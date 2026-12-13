// The running app as `IntentsRuntime` sees it (docs/spec/3x-intents.md §3.4): the signed-in account and its roster
// from `AppModel`, the screens from `MainTabController`, the recorder from `MemoController`.

import UIKit

nonisolated enum IntentDisplay {
    static func result(visible: Bool, gone: Bool) -> IntentsSessionOpen? {
        if gone { return .gone }
        return visible ? .opened : nil
    }
}

extension Notification.Name {
    static let intentTabsReady = Notification.Name("hq.intents.tabsReady")
    static let intentChatChanged = Notification.Name("hq.intents.chatChanged")
}

/// Observe the actual terminal callback, including failures that never produce a
/// visit. Forward launch restoration's callback and remove this hook on completion.
@MainActor enum IntentOpenWatch {
    static func terminal(_ live: LiveChatSession) -> IntentsSessionOpen? {
        if live.chatGone { return .gone }
        guard live.openFinished else { return nil }
        return live.openError == nil && live.openSettled ? .opened : .failed
    }

    static func install(on live: LiveChatSession, receive: @escaping (IntentsSessionOpen) -> Void) {
        if let result = terminal(live) { receive(result); return }
        let previous = live.onOpenStateChange
        live.onOpenStateChange = { [weak live] in
            guard let live else { return }
            if let result = terminal(live) {
                live.onOpenStateChange = previous
                receive(result)
            }
            previous?()
        }
    }
}

@MainActor final class LiveIntentsHost: IntentsHost {
    @MainActor private final class TransitionGate { var waiting = false }

    /// Register before sampling state, coalesce bursts, and tear down every observer on
    /// success, timeout or task cancellation. No wakeups while a slow gateway is idle.
    private func observe(until deadline: Double, transition: UIViewControllerTransitionCoordinator? = nil,
                         ready: () -> Bool) async {
        let (stream, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let center = NotificationCenter.default
        let names: [Notification.Name] = [.intentTabsReady, .intentChatChanged, SessionStrip.listChanged,
                                          UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
                                          UIApplication.didEnterBackgroundNotification, UIWindow.didBecomeVisibleNotification]
        let observers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in events.yield(()) }
        }
        // A reference avoids mutating a captured local from an escaping transition completion.
        let gate = TransitionGate()
        if let transition {
            gate.waiting = true
            if !transition.animate(alongsideTransition: nil, completion: { _ in
                gate.waiting = false
                events.yield(())
            }) { gate.waiting = false }
        }
        let delay = max(0, deadline - now())
        let timeout = Task {
            try? await Task.sleep(for: .milliseconds(delay))
            events.finish()
        }
        defer {
            observers.forEach { center.removeObserver($0) }
            timeout.cancel()
            events.finish()
        }
        events.yield(())
        for await _ in stream {
            if Task.isCancelled || (!gate.waiting && ready()) { return }
        }
    }

    func waitForRoute(until deadline: Double, ready: () -> Bool) async {
        guard !ready(), !Task.isCancelled, deadline > now() else { return }
        await observe(until: deadline, ready: ready)
    }

    private func current(_ root: MainTabController, _ client: any GatewayClient, until deadline: Double) -> Bool {
        !Task.isCancelled && isActive && isReady && now() < deadline && self.root === root &&
            model?.client === client && model?.account?.id == client.account.id
    }

    private func displayed(_ screen: ChatViewController, root: MainTabController, until deadline: Double) async -> IntentsSessionOpen {
        guard let live = screen.session as? LiveChatSession else { return .failed }
        let transition = screen.transitionCoordinator ?? screen.navigationController?.transitionCoordinator
        var displayed = false
        IntentOpenWatch.install(on: live) { [weak self, weak live, weak screen, weak root] result in
            NotificationCenter.default.post(name: .intentChatChanged, object: nil)
            guard displayed, result != .opened, let self, let root, let live, let screen,
                  self.root === root, self.model?.client === live.client, self.model?.account?.id == live.account.id,
                  (screen.session as? LiveChatSession) === live, root.chatOnShow === screen,
                  screen.viewIfLoaded?.window != nil else { return }
            screen.showNotice(result == .gone ? IntentsText.chatGone() : IntentsText.chatDidNotOpen)
        }
        await observe(until: deadline, transition: transition) {
            !self.current(root, live.client, until: deadline) || live.chatGone ||
                (root.chatOnShow === screen && screen.viewIfLoaded?.window != nil)
        }
        guard current(root, live.client, until: deadline), (screen.session as? LiveChatSession) === live,
              root.chatOnShow === screen, screen.viewIfLoaded?.window != nil,
              screen.navigationController?.transitionCoordinator == nil else { return .failed }
        if let result = IntentOpenWatch.terminal(live), result != .opened {
            if result == .gone, let navigation = screen.navigationController, navigation.topViewController === screen {
                navigation.popViewController(animated: false)
            }
            return result
        }
        displayed = true
        return .opened
    }

    private weak var model: AppModel?

    init(model: AppModel) { self.model = model }

    private var root: MainTabController? { MainTabController.current }

    // MARK: Account and roster

    var account: String? { model?.intentsAccount }

    var isActive: Bool { UIApplication.shared.applicationState == .active }

    var isForeground: Bool {
        UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
    }

    func cancelLaunchRestore() {
        var event: String?
        if MainTabController.launchRestorePending {
            MainTabController.launchRestorePending = false
            event = "launch restore canceled"
        }
        // A restore already in flight stops: one still waiting for the lists never shows its chat; one that has put
        // its chat back is no longer checked (the shortcut's chat takes its place).
        if let root, let watch = root.launchChatWatch {
            root.launchChatWatch = nil
            if case .awaiting = watch { event = "launch restore canceled" } else { event = event ?? "launch restore replaced" }
        }
        guard let event else { return }
        AppLog.note("intents", event)
        IntentsEvents.note(event)
    }

    var isReady: Bool { model?.account != nil && model?.client != nil && root?.viewIfLoaded?.window != nil }

    var rosterLoaded: Bool { model?.botsLoaded ?? false }

    func bot(forKey key: String) -> Bot? {
        guard let profile = VoiceBotCatalog.profile(key: key) else { return nil }
        return model?.routeBots.first { $0.id == profile }
    }

    func refreshRoster() async {
        AppLog.note("intents", "roster read")
        await model?.botStore?.refresh()
    }

    func syncCatalog() { model?.intentsListsChanged() }

    // MARK: The bot's chat

    func openBotChat(_ bot: Bot) async throws -> (any IntentsChat)? {
        try await openBotChat(bot, until: now() + 10_000)
    }

    func openBotChat(_ bot: Bot, until deadline: Double) async throws -> (any IntentsChat)? {
        guard let model, let root, let client = model.client, current(root, client, until: deadline) else { return nil }
        func member() -> Bot? {
            model.routeBots.first { $0.id == bot.id && $0.canonicalSessionId == bot.canonicalSessionId }
        }
        guard member() != nil else { return nil }
        let key = bot.canonicalSessionId.map { RouteSession(client: client, profile: bot.id, stored: $0) }
        if let key, await key.verify(timeout: (deadline - now()) / 1000) != .opened { return nil }
        guard current(root, client, until: deadline), member() != nil else { return nil }
        if let top = topChat(of: root), LiveIntentsChat.botProfile(top) == bot.id, settled(top),
           let live = top.session as? LiveChatSession, live.client === client, live.account.id == client.account.id,
           key?.matches(live) == true {
            guard await displayed(top, root: root, until: deadline) == .opened else { return nil }
            return LiveIntentsChat(screen: top)
        }
        guard current(root, client, until: deadline), member() != nil else { return nil }
        guard await root.clearForRoute(until: deadline, valid: { self.current(root, client, until: deadline) && member() != nil }) else { throw IntentsKept() }
        guard current(root, client, until: deadline), let selected = member(),
              let live = model.chat(for: selected) as? LiveChatSession, live.client === client,
              live.account.id == client.account.id, live.profile == bot.id, !live.chatGone,
              key?.matches(live) ?? (live.storedSessionId == nil) else { return nil }
        model.cancelPendingAlert()
        TasksHub.cancelPendingOpen()
        guard let chat = model.presentRouteChat(live, bot: true, root: root),
              await displayed(chat, root: root, until: deadline) == .opened else { return nil }
        return LiveIntentsChat(screen: chat)
    }

    private func topChat(of root: MainTabController) -> ChatViewController? {
        root.chatOnShow
    }

    /// In a window with no transition running (the rule of `M2Wiring.whenChatSettles`).
    private func settled(_ chat: ChatViewController) -> Bool {
        chat.viewIfLoaded?.window != nil && chat.navigationController?.transitionCoordinator == nil
    }

    var takeInProgress: (key: String?, active: Bool) {
        let controller = MemoController.shared
        guard controller.state.phase != .idle else { return (nil, false) }
        let live = controller.target?.session as? LiveChatSession
        return (live.flatMap { $0.menus.isBotChat ? VoiceBotCatalog.key(profile: $0.profile) : nil }, true)
    }

    func now() -> Double { Date().timeIntervalSince1970 * 1000 }

    func sleep(ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    // MARK: Alerts

    func show(_ notice: IntentsNoticeContent) { IntentsNotice.shared.show(notice) }
    func dismissNotice() { IntentsNotice.shared.dismiss() }
    func isShowing(_ notice: IntentsNoticeContent) -> Bool { IntentsNotice.shared.isShowing(notice) }

    // MARK: The saved older-build note

    func noteFile(_ path: String) -> URL? { LegacyNoteFile.resolve(path) }

    func importNote(_ file: URL) async -> MemoFile? {
        guard let key = MemoAccountStores.shared.key else { return nil }
        let wav = file.pathExtension.lowercased() == "wav"
        let destination = MemoPaths.newRecording(key, ext: wav ? "wav" : "m4a")
        return await Task.detached(priority: .userInitiated) { () -> MemoFile? in
            let files = FileManager.default
            do {
                MemoPaths.ensure(destination.deletingLastPathComponent())
                try files.copyItem(at: file, to: destination)
                let shape = try MemoWaveform.compute(destination)
                return MemoFile(path: destination.path, seconds: (shape.seconds * 100).rounded() / 100, peaks: shape.peaks,
                                mime: wav ? "audio/wav" : "audio/x-m4a")
            } catch {
                try? files.removeItem(at: destination.deletingLastPathComponent())
                return nil
            }
        }.value
    }

    func setDraft(_ memo: MemoFile, scope: String) -> Bool {
        guard let drafts = MemoAccountStores.shared.drafts else { return false }
        drafts.set(memo, for: scope)
        guard drafts.draft(for: scope)?.path == memo.path else { return false }
        MemoAccountStores.shared.shapes?.remember(memo.path, peaks: memo.peaks, seconds: memo.seconds)
        return true
    }

    func discard(_ memo: MemoFile) { MemoPaths.remove(memo.path) }

    func delete(_ file: URL) { LegacyNoteFile.remove(file) }

    // MARK: Quick actions

    func sessionProfile(_ stored: String) -> String? {
        guard let model else { return nil }
        let profiles = Set(model.routeSessions.filter { $0.id == stored }.map(\.profile) +
                           model.routeBots.filter { $0.canonicalSessionId == stored }.map(\.id))
        return profiles.count == 1 ? profiles.first : nil
    }

    func openSessionChat(stored: String, profile: String) async -> IntentsSessionOpen {
        await openSessionChat(stored: stored, profile: profile, until: now() + 10_000)
    }

    func openSessionChat(stored: String, profile: String, until deadline: Double) async -> IntentsSessionOpen {
        guard let model, let root, let client = model.client, current(root, client, until: deadline) else { return .failed }
        let key = RouteSession(client: client, profile: profile, stored: stored)
        func listed() -> SessionSummary? { model.routeSessions.first { $0.id == stored && $0.profile == profile } }
        func member() -> Bool { listed() != nil || model.routeBots.contains { $0.id == profile } }
        await waitForRoute(until: deadline) { member() || !self.current(root, client, until: deadline) }
        guard current(root, client, until: deadline), member() else { return .failed }
        let result = await key.verify(timeout: (deadline - now()) / 1000)
        guard current(root, client, until: deadline), member() else { return .failed }
        guard result == .opened else { return result }
        if let top = root.chatOnShow, let live = top.session as? LiveChatSession, key.matches(live), !live.chatGone {
            model.cancelPendingAlert()
            live.probeTailSoon(after: .milliseconds(1500), force: true)
            top.landOnNewestReply()
            return await displayed(top, root: root, until: deadline)
        }
        guard await root.clearForRoute(until: deadline, valid: { self.current(root, client, until: deadline) && member() }) else { return .kept }
        guard current(root, client, until: deadline), member() else { return .failed }
        let session = listed() ?? SessionSummary(id: stored, profile: profile, title: "", preview: nil,
                                                 lastActive: nil, source: nil, unread: false, isRunning: false)
        let bot = model.routeBots.first { $0.id == profile && $0.canonicalSessionId == stored }
        let destination = bot.map { model.chat(for: $0) } ?? model.chat(for: session)
        guard let live = destination as? LiveChatSession, key.matches(live), !live.chatGone else { return .failed }
        model.cancelPendingAlert()
        TasksHub.cancelPendingOpen()
        ChatViewController.landsNext = (stored, CACurrentMediaTime())
        guard let screen = model.presentRouteChat(live, bot: bot != nil, root: root) else { return .failed }
        return await displayed(screen, root: root, until: deadline)
    }

    func openRoom(_ key: String) async -> IntentsSessionOpen {
        await openRoom(key, until: now() + 10_000)
    }

    func openRoom(_ key: String, until deadline: Double) async -> IntentsSessionOpen {
        guard let model, let root, let client = model.client, current(root, client, until: deadline),
              let room = model.routeRoom(key) else { return .gone }
        guard await root.clearForRoute(until: deadline, valid: {
            self.current(root, client, until: deadline) && model.routeRoom(key)?.uid.value == room.uid.value
        }) else { return .kept }
        guard current(root, client, until: deadline) else { return .failed }
        guard model.routeRoom(key)?.uid.value == room.uid.value else { return .gone }
        model.cancelPendingAlert()
        TasksHub.cancelPendingOpen()
        root.select(.bots)
        root.botsViewController.navigationController?.popToRootViewController(animated: false)
        model.openRoom(key, from: nil)
        return .opened
    }

    func openSearch() {
        guard let root else { return }
        let open = { [weak self] in
            guard let self, let root = self.root else { return }
            #if targetEnvironment(macCatalyst)
            // [keys] Mac UI check 2026-11-13 (K1, K2): the Dock's Search Sessions does what Edit › Search Sessions (⇧⌘F)
            // does: with no Sessions place in the sidebar, Open Quickly (which finds the sessions too).
            if root.controller(for: .sessions) == nil {
                (UIApplication.shared.delegate as? AppDelegate)?.hqOpenQuickly(nil)
                return
            }
            #endif
            #if targetEnvironment(macCatalyst)
            // K2: the right pane follows, as a sidebar click on Sessions does (a Bots chat stayed beside the search).
            if let split = root.split { split.switchPlace(to: root.controller(for: .sessions)) { root.select(.sessions) } } else { root.select(.sessions) }
            #else
            root.select(.sessions)
            #endif
            let sessions = root.sessionsViewController
            sessions.navigationController?.popToRootViewController(animated: false)
            sessions.search("")                              // the field open and empty (§9.5)
            self.focusSearch(of: sessions, tries: 100)
        }
        // An alert that is up remembers the keyboard as it was (none) and puts that back once it has gone. A field
        // focused before then is left open with no keyboard (seen with another stream's alert up when the Home
        // Screen item arrived), so the search opens only when the alert has finished going.
        if root.presentedViewController != nil { root.dismiss(animated: false, completion: open) } else { open() }
    }

    /// The keyboard for the search field. A quick action arrives while the app is still coming forward, so this
    /// looks every 0.1 s, for 10 s at most, until the scene is active and the field has the keyboard. It stops as
    /// soon as the owner went elsewhere: another tab, another screen on top, or the search closed.
    private func focusSearch(of sessions: SessionsViewController, tries: Int) {
        guard tries > 0, let root, root.shownTab == .sessions, sessions.navigationController?.topViewController === sessions,
              let search = sessions.navigationItem.searchController,
              root.presentedViewController == nil || root.presentedViewController === search else { return }
        if !search.isActive, tries < 95 { return }          // closed again (the first half second is its opening)
        let field = search.searchBar.searchTextField
        if field.isFirstResponder { return }
        if field.window?.windowScene?.activationState == .foregroundActive {
            field.becomeFirstResponder()
            if field.isFirstResponder { return }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak sessions] in
            guard let self, let sessions else { return }
            self.focusSearch(of: sessions, tries: tries - 1)
        }
    }
}

/// A chat screen, as the runtime may use it.
@MainActor final class LiveIntentsChat: IntentsChat {
    private weak var screen: ChatViewController?

    init(screen: ChatViewController) { self.screen = screen }

    /// The profile when the screen shows a bot's own chat.
    static func botProfile(_ screen: ChatViewController) -> String? {
        guard let live = screen.session as? LiveChatSession, live.menus.isBotChat else { return nil }
        return live.profile
    }

    var botKey: String? { screen.flatMap(Self.botProfile).map(VoiceBotCatalog.key(profile:)) }

    var isTop: Bool {
        guard let screen else { return false }
        let window = screen.viewIfLoaded?.window ?? screen.navigationController?.viewIfLoaded?.window
        guard let window else { return false }
        return (AppRoot.tabs(window) ?? MainTabController.current)?.chatOnShow === screen
    }

    var composerReady: Bool {
        guard let screen, screen.navigationController?.transitionCoordinator == nil else { return false }
        return screen.voice.isAvailable && screen.voice.canSendMemo
    }

    var scope: String { screen?.voice.scope ?? "" }

    func beginHandsFreeMemo() { screen?.beginMemo(handsFree: true) }
}