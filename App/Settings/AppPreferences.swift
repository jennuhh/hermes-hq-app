// App-side preferences Settings controls on this iPhone (not the gateway): In-App Tips (`vendor/.../store/tips.ts`,
// default on; it gates the app's tips) and the completion sound picker
// (`CompletionCue.variant`). Rows the web has but this app has no behaviour for are left out (see SettingsRootView).

import Foundation

/// A local display choice. Saved progress stays available in the conversation's info.
enum ChatProgressPreference {
    static let key = "hqn.showTaskProgress"
    static let didChange = Notification.Name("hqn.showTaskProgress.changed")

    static var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            guard newValue != isEnabled else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

enum InAppTips {
    static let key = "hqn.inAppTips"

    static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static var isOn: Bool {
        get { isOn(in: .standard) }
        set {
            guard newValue != isOn else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            AppLog.note("settings", "In-App Tips set to \(newValue)")
        }
    }
}

/// [settings] Intro Splash (`vendor/.../store/intro-splash.ts`, default on): the bot's face and greeting on an empty
/// chat. Off: an empty chat is blank above the message bar (docs/spec/3x-settings.md §7).
enum IntroSplash {
    static let key = "hqn.introSplash"
    static let didChange = Notification.Name("hqn.introSplash.changed")

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            guard newValue != isOn else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            AppLog.note("settings", "Intro Splash set to \(newValue)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

/// [working-ring] Settings › Appearance › Theme › Working Ring (owner 2026-11-15: "a toggle to be able to remove the animation
/// that goes around a bot or session to show it's working"). On: a working bot's row, its pinned face and a working chat's
/// row wear the travelling ring (`WorkingArc`). Off: no ring anywhere; the working dots on a bot's face and a chat's
/// "Working…" line still say it is busy. Synced with the other Appearance settings.
/// [ring-off-default] Owner 2026-11-22 ("have the working ring be off by default going forward"): off unless turned on.
/// Both values are stored explicitly, so a device on an older build (where nothing stored meant on) reads the same.
nonisolated enum WorkingRing {
    static let key = "hqn.workingRing"
    /// Posted when the switch changes here (or is taken from another device): the Bots, Sessions and Other Apps lists
    /// ask their hairlines again. The ring itself reads the key through `@AppStorage` (`WorkingRingGate`).
    static let didChange = Notification.Name("hqn.workingRing.changed")

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
        set {
            guard newValue != isOn else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

/// [jobs-badge] Settings › Appearance › Tabs › Jobs Badge: when the Jobs tab's count of jobs under Needs Attention
/// clears (`JobsBadgeClear`). When Fixed, the default, is stored as nothing.
enum JobsBadgePref {
    static let key = "hqn.jobsBadgeClear"
    static let didChange = Notification.Name("hqn.jobsBadgeClear.changed")

    static var clear: JobsBadgeClear {
        get { UserDefaults.standard.string(forKey: key).flatMap(JobsBadgeClear.init(rawValue:)) ?? .whenFixed }
        set {
            guard newValue != clear else { return }
            if newValue == .whenFixed { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
            AppLog.note("settings", "Jobs Badge set to \(newValue.title)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

/// [settings] File Browser (`vendor/.../store/layout.ts` `$fileBrowserOpen`, default off). A phone has no "beside the
/// chat": on, a chat that has a project folder gets a Files button in its top bar; off, Files stays under ⋯ › More
/// (docs/spec/3x-settings.md §12).
enum FileBrowserPref {
    static let key = "hqn.fileBrowser"
    static let didChange = Notification.Name("hqn.fileBrowser.changed")

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
        set {
            guard newValue != isOn else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            AppLog.note("settings", "File Browser set to \(newValue)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// Whether a chat shows the bar button: the switch is on and the chat has a folder to list.
    nonisolated static func showsButton(on: Bool, directory: String?) -> Bool {
        on && !(directory ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Settings › Chat › Quick Swipe to Thinking.
enum QuickThinkingSwipePref {
    static let key = "hqn.quickThinkingSwipe"
    static let defaultValue = true

    static var isOn: Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? defaultValue
    }
}

/// Tester 2026-11-10: with a bot's pill picked, Sessions' New Chat started in no project at once; a chat in a
/// project (or a new project) sat behind the Filter menu. Compose now always opens the one New Chat sheet (the bot,
/// then the project). Off: with a pill picked, a chat in no project straight away, as before.
enum NewChatProjectChoice {
    static let key = "hqn.newChatAsksProject"

    static var isOn: Bool {
        // On by default: only "off" is stored. `bool(forKey:)`, so a launch argument's "NO" reads as off too.
        get { UserDefaults.standard.object(forKey: key) == nil ? true : UserDefaults.standard.bool(forKey: key) }
        set {
            if newValue { UserDefaults.standard.removeObject(forKey: key) } else { UserDefaults.standard.set(false, forKey: key) }
            AppLog.note("settings", "New Chat asks for a project: \(newValue)")
        }
    }
}

/// What the New Chat sheet last started: the bot (lit under All next time) and, per bot, the project (its row carries
/// "Last used"). On this device only.
enum NewChatLast {
    static let botKey = "hqn.newChat.lastBot"
    static let projectsKey = "hqn.newChat.lastProjects"
    static let recentsKey = "hqn.newChat.recentProjects"
    /// A sheet with this many projects or fewer lists them all; with more, `shownWhenMany` and All Projects.
    nonisolated static let showAllUpTo = 6
    nonisolated static let shownWhenMany = 5
    /// The stored word for No Project (a project's key is a folder path, never empty).
    nonisolated static let none = ""

    static var bot: String? { UserDefaults.standard.string(forKey: botKey) }

    /// The project `bot` last started in: a key, `none`, or nil when it has started nothing from the sheet.
    static func project(for bot: String) -> String? {
        (UserDefaults.standard.dictionary(forKey: projectsKey) as? [String: String])?[bot]
    }

    static func note(bot: String, project: String?) {
        UserDefaults.standard.set(bot, forKey: botKey)
        var all = (UserDefaults.standard.dictionary(forKey: projectsKey) as? [String: String]) ?? [:]
        all[bot] = project ?? none
        UserDefaults.standard.set(all, forKey: projectsKey)
        guard let project else { return }
        var recents = (UserDefaults.standard.dictionary(forKey: recentsKey) as? [String: [String]]) ?? [:]
        recents[bot] = Array(([project] + (recents[bot] ?? []).filter { $0 != project }).prefix(8))
        UserDefaults.standard.set(recents, forKey: recentsKey)
    }

    /// The projects `bot` started chats in from the sheet, newest first.
    static func recents(for bot: String) -> [String] {
        ((UserDefaults.standard.dictionary(forKey: recentsKey) as? [String: [String]]) ?? [:])[bot] ?? []
    }

    /// The projects the sheet lists, from `all` (their keys, in the list's own order): every one while there are few;
    /// with many, the `recent` ones first (newest first), filled from the list, and All Projects holds the rest.
    nonisolated static func shown(all: [String], recent: [String]) -> (keys: [String], more: Bool) {
        guard all.count > showAllUpTo else { return (all, false) }
        var keys: [String] = []
        for key in recent + all where all.contains(key) && !keys.contains(key) { keys.append(key) }
        return (Array(keys.prefix(shownWhenMany)), true)
    }

    /// Whether the row for `row` (nil: No Project) carries "Last used", given what is stored for the bot.
    nonisolated static func marks(stored: String?, row: String?) -> Bool {
        guard let stored else { return false }
        return stored == none ? row == nil : row == stored
    }

    /// The bot lit when the sheet opens: the picked pill's, else the one used last while it is still offered, else
    /// Hermes, else the first.
    nonisolated static func opensOn(picked: String?, last: String?, among ids: [String]) -> String {
        if let picked, ids.contains(picked) { return picked }
        if let last, ids.contains(last) { return last }
        return ids.contains("default") ? "default" : (ids.first ?? "default")
    }
}

/// [start-page] Owner 2026-12-09: the Mac opens on a new chat, its message box ready, instead of the last chat (or an
/// empty pane). On unless Settings › Chat › Open on a New Chat is turned off; never on the iPhone or iPad.
enum LaunchStartPage {
    static let key = "hqn.launchStartPage"

    static var chosen: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            AppLog.note("settings", "Open on a New Chat \(newValue ? "on" : "off")")
        }
    }

    static var isOn: Bool { DeviceWord.isMac && chosen }
}

/// [cmd-n] Tester 2026-11-02 (Mac): ⌘N asked for a bot (and a project) every time. It now starts a chat with one bot at
/// once, Hermes (the default profile) unless Settings › Chat › New Chat (⌘N) names another; ⇧⌘N (New Chat With…) keeps
/// the chooser. `ask` puts the chooser back on ⌘N.
enum NewChatKeyBot {
    static let key = "hqn.newChatKeyBot"
    static let ask = "ask"

    static var chosen: String {
        get { UserDefaults.standard.string(forKey: key) ?? "default" }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            AppLog.note("settings", "New Chat (⌘N) set to \(newValue)")
        }
    }

    /// What ⌘N opens. A tester 2026-11-02 (Discord): "Since bot chats are intended to be persistent and compact rather
    /// than reset … there should be an option for cmd+n to open an existing bot chat and focus the composer, rather than
    /// start a new session." `session` (the default) starts a new chat; `botChat` opens the bot's own chat (its Bots row)
    /// with the caret in the message field.
    enum Mode: String, CaseIterable, Identifiable {
        case session, botChat
        var id: String { rawValue }
        var title: String { self == .session ? "New Chat" : "Bot Chat" }
    }

    static let modeKey = "hqn.newChatKeyMode"

    static var mode: Mode {
        get { UserDefaults.standard.string(forKey: modeKey).flatMap(Mode.init(rawValue:)) ?? .session }
        set {
            guard newValue != mode else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: modeKey)
            AppLog.note("settings", "⌘N opens \(newValue.rawValue)")
        }
    }

    /// The project ⌘N starts the chat in: a project's key (its folder, `SessionProjects.key`); nil, none (Home, or the
    /// one project Filter › Project narrows Sessions to). Owner 2026-11-02: "have the session default to a certain project".
    static let projectKey = "hqn.newChatKeyProject"

    static var project: String? {
        get { UserDefaults.standard.string(forKey: projectKey).flatMap { $0.isEmpty ? nil : $0 } }
        set {
            guard newValue != project else { return }
            UserDefaults.standard.set(newValue ?? "", forKey: projectKey)
            AppLog.note("settings", "New Chat (⌘N) project set to \(newValue ?? "none")")
        }
    }

    /// The project ⌘N starts in among the gateway's project `keys`: the chosen one while a bot still has it, else none.
    static func project(chosen: String? = project, among keys: [String]) -> String? {
        guard let chosen, keys.contains(chosen) else { return nil }
        return chosen
    }

    /// The bot ⌘N starts with among the gateway's `bots`: the chosen one while the gateway still has it, else Hermes;
    /// nil asks (Ask Every Time). With the roster not read yet the chosen one is tried as it is.
    static func profile(chosen: String = chosen, among bots: [String]) -> String? {
        if chosen == ask { return nil }
        if bots.isEmpty || bots.contains(chosen) { return chosen }
        return bots.contains("default") ? "default" : bots.first
    }
}

/// The saved choice governs a normal send. A held Send or ⌘Return overrides just that message.
enum SendWhileBusy: String, CaseIterable, Identifiable {
    case auto, steer, queue
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: "Auto"
        case .steer: "Steer"
        case .queue: "Queue"
        }
    }
    var pickerTitle: String { self == .auto ? "Auto (recommended)" : title }
    var explanation: String {
        switch self {
        case .auto: ChatRowNotes.sendAuto
        case .steer: ChatRowNotes.sendSteer
        case .queue: ChatRowNotes.sendQueue
        }
    }
    var symbol: String {
        switch self {
        case .auto: "sparkles"
        case .steer: "arrow.turn.down.right"
        case .queue: "clock"
        }
    }

    static let key = "hqn.sendWhileBusy"
    private static let installKey = "hqn.sendWhileBusy.installDefault"
    static let autoTipSeenKey = "hqn.sendWhileBusy.autoTipSeen"

    /// Capture this before onboarding marks a new user as returning. Implicit defaults stay
    /// local so signing in on a new device cannot overwrite a choice from another device.
    static func prepareForLaunch(returningUser: Bool, defaults: UserDefaults = .standard) {
        guard defaults.object(forKey: installKey) == nil else { return }
        defaults.set((returningUser ? Self.steer : .auto).rawValue, forKey: installKey)
    }

    static func chosen(in defaults: UserDefaults) -> SendWhileBusy {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:))
            ?? defaults.string(forKey: installKey).flatMap(Self.init(rawValue:)) ?? .auto
    }

    /// Only an upgraded installation still using its original default. A saved or synced Steer is intentional.
    static func canEnableAutoFromTip(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil && chosen(in: defaults) == .steer && InAppTips.isOn(in: defaults)
    }

    static func canInviteToAuto(in defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: autoTipSeenKey) && canEnableAutoFromTip(in: defaults)
    }

    static var chosen: SendWhileBusy {
        get { chosen(in: .standard) }
        set {
            guard UserDefaults.standard.string(forKey: key) != newValue.rawValue else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            AppLog.note("settings", "Send While Replying set to \(newValue.rawValue)")
        }
    }

    /// Only a Hermes chat can request background work. Leave the saved choice intact on OpenClaw.
    nonisolated func available(allowAuto: Bool) -> Self { self == .auto && !allowAuto ? .steer : self }

    nonisolated static func options(running: Bool, allowAuto: Bool) -> [Self] {
        if running { return allowAuto ? [.auto, .steer, .queue] : [.steer, .queue] }
        return allowAuto ? [.auto, .steer] : []
    }

    nonisolated static func mode(picked: Self? = nil, command: Bool = false, chosen: Self) -> Self {
        if let picked { return picked }
        if command { return chosen == .queue ? .steer : .queue }
        return chosen
    }

    nonisolated static func queues(picked: SendWhileBusy? = nil, command: Bool = false, chosen: SendWhileBusy) -> Bool {
        mode(picked: picked, command: command, chosen: chosen) == .queue
    }
}

/// [compact-composer] How the chat message bar and its + sheet are laid out:
/// - `.compact` (default): single-row Grok-style pill (+, field, mic, monochrome Talk/Send), with Model, Commands, and
///   Link consolidated inside + and duplicate Memo/Talk tiles removed.
/// - `.classic`: the previous two-row bar on iPhone/iPad (+, ☰, Model pill, mic, Talk/Send) and the expanded bar on
///   Mac, with the original + sheet and ⋯ rows.
enum ComposerStyle: String, CaseIterable, Identifiable {
    case compact, classic
    var id: String { rawValue }
    var title: String { self == .compact ? "Compact" : "Classic" }

    static let key = "hqn.composerStyle"
    static let didChange = Notification.Name("hqn.composerStyle.didChange")

    /// `-HQDebugComposerStyle compact|classic` (this launch only, for tests and captures).
    nonisolated(unsafe) static var debugOverride: ComposerStyle?

    static var chosen: ComposerStyle {
        get {
            if let debugOverride { return debugOverride }
            return UserDefaults.standard.string(forKey: key).flatMap(ComposerStyle.init(rawValue:)) ?? .compact
        }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            AppLog.note("settings", "Message Bar set to \(newValue.rawValue)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static var isCompact: Bool { chosen == .compact }
}

/// [swipe-left] What a swipe in from the right edge of a bot's chat opens on iPhone and iPad (Settings › Chat ›
/// Swipe Left in a Bot's Chat; owner 2026-12-09). The tab on that edge opens the same thing with a tap.
/// - `.chats` (default): the bot's chats slide over the chat (`PhoneBotChatsDrawer`).
/// - `.sideQuestion`: Hermes's `/btw`, typed into the message bar with the keys up (OpenClaw: its Side Chat sheet).
/// - `.threads`: this chat's threads slide over it, newest first; a tap opens one.
/// - `.browser`: Watch Browser for this chat (`AppModel.openBrowser`).
/// - `.off`: no swipe and no tab.
enum ChatSwipeLeft: String, CaseIterable, Identifiable {
    case chats, sideQuestion, threads, browser, off
    var id: String { rawValue }

    var title: String {
        switch self {
        case .chats: "Chats"
        case .sideQuestion: "Side Question"
        case .threads: "Threads"
        case .browser: "Browser"
        case .off: "Off"
        }
    }

    /// Short description shown under each choice in Settings › Chat.
    var subtitle: String {
        switch self {
        case .chats: "This bot’s chats and projects"
        case .sideQuestion: "Ask a side question without interrupting"
        case .threads: "This chat's threads"
        case .browser: "Watch this chat's browser"
        case .off: "Turn off the edge swipe and tab"
        }
    }

    /// SF Symbol used for the Settings row's icon tile.
    var symbol: String {
        switch self {
        case .chats: "bubble.left.and.text.bubble.right"
        case .sideQuestion: "questionmark.bubble"
        case .threads: "arrow.turn.down.right"
        case .browser: "safari"
        case .off: "minus.circle"
        }
    }

    /// The edge tab's VoiceOver hint.
    var hint: String {
        switch self {
        case .chats: "Shows this bot’s chats and projects."
        case .sideQuestion: "Asks a side question without interrupting this chat."
        case .threads: "Shows this chat's threads."
        case .browser: "Opens this chat's browser."
        case .off: ""
        }
    }

    static let key = "hqn.chatSwipeLeft"
    static let didChange = Notification.Name("hqn.chatSwipeLeft.didChange")

    static var chosen: ChatSwipeLeft {
        get { UserDefaults.standard.string(forKey: key).flatMap(ChatSwipeLeft.init(rawValue:)) ?? .chats }
        set {
            guard newValue != chosen else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            AppLog.note("settings", "Swipe Left set to \(newValue.rawValue)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }
}

/// [all-gateways] Optional unified view across all saved gateways (Settings › Gateways › Show All Gateways Together,
/// and "All Gateways" in the gateway switcher menu). Off by default so single-gateway behavior and resource usage
/// stay completely unchanged unless opted in; only active when at least two gateways are saved.
enum AllGatewaysMode {
    static let key = "hqn.allGateways"
    static let didChange = Notification.Name("hqn.allGateways.didChange")

    static var isOn: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
        set {
            guard newValue != isOn else { return }
            UserDefaults.standard.set(newValue, forKey: key)
            AppLog.note("settings", "All Gateways Together set to \(newValue)")
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    /// [all-gateways] Gateways eligible to combine in All Gateways Together.
    /// Scoped to Hermes gateways so OpenClaw keeps its own dedicated Chats-first layout, tools, and theme.
    nonisolated static func eligibleAccounts(_ accounts: [GatewayAccount]) -> [GatewayAccount] {
        accounts.filter { !$0.isOpenClaw }
    }

    /// True when at least two eligible (Hermes) gateways are saved on this device.
    nonisolated static func canEnable(accounts: [GatewayAccount]) -> Bool {
        eligibleAccounts(accounts).count > 1
    }

    /// Whether the multi-gateway view is actually in effect for a device with `accountCount` eligible saved gateways.
    nonisolated static func effective(isOn: Bool, accountCount: Int) -> Bool {
        isOn && accountCount > 1
    }

    /// Whether the multi-gateway view is in effect for `accounts` and the currently focused `activeAccount`.
    /// Focusing an OpenClaw gateway suspends unified Hermes mode so OpenClaw renders its full native experience.
    nonisolated static func effective(isOn: Bool, accounts: [GatewayAccount], activeAccount: GatewayAccount?) -> Bool {
        guard isOn, activeAccount?.isOpenClaw != true else { return false }
        return eligibleAccounts(accounts).count > 1
    }

    static func effective(accountCount: Int) -> Bool {
        effective(isOn: isOn, accountCount: accountCount)
    }

    static func effective(accounts: [GatewayAccount], activeAccount: GatewayAccount?) -> Bool {
        effective(isOn: isOn, accounts: accounts, activeAccount: activeAccount)
    }
}

/// [all-gateways] Device-local display order and collapse state for gateway groups when All Gateways Together is on.
/// Stored separately from the active gateway so clicking a bot on another gateway never shifts gateways under the pointer.
enum GatewayGroupPrefs {
    static let orderKey = "hqn.gatewayGroups.order"
    static let collapsedKey = "hqn.gatewayGroups.collapsed"
    static let didChange = Notification.Name("hqn.gatewayGroups.didChange")

    static var order: [String] {
        get { UserDefaults.standard.stringArray(forKey: orderKey) ?? [] }
        set {
            guard newValue != order else { return }
            UserDefaults.standard.set(newValue, forKey: orderKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static var collapsed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: collapsedKey) ?? []) }
        set {
            let sorted = newValue.sorted()
            guard sorted != (UserDefaults.standard.stringArray(forKey: collapsedKey) ?? []) else { return }
            UserDefaults.standard.set(sorted, forKey: collapsedKey)
            NotificationCenter.default.post(name: didChange, object: nil)
        }
    }

    static func isCollapsed(_ accountId: String) -> Bool {
        collapsed.contains(accountId)
    }

    static func setCollapsed(_ accountId: String, _ isCollapsed: Bool) {
        var next = collapsed
        if isCollapsed { next.insert(accountId) } else { next.remove(accountId) }
        collapsed = next
    }

    static func toggleCollapsed(_ accountId: String) {
        setCollapsed(accountId, !isCollapsed(accountId))
    }

    /// Orders `items` according to the persisted gateway order, appending any new gateways in their incoming order.
    static func ordered<T>(_ items: [T], id: (T) -> String) -> [T] {
        let byId = Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        let ids = GatewayDisambiguation.mergedOrder(saved: order, current: items.map(id))
        return ids.compactMap { byId[$0] }
    }

    static func move(_ accountId: String, by delta: Int, among visible: [String]) {
        order = GatewayDisambiguation.reordered(saved: order, visible: visible, moving: accountId, by: delta)
    }

    static func move(_ accountId: String, to targetId: String, among visible: [String]) {
        order = GatewayDisambiguation.reordered(saved: order, visible: visible, moving: accountId, to: targetId)
    }

    /// Drops state for gateways that are no longer saved on this device.
    static func prune(keeping accountIds: Set<String>) {
        order = order.filter { accountIds.contains($0) }
        collapsed = collapsed.filter { accountIds.contains($0) }
    }
}
