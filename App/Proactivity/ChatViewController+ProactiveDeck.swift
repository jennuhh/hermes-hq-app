import UIKit

// [proactive-deck] Chat screen integration for the swipeable "Tasks I could help with:" deck.
// - Announces native card support (`PUT /api/plugins/hermes-hq-proactive/cards`) once per bot scope.
// - Syncs hidden/started card states across iPhone & Mac (`GET /api/plugins/hermes-hq-proactive/tasks/states`).
// - Start pops the card, tells the plugin, and sends the structured trigger via `sendFromCard` (queued cleanly when
//   the bot is already working on an earlier card).
// - Hide silently pops the card (no chat clutter) and tells the plugin so it learns at once.
// What you did is kept on this device first, and what the plugin has not confirmed hearing waits and is sent again
// (on the next card, the next time the chat opens): a Hide made with no signal is not lost.

@MainActor final class ProactiveDeckStore {
    static let shared = ProactiveDeckStore()

    private let defaults: UserDefaults
    private let hiddenKey = "hermes.proactive.deck.hidden.v1"
    private let startedKey = "hermes.proactive.deck.started.v1"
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let hidden = (defaults.dictionary(forKey: hiddenKey) as? [String: [String]]) ?? [:]
        let started = (defaults.dictionary(forKey: startedKey) as? [String: [String]]) ?? [:]
        for scope in Set(hidden.keys).union(started.keys) {
            statesByScope[scope] = ProactiveDeckCards.States(started: started[scope] ?? [], hidden: hidden[scope] ?? [])
        }
        let waiting = (defaults.dictionary(forKey: waitingKey) as? [String: [String]]) ?? [:]
        waitingByScope = waiting.mapValues { $0.compactMap(ProactiveDeckCards.PendingAction.init(stored:)) }.filter { !$0.value.isEmpty }
    }

    /// The started and hidden cards the rows are drawn with. A card started anywhere (this chat's messages, the
    /// queue, this device, the plugin's record) is started, never hidden.
    func rowsInput(_ messages: [ChatMessage], queued: [String] = [], scope: String) -> ProactiveDeckRowsInput {
        let kept = statesByScope[scope] ?? ProactiveDeckCards.States()
        let started = ProactiveDeckCards.startedIds(messages, queued: queued).union(kept.started)
        return ProactiveDeckRowsInput(startedIds: started, hiddenIds: Set(kept.hidden).subtracting(started))
    }

    func states(scope: String) -> ProactiveDeckCards.States { statesByScope[scope] ?? ProactiveDeckCards.States() }

    func waiting(scope: String) -> [ProactiveDeckCards.PendingAction] { waitingByScope[scope] ?? [] }

    func markStarted(_ id: String, scope: String) {
        change(scope) { $0.start(id) }
    }

    func markHidden(_ id: String, scope: String) {
        change(scope) { $0.hide(id) }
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
            guard let self else { return }
            let touched = self.proactiveDeckMessagesToRebuild()
            for mid in touched { self.rebuildMessage(mid) }
        }
    }

    // MARK: ChatPromptCellHandling

    func proactiveDeck(_ card: ProactiveDeckRow, start task: ProactiveDeckCards.Task) {
        guard composer.viewOnlyReason == nil else {
            rebuildMessage(card.messageId)
            return
        }
        let scope = proactiveDeckScope
        // Only a card this deck holds, and only once: a second Start for it (a late tap, another device got there
        // first) sends no second message.
        let shown = ProactiveDeckStore.shared.rowsInput(session.messages, queued: proactiveDeckQueuedTexts, scope: scope)
        guard card.deck.tasks.contains(where: { $0.id == task.id }), !shown.startedIds.contains(task.id) else {
            rebuildMessage(card.messageId)
            return
        }
        ProactiveDeckStore.shared.markStarted(task.id, scope: scope)
        if let live = session as? LiveChatSession {
            ProactiveDeckStore.shared.notifyAction(client: live.client, profile: live.profileParam, scope: scope, cardId: task.id, start: true)
        }
        AppLog.trace("proactive", "deck card \(AppLog.tag(task.id)) start \(logTag)")
        let payload = ProactiveDeckCards.startMessage(task)
        // Queue behind a running reply rather than steering into it, so rapid-starting multiple cards runs each cleanly.
        (session as? ChatSendQueueing)?.queuesNextSend = true
        sendFromCard(payload, display: task.title)
        rebuildMessage(card.messageId)
    }

    func proactiveDeck(_ card: ProactiveDeckRow, hide task: ProactiveDeckCards.Task) {
        let scope = proactiveDeckScope
        let shown = ProactiveDeckStore.shared.rowsInput(session.messages, queued: proactiveDeckQueuedTexts, scope: scope)
        // A started card stays started (the plugin settles the two the same way): nothing to hide.
        guard card.deck.tasks.contains(where: { $0.id == task.id }), !shown.startedIds.contains(task.id),
              !shown.hiddenIds.contains(task.id) else {
            rebuildMessage(card.messageId)
            return
        }
        ProactiveDeckStore.shared.markHidden(task.id, scope: scope)
        if let live = session as? LiveChatSession {
            ProactiveDeckStore.shared.notifyAction(client: live.client, profile: live.profileParam, scope: scope, cardId: task.id, start: false)
        }
        AppLog.trace("proactive", "deck card \(AppLog.tag(task.id)) hide \(logTag)")
        rebuildMessage(card.messageId)
    }
}
