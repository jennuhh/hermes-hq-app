// Keep account data covered through credential and storage checks. A validated shell owns
// roster refresh, offline recovery and the visible chat while the network catches up.
import UIKit

@MainActor protocol LaunchHost: AnyObject {
    var window: UIWindow? { get }
    /// Builds the tabs for the (already active) account and puts them on screen.
    func showApp(_ account: GatewayAccount)
    func showSignIn(prefill: SignInService.Prefill?)
    /// Reads the saved sign-in again and routes from the start.
    func restore()
    /// `fade` nil = no animation.
    func setRoot(_ controller: UIViewController, fade: TimeInterval?)
}

@MainActor final class LaunchCoordinator {
    enum Stage: Equatable { case booting, waiting, preparing, offline, signIn, app }

    private let model: AppModel
    private weak var host: (any LaunchHost)?
    private(set) var stage: Stage = .booting
    private(set) var phase: StartupPhase = .booting

    private var gate: LaunchGate?
    private var readinessGate: LaunchReadinessGate?
    private var preparingChat: RememberedChat?
    private var preparingListTab: HQTab?
    private weak var launchScreen: LaunchViewController?
    private weak var offlineScreen: OfflineViewController?
    private var screenModel: OfflineScreenModel?
    /// The active account the launch or offline screen waits on (nil while the saved sign-in cannot be opened).
    private var account: GatewayAccount?
    private var generation = 0
    private weak var firstListButton: UIButton?
    private var onShown: (() -> Void)?

    // The saved sign-in cannot be opened (§3.5 case A): this screen owns the retry ladder.
    private var keychainFailure: GatewayFailure?
    private var keychainAttempt = 0
    private var keychainTimer: Timer?
    private var keychainReading = false
    private var lastForcedRead = Date.distantPast

    private var retryWatch: Task<Void, Never>?
    private var statusRefresh: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    #if DEBUG
    private var heldOnce = false
    #endif

    /// The launch hand-over: 120 ms, 100 ms with Reduce Motion (§3.1).
    static var fade: TimeInterval { HQMotion.reduced ? 0.1 : LaunchGate.Timing.standard.leave }

    init(model: AppModel, host: any LaunchHost) {
        self.model = model
        self.host = host
        model.offlineHub.onLaunchStateChange = { [weak self] in self?.stateChanged() }
        model.onLaunchReadinessChange = { [weak self] in self?.readinessChanged() }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            // "Hermes HQ reconnects as soon as it is": the phone was unlocked.
            MainActor.assumeIsolated { self?.readSavedSignInAgain(forced: true) }
        })
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        keychainTimer?.invalidate()
        retryWatch?.cancel()
        statusRefresh?.cancel()
        readinessGate?.cancel()
    }

    // MARK: Launch screen

    /// A launch screen with a fresh gate (its timers start now).
    func makeLaunchScreen() -> LaunchViewController {
        let screen = LaunchViewController()
        screen.onTryAgain = { [weak self] in self?.launchTryAgain() }
        screen.onDifferentGateway = { [weak self] in self?.differentGateway() }
        screen.offersDifferentGateway = knownGateway != nil
        launchScreen = screen
        gate = LaunchGate(blocker: { [weak self] in
            // Not `?? .cover`: nil is an answer here (content is on show).
            guard let self, let account = self.account, self.model.canRevealLaunch(account) else { return .cover }
            return self.model.launchBlocker
        }, throughTailscale: { [weak self] in
            guard let url = self?.knownGateway.flatMap({ URL(string: $0.url) }) else { return false }
            return GatewayAddress.throughTailscale(url)
        }, nousHosted: { [weak self] in
            OfflineCopy.nousHosted(self?.knownGateway.flatMap { URL(string: $0.url) })
        }, render: { [weak self, weak screen] view in self?.rendered(view, on: screen) })
        return screen
    }

    private func rendered(_ view: LaunchGate.View, on screen: LaunchViewController?) {
        screen?.render(view)
        // An older gate winding down says nothing about the screen on show.
        guard let screen, screen === launchScreen else { return }
        if view.phase == .leaving, stage == .waiting, let account {
            if let remembered = recallLaunchChat(for: account) {
                beginPreparing(account, run: generation, remembered: remembered)
            } else {
                handOver(account)
            }
        }
    }

    private var launchScreenIsUp: Bool {
        guard let screen = launchScreen, let gate else { return false }
        return host?.window?.rootViewController === screen && gate.phase == .shown
    }

    private func ensureLaunchScreen(fade: TimeInterval) {
        guard !launchScreenIsUp else { return }
        host?.setRoot(makeLaunchScreen(), fade: fade)
    }

    /// The launch screen covers while the saved sign-in is read (launch, sign-out, Try Again).
    func cover() {
        generation += 1
        stopPreparing(discardChat: true)
        stopOffline()
        stage = .booting
        phase = .booting
        account = nil
        model.offlineHub.setAppShown(false)
        ensureLaunchScreen(fade: 0.3)
    }

    /// The saved sign-in, read off the main thread.
    func restoreState() async -> SignInService.RestoreState {
        #if DEBUG
        let hold = OfflineDebug.launchHold
        if hold > 0, !heldOnce {
            heldOnce = true
            try? await Task.sleep(for: .seconds(hold))
        }
        if let failure = OfflineDebug.restoreFailure() { return .unavailable(failure) }
        #endif
        return await model.signIn.restoreState()
    }

    private func launchTryAgain() {
        if stage == .waiting, let client = model.client, gate?.hasFailed == false {
            // Still connecting: the dial in flight is dropped and made again; the 12 s start over.
            client.reconnectNow()
            gate?.retry()
        } else {
            gate?.retry()
            host?.restore()
        }
    }

    // MARK: Signed in

    /// `adopting`: the app model holds another gateway's stores (a sign-in to a different gateway).
    func signedIn(_ account: GatewayAccount, typed: Bool = false, adopting: Bool = false, then shown: (() -> Void)? = nil) {
        generation += 1
        let run = generation
        stopPreparing(discardChat: true)
        stopOffline()
        // Do not let activation callbacks complete an earlier account's waiting gate.
        stage = .booting
        self.account = nil
        if typed { phase = .signingIn }
        onShown = shown
        Task { [weak self] in
            // §3.4: this phone's saved app data must open for the account before the stores are made.
            let directory = AppModel.listsCacheDirectory
            async let restore = LaunchStoreSnapshot.load(account: account, directory: directory)
            async let drafts: Void = AttachmentCenter.prepareDrafts(accountId: account.id)
            let failure = await Self.storageFailure(account)
            let (snapshot, _) = await (restore, drafts)
            guard let self, run == self.generation else { return }
            if let failure { return self.startupFailed(failure) }
            guard self.model.signIn.store.current?.id == account.id,
                  self.model.signIn.store.storedCurrent?.hasSession == true else {
                self.host?.restore()
                return
            }
            if adopting, self.model.account != nil, self.model.account?.id != account.id {
                self.model.adoptSignedInAccount(account)
            } else {
                self.model.activate(account, snapshot: snapshot)
                if typed {
                    self.model.settingsHub.switcher.switched(to: account.id)
                    self.model.settingsHub.accountsChanged()
                }
            }
            guard self.generation == run else { return }
            self.account = account
            let remembered = !typed && !adopting ? self.recallLaunchChat(for: account) : nil
            self.model.launchNeedsSessions = remembered.map { !$0.botChat } ?? (Self.openingList(account) == .sessions)
            StartupTimings.shared.markOnce("launch.storesReady")
            if self.model.canRevealLaunch(account) {
                if !typed && !adopting {
                    return self.beginPreparing(account, run: run, remembered: remembered)
                }
                return self.handOver(account)
            }
            self.stage = .waiting
            AppLog.note("launch", "waiting for a first list (\(self.model.launchBlocker == .loading ? "loading" : "not connected"))")
            self.ensureLaunchScreen(fade: typed ? 0.3 : Self.fade)
            self.gate?.mount()
            self.stateChanged()
        }
    }

    private static func storageFailure(_ account: GatewayAccount) async -> AccountStorageError? {
        do throws(AccountStorageError) {
            try await AccountStorage.checkOffMain(account)
            return nil
        } catch {
            return error
        }
    }

    /// §3.4: an unexpected error ends startup only while starting or signing in; later it is only logged.
    func startupFailed(_ error: any Error) {
        guard StartupProblems.isFatal(phase: phase, error: error) else {
            AppLog.note("stray", "\(type(of: error)) after start: not shown")
            return
        }
        AppLog.note("launch", "startup stopped: \(type(of: error))")
        stopPreparing(discardChat: true)
        stage = .booting
        ensureLaunchScreen(fade: 0.3)
        launchScreen?.offersDifferentGateway = knownGateway != nil
        gate?.fail(StartupProblems.message(for: error))
    }

    private func handOver(_ account: GatewayAccount) {
        guard self.account?.id == account.id, model.canRevealLaunch(account) else {
            stopPreparing(discardChat: true)
            return
        }
        stopPreparing(discardChat: false)
        stage = .app
        phase = .mounted
        Signposts.end(.launch, "Launch", outcome: "tabs")
        StartupTimings.shared.markOnce("launch.ready")   // [diagnostics] §2.3 "App ready": the launch screen let go
        stopOffline()
        gate?.hide()
        AppLog.note("launch", "app shown")
        host?.showApp(account)
        if let tabs = AppRoot.tabs(host?.window), tabs.services as? AppModel === model {
            ownRestoredChat(in: tabs, account: account, run: generation)
        }
        // Drop any prepared chat that `MainTabController` did not claim (e.g. external launch or removed target).
        model.discardPreparedLaunchChat()
        model.offlineHub.setAppShown(true)
        if model.launchBlocker == .loading { showFirstListStatus(account, run: generation) }
        let shown = onShown
        onShown = nil
        shown?()
    }

    static func shouldRetireRestoredChat(owned: Bool, gone: Bool, listed: Bool?) -> Bool {
        owned && (gone || listed == false)
    }

    /// Taking a prepared chat clears its readiness callback. The tabs' original
    /// verification watches only lists, expires after 30s and stops on a positive
    /// list even if resume is still outstanding. Keep both answers on the exact
    /// restored controller; the normal intent/switch cancellation token still wins.
    private func ownRestoredChat(in tabs: MainTabController, account: GatewayAccount, run: Int) {
        guard let watch = tabs.launchChatWatch else { return }
        if case .awaiting(let chat, _) = watch, let place = model.onLaunchListsChange {
            // The existing callback owns the deadline and the untouched-list check.
            model.onLaunchListsChange = { [weak self, weak tabs] in
                guard let self, let tabs, self.generation == run, self.stage == .app,
                      AppRoot.tabs(self.host?.window) === tabs, self.model.canRevealLaunch(account),
                      case .awaiting? = tabs.launchChatWatch else { return }
                let previous = tabs.chatOnShow
                place()
                guard previous == nil, tabs.launchChatWatch == nil, let screen = tabs.chatOnShow,
                      let live = screen.session as? LiveChatSession, live.profile == chat.profile,
                      live.menus.isBotChat == chat.botChat,
                      chat.botChat || live.storedSessionId == chat.storedId else { return }
                tabs.launchChatWatch = .verifying(chat, screen: WeakBox(screen), until: .distantFuture)
                self.ownRestoredChat(in: tabs, account: account, run: run)
            }
            return
        }
        guard case .verifying(let chat, let box, _) = watch,
              let screen = box.value as? ChatViewController, let live = screen.session as? LiveChatSession else { return }
        let verify: () -> Void = { [weak self, weak tabs, weak screen, weak live] in
            guard let self, let tabs, self.generation == run, self.stage == .app,
                  AppRoot.tabs(self.host?.window) === tabs, self.model.canRevealLaunch(account),
                  case .verifying(_, let target, _)? = tabs.launchChatWatch, target.value === screen else { return }
            guard let screen, let live, screen.session === live, live.account.id == account.id else {
                tabs.launchChatWatch = nil
                self.model.onLaunchListsChange = nil
                return
            }
            let fresh = chat.botChat ? self.model.launchBotsFresh : self.model.launchSessionsFresh
            let listed = fresh ? !self.isRememberedChatGone(chat) : nil
            let owned = tabs.chatOnShow === screen && screen.navigationController?.topViewController === screen
            let retire = Self.shouldRetireRestoredChat(owned: owned, gone: live.chatGone, listed: listed)
            guard retire || !owned || (fresh && live.openFinished) else { return }
            tabs.launchChatWatch = nil
            self.model.onLaunchListsChange = nil
            live.onOpenStateChange = nil
            if retire {
                screen.retireRestoredChat()
                tabs.leave(screen, animated: true)
            }
        }
        model.onLaunchListsChange = verify
        live.onOpenStateChange = verify
        verify()
    }

    // The menu belongs to this root only. Do not replace tabs (or a draft) on a late failure.
    private func showFirstListStatus(_ account: GatewayAccount, run: Int) {
        guard let root = host?.window?.rootViewController?.view else { return }
        let button = UIButton(configuration: .tinted())
        button.configuration?.cornerStyle = .capsule
        button.configuration?.image = UIImage(systemName: "chevron.down")
        button.configuration?.imagePlacement = .trailing
        button.configuration?.imagePadding = 6
        button.backgroundColor = .systemBackground
        button.layer.cornerRadius = 22
        button.accessibilityIdentifier = "launch.firstList"
        button.showsMenuAsPrimaryAction = true
        let switches: [UIMenuElement] = model.settingsHub.accounts.compactMap { gateway in
            guard !gateway.isCurrent, gateway.id != account.id, gateway.hasSession else { return nil }
            return UIAction(title: "Switch to \(gateway.title)") { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == run, self.stage == .app, self.model.canRevealLaunch(account) else { return }
                    do { try await self.model.settingsHub.switchTo(gateway.id) }
                    catch {
                        guard self.generation == run, self.model.canRevealLaunch(account) else { return }
                        FailureAlert.present(error, fallbackTitle: "Couldn’t Switch Gateway", from: self.host?.window?.rootViewController)
                    }
                }
            }
        }
        button.menu = UIMenu(children: switches + [
            UIAction(title: RosterStateCopy.tryAgain) { [weak self] _ in
                guard let self, self.generation == run, self.stage == .app,
                      self.model.canRevealLaunch(account), self.model.launchBlocker == .loading else { return }
                self.model.retryFirstLaunchList()
            },
            UIAction(title: "Use a Different Gateway") { [weak self] _ in
                guard let self, self.generation == run, self.stage == .app,
                      self.model.canRevealLaunch(account) else { return }
                self.differentGateway()
            },
            UIAction(title: "Dismiss") { [weak button] _ in button?.removeFromSuperview() }
        ])
        button.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(button)
        NSLayoutConstraint.activate([
            button.centerXAnchor.constraint(equalTo: root.safeAreaLayoutGuide.centerXAnchor),
            button.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 56),
            button.widthAnchor.constraint(lessThanOrEqualTo: root.safeAreaLayoutGuide.widthAnchor, constant: -16),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        firstListButton = button
        refreshFirstListStatus()
    }

    private func refreshFirstListStatus() {
        guard let button = firstListButton else { return }
        guard stage == .app, let account, model.canRevealLaunch(account), model.launchBlocker == .loading else {
            button.removeFromSuperview()
            return
        }
        let title: String
        switch model.connection {
        case .ready: title = LaunchGate.Status.loading
        case .offline: title = "Offline"
        default: title = "Connecting…"
        }
        if button.configuration?.title != title { button.configuration?.title = title }
    }

    // MARK: Cold-launch fresh readiness

    private func recallLaunchChat(for account: GatewayAccount) -> RememberedChat? {
        guard MainTabController.launchRestorePending else { return nil }
        guard !LaunchStartPage.isOn else { return nil }   // [start-page] the Mac opens on a new chat: nothing to open ahead
        let memory = LaunchChatMemory.shared
        guard memory.resume(account: account.id) else { return nil }
        return memory.recall(account: account.id)
    }

    private static func openingList(_ account: GatewayAccount) -> HQTab? {
        let tag = PagesTabs.savedTabTag(for: account) ?? HQTab.bots.rawValue
        if tag == HQTab.bots.rawValue { return account.isOpenClaw ? .sessions : .bots }
        return tag == HQTab.sessions.rawValue ? .sessions : nil
    }

    private func beginPreparing(_ account: GatewayAccount, run: Int, remembered: RememberedChat?) {
        stopPreparing(discardChat: true)
        if let remembered {
            if isRememberedChatGone(remembered) {
                return handOver(account)
            }
            stage = .preparing
            preparingChat = remembered
            preparingListTab = nil
            _ = model.prepareLaunchChat(remembered)
            AppLog.note("launch", "preparing restored chat (\(remembered.origin.rawValue)) behind launch cover")
        } else {
            guard let listTab = Self.openingList(account) else { return handOver(account) }
            let updated = listTab == .bots ? model.botStore?.lastUpdated : model.sessionStore?.lastUpdated
            let hasRows = listTab == .bots ? !model.bots.isEmpty : model.sessionStore?.holdsRows == true
            if hasRows, LaunchReadinessGate.isRecentList(updated) { return handOver(account) }
            if listTab == .bots ? model.launchBotsDone : model.launchSessionsDone {
                return handOver(account)
            }
            stage = .preparing
            preparingChat = nil
            preparingListTab = listTab
            AppLog.note("launch", "preparing \(listTab == .bots ? "bots" : "sessions") list behind launch cover")
        }
        let gate = LaunchReadinessGate(input: { [weak self] in
            self?.readinessInput() ?? LaunchReadinessInput(target: .list(listDone: true), offline: false, signedOut: false)
        }, finish: { [weak self] outcome in
            guard let self, run == self.generation, self.stage == .preparing else { return }
            switch outcome {
            case .ready:
                self.handOver(account)
            case .abort:
                self.stopPreparing(discardChat: true)
            }
        })
        readinessGate = gate
        gate.start()
    }

    private func readinessChanged() {
        if model.launchNeedsSessions, stage == .waiting || stage == .offline { stateChanged(); return }
        if stage == .app { return refreshFirstListStatus() }
        guard stage == .preparing else { return }
        if let chat = preparingChat {
            if isRememberedChatGone(chat) {
                model.discardPreparedLaunchChat()
            } else {
                _ = model.prepareLaunchChat(chat)
            }
        }
        readinessGate?.check()
    }

    private func isRememberedChatGone(_ chat: RememberedChat) -> Bool {
        if chat.botChat {
            return model.launchBotsFresh && !model.bots.contains { $0.id == chat.profile }
        }
        guard model.launchSessionsFresh else { return false }
        guard let id = chat.storedId, !id.isEmpty else { return true }
        return model.launchListedSession(profile: chat.profile, id: id) == nil
    }

    private func readinessInput() -> LaunchReadinessInput {
        guard let account, model.canRevealLaunch(account) else {
            return LaunchReadinessInput(target: .list(listDone: false), offline: false, signedOut: true)
        }
        let shellAvailable = model.launchBlocker != .cover
        let offline: Bool
        let signedOut: Bool
        switch model.connection {
        case .offline(let reason):
            offline = reason != GatewayFailure.paused.code
            signedOut = false
        case .signedOut:
            offline = false
            signedOut = true
        case .connecting, .reconnecting, .ready:
            offline = false
            signedOut = false
        }
        if let chat = preparingChat {
            let live = model.preparedLaunchChat?.session
            let listDone = chat.botChat ? model.launchBotsDone : model.launchSessionsDone
            let gone = isRememberedChatGone(chat) || (live?.chatGone == true && listDone)
            let hasCached = !(live?.messages.isEmpty ?? true)
            let chatSettled = (live?.openSettled == true) && (live?.firstPageOwed != true)
            let chatFinished = live?.openFinished == true
            return LaunchReadinessInput(
                target: .chat(hasCachedMessages: hasCached, listDone: listDone,
                              chatSettled: chatSettled, chatFinished: chatFinished, chatGone: gone),
                offline: offline,
                signedOut: signedOut, shellAvailable: shellAvailable)
        }
        let listDone: Bool
        switch preparingListTab {
        case .bots: listDone = model.launchBotsDone
        case .sessions: listDone = model.launchSessionsDone
        default: listDone = true
        }
        return LaunchReadinessInput(target: .list(listDone: listDone), offline: offline, signedOut: signedOut, shellAvailable: shellAvailable)
    }

    private func stopPreparing(discardChat: Bool) {
        readinessGate?.cancel()
        readinessGate = nil
        preparingChat = nil
        preparingListTab = nil
        firstListButton?.removeFromSuperview()
        if discardChat { model.discardPreparedLaunchChat() }
    }

    /// The sign-in form owns the window (no saved sign-in, or the gateway ended the session before the app showed).
    func signInShown() {
        generation += 1
        stopPreparing(discardChat: true)
        stopOffline()
        stage = .signIn
        phase = .signingIn
        Signposts.end(.launch, "Launch", outcome: "sign-in")
        StartupTimings.shared.markOnce("launch.ready")   // [diagnostics] §2.3 "App ready": the launch screen let go
        account = nil
        gate?.hide()
        model.offlineHub.setAppShown(false)
    }

    // MARK: Changes while waiting

    private func stateChanged() {
        switch stage {
        case .waiting:
            // §3.2 step 4: nothing saved to show and the gateway can't be reached → the offline screen.
            if model.launchBlocker == .cover, case .offline(let reason) = model.connection, reason != GatewayFailure.paused.code {
                showOffline()
            } else {
                gate?.check()
            }
        case .offline:
            guard let account else { return }
            if model.connection == .ready {
                // §3.7: a connection that opens while the form is up dismisses the form and shows the app.
                if let sheet = host?.window?.rootViewController?.presentedViewController, !sheet.isModalInPresentation {
                    sheet.dismiss(animated: false)
                }
                if model.launchBlocker == nil { handOver(account) } else { enterWaiting() }
            } else {
                refreshOffline()
            }
        case .preparing:
            readinessChanged()
        case .app: refreshFirstListStatus()
        case .booting, .signIn:
            break
        }
    }

    /// Connected from the offline screen with a first list still out: the launch screen covers the load (§3.2).
    private func enterWaiting() {
        stopOffline()
        stage = .waiting
        phase = .booting
        host?.setRoot(makeLaunchScreen(), fade: Self.fade)
        gate?.mount()
    }

    // MARK: Offline screen

    /// The saved sign-in cannot be opened (§3.5 case A).
    func unavailable(_ failure: GatewayFailure) {
        generation += 1
        stopPreparing(discardChat: true)
        account = nil
        keychainFailure = failure
        if stage == .offline, offlineScreen != nil, let screenModel {
            fill(screenModel)
        } else {
            keychainAttempt = 0
            screenModel?.keychainReads = 0
            // The scene becoming active as the app starts is not a return: the first read just failed.
            lastForcedRead = Date()
            showOffline()
        }
        scheduleKeychainRetry()
    }

    private func showOffline() {
        stopPreparing(discardChat: true)
        stage = .offline
        phase = .offline
        Signposts.end(.launch, "Launch", outcome: "offline")
        StartupTimings.shared.markOnce("launch.ready")   // [diagnostics] §2.3 "App ready": the launch screen let go
        gate?.hide()
        model.offlineHub.setAppShown(false)
        let screen = OfflineScreenModel()
        screenModel = screen
        fill(screen)
        let controller = OfflineViewController(screen: screen)
        controller.onTryAgain = { [weak self] in self?.offlineTryAgain() }
        controller.onDifferentGateway = { [weak self] in self?.differentGateway() }
        controller.onSignInAgain = { [weak self] in self?.differentGateway() }
        controller.onSwitch = { [weak self] id in self?.switchGateway(id) }
        offlineScreen = controller
        host?.setRoot(controller, fade: Self.fade)
        watchRetries()
        AppLog.note("launch", "offline screen: \(screen.reason ?? "-")")
    }

    /// The gateway to name, and to start "Change Address or Sign In" from: the active account, else the last one
    /// the app opened (kept where it can be read while the Keychain cannot).
    private var knownGateway: LastGatewayHint? {
        if let account = model.account ?? account {
            return LastGatewayHint(url: account.baseURL.absoluteString, accountName: GatewayNaming.accountName(account),
                                   label: model.signIn.store.stored(account)?.label,
                                   username: account.kind == .password ? account.username : nil,
                                   engine: account.engine)
        }
        return LastGatewayHint.load()
    }

    private func fill(_ screen: OfflineScreenModel) {
        let gateway = knownGateway
        screen.url = gateway.flatMap { URL(string: $0.url) }
        screen.label = gateway?.label
        screen.accountName = gateway?.accountName
        screen.engine = gateway?.engine ?? account?.engine ?? .hermes
        // UX study #125: the other saved gateways, only once the saved sign-in was read (an unreadable one is never
        // left behind without the Sign In Again confirmation).
        if let current = account {
            screen.otherGateways = model.settingsHub.accounts.filter { !$0.isCurrent && $0.id != current.id }
                .map { OfflineScreenModel.OtherGateway(id: $0.id, title: $0.title) }
        } else {
            screen.otherGateways = []
        }
        var reason: String?
        if account != nil {
            if case .offline(let why) = model.connection { reason = why } else { reason = screen.reason }
        } else {
            reason = keychainFailure?.code
        }
        #if DEBUG
        if let forced = OfflineDebug.offlineReason { reason = forced }
        #endif
        screen.reason = reason
    }

    private func refreshOffline() {
        guard stage == .offline, let screenModel else { return }
        fill(screenModel)
        refreshStatusSoon()
    }

    /// The connection's states and its retry clock arrive on two streams: read both once they have settled, so the
    /// line never flickers to "Connecting…" between a failed dial and its countdown.
    private func refreshStatusSoon(after delay: Duration = .milliseconds(60)) {
        statusRefresh?.cancel()
        statusRefresh = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.refreshStatus()
        }
    }

    private func refreshStatus() {
        guard stage == .offline, let screenModel else { return }
        guard account != nil, let client = model.client else { return }   // case A sets its own
        let due = client.nextRetry
        var dialing = false
        if due == nil {
            switch client.connectionState {
            case .connecting, .reconnecting: dialing = true
            case .offline(let reason): dialing = reason != GatewayFailure.offline.code && reason != GatewayFailure.paused.code
            case .ready: dialing = true          // open: the first list is on its way
            case .signedOut: dialing = false
            }
        }
        screenModel.setStatus(due: due, connecting: dialing)
    }

    /// §3.6: the countdown is the connection's own retry timer.
    private func watchRetries() {
        retryWatch?.cancel()
        guard account != nil, let client = model.client else { return }
        let changes = client.retryChanges()
        retryWatch = Task { [weak self] in
            for await _ in changes {
                guard let self, !Task.isCancelled else { return }
                self.refreshStatusSoon()
            }
        }
    }

    private func stopOffline() {
        keychainTimer?.invalidate(); keychainTimer = nil
        keychainReading = false
        retryWatch?.cancel(); retryWatch = nil
        statusRefresh?.cancel(); statusRefresh = nil
        screenModel = nil
    }

    private func offlineTryAgain() {
        guard stage == .offline, let screenModel, screenModel.tryAgainEnabled else { return }
        screenModel.problem = nil
        screenModel.focusStatus()
        if account != nil, let client = model.client {
            // One dial of the saved session now; the ladder keeps its place.
            screenModel.setStatus(due: nil, connecting: true)
            client.reconnectNow()
            refreshStatusSoon(after: .milliseconds(1500))
        } else {
            readSavedSignInAgain(forced: false)
        }
    }

    // MARK: Case A: the Keychain

    private func scheduleKeychainRetry() {
        keychainTimer?.invalidate()
        let wait = RetryLadder.wait(attempt: keychainAttempt)
        keychainAttempt += 1
        screenModel?.keychainReads = keychainAttempt
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.readSavedSignInAgain(forced: false) }
        }
        RunLoop.main.add(timer, forMode: .common)
        keychainTimer = timer
        screenModel?.setStatus(due: Date().addingTimeInterval(wait), connecting: false)
    }

    /// One more Keychain read (no network). `forced`: a return to the app or the phone unlocking, at most one a second.
    private func readSavedSignInAgain(forced: Bool) {
        guard stage == .offline, account == nil, !keychainReading else { return }
        if forced {
            guard Date().timeIntervalSince(lastForcedRead) >= 1 else { return }
            lastForcedRead = Date()
        }
        keychainTimer?.invalidate(); keychainTimer = nil
        keychainReading = true
        let run = generation
        screenModel?.setStatus(due: nil, connecting: false)
        Task { [weak self] in
            guard let self, let state = await KeychainRetry.read(
                current: { self.generation == run && self.stage == .offline && self.keychainReading },
                connecting: { self.screenModel?.setStatus(due: nil, connecting: true) },
                restore: { await self.restoreState() }
            ) else { return }
            self.keychainReading = false
            AppLog.note("launch", "restore again: \(state.logLabel)")
            switch state {
            case .signedIn(let account): self.signedIn(account)
            case .signedOut(let prefill): self.host?.showSignIn(prefill: prefill)
            case .unavailable(let failure): self.unavailable(failure)
            }
        }
    }

    /// Back in the app (a real return): the offline screen retries at once (§3.7). With an account the connection's
    /// own return does it.
    func appBecameActive() {
        if stage == .offline, account == nil { readSavedSignInAgain(forced: true) }
        if stage == .offline, account != nil { refreshStatusSoon(after: .milliseconds(300)) }
    }

    // MARK: A different gateway (§3.7)

    private func differentGateway() {
        let gateway = knownGateway
        signInSheet(address: gateway?.url ?? "", username: gateway?.username ?? "")
    }

    /// UX study #125: another saved gateway from the offline screen, as the title menu switches. Its saved session is
    /// made current and the launch takes over from there (the app, or the launch screen while a first list loads); a
    /// gateway whose session ended opens the sign-in sheet prefilled with it.
    private func switchGateway(_ id: String) {
        guard stage == .offline, let current = account, id != current.id,
              let other = model.signIn.store.accounts.first(where: { $0.id == id }) else { return }
        guard model.settingsHub.switcher.hasUsableSession(other) else {
            return signInSheet(address: other.baseURL.absoluteString, username: other.kind == .password ? (other.username ?? "") : "")
        }
        let run = generation
        Task { [weak self] in
            guard let self, self.generation == run else { return }
            do {
                // [offline] §3.4, as Settings switches: this phone's saved app data must open first, or nothing changes
                // (review: the saved current gateway moved before the check, so a failed switch relaunched on it).
                try await AccountStorage.checkOffMain(other, switching: true)
                guard self.generation == run, self.stage == .offline else { return }
                guard try self.model.signIn.switchTo(other) else { throw GatewayFailure.accountMissing }
            } catch {
                guard self.generation == run else { return }
                AppLog.note("launch", "offline switch failed: \(type(of: error))")
                let title = self.model.settingsHub.accounts.first(where: { $0.id == id })?.title ?? GatewayNaming.unnamed
                FailureAlert.present(error, fallbackTitle: "Couldn’t Switch to \(title)", from: self.host?.window?.rootViewController)
                return
            }
            AppLog.note("launch", "offline screen: switched gateway")
            Haptics.play(.selection)   // as a switch from Settings
            self.signedIn(other, adopting: true)
        }
    }

    /// Audit 06-13: the prefilled sign-in form (a gateway ended this phone's session) switches to another saved gateway
    /// that still has its session, as the offline screen's "Switch to <name>" does. Never a sign-in.
    func switchFromSignIn(_ id: String) {
        guard stage == .signIn, let other = model.signIn.store.accounts.first(where: { $0.id == id }),
              model.settingsHub.switcher.hasUsableSession(other) else { return }
        let run = generation
        Task { [weak self] in
            guard let self, self.generation == run else { return }
            do {
                try await AccountStorage.checkOffMain(other, switching: true)
                guard self.generation == run, self.stage == .signIn else { return }
                guard try self.model.signIn.switchTo(other) else { throw GatewayFailure.accountMissing }
            } catch {
                guard self.generation == run else { return }
                AppLog.note("launch", "sign-in form switch failed: \(type(of: error))")
                let title = self.model.settingsHub.accounts.first(where: { $0.id == id })?.title ?? GatewayNaming.unnamed
                FailureAlert.present(error, fallbackTitle: "Couldn’t Switch to \(title)", from: self.host?.window?.rootViewController)
                return
            }
            AppLog.note("launch", "sign-in form: switched gateway")
            Haptics.play(.selection)   // as a switch from Settings
            self.signedIn(other, adopting: true)
        }
    }

    private func signInSheet(address: String, username: String) {
        guard let root = host?.window?.rootViewController else { return }
        // [onboarding] One version check, inside the sheet, before the app (docs/spec/3x-onboarding.md D28, I1).
        DifferentGatewayFlow.present(from: root, model: model, address: address, username: username, onSaved: {
            [weak self] in
            // The sign-in is saved; the form now reads the version and may lock the sheet on "Update Hermes": this
            // screen stops reading and retrying under it from here (D34), so the sheet alone decides what shows next.
            guard let self, self.stage == .offline else { return }
            self.signInShown()
        }) { [weak self] account in
            guard let self else { return }
            // A retry underneath may have found the new sign-in while the sheet was still closing: once is enough,
            // as long as the active client is still live and matches this sign-in.
            if self.stage == .app, self.account?.id == account.id,
               let current = self.model.client, self.model.signIn.isActiveClient(current, for: account) { return }
            self.signedIn(account, typed: true, adopting: true)
        }
    }
}
/// Delay only the transient status. Account ownership is checked before and after the read,
/// and again when the clock fires, even if the underlying Keychain request can't cancel.
@MainActor enum KeychainRetry {
    static func read<Value>(clock: any FlightClock = LiveFlightClock.shared,
                            current: @escaping @MainActor () -> Bool,
                            connecting: @escaping @MainActor () -> Void,
                            restore: @MainActor () async -> Value) async -> Value? {
        guard current() else { return nil }
        let timer = clock.schedule(after: 0.18) { if current() { connecting() } }
        defer { timer.cancel() }
        let value = await restore()
        return current() ? value : nil
    }
}
