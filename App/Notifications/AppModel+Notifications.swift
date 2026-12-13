// Notifications' hooks into the app model: push registration for the signed-in account (and its removal on sign-out
// or a gateway switch), who each chat's alerts are from, local alerts from the gateway socket, the badge, the Back
// count, opening the chat an alert or a hermes:// link names, and asking for permission once, in context.

import UIKit
import UserNotifications

nonisolated struct AlertRouteTicket: Equatable {
    let account: String
    private let id = UUID()

    @MainActor static func contains(_ id: String, profile: String?, tasks: [TodoTask], goals: [Goal]) -> Bool {
        if let goal = GoalBots.pushedGoal(id) {
            return goals.contains { $0.id == goal && (profile == nil || $0.lead == profile) }
        }
        return tasks.contains { $0.id == id && (profile == nil || ($0.bot ?? $0.chat?.profile) == profile) }
    }

    func accepts(current: Self?, account: String?) -> Bool {
        self == current && self.account == account
    }
}

/// A list row is a routing hint, not permission to dismiss an editor. Verify the
/// requested session using a read-only, profile-scoped request (never resume/create).
nonisolated struct RouteSession: Equatable, Sendable {
    let client: any GatewayClient
    let profile: String
    let stored: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.client === rhs.client && lhs.profile == rhs.profile && lhs.stored == rhs.stored
    }

    @MainActor func matches(_ live: LiveChatSession) -> Bool {
        live.client === client && live.account.id == client.account.id && live.profile == profile &&
            (live.storedSessionId == stored || live.resolvedStoredId == stored)
    }

    func verify(timeout: TimeInterval) async -> IntentsSessionOpen {
        guard !Task.isCancelled, timeout > 0, !profile.isEmpty, NotificationRules.valid(stored) else { return .failed }
        let request = HistoryRequest(storedSessionId: stored, profile: profile, limit: 1, inlineImages: false)
        let (path, query) = request.core()
        do {
            let data = try await client.rest("GET", path, query: query, body: nil, timeout: timeout)
            let page = try HistoryAPI.decodePage(data, request: request)
            guard !Task.isCancelled, page.sessionId != nil else { return .failed }
            return page.sessionId == stored && (page.profile ?? profile) == profile ? .opened : .gone
        } catch let error as HTTPError where [403, 404, 410].contains(error.status) { return .gone }
        catch { return .failed }
    }
}

@MainActor private final class PendingAlertRoute {
    enum Target { case task(String, String?), chat(String, String?) }
    let target: Target
    let ticket: AlertRouteTicket
    let created = Date()
    weak var owner: AppModel?
    var waitingForTransition = false
    let client: any GatewayClient
    var verifying = false
    var verified: RouteSession?
    var readingTasks = false
    var readTasks = false

    init(_ target: Target, owner: AppModel, account: String, client: any GatewayClient) {
        self.client = client
        self.target = target
        self.owner = owner
        ticket = AlertRouteTicket(account: account)
    }
}

extension AppModel {
    private static var pendingAlert: PendingAlertRoute?
    // Before focus completes there is no destination client to bind a PendingAlertRoute to.
    private static var pendingAlertFocus: AlertRouteTicket?
    private static weak var askingRoot: MainTabController?

    // MARK: Account lifecycle

    /// Signed in (launch restore, a fresh sign-in, a switch): push talks to this account's gateway now.
    func notificationsDidActivate(_ account: GatewayAccount, client: any GatewayClient) {
        cancelPendingAlert(keepingFocus: Self.pendingAlertFocus?.account == account.id)
        let push = PushRegistrar.shared
        push.call = client.capabilities.contains(.pushRelay) ? Self.pushCall(client) : nil
        let stored = signIn.store.stored(account)
        push.setOwner(PushPolicy.owner(url: stored?.url ?? account.baseURL.absoluteString,
                                       username: stored?.username ?? account.username ?? ""))
        let hub = NotificationHub.shared
        hub.bindDirectory(to: client)
        hub.face = { [weak self] profile in self?.peekFace(profile) }
        hub.scopedFace = { [weak self] accountId, profile in self?.peekFace(profile, accountId: accountId) }
        hub.isRoomMemberSession = { [weak self] stored in self?.groupsHub.isMemberSession(stored) ?? false }
        // [photoheads] A bot's photo arrived, changed or went: the face kept for pushed alerts is drawn again.
        BotFaces.shared.onFacesChanged = { [weak self] in
            self?.refreshNotificationDirectory()
            self?.shareRosterChanged()                // [ship, m9] the Share sheet's faces follow a photo too
        }
        hub.window = { MainTabController.current?.view.window }
        hub.openChat = { [weak self] stored, profile in
            ShareInbox.personAsked()                  // [share] a chat the person asked for wins over a share's own
            self?.openNotifiedChat(stored: stored, profile: profile)
        }
        hub.openScopedChat = { [weak self] accountId, stored, profile in
            ShareInbox.personAsked()
            self?.openScopedNotifiedChat(accountId: accountId, stored: stored, profile: profile)
        }
        gatewayPool.onSecondaryTurnEnd = { [weak self] secondaryAccount, event, profile, bot in
            self?.notificationsSecondaryTurnEnded(account: secondaryAccount, event: event, profile: profile, bot: bot)
        }
        // UX study #262: an alert pushed by a gateway this phone left names it, rather than opening a chat it can't show.
        hub.otherGateway = { [weak self] account, chat in self?.alertFromOtherGateway(account, chat: chat) }
        DeviceAccessCenter.shared.botNames = { [weak self] profile in PagesNames.botName(profile, bots: self?.bots ?? []) }
        // [device-access] A bot's draft: Mail or Messages over whatever is on screen.
        hub.openDraft = { id in
            guard let host = FailureAlert.topmost(MainTabController.current) else { return }
            DraftsStore.open(id, from: host)
        }
        // [tasks] A task's alert; [goals step 4] a check-in's push opens its goal. Both through the guarded route.
        hub.openTask = { [weak self] id, profile in self?.openNotifiedTask(id, profile: profile.flatMap { $0.isEmpty ? nil : $0 }) }
        hub.answerLocal = { [weak self] request, approve in
            guard let center = self?.serverRequests else { return }
            let active = UIApplication.shared.applicationState == .active
            do {
                // [#256, #595] Waits for the request on a cold launch and awaits completion so Apple Watch / background
                // taps deliver reliably before the notification response handler returns.
                switch try await center.answerApprovalFromAlert(request, approve ? .once : .deny) {
                case .sent:
                    if active {
                        Haptics.play(.success)
                        MenusHUD.show(LocalApprovalWords.sent(approve: approve), in: MainTabController.current?.view.window)
                    }
                case .gone:
                    if active, let host = FailureAlert.topmost(MainTabController.current) {
                        Haptics.play(.warning)
                        let alert = UIAlertController(title: LocalApprovalWords.title(approve: approve), message: LocalApprovalWords.gone,
                                                      preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "OK", style: .default))
                        host.present(alert, animated: true)
                    } else {
                        await PushRegistrar.shared.postLocalApprovalFeedback(request: request, title: LocalApprovalWords.title(approve: approve),
                                                                             body: LocalApprovalWords.gone)
                    }
                }
            } catch {
                // [#138] Said, not swallowed: foreground shows an alert; background/Watch posts a follow-up alert.
                if active {
                    FailureAlert.present(title: LocalApprovalWords.title(approve: approve), reason: LocalApprovalWords.reason(for: error),
                                         detail: "\(error)", from: MainTabController.current, whole: true)
                } else {
                    await PushRegistrar.shared.postLocalApprovalFeedback(request: request, title: LocalApprovalWords.title(approve: approve),
                                                                         body: LocalApprovalWords.reason(for: error))
                }
            }
        }
        serverRequests?.onArrived = { [weak self] entry, runtime in
            guard let self else { return }
            NotificationHub.shared.observeRequest(id: entry.id, kind: entry.kind, runtime: entry.sessionId, params: entry.params,
                                                  entry: self.notificationEntry(runtime: entry.sessionId, profile: runtime?.profile,
                                                                                storedId: runtime?.storedId))
        }
        push.outsideChats = { [weak self] in self?.sessionStore?.showOutsideChats ?? false }
        outsideChatsObserver = NotificationCenter.default.addObserver(forName: SessionStore.outsideChatsChanged, object: nil, queue: .main) { [weak self] note in
            let sender = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let store = self.sessionStore, sender == ObjectIdentifier(store) else { return }
                PushRegistrar.shared.sync()
            }
        }
        push.sync()
        DeviceAccessCenter.shared.accountReady()     // [device-access] this gateway hears what this phone shares
        PushSetupOffer.shared.afterLaunch(model: self)
        PluginUpdateFlow.shared.afterLaunch(model: self)   // [plugin-updates] which plugins have an update
    }

    /// A saved gateway's name by its push owner tag (`PushPolicy.owner`), nil when no saved gateway has it.
    func gatewayTitle(owner: String) -> String? { savedGateway(owner: owner)?.title }

    /// The saved gateway a push account tag names (its `PushPolicy.owner` hash), with the name it goes by here.
    func savedGateway(owner: String) -> (account: GatewayAccount, title: String)? {
        for account in signIn.store.accounts {
            let stored = signIn.store.stored(account)
            guard PushPolicy.owner(url: stored?.url ?? account.baseURL.absoluteString,
                                   username: stored?.username ?? account.username ?? "") == owner else { continue }
            return (account, GatewayNaming.title(url: account.baseURL, label: stored?.label))
        }
        return nil
    }

    /// UX study #262: a tapped alert pushed by a gateway this phone switched away from names it and offers the switch in
    /// one tap ("Switch to <name>", through the live-work guard); once there, the alert's chat opens. A gateway no
    /// longer saved here gets the plain sentence and OK.
    func alertFromOtherGateway(_ owner: String, chat: (stored: String, profile: String?)?) {
        guard let saved = savedGateway(owner: owner), let host = FailureAlert.topmost(MainTabController.current) else {
            FailureAlert.present(title: "From Another Gateway", reason: PushRegistrar.otherGatewayChatWords,
                                 from: MainTabController.current, whole: true)
            return
        }
        Haptics.play(.warning)
        let alert = UIAlertController(title: "From Another Gateway",
                                      message: "That alert came from \(saved.title), not the gateway you’re using now.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel))
        let action = UIAlertAction(title: OfflineCopy.switchTo(saved.title), style: .default) { [weak self] _ in
            GatewaySwitchGuard.confirm(switchingTo: saved.title, from: MainTabController.current) {
                self?.switchForAlert(to: saved.account, title: saved.title, chat: chat)
            }
        }
        alert.addAction(action)
        alert.preferredAction = action
        alert.view.accessibilityIdentifier = "notify.other-gateway"
        host.present(alert, animated: true)
    }

    private func switchForAlert(to account: GatewayAccount, title: String, chat: (stored: String, profile: String?)?) {
        let ticket = beginAlertFocus(account.id)
        Task { [weak self] in
            guard let self, Self.pendingAlertFocus == ticket else { return }
            defer { if Self.pendingAlertFocus == ticket { Self.pendingAlertFocus = nil } }
            do {
                try await self.settingsHub.switchTo(account.id, preserveLists: self.isAllGatewaysActive)
                guard ticket.accepts(current: Self.pendingAlertFocus, account: self.account?.id) else { return }
                if let chat { NotificationHub.shared.open(chat.stored, profile: chat.profile) }
            } catch GatewaySwitchError.needsSignIn(let account) {
                AddGatewayFlow.present(from: MainTabController.current, services: self, prefill: account)
            } catch {
                FailureAlert.present(title: "Couldn’t Switch to \(title)", reason: GatewaySwitchError.reason(switchingTo: title),
                                     detail: "\(error)", from: MainTabController.current)
            }
        }
    }

    /// Plugin calls through the signed-in client.
    static func pushCall(_ client: any GatewayClient) -> PushRegistrar.Call {
        { [weak client] path, method, body in
            guard let client else { return (0, nil) }
            return await Self.pushCall(client, path: path, method: method, body: body)
        }
    }

    /// Plugin calls with a saved account's own session and no client (a gateway already left or being removed).
    /// `persisted` false: a session renewed by the call isn't written back (the account was signed out here).
    static func pushCall(_ stored: StoredAccount, vault: AccountVault, persisted: Bool = true) -> PushRegistrar.Call {
        { path, method, body in
            let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            let answer = await AccountREST.call(stored, vault: vault, method: method, path: path, body: data, persisted: persisted)
            return (answer.status, answer.data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] })
        }
    }

    /// A switch that didn't happen (the next gateway couldn't be made current): push talks to the current one again.
    func notificationsResume() {
        guard let client else { return }
        PushRegistrar.shared.call = Self.pushCall(client)
        PushRegistrar.shared.sync()
        viewingBeat.poke()   // [viewing]
        refreshNotificationDirectory()
    }

    /// Add Gateway signed in elsewhere (the old client is already gone): this phone leaves the old gateway's push list
    /// with that account's own saved session, so it stops pushing here.
    /// Call it before the new account is activated: the DELETE goes out once the new account owns this device.
    func notificationsLeftForAdded(stored: StoredAccount?) {
        cancelPendingAlert()
        NotificationHub.shared.clear()
        PushSetupOffer.shared.reset()
        PushRegistrar.shared.call = nil
        guard let stored else { return }
        let owner = PushPolicy.owner(url: stored.url, username: stored.username)
        let call = Self.pushCall(stored, vault: signIn.store.vault)
        Task { @MainActor in await PushRegistrar.shared.removeDevice(from: owner, call: call) }
    }

    /// One plugin call through the signed-in client: (HTTP status, JSON object). 0 = no answer.
    static func pushCall(_ client: any GatewayClient, path: String, method: String, body: [String: Any]?) async -> (status: Int, body: [String: Any]?) {
        let data = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        do {
            let answer = try await client.rest(method, path, query: [], body: data, timeout: 15)
            return (200, (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] ?? [:])
        } catch let error as HTTPError {
            return (error.status, nil)
        } catch {
            return (0, nil)
        }
    }

    /// Before a sign-out or a switch: this device leaves the gateway it is on (at most 4 s), alerts and badge clear.
    func notificationsLeaving(signingOut: Bool) async {
        cancelPendingAlert(keepingFocus: !signingOut)
        let push = PushRegistrar.shared
        let leaving = push.owner
        // Audit 14-1: that gateway's own saved session, taken before a sign-out removes it from this phone.
        let stored = account.flatMap { signIn.store.stored($0) }
        if leaving != nil {
            await PushRegistrar.withBudget(seconds: 4) { await push.unregister() }
            await PushRegistrar.withBudget(seconds: 2) { await DeviceAccessCenter.shared.leaving() }   // [device-access]
        }
        if signingOut { push.clear() }
        push.call = nil
        NotificationHub.shared.clear()
        PushSetupOffer.shared.reset()
        // Audit 14-1: a removal the budget didn't see answered (a slow connection) is sent once more with that gateway's
        // own session, after the client has gone (a sign-out or switch ends it, and its DELETE with it). Not to a gateway
        // another saved account still uses (one device entry per gateway: it would remove that one's).
        guard let leaving, let stored, stored.hasSession, push.owesRemoval(leaving), !sharesGateway(stored, leaving: account) else { return }
        let call = Self.pushCall(stored, vault: signIn.store.vault, persisted: !signingOut)
        Task { @MainActor in await push.removeDevice(from: leaving, call: call) }
    }

    /// [all-gateways] Non-blocking push/device-access handoff for fast cross-gateway focus hops (`preserveLists: true`):
    /// detaches push from the demoted gateway and unregisters it asynchronously so tapping a bot on another healthy
    /// gateway never stalls behind a slow or unreachable outgoing gateway, and preserves delivered alerts across gateways.
    func notificationsLeavingForFocus() {
        cancelPendingAlert(keepingFocus: true)
        let push = PushRegistrar.shared
        let leaving = push.owner
        let leavingAccount = account
        let stored = leavingAccount.flatMap { signIn.store.stored($0) }
        push.call = nil
        NotificationHub.shared.viewing = nil
        NotificationHub.shared.viewingStored = nil
        PushSetupOffer.shared.reset()
        guard let leaving else { return }
        let canRemove = stored?.hasSession == true && !sharesGateway(stored!, leaving: leavingAccount)
        let call = canRemove ? stored.map { Self.pushCall($0, vault: signIn.store.vault, persisted: true) } : nil
        Task { @MainActor in
            await PushRegistrar.withBudget(seconds: 2) { await DeviceAccessCenter.shared.leaving() }
            if let call {
                await push.removeDevice(from: leaving, call: call)
            }
        }
    }

    /// Another saved account is on the same gateway address as `stored` (two usernames on one Hermes).
    private func sharesGateway(_ stored: StoredAccount, leaving: GatewayAccount?) -> Bool {
        let key = GatewayAddress.accountKey(url: stored.url, username: "")
        return signIn.store.accounts.contains { other in
            other.id != leaving?.id && GatewayAddress.accountKey(url: other.baseURL.absoluteString, username: "") == key
        }
    }

    /// Audit 14-1: removals still owed by saved gateways not in use (a switch whose DELETE never got an answer, and its
    /// second try neither), sent with each one's own session once per app run, when the app comes to the front. A
    /// gateway signed out here has no session left: its owed removal goes with its next sign-in's registration.
    func notificationsSettleOwedRemovals() {
        let push = PushRegistrar.shared
        guard PushRegistrar.available, !push.owedRemovals.isEmpty else { return }
        for other in signIn.store.accounts where other.id != account?.id {
            guard let stored = signIn.store.stored(other), stored.hasSession else { continue }
            let owner = PushPolicy.owner(url: stored.url, username: stored.username)
            guard push.owedRemovals.contains(owner), !Self.settledThisRun.contains(owner),
                  !sharesGateway(stored, leaving: other) else { continue }
            Self.settledThisRun.insert(owner)
            let call = Self.pushCall(stored, vault: signIn.store.vault)
            Task { @MainActor in await push.removeDevice(from: owner, call: call) }
        }
    }

    @MainActor private static var settledThisRun: Set<String> = []

    /// A saved gateway removed from this phone (not the one in use).
    func notificationsForget(_ account: GatewayAccount, stored: StoredAccount?) async {
        let owner = PushPolicy.owner(url: stored?.url ?? account.baseURL.absoluteString, username: stored?.username ?? account.username ?? "")
        // Sent with its own session, before its sign-out ends that session.
        await PushRegistrar.shared.forget(owner, call: stored.map { Self.pushCall($0, vault: signIn.store.vault) })
    }

    // MARK: Who a chat is

    func notificationEntry(runtime: String?, profile: String?, storedId: String?) -> NotificationHub.Entry? {
        let hub = NotificationHub.shared
        guard let client, client.account.id == account?.id else { return nil }
        if let storedId, let known = hub.entry(storedId, profile: profile, stored: storedId) { return known }
        if let runtime, let known = hub.entry(runtime, profile: profile, stored: storedId) { return known }
        guard let profile else { return nil }
        let bot = routeBots.first { $0.id == profile }
        let session = storedId.flatMap { id in routeSessions.first { $0.id == id && $0.profile == profile } }
        let isBotChat = bot != nil && (storedId == nil || bot?.canonicalSessionId == nil || bot?.canonicalSessionId == storedId)
        let who = NotificationWho(sender: bot?.name ?? sessionStore.flatMap { s in session.map { s.ownerName(for: $0) } } ?? "",
                                  chat: isBotChat ? "" : (session?.title ?? ""), group: "", bot: isBotChat)
        let stored = storedId ?? bot?.canonicalSessionId ?? runtime ?? ""
        guard NotificationRules.valid(stored) else { return nil }
        let entry = NotificationHub.Entry(who: who, stored: stored, profile: profile, badge: stored)
        hub.label(runtime: runtime, entry: entry)
        return entry
    }

    /// Every bot chat and listed session, so alerts and pushes name their sender (and the extension has their faces).
    func refreshNotificationDirectory() {
        // AppModel coalesces both roster and session changes into this callback.
        consumeAlertIfReady()
        let hub = NotificationHub.shared
        for bot in routeBots {
            guard let id = bot.canonicalSessionId, NotificationRules.valid(id) else { continue }
            hub.label(runtime: nil, entry: .init(who: NotificationWho(sender: bot.name, chat: "", group: "", bot: true),
                                                 stored: id, profile: bot.id, badge: id))
        }
        for session in routeSessions where NotificationRules.valid(session.id) {
            let owner = botStore?.bot(named: session.profile)
            if owner?.canonicalSessionId == session.id { continue }
            let name = owner?.name ?? sessionStore?.ownerName(for: session) ?? ""
            hub.label(runtime: nil, entry: .init(who: NotificationWho(sender: name, chat: session.title, group: "", bot: false),
                                                 stored: session.id, profile: session.profile, badge: session.id))
        }
        if PushRegistrar.available, let owner = PushRegistrar.shared.owner {
            // [photoheads] Each bot's face for pushed alerts: its photo when it wears one, else its head. A face this
            // run already saved is skipped; a photo not in memory is decoded off the main actor (PushFaceSaver).
            PushFaceSaver.shared.save(bots, account: owner)
        }
        refreshBadge()
    }

    // [photoheads] The peek's face comes from the registry: the bot's photo as an app-icon tile when it wears one, its
    // head otherwise. A photo that cannot be drawn yet (just fetched, its file still being written) comes as the head,
    // and says so, so the peek cuts it round as it does every head.
    /// [presence] internal: the "is using its browser" notice shows the same face.
    func peekFace(_ profile: String, accountId: String? = nil) -> BotFaces.Face? {
        if let accountId, !accountId.isEmpty, accountId != account?.id {
            guard let ctx = gatewayPool.context(for: accountId),
                  let bot = ctx.bots.first(where: { $0.id == profile }) else { return nil }
            let dark = MainTabController.current?.traitCollection.userInterfaceStyle == .dark
            let faces = BotFaces.shared
            return faces.readyFace(profile: bot.id, raw: bot.head, side: 40, scale: 3, dark: dark, shape: .appIcon, accountId: accountId)
                ?? BotFaces.Face(image: faces.headImage(profile: bot.id, raw: bot.head, side: 40, scale: 3, dark: dark), isPhoto: false)
        }
        let speaker = groupsHub.alertSpeaker(profile) ?? profile   // [groups] a room's alert wears the face of the member who spoke
        guard let bot = botStore?.bot(named: speaker) else { return nil }
        let dark = MainTabController.current?.traitCollection.userInterfaceStyle == .dark
        let faces = BotFaces.shared
        return faces.readyFace(profile: bot.id, raw: bot.head, side: 40, scale: 3, dark: dark, shape: .appIcon)
            ?? BotFaces.Face(image: faces.headImage(profile: bot.id, raw: bot.head, side: 40, scale: 3, dark: dark), isPhoto: false)
    }

    // MARK: Badge and Back

    /// The icon's badge = the Bots tab's unread bots + the Sessions tab's unread chats (plus pooled secondary gateways
    /// when All Gateways Together is on); Back inside a chat says the same count.
    func refreshBadge() {
        var ids = BadgeMath.ids(bots: bots, sessions: sessions, visible: SessionList.isVisible)
        if isAllGatewaysActive {
            let secondary = gatewayPool.contexts.map { (accountId: $0.key, bots: $0.value.bots, rooms: $0.value.rooms) }
            ids += BadgeMath.secondaryIds(secondary)
        }
        NotificationHub.shared.setUnread(ids)
        MainTabController.current?.setBackCount(ids.count)
    }

    // MARK: Socket events

    /// [all-gateways] A finished or failed reply on a pooled secondary gateway raises a local alert / peek tagged with its gateway.
    func notificationsSecondaryTurnEnded(account secondaryAccount: GatewayAccount, event: GatewayEvent, profile: String, bot: Bot?) {
        guard isAllGatewaysActive, secondaryAccount.id != account?.id else { return }
        let failed = event.type == "error" || event.payload["status"]?.string == "error"
        let text: String
        if failed {
            let surface = event.payload["error_surface"]
            text = NotificationText.errorReason(event.payload["error"]?.string ?? event.payload["message"]?.string ?? event.payload["text"]?.string ?? "",
                                                code: surface?["code"]?.string, provider: surface?["provider_label"]?.string ?? surface?["provider"]?.string)
        } else {
            text = String((event.payload["text"]?.string ?? event.payload["rendered"]?.string ?? "").prefix(4000))
        }
        let gatewayTitle = settingsHub.accounts.first(where: { $0.id == secondaryAccount.id })?.title
            ?? GatewayNaming.title(url: secondaryAccount.baseURL, label: secondaryAccount.label)
        let sender = bot?.name ?? profile
        let stored = event.payload["stored_session_id"]?.nonEmptyString
            ?? bot?.canonicalSessionId
            ?? (NotificationRules.valid(event.sessionId) ? event.sessionId : "bot:\(profile)")
        let who = NotificationWho(sender: sender, chat: gatewayTitle, group: "", bot: false)
        let entry = NotificationHub.Entry(
            who: who,
            stored: stored,
            profile: profile,
            badge: "gw:\(secondaryAccount.id):\(stored)",
            accountId: secondaryAccount.id
        )
        NotificationHub.shared.observeSecondaryTurnEnd(
            accountId: secondaryAccount.id,
            runtime: event.sessionId,
            seq: event.seq,
            failed: failed,
            text: text,
            entry: entry
        )
    }

    /// [all-gateways] Focuses the secondary gateway named by a tapped local alert / peek, then opens the chat on it.
    func openScopedNotifiedChat(accountId: String, stored: String, profile: String?) {
        if accountId == account?.id {
            openNotifiedChat(stored: stored, profile: profile)
            return
        }
        let ticket = beginAlertFocus(accountId)
        focusGatewayForUnifiedOpen(accountId: accountId, from: MainTabController.current) { [weak self] in
            guard let self, ticket.accepts(current: Self.pendingAlertFocus, account: self.account?.id) else { return }
            self.openNotifiedChat(stored: stored, profile: profile)
        }
    }

    /// A turn ended in a chat this run opened (its screen may be gone): another chat's alert, or the peek.
    func notificationsTurnEnded(_ event: GatewayEvent, profile: String, storedId: String?) {
        let failed = event.type == "error" || event.payload["status"]?.string == "error"
        let text: String
        if failed {
            let surface = event.payload["error_surface"]
            text = NotificationText.errorReason(event.payload["error"]?.string ?? event.payload["message"]?.string ?? event.payload["text"]?.string ?? "",
                                                code: surface?["code"]?.string, provider: surface?["provider_label"]?.string ?? surface?["provider"]?.string)
        } else {
            text = String((event.payload["text"]?.string ?? event.payload["rendered"]?.string ?? "").prefix(4000))
        }
        let entry = notificationEntry(runtime: event.sessionId, profile: profile, storedId: storedId)
        NotificationHub.shared.observeTurnEnd(runtime: event.sessionId, seq: event.seq, failed: failed, text: text, entry: entry)
    }

    /// [settings] Alerts the gateway announces by event (spec §15): credits paused or restored, and a background process closing.
    func notificationsGatewayEvent(_ event: GatewayEvent) {
        switch event.type {
        case "notification.show":
            guard let key = event.payload["key"]?.nonEmptyString, let text = event.payload["text"]?.nonEmptyString else { return }
            NotificationHub.shared.observeNotificationShow(
                key: key,
                sessionId: event.sessionId,
                id: event.payload["id"]?.nonEmptyString,
                text: text,
                detail: event.payload["detail"]?.nonEmptyString,
                level: event.payload["level"]?.nonEmptyString
            )
        case "notification.clear":
            guard let key = event.payload["key"]?.nonEmptyString else { return }
            let scope = NotificationClearScope.parse(event.payload["scope"]?.string)
            NotificationHub.shared.observeNotificationClear(key: key, sessionId: event.sessionId, scope: scope)
        case "terminal.close":
            guard let process = event.payload["process_id"]?.nonEmptyString, !event.sessionId.isEmpty else { return }
            backgroundProcessClosed(process, event: event)
        default: break
        }
    }

    /// `terminal.close` names only the process, so ask the gateway what it was (`process.list`, the web's own source) once.
    private func backgroundProcessClosed(_ process: String, event: GatewayEvent) {
        guard let client else { return }
        let runtime = event.sessionId
        let tracked = runningChats[runtime]
        let chat = focusedChat?.runtimeSessionId == runtime ? focusedChat : nil
        guard let profile = chat?.profile ?? tracked?.profile ?? presenceOwner(ofRuntime: runtime) else { return }
        let storedId = chat?.storedSessionId ?? tracked?.storedId
        Task { @MainActor [weak self] in
            guard let answer = try? await client.call("process.list", ["session_id": .string(runtime), "profile": .string(profile)], timeout: .seconds(15)),
                  let self else { return }
            let entries = answer["processes"]?.array ?? []
            guard let entry = entries.first(where: { $0["session_id"]?.string == process }) else { return }
            let text = BackgroundTaskText.line(command: entry["command"]?.string, status: entry["status"]?.string,
                                               exitCode: entry["exit_code"]?.int, tail: entry["output_tail"]?.string)
            let known = self.notificationEntry(runtime: runtime, profile: profile, storedId: storedId)
            NotificationHub.shared.observeBackground(processId: process, runtime: runtime, stored: storedId, text: text, entry: known)
        }
    }

    /// The chat on screen (nil on a list): its own replies don't alert.
    func notificationsFocus(runtime: String?, stored: String?) {
        NotificationCenter.default.post(name: .intentChatChanged, object: nil)
        NotificationHub.shared.viewing = runtime
        NotificationHub.shared.viewingStored = stored
        // UX study #257: the chat is read, so its alerts leave Notification Center, as Messages' do.
        if let stored { NotificationHub.shared.withdrawDelivered(thread: stored) }
        viewingBeat.poke()   // [viewing] the add-on hears which chat is in front, so no other device alerts for it
    }

    /// Issue 784: back in front on the chat that was on screen, nothing opens it again, yet it is read now: its alerts
    /// that came while the app was away leave Notification Center too. Not while a page or another tab covers it.
    func notificationsReadOnReturn() {
        guard let chat = focusedChat, chat.observing, !chat.covered,
              let stored = chat.storedSessionId ?? chat.resolvedStoredId else { return }
        NotificationHub.shared.withdrawDelivered(thread: stored)
    }

    /// Issue 784: the chat on screen was covered or uncovered. Uncovered it is read again (its alerts go); either way the
    /// add-on hears it, so other devices alert for it while covered and clear its alerts once it is read.
    func notificationsCovered(_ chat: LiveChatSession, covered: Bool) {
        if !covered, let stored = chat.storedSessionId ?? chat.resolvedStoredId {
            NotificationHub.shared.withdrawDelivered(thread: stored)
        }
        viewingBeat.poke()
    }

    // MARK: Permission, once, in context

    /// After a reply finishes in the chat on screen: ask iOS once, with a word first (notification-permission.ts).
    func askNotificationsOnce(after event: GatewayEvent) {
        guard event.type == "message.complete", UIApplication.shared.applicationState == .active,
              !UserDefaults.standard.bool(forKey: Self.askedKey), !Self.asking,
              let readySince = notificationsReadySince, Date().timeIntervalSince(readySince) > 10 else { return }
        Self.asking = true
        Task { @MainActor in
            defer { Self.asking = false }
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            if status != .notDetermined { UserDefaults.standard.set(true, forKey: Self.askedKey); return }
            guard MemoController.shared.takeId == nil, let host = FailureAlert.topmost(MainTabController.current) else { return }
            let answered: Bool? = await withCheckedContinuation { continuation in
                // [intents] Dismissed with no button tapped (a shortcut, a quick action, a tapped alert): not an
                // answer, so it is asked again after a later reply.
                let answer = AlertAnswer<Bool?>(continuation, unanswered: nil)
                let alert = UIAlertController(title: "Know When a Bot Replies?",
                                              message: "\(AppIdentity.current.displayName) can tell you when a bot finishes a reply while you’re away. \(DeviceWord.system) asks next.",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Not Now", style: .cancel) { _ in answer.answer(false) })
                alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in answer.answer(true) })
                host.present(alert, animated: true)
            }
            guard let go = answered else { return }          // [intents]
            UserDefaults.standard.set(true, forKey: Self.askedKey)
            guard go else { return }
            _ = await Self.requestPermission()
        }
    }

    static let askedKey = "dispatch.notifications.asked"
    @MainActor static var asking = false

    /// iOS's prompt (once ever); a grant turns alerts on and registers with the gateway's plugin.
    static func requestPermission() async -> Bool {
        let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        AppLog.note("notify", granted ? "permission granted" : "permission not granted")
        if granted {
            var prefs = NotificationPrefs.load()
            if !prefs.enabled { prefs.enabled = true; prefs.save() }
            PushRegistrar.shared.sync()
        }
        return granted
    }

    // MARK: Opening the chat an alert names

    func openNotifiedChat(stored: String, profile: String?) {
        enqueueAlert(.chat(stored, profile))
    }

    func openNotifiedTask(_ id: String, profile: String? = nil) { enqueueAlert(.task(id, profile)) }

    func cancelPendingAlert(keepingFocus: Bool = false) {
        if !keepingFocus { Self.pendingAlertFocus = nil }
        if Self.pendingAlert?.owner === self { Self.pendingAlert = nil }
    }

    private func beginAlertFocus(_ accountId: String) -> AlertRouteTicket {
        cancelPendingAlert()
        TasksHub.cancelPendingOpen()
        let ticket = AlertRouteTicket(account: accountId)
        Self.pendingAlertFocus = ticket
        return ticket
    }

    private func enqueueAlert(_ target: PendingAlertRoute.Target) {
        Self.pendingAlertFocus = nil
        guard let account, let client, client.account.id == account.id else { return }
        TasksHub.cancelPendingOpen()
        Self.pendingAlert = PendingAlertRoute(target, owner: self, account: account.id, client: client)
        consumeAlertIfReady()
    }

    /// showApp has installed the root. Let synchronous window attachment finish first.
    func openChatAwaitingTabs() {
        DispatchQueue.main.async { [weak self] in
            self?.consumeAlertIfReady()
            NotificationCenter.default.post(name: .intentTabsReady, object: nil)
        }
    }

    private func consumeAlertIfReady() {
        guard let route = Self.pendingAlert, route.owner === self else { return }
        guard route.ticket.accepts(current: Self.pendingAlert?.ticket, account: account?.id),
              client === route.client, Date().timeIntervalSince(route.created) < 120 else { cancelPendingAlert(); return }
        guard let client, let root = MainTabController.current, root.viewIfLoaded?.window != nil,
              Self.askingRoot !== root else { return }
        // A second tap during a push replaces the first, but must not mutate UIKit's
        // stack mid-transition. Only the still-current ticket can resume navigation.
        guard !route.waitingForTransition, !route.verifying, !route.readingTasks else { return }
        if let transition = root.chatOnShow?.navigationController?.transitionCoordinator {
            route.waitingForTransition = true
            if transition.animate(alongsideTransition: nil, completion: { [weak self, weak route] _ in
                DispatchQueue.main.async {
                    guard let route, route === Self.pendingAlert else { return }
                    route.waitingForTransition = false
                    self?.consumeAlertIfReady()
                }
            }) { return }
            route.waitingForTransition = false
        }
        let store: TasksStore? = TasksHub.current.flatMap { store in
            store.api.client === client && store.account.id == route.ticket.account && !TasksHub.isOff(store.account) ? store : nil
        }
        store?.prepare()
        switch route.target {
        case .task(let id, let profile):
            guard let store else { return }
            guard route.readTasks else { readAlertTasks(store, route); return }
            guard !store.loading, store.error == nil, !store.needsAddOn else { cancelPendingAlert(); return }
            guard AlertRouteTicket.contains(id, profile: profile, tasks: store.tasks, goals: store.goals) else {
                cancelPendingAlert()
                return
            }
            guard clearForAlert(root) else { return }
            if let goal = GoalBots.pushedGoal(id) { TasksHub.openGoal(goal) } else { TasksHub.open(taskID: id) }
        case .chat(let stored, let requested):
            if let requested, requested.hasPrefix("room:") {
                let key = String(requested.dropFirst(5))
                guard let room = routeRoom(key), GroupsHub.alertId(room) == stored,
                      GroupKeys.muteKey(room.key) == requested, clearForAlert(root) else { return }
                openRoom(key, from: nil)
                return
            }
            guard NotificationRules.valid(stored) else { cancelPendingAlert(); return }
            let links = store.map { store in
                store.tasks.compactMap { task -> (TodoTask, String)? in
                    guard let link = TaskChatLinks.link(task, account: store.account), link.sessionId == stored else { return nil }
                    return (task, link.profile)
                }
            } ?? []
            let listed = routeSessions.filter { $0.id == stored }
            let canonical = routeBots.filter { $0.canonicalSessionId == stored }
            let profiles = Set(links.map { $0.1 } + listed.map(\.profile) + canonical.map(\.id))
            // An unscoped legacy link can only be inferred from an unambiguous local match.
            let profile = requested ?? (profiles.count == 1 ? profiles.first : nil)
            if !route.readTasks, let store, !store.needsAddOn, profiles.isEmpty || !links.isEmpty {
                readAlertTasks(store, route)
                return
            }
            guard let profile, !profile.isEmpty,
                  profiles.contains(profile) || routeBots.contains(where: { $0.id == profile }) else {
                if botsLoaded, sessionStore?.loadState == .ready { cancelPendingAlert() }
                return
            }
            let key = RouteSession(client: client, profile: profile, stored: stored)
            guard route.verified == key else {
                route.verifying = true
                Task { @MainActor [weak self, weak route] in
                    guard let route, route === Self.pendingAlert else { return }
                    let result = await key.verify(timeout: 10)
                    guard route === Self.pendingAlert else { return }
                    route.verifying = false
                    guard result == .opened else { self?.cancelPendingAlert(); return }
                    route.verified = key
                    self?.consumeAlertIfReady()
                }
                return
            }
            for top in [Self.sheetChat(root), root.chatOnShow].compactMap({ $0 }) {
                guard let live = top.session as? LiveChatSession, key.matches(live), !live.chatGone else { continue }
                cancelPendingAlert()
                live.probeTailSoon(after: .milliseconds(1500), force: true)
                TodoSheet.model(of: top)?.tuck(.alert)
                top.landOnNewestReply()
                return
            }
            if let task = links.first(where: { $0.1 == profile })?.0 {
                guard store?.error == nil, store?.loading == false, store?.needsAddOn == false else { cancelPendingAlert(); return }
                guard clearForAlert(root) else { return }
                TasksHub.open(taskID: task.id, atReply: true)
                return
            }
            let bot = canonical.first { $0.id == profile }
            let summary = listed.first { $0.profile == profile } ?? SessionSummary(id: stored, profile: profile,
                title: "", preview: nil, lastActive: nil, source: nil, unread: false, isRunning: false)
            // Creating a model marks the session read. Don't do this while consent is pending.
            if root.guardedSheet != nil { _ = clearForAlert(root); return }
            let destination = bot.map { chat(for: $0) } ?? chat(for: summary)
            guard let live = destination as? LiveChatSession, key.matches(live), !live.chatGone,
                  clearForAlert(root) else { return }
            ChatViewController.landsNext = (stored, CACurrentMediaTime())
            _ = presentRouteChat(live, bot: bot != nil, root: root)
        }
    }

    var routeBots: [Bot] {
        guard let client, botStore?.client === client, botStore?.account.id == account?.id else { return [] }
        return bots
    }

    var routeSessions: [SessionSummary] {
        guard let client, sessionStore?.client === client, sessionStore?.account.id == account?.id else { return [] }
        return sessions
    }

    func routeRoom(_ key: String) -> GroupRoom? {
        guard let client, client.account.id == account?.id, groupStore?.account.id == account?.id,
              botStore?.client === client, groupsHub.model === self else { return nil }
        return groupStore?.room(key)
    }

    private func readAlertTasks(_ store: TasksStore, _ route: PendingAlertRoute) {
        guard !route.readTasks, !store.needsAddOn else { cancelPendingAlert(); return }
        route.readingTasks = true
        Task { @MainActor [weak self, weak route] in
            guard let route, route === Self.pendingAlert else { return }
            await store.refresh(force: true)
            guard route === Self.pendingAlert else { return }
            route.readingTasks = false
            route.readTasks = true
            self?.consumeAlertIfReady()
        }
    }

    /// Keep one sheet question alive across rapid taps. Re-resolve the newest target after
    /// consent, never use pre-await roster objects. Keep cancels all taps covered by the question.
    private func clearForAlert(_ root: MainTabController) -> Bool {
        guard let route = Self.pendingAlert, route.owner === self, route.client === client else { return false }
        if root.guardedSheet != nil {
            Self.askingRoot = root
            Task { @MainActor [weak self] in
                guard let self, Self.askingRoot === root, MainTabController.current === root,
                      Self.pendingAlert === route, self.client === route.client else {
                    if Self.askingRoot === root { Self.askingRoot = nil; self?.consumeAlertIfReady() }
                    return
                }
                let cleared = await root.clearForRoute(until: route.created.addingTimeInterval(120).timeIntervalSince1970 * 1000) {
                    Self.pendingAlert === route && self.client === route.client && self.account?.id == route.ticket.account &&
                        MainTabController.current === root
                }
                guard Self.askingRoot === root else { return }
                Self.askingRoot = nil
                guard MainTabController.current === root else { return }
                if cleared || Self.pendingAlert !== route {
                    route.verified = nil
                    self.consumeAlertIfReady()
                } else { self.cancelPendingAlert() }
            }
            return false
        }
        cancelPendingAlert()
        root.presentedViewController?.dismiss(animated: false)
        return true
    }

    /// Authorized destinations show their shell immediately. Do not hold a push for first rows:
    /// an older delayed push could otherwise replace a newer tap or cross a gateway switch.
    func presentRouteChat(_ session: any ChatSessionModel, bot: Bool, root: MainTabController) -> ChatViewController? {
        root.select(bot ? .bots : .sessions)
        let stack = bot ? root.botsViewController.navigationController : root.sessionsViewController.navigationController
        guard let stack, let screen = makeChatScreen(session) as? ChatViewController else { return nil }
        ChatViewController.dropHeldPush()
        stack.popToRootViewController(animated: false)
        screen.hidesBottomBarWhenPushed = true
        screen.navigationItem.largeTitleDisplayMode = .never
        stack.pushViewController(screen, animated: true)
        return screen
    }

    /// The chat in the sheet on top (a task's page on the iPhone), if one is.
    private static func sheetChat(_ root: MainTabController) -> ChatViewController? {
        var shown = root.presentedViewController
        while let next = shown?.presentedViewController { shown = next }
        return ((shown as? UINavigationController)?.topViewController ?? shown) as? ChatViewController
    }

    /// A connect link or QR code for the gateway already in use.
    nonisolated static func alreadyConnected(_ name: String) -> String { "Already connected to \(name)" }

    /// hermes://session/<id> and hermes://connect?url=… (the gateway's connect QR: fills the form, never signs in).
    func handleLink(_ link: NotificationRules.Link, signedIn: Bool, showSignIn: (String) -> Void) {
        switch link {
        case .session(let id):
            NotificationHub.shared.open(id, profile: nil)
        case .connect(let address):
            AppLog.note("link", "connect")
            if !signedIn { showSignIn(address); return }
            if let current = account, GatewayAddress.accountKey(url: current.baseURL.absoluteString, username: "")
                == GatewayAddress.accountKey(url: address, username: "") {
                // The gateway in use already: nothing to change, and that is said (it had done nothing at all).
                let name = settingsHub.accounts.first(where: \.isCurrent)?.title ?? GatewayNaming.title(url: current.baseURL, label: nil)
                MenusHUD.show(Self.alreadyConnected(name), in: FailureAlert.topmost(MainTabController.current)?.view)
                return
            }
            // UX study #267: a connect link or QR code that opens Add Gateway asks first while Talk or a memo take is live
            // (a sheet already open has asked).
            let host = MainTabController.current
            if let top = FailureAlert.topmost(host), AddGatewayFlow.openFlow(under: top) != nil {
                AddGatewayFlow.present(from: host, services: self, address: address)
                return
            }
            GatewaySwitchGuard.confirm(switchingTo: nil, from: host) { [weak self, weak host] in
                guard let self else { return }
                AddGatewayFlow.present(from: host, services: self, address: address)
            }
        }
    }
}

extension MainTabController {
    /// A sheet over the tabs that guards unsaved edits (it is modal in presentation), nil when none does.
    var guardedSheet: UIViewController? {
        MainBotRequest.presented(over: self).last { $0.isModalInPresentation && !($0 is UIAlertController) }
    }

    /// Before a tapped alert or a quick action opens a chat (spec S23): what is presented closes at once, except a sheet
    /// holding unsaved edits (UX study #263), which asks first, as its own ✕ or a pull down does (its presentation
    /// delegate's question, else a plain "Close This Sheet?"). True once nothing is presented; false when the sheet was
    /// kept, asked nothing, or is still up 30 s later, and then the chat doesn't open.
    func clearForRoute(until deadline: Double? = nil, valid: () -> Bool = { true }) async -> Bool {
        func allowed() -> Bool {
            !Task.isCancelled && valid() && (deadline.map { Date().timeIntervalSince1970 * 1000 < $0 } ?? true)
        }
        guard allowed() else { return false }
        guard presentedViewController != nil else { return true }
        guard let sheet = guardedSheet else {
            presentedViewController?.dismiss(animated: false)
            return true
        }
        AppLog.note("route", "a sheet with changes asks first")
        // An alert or menu over the sheet goes, so the question can show.
        if let over = sheet.presentedViewController { over.dismiss(animated: false) }
        if let presentation = sheet.presentationController, let delegate = presentation.delegate,
           delegate.responds(to: #selector(UIAdaptivePresentationControllerDelegate.presentationControllerDidAttemptToDismiss(_:))) {
            delegate.presentationControllerDidAttemptToDismiss?(presentation)
        } else {
            // No question of its own: the sheet may hold typed edits, or only be busy (a sign-in, a bot being created,
            // a task saving) or locked (the Update screen, a webhook's one-time secret). The words claim neither.
            var timeout: Task<Void, Never>?
            let discard = await withCheckedContinuation { continuation in
                let answer = AlertAnswer(continuation, unanswered: false)
                let alert = UIAlertController(title: "Close This Sheet?",
                                              message: "It isn’t finished, and anything not saved in it is lost. Close it to open the chat.",
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Keep Open", style: .cancel) { _ in answer.answer(false) })
                alert.addAction(UIAlertAction(title: "Close", style: .destructive) { _ in answer.answer(true) })
                if let deadline {
                    timeout = Task { @MainActor [weak alert, weak answer] in
                        try? await Task.sleep(for: .milliseconds(max(0, deadline - Date().timeIntervalSince1970 * 1000)))
                        guard !Task.isCancelled else { return }
                        answer?.answer(false)
                        alert?.dismiss(animated: false)
                    }
                }
                sheet.present(alert, animated: true)
            }
            timeout?.cancel()
            guard discard, allowed(), guardedSheet === sheet else { return false }
            presentedViewController?.dismiss(animated: false)
            return true
        }
        // Only Discard counts: once its question is answered Keep, or none shows (a save running, nothing unsaved), a
        // close later on (a save finishing) is not a yes, and the chat or memo doesn't open long after (review of #263).
        var asked = false
        for tick in 0..<600 {
            guard allowed() else { return false }
            if presentedViewController == nil { return true }
            if sheet.presentedViewController != nil {
                asked = true
            } else if asked || tick >= 10 {
                // Discard closes the sheet as its question goes: give that closing a moment to finish.
                for _ in 0..<20 where presentedViewController != nil {
                    guard allowed() else { return false }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                return presentedViewController == nil
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return false
    }
}

/// The badge's ids: unread bots (by their chat's stored id, so an alert about it counts once) and unread listed chats.
enum BadgeMath {
    static func ids(bots: [Bot], sessions: [SessionSummary], visible: (SessionSummary) -> Bool) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for bot in bots where bot.unread && !bot.hidden {
            let id = bot.canonicalSessionId ?? "bot:" + bot.id
            if seen.insert(id).inserted { ids.append(id) }
        }
        for session in sessions where session.unread && visible(session) {
            if seen.insert(session.id).inserted { ids.append(session.id) }
        }
        return ids
    }

    /// [all-gateways] Scoped unread ids from pooled secondary gateways so cross-gateway unreads count on the badge
    /// without colliding with primary ids or each other.
    static func secondaryIds(_ contexts: [(accountId: String, bots: [Bot], rooms: [GroupRowModel])]) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for ctx in contexts {
            for bot in ctx.bots where bot.unread && !bot.hidden {
                let raw = bot.canonicalSessionId ?? "bot:" + bot.id
                let scoped = "gw:\(ctx.accountId):\(raw)"
                if seen.insert(scoped).inserted { ids.append(scoped) }
            }
            for room in ctx.rooms where room.unread && !room.hidden {
                let scoped = "gw:\(ctx.accountId):room:\(room.id)"
                if seen.insert(scoped).inserted { ids.append(scoped) }
            }
        }
        return ids
    }

    /// "‹ 3" on Back inside a chat (nil: none).
    static func backTitle(_ count: Int) -> String? { count > 0 ? badge(count) : nil }

    /// A count on a badge: the number, "99+" past 99 (the tab badges and the Sessions count capsules, audit 05-19).
    nonisolated static func badge(_ count: Int) -> String { count > 99 ? "99+" : String(count) }
}

extension PushRegistrar {
    /// Runs `work`, waiting for it at most `seconds` (sign-out and switches never hang on an unreachable gateway; the work
    /// itself goes on).
    static func withBudget(seconds: Double, _ work: @escaping @MainActor () async -> Void) async {
        let flag = DoneFlag()
        Task { @MainActor in await work(); flag.done = true }
        let deadline = Date().addingTimeInterval(seconds)
        while !flag.done, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private final class DoneFlag { var done = false }
}