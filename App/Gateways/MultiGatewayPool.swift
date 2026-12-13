// [all-gateways] Pool of secondary gateway runtimes kept alive alongside the primary `AppModel` account when
// All Gateways Together is turned on. Mirrors native Hermes Desktop's Primary + Secondary socket pool
// (`store/gateway.ts` / `store/gateway-persistence.ts`) with mobile battery, sleeping-Cloud, and auth-park guardrails.

import Foundation

/// Live runtime handed from a secondary context to `AppModel` during fast cross-gateway promotion (or back on demotion)
/// without closing the underlying WebSocket or rebuilding the bot roster from scratch.
@MainActor struct GatewayRuntimeTransfer {
    let account: GatewayAccount
    let client: any GatewayClient
    let botStore: BotStore
    let liveStatus: LiveStatusWatch?
}

/// One non-primary saved gateway tracked by `MultiGatewayPool`.
@MainActor final class SecondaryGatewayContext {
    let account: GatewayAccount
    private let cacheDirectory: URL
    private let readOnlyGateway: Bool
    private let onUpdate: () -> Void
    private let onAuthParked: (String) -> Void
    private let onTurnEnd: (GatewayAccount, GatewayEvent, String, Bot?) -> Void

    private(set) var client: (any GatewayClient)?
    private(set) var botStore: BotStore?
    private(set) var groupStore: GroupStore?
    private(set) var liveStatus: LiveStatusWatch?
    /// Last settled roster (from disk cache at init, updated whenever `botStore` has bots) so transient disconnects
    /// never blank the gateway's section.
    private(set) var cachedBots: [Bot] = []
    private(set) var connection: ConnectionState?
    private(set) var status: SecondaryGatewayStatus = .offline
    /// True after a socket connects until the first roster answer settles, preventing an empty-state flash.
    private(set) var isHydrating = false

    private var statesTask: Task<Void, Never>?
    private var eventsTask: Task<Void, Never>?
    private var groupObserver: UUID?
    private var hasSession: Bool
    private var isSleepingCloud: Bool
    private var isParkedAuth: Bool

    init(account: GatewayAccount,
         cacheDirectory: URL,
         readOnlyGateway: Bool,
         hasSession: Bool,
         isSleepingCloud: Bool,
         isParkedAuth: Bool,
         initialBots: [Bot]? = nil,
         onUpdate: @escaping () -> Void,
         onAuthParked: @escaping (String) -> Void,
         onTurnEnd: @escaping (GatewayAccount, GatewayEvent, String, Bot?) -> Void = { _, _, _, _ in }) {
        self.account = account
        self.cacheDirectory = cacheDirectory
        self.readOnlyGateway = readOnlyGateway
        self.hasSession = hasSession
        self.isSleepingCloud = isSleepingCloud
        self.isParkedAuth = isParkedAuth
        self.onUpdate = onUpdate
        self.onAuthParked = onAuthParked
        self.onTurnEnd = onTurnEnd
        self.cachedBots = initialBots ?? GatewayPoolPolicy.cachedBots(for: account, directory: cacheDirectory)
        // Load cached group rooms synchronously for offline/parked display too.
        let groups = GroupStore(account: account, directory: cacheDirectory, bots: nil)
        self.groupStore = groups
        self.groupObserver = groups.observe { [weak self] in self?.onUpdate() }
        self.status = GatewayPoolPolicy.resolveStatus(
            hasSession: hasSession,
            isSleepingCloud: isSleepingCloud,
            isParkedAuth: isParkedAuth,
            connection: nil
        )
    }

    isolated deinit {
        statesTask?.cancel()
        eventsTask?.cancel()
    }

    var bots: [Bot] {
        GatewayPoolPolicy.settledBots(live: botStore?.bots ?? [], cached: cachedBots)
    }

    var rooms: [GroupRowModel] {
        groupStore?.rows() ?? []
    }

    var unreadCount: Int {
        bots.filter(\.unread).count + rooms.filter(\.unread).count
    }

    var tone: GatewayConnectionTone { status.tone }

    var hasLiveClient: Bool {
        guard let client else { return false }
        return !client.isShutDown
    }

    /// Starts a live WebSocket + `BotStore` + `LiveStatusWatch` for this secondary gateway.
    func attachLive(client: any GatewayClient, active: Bool, occluded: Bool, powerSaving: Bool, listVisible: Bool) {
        guard self.client == nil || self.client?.isShutDown == true else { return }
        self.client = client
        self.connection = client.connectionState
        self.isHydrating = true
        updateStatus()

        let store = BotStore(client: client, account: account, cacheDirectory: cacheDirectory,
                             autoStart: false, label: { ModelNames.displayModelName($0) })
        store.readOnlyGateway = readOnlyGateway
        store.reconcilesPinned = false   // secondary contexts stay read-light until promoted
        if !store.bots.isEmpty { cachedBots = store.bots }
        store.onChange = { [weak self] in self?.botsChanged() }
        self.botStore = store
        BotFaces.shared.registerSecondary(store.photos)

        groupStore?.bots = store
        groupStore?.isOnline = { [weak self] in self?.connection == .ready }

        let live = LiveStatusWatch(client: client)
        live.onChange = { [weak self] in self?.liveStatusChanged() }
        live.setListVisible(listVisible)
        live.setWanted(active && !occluded)
        self.liveStatus = live

        if powerSaving { client.setPowerSaving(true) }
        #if targetEnvironment(macCatalyst)
        if occluded { client.setMacOccluded(true) }
        #endif

        store.setListVisible(listVisible)
        store.start()
        if !active || occluded {
            store.appDidEnterBackground()
        }

        watch(client: client)
        onUpdate()
    }

    /// Wraps an outgoing primary gateway's already-live `client` + `botStore` + `liveStatus` without closing its socket.
    func adoptDemoted(_ transfer: GatewayRuntimeTransfer, active: Bool, occluded: Bool, powerSaving: Bool, listVisible: Bool) {
        stopLive(shutdownClient: false)
        self.client = transfer.client
        self.botStore = transfer.botStore
        self.liveStatus = transfer.liveStatus
        self.connection = transfer.client.connectionState
        self.isHydrating = false
        if !transfer.botStore.bots.isEmpty { cachedBots = transfer.botStore.bots }

        transfer.botStore.onSlimReady = nil
        transfer.botStore.onChange = { [weak self] in self?.botsChanged() }
        transfer.botStore.setListVisible(listVisible)
        BotFaces.shared.registerSecondary(transfer.botStore.photos)

        groupStore?.bots = transfer.botStore
        groupStore?.isOnline = { [weak self] in self?.connection == .ready }

        transfer.liveStatus?.onChange = { [weak self] in self?.liveStatusChanged() }
        transfer.liveStatus?.setListVisible(listVisible)
        transfer.liveStatus?.setWanted(active && !occluded)

        if powerSaving { transfer.client.setPowerSaving(true) }
        #if targetEnvironment(macCatalyst)
        if occluded { transfer.client.setMacOccluded(true) }
        #endif
        if !active || occluded {
            transfer.botStore.appDidEnterBackground()
        }

        watch(client: transfer.client)
        updateStatus()
        onUpdate()
    }

    /// Detaches and returns the live runtime for zero-teardown promotion into `AppModel`.
    func detachForPromotion() -> GatewayRuntimeTransfer? {
        guard let client, !client.isShutDown, let botStore else { return nil }
        statesTask?.cancel(); statesTask = nil
        eventsTask?.cancel(); eventsTask = nil
        botStore.onChange = nil
        liveStatus?.onChange = nil
        let transfer = GatewayRuntimeTransfer(account: account, client: client, botStore: botStore, liveStatus: liveStatus)
        self.client = nil
        self.botStore = nil
        self.liveStatus = nil
        closeGroupStore()
        return transfer
    }

    func updatePolicyFlags(hasSession: Bool, isSleepingCloud: Bool, isParkedAuth: Bool) {
        let changed = self.hasSession != hasSession
            || self.isSleepingCloud != isSleepingCloud
            || self.isParkedAuth != isParkedAuth
        self.hasSession = hasSession
        self.isSleepingCloud = isSleepingCloud
        self.isParkedAuth = isParkedAuth
        if !GatewayPoolPolicy.shouldDial(hasSession: hasSession, isSleepingCloud: isSleepingCloud, isParkedAuth: isParkedAuth),
           client != nil {
            stopLive(shutdownClient: true)
        }
        updateStatus()
        if changed { onUpdate() }
    }

    func setAppActive(_ active: Bool, occluded: Bool) {
        let running = active && !occluded
        if running {
            client?.appDidBecomeActive()
            botStore?.appDidBecomeActive()
            liveStatus?.setWanted(true)
        } else {
            // Mobile & occluded battery guardrail: pause secondary polls and let iOS drop secondary sockets cleanly.
            botStore?.appDidEnterBackground()
            liveStatus?.setWanted(false)
            #if !targetEnvironment(macCatalyst)
            client?.appDidEnterBackground()
            #endif
        }
    }

    #if targetEnvironment(macCatalyst)
    func setMacOccluded(_ occluded: Bool, active: Bool) {
        client?.setMacOccluded(occluded)
        setAppActive(active, occluded: occluded)
    }
    #endif

    func setPowerSaving(_ saving: Bool) {
        client?.setPowerSaving(saving)
    }

    func setListVisible(_ visible: Bool) {
        botStore?.setListVisible(visible)
        liveStatus?.setListVisible(visible)
    }

    func refresh() {
        guard let botStore else { return }
        Task { await botStore.refresh() }
    }

    func stopLive(shutdownClient: Bool) {
        statesTask?.cancel(); statesTask = nil
        eventsTask?.cancel(); eventsTask = nil
        botStore?.onChange = nil
        botStore?.stop()
        botStore = nil
        liveStatus?.onChange = nil
        liveStatus?.stop()
        liveStatus = nil
        BotFaces.shared.unregisterSecondary(accountId: account.id)
        BotMoods.shared.reset(accountId: account.id)
        if shutdownClient { client?.shutdown() }
        client = nil
        connection = nil
        isHydrating = false
        groupStore?.bots = nil
        groupStore?.isOnline = { false }
        updateStatus()
    }

    func tearDown(shutdownClient: Bool) {
        stopLive(shutdownClient: shutdownClient)
        closeGroupStore()
    }

    // MARK: - Private

    private func closeGroupStore() {
        if let token = groupObserver { groupStore?.stopObserving(token) }
        groupObserver = nil
        groupStore?.close()
        groupStore = nil
    }

    private func watch(client: any GatewayClient) {
        statesTask?.cancel()
        let states = client.connectionStates()
        statesTask = Task { [weak self] in
            for await state in states {
                guard let self else { return }
                self.connectionChanged(state)
            }
        }

        eventsTask?.cancel()
        let events = client.events(where: { event in
            event.type == "sessions.changed"
                || event.type == "message.start"
                || event.type == "message.delta"
                || event.type == "message.complete"
                || event.type == "tool.start"
                || event.type == "tool.complete"
                || event.type == "error"
                || event.type == "session.interrupt"
        })
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                if event.type == "sessions.changed" {
                    self.liveStatus?.sessionsChanged()
                } else {
                    let profile = RosterText.trimmed(event.payload["profile"])
                    BotMoods.shared.handle(event, profile: profile, accountId: self.account.id)
                    if event.type == "message.complete" || event.type == "error" {
                        let resolvedProfile = profile ?? "default"
                        let bot = self.botStore?.bot(named: resolvedProfile)
                            ?? self.cachedBots.first(where: { $0.id == resolvedProfile })
                        self.onTurnEnd(self.account, event, resolvedProfile, bot)
                    }
                }
            }
        }
    }

    private func connectionChanged(_ state: ConnectionState) {
        connection = state
        if case .signedOut = state {
            // Auth refusal: park immediately so we never redial in a loop.
            isParkedAuth = true
            stopLive(shutdownClient: true)
            onAuthParked(account.id)
            onUpdate()
            return
        }
        if state == .ready {
            liveStatus?.reconnected()
            isSleepingCloud = false
            CloudSleepTracker.shared.markAwake(account.baseURL)
        }
        updateStatus()
        onUpdate()
    }

    private func botsChanged() {
        if let live = botStore?.bots, !live.isEmpty {
            cachedBots = live
        }
        if botStore?.phase ?? .none >= .slim {
            isHydrating = false
        }
        onUpdate()
    }

    private func liveStatusChanged() {
        guard let liveStatus else { return }
        botStore?.setLiveStatus(working: liveStatus.working, waiting: liveStatus.waiting)
    }

    private func updateStatus() {
        status = GatewayPoolPolicy.resolveStatus(
            hasSession: hasSession,
            isSleepingCloud: isSleepingCloud,
            isParkedAuth: isParkedAuth,
            connection: connection
        )
    }
}

/// Manages secondary gateway contexts whenever `AllGatewaysMode` is enabled and ≥ 2 gateways exist.
@MainActor final class MultiGatewayPool {
    let signIn: SignInService
    let cacheDirectory: URL
    let readOnlyGateway: Bool
    /// Test injection hook: defaults to `signIn.pooledClient(for:)`.
    var makeClient: ((GatewayAccount) -> any GatewayClient)?
    /// Test injection hook: defaults to `CloudGatewayFlow.isCloud(_:)`.
    var isCloudURL: (URL) -> Bool = { CloudGatewayFlow.isCloud($0) }
    /// Test injection hook: defaults to `CloudSleepTracker.shared.isSleeping(_:)`.
    var isSleepingCloud: (URL) -> Bool = { CloudSleepTracker.shared.isSleeping($0) }
    /// [all-gateways] Fired when a secondary gateway socket receives `message.complete` or `error` (for local alerts / peeks).
    var onSecondaryTurnEnd: ((GatewayAccount, GatewayEvent, String, Bot?) -> Void)?

    private(set) var contexts: [String: SecondaryGatewayContext] = [:]
    /// Accounts whose secondary socket was rejected by auth this run (cleared on re-sign-in or account change).
    private(set) var parkedAuthAccounts: Set<String> = []

    private var active = true
    private var occluded = false
    private var powerSaving = false
    private var listVisible = true
    private var lastPrimaryId: String?
    private var lastEnabled = false

    private var observers: [UUID: @MainActor () -> Void] = [:]
    private var cloudSleepToken: NSObjectProtocol?

    init(signIn: SignInService, cacheDirectory: URL, readOnlyGateway: Bool = false) {
        self.signIn = signIn
        self.cacheDirectory = cacheDirectory
        self.readOnlyGateway = readOnlyGateway
        cloudSleepToken = NotificationCenter.default.addObserver(forName: CloudSleepTracker.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileCurrent() }
        }
    }

    isolated deinit {
        if let cloudSleepToken { NotificationCenter.default.removeObserver(cloudSleepToken) }
    }

    /// Secondary accounts that currently have a live pooled socket (so `GatewaySwitcherModel` skips redundant REST probes).
    var livePooledAccountIds: Set<String> {
        Set(contexts.compactMap { $0.value.hasLiveClient ? $0.key : nil })
    }

    func context(for accountId: String) -> SecondaryGatewayContext? {
        contexts[accountId]
    }

    func liveUnreadCount(for accountId: String) -> Int? {
        guard let ctx = contexts[accountId], ctx.hasLiveClient else { return nil }
        return ctx.unreadCount
    }

    @discardableResult
    func observe(_ handler: @escaping @MainActor () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func stopObserving(_ id: UUID) {
        observers.removeValue(forKey: id)
    }

    private var reconciling = false
    private func notify() {
        guard !reconciling else { return }
        for handler in observers.values { handler() }
    }

    // MARK: - Reconciliation

    /// Syncs secondary contexts with saved accounts, `primaryId`, and whether All Gateways Together is enabled.
    func reconcile(primaryId: String?, enabled: Bool) {
        lastPrimaryId = primaryId
        lastEnabled = enabled

        let accounts = signIn.store.accounts
        let eligible = AllGatewaysMode.eligibleAccounts(accounts)
        let eligibleIds = Set(eligible.map(\.id))
        let primaryAccount = primaryId.flatMap { id in accounts.first { $0.id == id } }
        parkedAuthAccounts = parkedAuthAccounts.intersection(eligibleIds)
        GatewayGroupPrefs.prune(keeping: eligibleIds)

        guard AllGatewaysMode.effective(isOn: enabled, accounts: accounts, activeAccount: primaryAccount), let primaryId else {
            tearDownAll()
            return
        }

        let wanted = eligible.filter { $0.id != primaryId }
        let wantedIds = Set(wanted.map(\.id))

        // Drop contexts for removed accounts or the newly promoted primary.
        for existingId in Array(contexts.keys) where !wantedIds.contains(existingId) {
            if let ctx = contexts.removeValue(forKey: existingId) {
                ctx.tearDown(shutdownClient: existingId != primaryId)
                if existingId != primaryId { signIn.releasePooledClient(accountId: existingId) }
            }
        }

        reconciling = true
        for account in wanted {
            let hasSession = signIn.store.stored(account)?.hasSession ?? false
            let sleeping = isCloudURL(account.baseURL) && isSleepingCloud(account.baseURL)
            let parkedAuth = parkedAuthAccounts.contains(account.id)
            let shouldDial = GatewayPoolPolicy.shouldDial(
                hasSession: hasSession,
                isSleepingCloud: sleeping,
                isParkedAuth: parkedAuth
            )

            let ctx: SecondaryGatewayContext
            if let existing = contexts[account.id] {
                ctx = existing
                ctx.updatePolicyFlags(hasSession: hasSession, isSleepingCloud: sleeping, isParkedAuth: parkedAuth)
            } else {
                ctx = SecondaryGatewayContext(
                    account: account,
                    cacheDirectory: cacheDirectory,
                    readOnlyGateway: readOnlyGateway,
                    hasSession: hasSession,
                    isSleepingCloud: sleeping,
                    isParkedAuth: parkedAuth,
                    initialBots: shouldDial ? [] : nil,
                    onUpdate: { [weak self] in self?.notify() },
                    onAuthParked: { [weak self] id in
                        self?.parkedAuthAccounts.insert(id)
                        self?.signIn.releasePooledClient(accountId: id)
                    },
                    onTurnEnd: { [weak self] account, event, profile, bot in
                        self?.onSecondaryTurnEnd?(account, event, profile, bot)
                    }
                )
                contexts[account.id] = ctx
            }

            if shouldDial, !ctx.hasLiveClient {
                let client = makeClient?(account) ?? signIn.pooledClient(for: account)
                ctx.attachLive(client: client, active: active, occluded: occluded, powerSaving: powerSaving, listVisible: listVisible)
            }
        }
        reconciling = false
        notify()
    }

    private func reconcileCurrent() {
        reconcile(primaryId: lastPrimaryId, enabled: lastEnabled)
    }

    /// Clears a parked auth refusal (e.g., after the user signed in to `accountId` again) and reconciles.
    func clearAuthPark(accountId: String) {
        guard parkedAuthAccounts.remove(accountId) != nil else { return }
        reconcileCurrent()
    }

    /// Explicitly wakes and dials a sleeping Cloud or offline secondary gateway in response to a user gesture.
    func wakeAndConnect(accountId: String) {
        guard let ctx = contexts[accountId] else { return }
        let account = ctx.account
        guard signIn.store.stored(account)?.hasSession == true, !parkedAuthAccounts.contains(accountId) else { return }
        CloudSleepTracker.shared.markAwake(account.baseURL)
        ctx.updatePolicyFlags(hasSession: true, isSleepingCloud: false, isParkedAuth: false)
        if !ctx.hasLiveClient {
            let client = makeClient?(account) ?? signIn.pooledClient(for: account)
            ctx.attachLive(client: client, active: active, occluded: occluded, powerSaving: powerSaving, listVisible: listVisible)
        } else {
            ctx.refresh()
        }
        notify()
    }

    // MARK: - Zero-teardown promote / demote

    /// Extracts a warm secondary runtime so `AppModel` can promote it to primary without closing its socket.
    func takeForPromotion(accountId: String) -> GatewayRuntimeTransfer? {
        guard let ctx = contexts.removeValue(forKey: accountId) else { return nil }
        let transfer = ctx.detachForPromotion()
        if transfer == nil { ctx.tearDown(shutdownClient: false) }
        notify()
        return transfer
    }

    /// Adopts the outgoing primary runtime as a live secondary context so its socket & roster stay warm.
    func adoptDemotedPrimary(_ transfer: GatewayRuntimeTransfer) {
        let account = transfer.account
        if let existing = contexts.removeValue(forKey: account.id) {
            existing.tearDown(shutdownClient: true)
        }
        let ctx = SecondaryGatewayContext(
            account: account,
            cacheDirectory: cacheDirectory,
            readOnlyGateway: readOnlyGateway,
            hasSession: true,
            isSleepingCloud: false,
            isParkedAuth: false,
            initialBots: transfer.botStore.bots,
            onUpdate: { [weak self] in self?.notify() },
            onAuthParked: { [weak self] id in
                self?.parkedAuthAccounts.insert(id)
                self?.signIn.releasePooledClient(accountId: id)
            },
            onTurnEnd: { [weak self] account, event, profile, bot in
                self?.onSecondaryTurnEnd?(account, event, profile, bot)
            }
        )
        contexts[account.id] = ctx
        ctx.adoptDemoted(transfer, active: active, occluded: occluded, powerSaving: powerSaving, listVisible: listVisible)
        notify()
    }

    // MARK: - Lifecycle & power

    func setAppActive(_ active: Bool) {
        self.active = active
        for ctx in contexts.values { ctx.setAppActive(active, occluded: occluded) }
    }

    #if targetEnvironment(macCatalyst)
    func setMacOccluded(_ occluded: Bool) {
        self.occluded = occluded
        for ctx in contexts.values { ctx.setMacOccluded(occluded, active: active) }
    }
    #endif

    func setPowerSaving(_ saving: Bool) {
        self.powerSaving = saving
        for ctx in contexts.values { ctx.setPowerSaving(saving) }
    }

    func setListVisible(_ visible: Bool) {
        self.listVisible = visible
        for ctx in contexts.values { ctx.setListVisible(visible) }
    }

    func refreshAll() {
        for ctx in contexts.values where ctx.hasLiveClient { ctx.refresh() }
    }

    func tearDownAll() {
        guard !contexts.isEmpty || !signIn.pooledAccountIDs.isEmpty else { return }
        let all = contexts.values
        contexts.removeAll()
        for ctx in all { ctx.tearDown(shutdownClient: true) }
        signIn.releaseAllPooledClients()
        BotFaces.shared.clearSecondaryStores()
        notify()
    }
}
