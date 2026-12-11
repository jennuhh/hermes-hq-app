// [restore] Reopening the last chat on a cold launch (HermesKit/Store/LaunchChatMemory.swift says what is remembered
// and when it is not reopened). The chat goes back over the list (or page) it was opened from before the first frame,
// without a push, so Back returns there as it did; its rows paint from the transcript cache as a tapped open's do. When
// the lists it is checked against have nothing cached yet, the check waits for their first answer (at most 8 s, the
// web's settle limit) and the chat is put back then only if nothing else was opened meanwhile. A chat reopened from
// cache that the gateway's first fresh answer no longer has (deleted, archived, its bot removed) goes back to its list
// quietly. A launch from a tapped alert or a link opens that instead.

import UIKit

/// What the launch restore still waits for.
enum LaunchChatWatch {
    /// The lists had nothing cached: decide on their first answer.
    case awaiting(RememberedChat, until: Date)
    /// Reopened from cached lists: confirm against the first fresh answer.
    case verifying(RememberedChat, screen: WeakBox<UIViewController>, until: Date)
    /// [start-page] The Mac's start page waits for the roster's first answer (no bot is known yet).
    case starting(until: Date)
}

extension MainTabController {
    /// Set by the scene for its cold launch only: a sign-in, the next saved account after a sign-out and a gateway switch
    /// never reopen a chat.
    static var launchRestorePending = false

    /// Called once from `init`, after the tabs (and the last tab) are in place.
    func restoreLaunchChat() {
        defer {
            launchChatSettled = true
            noteLaunchScreen()
        }
        guard Self.launchRestorePending else { return }
        Self.launchRestorePending = false
        guard let model = services as? AppModel, let account = model.account?.id else { return }
        // [start-page] The Mac opens on a new chat (Settings › Chat › Open on a New Chat), not the last one.
        if LaunchStartPage.isOn {
            AppLog.note("restore", "skipped: the Mac opens on a new chat")
            return startLaunchPage(model, always: true)
        }
        let memory = LaunchChatMemory.shared
        guard let chat = memory.recall(account: account) else {
            if memory.crashed(account: account) { AppLog.note("restore", "skipped: \(LaunchChatDecision.Reason.crashed.rawValue)") }
            return startLaunchPage(model)
        }
        guard memory.resume(account: account) else {
            AppLog.note("restore", "skipped: \(LaunchChatDecision.Reason.resumeOff.rawValue)")
            return startLaunchPage(model)
        }
        // Nothing to check it against yet (a first launch after an update, caches cleared): the lists' first answer.
        guard chat.botChat ? !model.bots.isEmpty : model.launchSessionsCached else {
            AppLog.note("restore", "waiting for the lists")
            watchLaunchLists(model)
            launchChatWatch = .awaiting(chat, until: Date().addingTimeInterval(8))
            return
        }
        switch decideLaunchChat(chat, model: model) {
        case .skip(let reason):
            AppLog.note("restore", "skipped: \(reason.rawValue)")
            startLaunchPage(model)
        case .reopen(let chat):
            guard let screen = placeLaunchChat(chat, model: model) else { return startLaunchPage(model) }
            AppLog.note("restore", "reopened the last chat (\(chat.origin.rawValue))")
            watchLaunchLists(model)
            launchChatWatch = .verifying(chat, screen: WeakBox(screen), until: Date().addingTimeInterval(30))
        }
    }

    /// The screen on show is what the next cold launch reopens: kept current on every tab change and navigation, and
    /// written again as the app leaves the foreground (SceneDelegate).
    func noteLaunchScreen() {
        guard launchChatSettled, let account = services.account?.id else { return }
        if let start = launchStartScreen {   // [start-page]
            if start.isUntouchedStartPage, paneChatOnShow?.chat === start { return }
            launchStartScreen = nil
        }
        if let live = paneChatOnShow?.chat.session as? LiveChatSession { MoreChatFolder.note(live, account: account) }   // [morepages] Files' "last chat" folder
        LaunchChatMemory.shared.remember(rememberedChatOnShow(), account: account,
                                         foreground: UIApplication.shared.applicationState != .background)
    }

    /// The chat on top of the selected tab, and where it was opened from.
    private func rememberedChatOnShow() -> RememberedChat? {
        // [m9/ipad] In two panes the chat is in the right pane; its origin is the list it was opened from.
        guard let (screen, navigation, tab) = paneChatOnShow,
              let live = screen.session as? LiveChatSession else { return nil }
        if screen.isUntouchedStartPage { return nil }   // [start-page] nothing to reopen: no chat was made
        let origin: RememberedChat.Origin = tab == .bots ? .bots : tab == .sessions ? .sessions : .page
        let kind = navigation.tabBarItem.accessibilityIdentifier
        if origin == .page && kind == nil { return nil }
        return RememberedChat(origin: origin, profile: live.profile, storedId: live.storedSessionId ?? live.resolvedStoredId,
                              botChat: live.menus.isBotChat, pageTab: origin == .page ? tab?.rawValue : nil,
                              pageKind: origin == .page ? kind : nil)
    }

    private func decideLaunchChat(_ chat: RememberedChat, model: AppModel) -> LaunchChatDecision {
        LaunchChatDecision.decide(chat, crashed: false, resume: true,
                                  bot: { id in model.bots.contains { $0.id == id } },
                                  listed: { profile, id in model.launchListedSession(profile: profile, id: id) != nil },
                                  page: { [weak self] tab, kind in self?.pageNavigation(tab, kind: kind) != nil })
    }

    /// [taborder] `tab` is the page tab's tag (`HQTab`), which is also the place it had when older builds saved it.
    private func pageNavigation(_ tab: Int, kind: String) -> UINavigationController? {
        guard tab >= HQTab.jobs.rawValue, let page = HQTab(rawValue: tab),
              let navigation = controller(for: page) as? UINavigationController,
              navigation.tabBarItem.accessibilityIdentifier == kind else { return nil }
        return navigation
    }

    /// Puts the chat over its tab's root, with no push: [list, chat], Back pops to the list.
    private func placeLaunchChat(_ chat: RememberedChat, model: AppModel) -> UIViewController? {
        let navigation: UINavigationController?
        switch chat.origin {
        case .bots: navigation = listStack(.bots)            // [customtabs] the other list's while Bots is hidden
        case .sessions: navigation = listStack(.sessions)
        case .page: navigation = chat.pageKind.flatMap { pageNavigation(chat.pageTab ?? -1, kind: $0) }
        }
        guard let navigation, let root = navigation.viewControllers.first else { return nil }
        let session: ChatSessionModel
        if let prepared = model.takePreparedLaunchChat(matching: chat) {
            session = prepared
        } else if chat.botChat, let bot = model.bots.first(where: { $0.id == chat.profile }) {
            session = model.chat(for: bot)
        } else if let id = chat.storedId, let summary = model.launchListedSession(profile: chat.profile, id: id) {
            session = model.chat(for: summary)
        } else {
            return nil
        }
        let screen = makeChat(session)
        screen.hidesBottomBarWhenPushed = true
        screen.navigationItem.largeTitleDisplayMode = .never
        if let tab = viewControllers?.firstIndex(where: { $0 === navigation }), selectedIndex != tab { selectedIndex = tab }
        // Disable animations while placing the restored chat onto the navigation stack so UIKit on iOS 26/27 never
        // attaches an implicit fluid spring animation from `.zero` to `UIViewControllerWrapperView`.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation {
            navigation.setViewControllers([root, screen], animated: false)
        }
        CATransaction.commit()
        return screen
    }

    private func watchLaunchLists(_ model: AppModel) {
        model.onLaunchListsChange = { [weak self, weak model] in
            guard let self, let model else { return }
            self.launchListsChanged(model)
        }
    }

    /// The roster or the Sessions list changed: settle what the launch restore waits for.
    private func launchListsChanged(_ model: AppModel) {
        guard let watch = launchChatWatch else { model.onLaunchListsChange = nil; return }
        let done = { [weak self] in
            self?.launchChatWatch = nil
            model.onLaunchListsChange = nil
        }
        switch watch {
        case .awaiting(let chat, let until):
            guard Date() < until else { return done() }
            guard chat.botChat ? model.botsLoaded : model.launchSessionsCached else { return }
            done()
            // Only onto the list the launch showed, untouched: anything opened meanwhile stands.
            guard presentedViewController == nil, nothingOpen else { return }   // [m9/ipad] `nothingOpen` covers the right pane
            switch decideLaunchChat(chat, model: model) {
            case .skip(let reason):
                AppLog.note("restore", "skipped: \(reason.rawValue)")
                startLaunchPage(model)
            case .reopen(let chat):
                if placeLaunchChat(chat, model: model) != nil {
                    AppLog.note("restore", "reopened the last chat (\(chat.origin.rawValue)) after the lists loaded")
                    noteLaunchScreen()
                }
            }
        case .starting(let until):
            guard Date() < until else { return done() }
            guard !model.bots.isEmpty else { return }
            done()
            guard presentedViewController == nil, nothingOpen else { return }
            if let screen = placeStartPage(selectsBots: true) {
                launchStartScreen = screen
                AppLog.note("restore", "start page after the roster loaded")
            }
        case .verifying(let chat, let screen, let until):
            guard Date() < until, let shown = screen.value, let navigation = shown.navigationController,
                  navigation.topViewController === shown else { return done() }
            guard chat.botChat ? model.launchBotsFresh : model.launchSessionsFresh else { return }
            done()
            guard case .skip(let reason) = decideLaunchChat(chat, model: model) else { return }
            AppLog.note("restore", "closed the reopened chat: \(reason.rawValue)")
            // [m9/ipad] Two panes: the right pane goes back to its placeholder.
            if split?.isDouble == true { leave(shown, animated: true) } else { navigation.popToRootViewController(animated: true) }
        }
    }
}

extension AppModel {
    /// A listed chat of `profile` (Sessions recents, scheduled runs, messaging threads), as the lists hold it now.
    func launchListedSession(profile: String, id: String) -> SessionSummary? {
        guard let store = sessionStore else { return nil }
        return (store.sessions + store.cronSessions + store.messagingSessions).first { $0.id == id && $0.profile == profile }
    }

    /// The Sessions list has rows from its cache or a read.
    var launchSessionsCached: Bool { sessionStore?.lastUpdated != nil }
    /// The roster answered since launch (not only painted from cache).
    var launchBotsFresh: Bool { (botStore?.phase ?? .none) >= .slim }
    /// The roster either answered fresh or finished with an error.
    var launchBotsDone: Bool {
        guard let botStore else { return false }
        if case .failed = botStore.loadState { return true }
        return launchBotsFresh
    }
    /// The Sessions list answered since launch.
    var launchSessionsFresh: Bool { sessionStore?.loadState == .ready }
    /// The Sessions list either answered fresh or finished with an error.
    var launchSessionsDone: Bool {
        guard let sessionStore else { return false }
        switch sessionStore.loadState {
        case .ready, .failed: return true
        case .idle, .loading: return false
        }
    }

    /// Pre-opens `chat` while the launch screen still covers the window so fresh history, inflight turns, and model
    /// state settle before the first visible frame. Reuses an already-prepared session when its target still matches,
    /// and replaces it if a bot's canonical session changed while the app was away.
    @discardableResult
    func prepareLaunchChat(_ chat: RememberedChat) -> LiveChatSession? {
        if chat.botChat {
            guard let bot = bots.first(where: { $0.id == chat.profile }) else { return nil }
            if let existing = preparedLaunchChat, existing.chat == chat {
                let freshId = bot.canonicalSessionId
                let oldId = existing.session.storedSessionId
                if freshId == nil || oldId == nil || freshId == oldId { return existing.session }
                discardPreparedLaunchChat()
            } else if preparedLaunchChat != nil {
                discardPreparedLaunchChat()
            }
            guard let live = self.chat(for: bot) as? LiveChatSession else { return nil }
            live.onOpenStateChange = { [weak self] in self?.onLaunchReadinessChange?() }
            preparedLaunchChat = (chat, live)
            live.start()
            return live
        } else {
            guard let id = chat.storedId, let summary = launchListedSession(profile: chat.profile, id: id) else { return nil }
            if let existing = preparedLaunchChat, existing.chat == chat { return existing.session }
            discardPreparedLaunchChat()
            guard let live = self.chat(for: summary) as? LiveChatSession else { return nil }
            live.onOpenStateChange = { [weak self] in self?.onLaunchReadinessChange?() }
            preparedLaunchChat = (chat, live)
            live.start()
            return live
        }
    }

    /// Hands ownership of a matching pre-opened launch chat to `MainTabController` on restore.
    func takePreparedLaunchChat(matching chat: RememberedChat) -> LiveChatSession? {
        guard let existing = preparedLaunchChat, existing.chat == chat else { return nil }
        if chat.botChat, let bot = bots.first(where: { $0.id == chat.profile }),
           let freshId = bot.canonicalSessionId, let oldId = existing.session.storedSessionId, freshId != oldId {
            discardPreparedLaunchChat()
            return nil
        }
        preparedLaunchChat = nil
        existing.session.onOpenStateChange = nil
        return existing.session
    }

    /// Stops and drops any pre-opened launch chat that was not handed over to a chat screen.
    func discardPreparedLaunchChat() {
        guard let existing = preparedLaunchChat else { return }
        preparedLaunchChat = nil
        existing.session.onOpenStateChange = nil
        existing.session.stopObserving()
    }

    /// `display.resume_last_session` from the gateway's config, once per sign-in, a moment after the link is first
    /// ready (the gateway reads its whole config under one lock; the launch's own reads go first). Kept for the next
    /// cold launch; a failed read keeps the last answer.
    func readResumePreference() {
        guard !resumePreferenceRead, let client, let account else { return }
        resumePreferenceRead = true
        let accountId = account.id
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let on = await Self.readResume(client), let self, self.account?.id == accountId else { return }
            if LaunchChatMemory.shared.resume(account: accountId) != on { AppLog.note("restore", "reopen last chat: \(on ? "on" : "off")") }
            LaunchChatMemory.shared.setResume(on, account: accountId)
        }
    }

    @concurrent private static func readResume(_ client: any GatewayClient) async -> Bool? {
        guard let data = try? await client.configData([]),   // [load-cache] shared with the launch's other readers
              let json = try? JSONValue.parse(data) else { return nil }
        return LaunchChatMemory.resume(config: json)
    }
}

// MARK: [start-page] The Mac opens on a new chat

extension MainTabController {
    /// The launch has no chat to put back (or the Mac is set to open on a new one): the start page, in the Bots place,
    /// whose list is the sidebar, so the page has the whole card. `always`: whatever place the last run left on show;
    /// otherwise only over Bots or Sessions (a launch that lands on Jobs or Kanban keeps that page).
    fileprivate func startLaunchPage(_ model: AppModel, always: Bool = false) {
        guard DeviceWord.isMac else { return }
        guard always || shownTab == .bots || shownTab == .sessions else { return }
        guard !model.bots.isEmpty else {
            AppLog.note("restore", "start page waits for the roster")
            model.onLaunchListsChange = { [weak self, weak model] in
                guard let self, let model else { return }
                self.startPageListsChanged(model)
            }
            launchChatWatch = .starting(until: Date().addingTimeInterval(8))
            return
        }
        if let screen = placeStartPage(selectsBots: true) {
            launchStartScreen = screen
            AppLog.note("restore", "start page")
        }
    }

    private func startPageListsChanged(_ model: AppModel) {
        guard case .starting(let until)? = launchChatWatch else { model.onLaunchListsChange = nil; return }
        guard Date() < until else { launchChatWatch = nil; model.onLaunchListsChange = nil; return }
        guard !model.bots.isEmpty else { return }
        launchChatWatch = nil
        model.onLaunchListsChange = nil
        guard presentedViewController == nil, nothingOpen else { return }
        if let screen = placeStartPage(selectsBots: true) {
            launchStartScreen = screen
            AppLog.note("restore", "start page after the roster loaded")
        }
    }

    /// The bot a start page begins with: `profile`, else ⌘N's (Settings › Chat › New Chat), else Hermes.
    private func startBot(_ model: AppModel, profile: String?) -> Bot? {
        let shown = model.bots.filter { !$0.hidden }
        let id = profile ?? NewChatKeyBot.profile(among: shown.map(\.id)) ?? "default"
        return shown.first { $0.id == id } ?? shown.first { $0.id == "default" } ?? shown.first ?? model.bots.first
    }

    /// A start page for `profile` (nil: the usual bot), not yet on any stack. Nil off the Mac, signed out, or with no bot.
    func makeStartPage(profile: String? = nil) -> ChatViewController? {
        guard DeviceWord.isMac, let model = services as? AppModel, let bot = startBot(model, profile: profile),
              let session = model.startChat(for: bot), let screen = makeChat(session) as? ChatViewController else { return nil }
        screen.hidesBottomBarWhenPushed = true
        screen.navigationItem.largeTitleDisplayMode = .never
        screen.startPage = true
        let current = bot.id
        screen.startBotMenu = { [weak self] in
            guard let self, let model = self.services as? AppModel else { return nil }
            let bots = model.bots.filter { !$0.hidden || $0.id == current }
            guard bots.count > 1 else { return nil }
            return UIMenu(children: bots.map { other in
                UIAction(title: other.name, state: other.id == current ? .on : .off) { [weak self] _ in
                    guard other.id != current else { return }
                    AppLog.note("mac", "start page: another bot")
                    self?.placeStartPage(profile: other.id, selectsBots: false)
                }
            })
        }
        return screen
    }

    /// Puts a start page over the Bots list (the right pane in two panes), in place of what is there.
    /// `selectsBots`: Bots becomes the place on show (the launch); otherwise the place on show stays.
    @discardableResult
    func placeStartPage(profile: String? = nil, selectsBots: Bool) -> ChatViewController? {
        guard let navigation = listStack(.bots), let root = navigation.viewControllers.first,
              let screen = makeStartPage(profile: profile) else { return nil }
        if selectsBots, selectedViewController !== navigation {
            #if targetEnvironment(macCatalyst)
            if let split {
                split.switchPlace(to: navigation) { pick(navigation) }
            } else if let tab = viewControllers?.firstIndex(where: { $0 === navigation }) {
                selectedIndex = tab   // the launch, before the window has its panes
            }
            #else
            if let tab = viewControllers?.firstIndex(where: { $0 === navigation }) { selectedIndex = tab }
            #endif
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation { navigation.setViewControllers([root, screen], animated: false) }
        CATransaction.commit()
        return screen
    }
}
