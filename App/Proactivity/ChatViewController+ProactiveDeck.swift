import UIKit

// [proactive-deck] Chat screen integration for the swipeable "Tasks I could help with:" deck.
// - Announces native card support (`PUT /api/plugins/hermes-hq-proactive/cards`) once per bot scope.
// - Syncs hidden/started card states across iPhone & Mac (`GET /api/plugins/hermes-hq-proactive/tasks/states`).
// - Start pops the card and sends the structured trigger via `sendFromCard` (queued cleanly when the bot is already
//   working on an earlier card). The message itself marks the card started, here and on the plugin (its
//   `pre_llm_call` records the start), so a queued Start that is deleted never counts.
// - Hide silently pops the card (no chat clutter), offers "Hidden · Undo" for a few seconds, then tells the plugin.
// What you did is kept on this device first, and what the plugin has not confirmed hearing waits and is sent again
// (on the next card, the next time the chat opens): a Hide made with no signal is not lost.

@MainActor final class ProactiveDeckStore {
    static let shared: ProactiveDeckStore = {
        let store = ProactiveDeckStore()
        store.releaseHeldHidesInBackground()
        return store
    }()

    /// [deck-undo] How long a Hide can be taken back before the plugin hears of it. Under VoiceOver, focus moves on
    /// to the next card, so the Hide is held until the next Hide or the chat closing instead.
    static let undoWindow: Duration = .seconds(5)

    private let defaults: UserDefaults
    private let hiddenKey = "hermes.proactive.deck.hidden.v1"
    private let startedKey = "hermes.proactive.deck.started.v1"
    private let expiredKey = "hermes.proactive.deck.expired.v1"
    private let waitingKey = "hermes.proactive.deck.waiting.v1"

    /// Scopes (`accountId|profile`) that already announced `/cards` in this app run.
    private var announcedScopes = Set<String>()
    /// Scopes that returned 404 (plugin not installed) — avoid re-probing repeatedly this run.
    private var missingScopes = Set<String>()
    /// Scopes whose waiting actions are going out now.
    private var sendingScopes = Set<String>()

    private var statesByScope: [String: ProactiveDeckCards.States] = [:]
    /// What the plugin has not confirmed hearing, oldest first.
    private var waitingByScope: [String: [ProactiveDeckCards.PendingAction]] = [:]

    /// [deck-undo] The newest Hide per bot, still in its Undo window: hidden here, told to the plugin when the window
    /// closes (or at once when another Hide, the app going to the background or the chat closing comes first).
    private struct HeldHide {
        var id: String
        var client: (any GatewayClient)?
        var profile: String?
        var timer: Task<Void, Never>
        /// Redraws the deck without its Undo.
        var closed: @MainActor () -> Void
    }
    private var heldHides: [String: HeldHide] = [:]
    private var backgroundObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let hidden = (defaults.dictionary(forKey: hiddenKey) as? [String: [String]]) ?? [:]
        let started = (defaults.dictionary(forKey: startedKey) as? [String: [String]]) ?? [:]
        let expired = (defaults.dictionary(forKey: expiredKey) as? [String: [String]]) ?? [:]
        for scope in Set(hidden.keys).union(started.keys).union(expired.keys) {
            statesByScope[scope] = ProactiveDeckCards.States(started: started[scope] ?? [], hidden: hidden[scope] ?? [],
                                                             expired: expired[scope] ?? [])
        }
        let waiting = (defaults.dictionary(forKey: waitingKey) as? [String: [String]]) ?? [:]
        waitingByScope = waiting.mapValues { $0.compactMap(ProactiveDeckCards.PendingAction.init(stored:)) }.filter { !$0.value.isEmpty }
    }

    /// The started and hidden cards the rows are drawn with. A card started anywhere (this chat's messages, the
    /// queue, this device, the plugin's record) is started, never hidden.
    func rowsInput(_ messages: [ChatMessage], queued: [String] = [], scope: String) -> ProactiveDeckRowsInput {
        let kept = statesByScope[scope] ?? ProactiveDeckCards.States()
        let started = ProactiveDeckCards.startedIds(messages, queued: queued).union(kept.started)
        let hidden = Set(kept.hidden).subtracting(started)
        let held = heldHides[scope]?.id
        return ProactiveDeckRowsInput(startedIds: started, hiddenIds: hidden,
                                      expiredIds: Set(kept.expired).subtracting(started).subtracting(hidden),
                                      undoId: held.flatMap { hidden.contains($0) ? $0 : nil })
    }

    func states(scope: String) -> ProactiveDeckCards.States { statesByScope[scope] ?? ProactiveDeckCards.States() }

    func waiting(scope: String) -> [ProactiveDeckCards.PendingAction] { waitingByScope[scope] ?? [] }

    func markStarted(_ id: String, scope: String) {
        change(scope) { $0.start(id) }
    }

    func markHidden(_ id: String, scope: String) {
        change(scope) { $0.hide(id) }
    }

    /// [deck-undo] A Hide taken back before it reached the plugin.
    @discardableResult func unmarkHidden(_ id: String, scope: String) -> Bool {
        change(scope) { $0.unhide(id) }
    }

    /// [deck-undo] Hides `id` here at once and tells the plugin only when the Undo window closes; `closed` runs then
    /// (to redraw the deck without its Undo). Only the newest Hide can be taken back, so an older one still held goes
    /// out now (the caller redraws). With no client (a chat that can't reach the plugin) nothing is sent, as before.
    func holdHide(_ id: String, scope: String, client: (any GatewayClient)?, profile: String?,
                  closed: @escaping @MainActor () -> Void) {
        releaseHeldHide(scope: scope, redraw: false)
        markHidden(id, scope: scope)
        let timed = !UIAccessibility.isVoiceOverRunning
        let timer = Task { [weak self] in
            guard timed else { return }
            try? await Task.sleep(for: ProactiveDeckStore.undoWindow)
            guard !Task.isCancelled, let self, self.heldHides[scope]?.id == id else { return }
            self.releaseHeldHide(scope: scope)
        }
        heldHides[scope] = HeldHide(id: id, client: client, profile: profile, timer: timer, closed: closed)
    }

    /// [deck-undo] Undo: the held Hide is dropped before the plugin heard of it, and the card is back. False when
    /// `id` is not the Hide still held (its window closed, or a newer Hide replaced it).
    @discardableResult func undoHeldHide(_ id: String, scope: String) -> Bool {
        guard let held = heldHides[scope], held.id == id else { return false }
        heldHides[scope] = nil
        held.timer.cancel()
        unmarkHidden(id, scope: scope)
        return true
    }

    /// [deck-undo] The held Hide goes to the plugin now (its window closed, or the screen is going away), and the deck
    /// is redrawn without its Undo on the next turn of the run loop (never inside a table pass).
    func releaseHeldHide(scope: String, redraw: Bool = true) {
        guard let held = heldHides.removeValue(forKey: scope) else { return }
        held.timer.cancel()
        if let client = held.client {
            notifyAction(client: client, profile: held.profile, scope: scope, cardId: held.id, start: false)
        }
        if redraw {
            let closed = held.closed
            Task { closed() }
        }
    }

    /// [deck-undo] Every held Hide goes out now: never lost to a closed chat or a closed app.
    func releaseHeldHides() {
        for scope in Array(heldHides.keys) { releaseHeldHide(scope: scope) }
    }

    private func releaseHeldHidesInBackground() {
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.releaseHeldHides() }
        }
    }

    @discardableResult func mergeRemoteStates(_ states: [String: ProactiveDeckCards.CardStatus], scope: String) -> Bool {
        change(scope) { $0.merge(states) }
    }

    @discardableResult private func change(_ scope: String, _ body: (inout ProactiveDeckCards.States) -> Bool) -> Bool {
        var states = statesByScope[scope] ?? ProactiveDeckCards.States()
        guard body(&states) else { return false }
        statesByScope[scope] = states
        defaults.set(statesByScope.mapValues(\.started), forKey: startedKey)
        defaults.set(statesByScope.mapValues(\.hidden), forKey: hiddenKey)
        defaults.set(statesByScope.mapValues(\.expired), forKey: expiredKey)
        return true
    }

    private func setWaiting(_ actions: [ProactiveDeckCards.PendingAction], scope: String) {
        waitingByScope[scope] = actions.isEmpty ? nil : actions
        defaults.set(waitingByScope.mapValues { $0.map(\.stored) }, forKey: waitingKey)
    }

    /// Best-effort capability announcement (`PUT /cards`), then what still waits to be told, then the cross-device
    /// state sync (`GET /tasks/states`).
    func sync(client: any GatewayClient, profile: String?, scope: String, onChanged: @escaping @MainActor () -> Void) {
        guard !missingScopes.contains(scope) else { return }
        let query = profile.map { [URLQueryItem(name: "profile", value: $0)] } ?? []
        let needsAnnounce = !announcedScopes.contains(scope)

        Task { [weak self] in
            guard let self else { return }
            if needsAnnounce {
                do {
                    _ = try await client.rest("PUT", ProactiveDeckCards.cardsPath, query: query, body: nil)
                    self.announcedScopes.insert(scope)
                    AppLog.note("proactive", "announced native task deck card support")
                } catch {
                    if Self.isNotFound(error) {
                        self.missingScopes.insert(scope)
                        return
                    }
                }
            }
            await self.sendWaiting(client: client, profile: profile, scope: scope)
            do {
                let limit = URLQueryItem(name: "limit", value: String(ProactiveDeckCards.statesLimit))
                let data = try await client.rest("GET", ProactiveDeckCards.statesPath, query: query + [limit], body: nil)
                let states = ProactiveDeckCards.parseStatesResponse(data)
                if self.mergeRemoteStates(states, scope: scope) {
                    onChanged()
                }
            } catch {
                if Self.isNotFound(error) { self.missingScopes.insert(scope) }
            }
        }
    }

    /// A Start or Hide to tell the plugin: kept until the plugin answers, so one made with no signal goes out later.
    func notifyAction(client: any GatewayClient, profile: String?, scope: String, cardId: String, start: Bool) {
        queue(ProactiveDeckCards.PendingAction(id: cardId, start: start), scope: scope)
        Task { [weak self] in await self?.sendWaiting(client: client, profile: profile, scope: scope) }
    }

    /// `action` waits to be told to the plugin (kept across launches).
    func queue(_ action: ProactiveDeckCards.PendingAction, scope: String) {
        setWaiting(ProactiveDeckCards.queueing(action, onto: waiting(scope: scope)), scope: scope)
    }

    /// Sends what waits, oldest first, one at a time. An action the plugin answered (done, or refused for good: an
    /// unknown card, no plugin) is dropped; one that never got an answer stays for the next try.
    func sendWaiting(client: any GatewayClient, profile: String?, scope: String) async {
        guard !sendingScopes.contains(scope) else { return }
        sendingScopes.insert(scope)
        defer { sendingScopes.remove(scope) }
        let query = profile.map { [URLQueryItem(name: "profile", value: $0)] } ?? []
        while let action = waiting(scope: scope).first {
            let encoded = action.id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? action.id
            let path = "\(ProactiveDeckCards.pluginRoute)/tasks/\(encoded)/\(action.start ? "start" : "hide")"
            do {
                _ = try await client.rest("POST", path, query: query, body: nil)
            } catch {
                guard Self.isRefusedForGood(error) else {
                    AppLog.trace("proactive", "deck \(action.start ? "start" : "hide") not delivered yet; \(waiting(scope: scope).count) waiting")
                    return
                }
            }
            setWaiting(waiting(scope: scope).filter { $0 != action }, scope: scope)
        }
    }

    private static func isNotFound(_ error: Error) -> Bool {
        (error as? HTTPError)?.status == 404
    }

    /// The gateway answered, and asking again would get the same answer (not a sign-in, a timeout or a busy server).
    static func isRefusedForGood(_ error: Error) -> Bool {
        guard let status = (error as? HTTPError)?.status else { return false }
        return (400..<500).contains(status) && ![401, 403, 408, 425, 429].contains(status)
    }
}

extension ChatViewController {
    var proactiveDeckScope: String {
        if let live = session as? LiveChatSession {
            return "\(live.account.id)|\(live.profile)"
        }
        return scope
    }

    var proactiveDeckQueuedTexts: [String] {
        (session as? LiveChatSession)?.queuedMessages.map(\.text).filter {
            $0.hasPrefix(ProactiveDeckCards.markLead)
        } ?? []
    }

    func proactiveDeckMessagesToRebuild() -> [String] {
        let messages = session.messages
        let now = ProactiveDeckStore.shared.rowsInput(messages, queued: proactiveDeckQueuedTexts, scope: proactiveDeckScope)
        guard now != proactiveDecksShown else { return [] }
        proactiveDecksShown = now
        return messages.filter { m in
            m.role == .assistant && m.parts.contains { part in
                guard case .tool(let call) = part else { return false }
                return call.name == ProactiveDeckCards.tool
            }
        }.map(\.id)
    }

    func syncProactiveDeckIfConnected() {
        guard let live = session as? LiveChatSession else { return }
        ProactiveDeckStore.shared.sync(client: live.client, profile: live.profileParam, scope: proactiveDeckScope) { [weak self] in
            self?.rebuildChangedProactiveDecks()
        }
    }

    func rebuildChangedProactiveDecks() {
        for mid in proactiveDeckMessagesToRebuild() { rebuildMessage(mid) }
    }

    // MARK: ChatPromptCellHandling

    func proactiveDeck(_ card: ProactiveDeckRow, start task: ProactiveDeckCards.Task) -> Bool {
        guard composer.viewOnlyReason == nil else {
            rebuildMessage(card.messageId)
            return false
        }
        let scope = proactiveDeckScope
        // Only a card this deck holds, and only once: a second Start for it (a late tap, another device got there
        // first) sends no second message.
        let shown = ProactiveDeckStore.shared.rowsInput(session.messages, queued: proactiveDeckQueuedTexts, scope: scope)
        guard card.deck.tasks.contains(where: { $0.id == task.id }), !shown.startedIds.contains(task.id) else {
            rebuildMessage(card.messageId)
            return false
        }
        // No markStarted or POST /start here: the sent (or queued) message is the start, so deleting it from the
        // queue undoes it, and the plugin records the real start when the turn reaches it.
        AppLog.trace("proactive", "deck card \(AppLog.tag(task.id)) start \(logTag)")
        let payload = ProactiveDeckCards.startMessage(task)
        // Queue behind a running reply rather than steering into it, so rapid-starting multiple cards runs each cleanly.
        (session as? ChatSendQueueing)?.queuesNextSend = true
        sendFromCard(payload, display: task.title, holding: card.rowId)
        rebuildMessage(card.messageId)
        // Accepted only when the message went out or into the queue (a room may refuse it).
        return ProactiveDeckStore.shared.rowsInput(session.messages, queued: proactiveDeckQueuedTexts, scope: scope)
            .startedIds.contains(task.id)
    }

    func proactiveDeck(_ card: ProactiveDeckRow, hide task: ProactiveDeckCards.Task) -> Bool {
        let scope = proactiveDeckScope
        let shown = ProactiveDeckStore.shared.rowsInput(session.messages, queued: proactiveDeckQueuedTexts, scope: scope)
        // A started card stays started (the plugin settles the two the same way): nothing to hide.
        guard card.deck.tasks.contains(where: { $0.id == task.id }), !shown.startedIds.contains(task.id),
              !shown.hiddenIds.contains(task.id) else {
            rebuildMessage(card.messageId)
            return false
        }
        // [deck-undo] Hidden here at once; the plugin hears of it when the Undo window closes.
        let live = session as? LiveChatSession
        ProactiveDeckStore.shared.holdHide(task.id, scope: scope, client: live?.client, profile: live?.profileParam) { [weak self] in
            self?.rebuildChangedProactiveDecks()
        }
        AppLog.trace("proactive", "deck card \(AppLog.tag(task.id)) hide \(logTag)")
        rebuildMessage(card.messageId)
        return true
    }

    /// [deck-undo] "Hidden · Undo": the card comes back, and the plugin never hears of the Hide.
    func proactiveDeckUndoHide(_ card: ProactiveDeckRow) {
        if let id = card.undoId, ProactiveDeckStore.shared.undoHeldHide(id, scope: proactiveDeckScope) {
            AppLog.trace("proactive", "deck card \(AppLog.tag(id)) hide undone \(logTag)")
        }
        rebuildMessage(card.messageId)
    }
}
