import UIKit

// [proactive-deck] Chat screen integration for the swipeable "Tasks I could help with:" deck.
// - Announces native card support (`PUT /api/plugins/hermes-hq-proactive/cards`) once per bot scope.
// - Syncs hidden/started card states across iPhone & Mac (`GET /api/plugins/hermes-hq-proactive/tasks/states`).
// - Start pops the card and sends the structured trigger via `sendFromCard` (queued cleanly when the bot is already
//   working on an earlier card). The message itself marks the card started, here and on the plugin (its
//   `pre_llm_call` records the start), so a queued Start that is deleted never counts.
// - Hide pops the card (no chat clutter) and tells the plugin so it learns at once.
// What you did is kept on this device first, and what the plugin has not confirmed hearing waits and is sent again
// (on the next card, the next time the chat opens): a Hide made with no signal is not lost.
// [proactivity-080]
// - Only the newest deck in the chat can be started; an older deck, or a card the plugin expired, is settled.
// - After a Hide the deck says "Hidden · Fewer like this · Undo" in its intro's place for 5 seconds (under VoiceOver,
//   until the next Hide or the deck leaving the screen), on the newest deck only. Undo takes back a Hide that has not
//   gone out yet on this device alone; one the plugin already heard goes back through `POST /tasks/<id>/unhide`,
//   which only plugin 0.8.0 and later have, and the card returns once the plugin answers (so it can't be started
//   before then). On an older plugin (by its version, or a 404) the pill shows without Undo.
// - An Undo made on another device reaches this one: a card hidden here that the plugin has pending again (listed as
//   pending, or left out of a whole `/tasks/states` list) is back, unless this device still has its Hide to send.
// - An Undo the plugin answers with "expired" (the card's time passed while it was hidden) settles the card.

@MainActor final class ProactiveDeckStore {
    static let shared = ProactiveDeckStore()

    private let defaults: UserDefaults
    private let hiddenKey = "hermes.proactive.deck.hidden.v1"
    private let startedKey = "hermes.proactive.deck.started.v1"
    private let waitingKey = "hermes.proactive.deck.waiting.v1"
    /// [proactivity-080] Cards the plugin expired unanswered.
    private let expiredKey = "hermes.proactive.deck.expired.v1"

    /// Scopes (`accountId|profile`) that already announced `/cards` in this app run.
    private var announcedScopes = Set<String>()
    /// Scopes that returned 404 (plugin not installed) — avoid re-probing repeatedly this run.
    private var missingScopes = Set<String>()
    /// Scopes whose waiting actions are going out now.
    private var sendingScopes = Set<String>()
    /// [proactivity-080] The action being sent right now, per scope (an Undo waits for its Hide to land first).
    private var inFlight: [String: ProactiveDeckCards.PendingAction] = [:]
    /// [proactivity-080] The plugin's version per scope, from its `/status` (this run only).
    private var versionByScope: [String: String] = [:]
    /// [proactivity-080] Scopes whose plugin answered 404 to an Undo: no Undo there again this run.
    private var unhideMissingScopes = Set<String>()

    /// [deck-undo] The newest Hide per bot while its "Hidden · Fewer like this" pill shows. The Hide itself has
    /// already gone to the plugin (or waits to); this is only how long the pill, and its Undo, stay. One timer.
    private struct HideOffer {
        var id: String
        /// Nothing was told to a plugin (a chat that can't reach one, such as the demo): Undo is local.
        var local: Bool
        var timer: Task<Void, Never>
        /// Redraws the deck without the pill.
        var closed: @MainActor () -> Void
    }
    private var hideOffers: [String: HideOffer] = [:]

    private var statesByScope: [String: ProactiveDeckCards.States] = [:]
    /// What the plugin has not confirmed hearing, oldest first.
    private var waitingByScope: [String: [ProactiveDeckCards.PendingAction]] = [:]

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
    /// queue, this device, the plugin's record) is started, never hidden. [proactivity-080] Also the expired cards and
    /// which deck is the newest, so every older deck settles.
    func rowsInput(_ messages: [ChatMessage], queued: [String] = [], scope: String) -> ProactiveDeckRowsInput {
        let kept = statesByScope[scope] ?? ProactiveDeckCards.States()
        let started = ProactiveDeckCards.startedIds(messages, queued: queued).union(kept.started)
        let hidden = Set(kept.hidden).subtracting(started)
        let offer = hideOffers[scope].flatMap { hidden.contains($0.id) ? $0 : nil }
        return ProactiveDeckRowsInput(startedIds: started, hiddenIds: hidden,
                                      expiredIds: Set(kept.expired).subtracting(started).subtracting(hidden),
                                      newestDeck: ProactiveDeckCards.newestDeckRowId(in: messages),
                                      undoId: offer?.id,
                                      canUndo: offer.map { $0.local || canUndoHide(scope: scope) } ?? false)
    }

    func states(scope: String) -> ProactiveDeckCards.States { statesByScope[scope] ?? ProactiveDeckCards.States() }

    /// [proactivity-080] Hidden cards whose Hide this device has handed over: none waiting to be sent or on its way.
    /// Taken just before asking the plugin, so a Hide made or sent while the answer was coming is never read as undone.
    func settledHidden(scope: String) -> Set<String> {
        var busy = Set(waiting(scope: scope).filter { !$0.start }.map(\.id))
        if let sending = inFlight[scope], !sending.start { busy.insert(sending.id) }
        return Set(states(scope: scope).hidden).subtracting(busy)
    }

    /// [proactivity-080] Cards the plugin has pending again after an Undo elsewhere: back in their decks here too.
    /// `ids` are what the plugin says is pending; `settled` is `settledHidden` from before it was asked. Only a plugin
    /// that can take a Hide back (0.8.0) is believed, and a Hide still waiting here keeps its card hidden. True when
    /// something changed.
    @discardableResult func mergeTakenBack(_ ids: Set<String>, settled: Set<String>, scope: String) -> Bool {
        guard ProactiveDeckCards.supportsUnhide(version: versionByScope[scope]) else { return false }
        let back = ids.intersection(settled).intersection(settledHidden(scope: scope))
        guard !back.isEmpty else { return false }
        return change(scope) { states in
            var changed = false
            for id in back.sorted() where states.unhide(id) { changed = true }
            return changed
        }
    }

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
        defaults.set(statesByScope.mapValues(\.expired), forKey: expiredKey)
        return true
    }

    private func setWaiting(_ actions: [ProactiveDeckCards.PendingAction], scope: String) {
        waitingByScope[scope] = actions.isEmpty ? nil : actions
        defaults.set(waitingByScope.mapValues { $0.map(\.stored) }, forKey: waitingKey)
    }

    // MARK: [proactivity-080] Undo of a Hide

    /// The plugin's version for `scope`, as its `/status` said (the chat asks once per run; Favorites tells it too).
    func noteVersion(_ version: String?, scope: String) {
        guard let version = version?.trimmingCharacters(in: .whitespacesAndNewlines), !version.isEmpty else { return }
        versionByScope[scope] = version
    }

    func version(scope: String) -> String? { versionByScope[scope] }

    /// Whether a Hide in `scope` can be undone: the plugin is 0.8.0 or later and has not answered an Undo with 404.
    func canUndoHide(scope: String) -> Bool {
        !unhideMissingScopes.contains(scope) && ProactiveDeckCards.supportsUnhide(version: versionByScope[scope])
    }

    /// [deck-undo] A Hide from the chat's deck: hidden here and told to the plugin at once (it waits when there is no
    /// signal), then "Hidden · Fewer like this" shows for `ProactiveDeckCards.undoSeconds`; `closed` redraws the deck
    /// when it goes. Under VoiceOver focus moves on to the next card, so the pill stays until the next Hide or the deck
    /// leaving the screen instead. Only the newest Hide has the pill. With no client (a chat that can't reach the
    /// plugin, such as the demo) nothing is sent and Undo stays on this device.
    func hide(_ id: String, scope: String, client: (any GatewayClient)?, profile: String?,
              closed: @escaping @MainActor () -> Void) {
        closeHideOffer(scope: scope, redraw: false)
        markHidden(id, scope: scope)
        if let client { notifyAction(client: client, profile: profile, scope: scope, cardId: id, start: false) }
        let timed = !HQAccessibility.voiceOver
        let timer = Task { [weak self] in
            guard timed else { return }
            try? await Task.sleep(for: .seconds(ProactiveDeckCards.undoSeconds))
            guard !Task.isCancelled, let self, self.hideOffers[scope]?.id == id else { return }
            self.closeHideOffer(scope: scope)
        }
        hideOffers[scope] = HideOffer(id: id, local: client == nil, timer: timer, closed: closed)
    }

    /// [deck-undo] The pill goes (its time is up, a newer Hide or an Undo came, or the deck left the screen). With
    /// `redraw`, the deck is drawn again without it on the next turn of the run loop (never inside a table pass).
    func closeHideOffer(scope: String, redraw: Bool = true) {
        guard let offer = hideOffers.removeValue(forKey: scope) else { return }
        offer.timer.cancel()
        if redraw {
            let closed = offer.closed
            Task { closed() }
        }
    }

    /// [deck-undo] Every pill goes: the chat is closing.
    func closeHideOffers() {
        for scope in Array(hideOffers.keys) { closeHideOffer(scope: scope) }
    }

    /// Takes a Hide back (the chat's pill and the Favorites card both come here), calling `onChanged` once. A Hide
    /// that has not gone out yet is simply dropped, so nothing is sent at all, and with no client nothing was ever
    /// sent: the card is back at once. One the plugin has (or is hearing now) stays hidden until the plugin answers
    /// the Undo, so the card can't be started meanwhile: `onChanged(true)` once it is back (pending, or settled as
    /// expired: `states.expired` says which), `onChanged(false)` if the plugin would not take it back (a 404 from an
    /// older plugin, a 409 or no answer).
    func undoHide(_ id: String, client: (any GatewayClient)?, profile: String?, scope: String,
                  onChanged: @escaping @MainActor (_ restored: Bool) -> Void) {
        if hideOffers[scope]?.id == id { closeHideOffer(scope: scope, redraw: false) }
        guard states(scope: scope).hidden.contains(id) else { return onChanged(false) }
        let hide = ProactiveDeckCards.PendingAction(id: id, start: false)
        if waiting(scope: scope).contains(hide), inFlight[scope] != hide {
            setWaiting(waiting(scope: scope).filter { $0 != hide }, scope: scope)
            change(scope) { $0.unhide(id) }
            return onChanged(true)
        }
        guard let client else {
            change(scope) { $0.unhide(id) }
            return onChanged(true)
        }
        // Still hidden here until the plugin answers: a card back on this device before then could be started while
        // the plugin keeps it hidden (409) or has expired it.
        let query = profile.map { [URLQueryItem(name: "profile", value: $0)] } ?? []
        Task { [weak self] in
            // The Hide may still be on its way: the plugin has to hear it before it can take it back.
            var tries = 0
            while self?.inFlight[scope] == hide, tries < 100 {
                try? await Task.sleep(for: .milliseconds(100))
                tries += 1
            }
            guard let self else { return }
            if self.waiting(scope: scope).contains(hide), self.inFlight[scope] != hide {
                // It never got there (no signal): there is nothing to take back, only the Hide to drop.
                self.setWaiting(self.waiting(scope: scope).filter { $0 != hide }, scope: scope)
                self.change(scope) { $0.unhide(id) }
                return onChanged(true)
            }
            do {
                let data = try await client.rest("POST", ProactiveDeckCards.taskPath(id, "unhide"), query: query, body: nil)
                if ProactiveDeckCards.unhiddenStatus(in: data) == .expired {
                    // Its time passed while it was hidden: the plugin took it back as expired, so it is settled
                    // here too (no Start), not offered again.
                    self.change(scope) { states in
                        let unhid = states.unhide(id)
                        return states.expire(id) || unhid
                    }
                } else {
                    // The plugin has it pending again (a state sync that crossed the Undo may already have said so).
                    self.change(scope) { $0.unhide(id) }
                }
                onChanged(true)
            } catch {
                if Self.isNotFound(error) { self.unhideMissingScopes.insert(scope) }
                AppLog.trace("proactive", "deck undo hide not taken back")
                onChanged(false)
            }
        }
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
                // [proactivity-080] Its version decides whether a Hide can be undone (once per run, like the above).
                if self.versionByScope[scope] == nil,
                   let data = try? await client.rest("GET", "\(ProactiveDeckCards.pluginRoute)/status", query: query, body: nil) {
                    self.noteVersion(Self.version(in: data), scope: scope)
                }
            }
            await self.sendWaiting(client: client, profile: profile, scope: scope)
            // [proactivity-080] What this device had fully told the plugin before asking: only those can have been
            // taken back on another device.
            let settled = self.settledHidden(scope: scope)
            do {
                let limit = URLQueryItem(name: "limit", value: String(ProactiveDeckCards.statesLimit))
                let data = try await client.rest("GET", ProactiveDeckCards.statesPath, query: query + [limit], body: nil)
                guard let answer = ProactiveDeckCards.parseStates(data) else { return }
                let merged = self.mergeRemoteStates(answer.states, scope: scope)
                let back = ProactiveDeckCards.takenBack(answer.states, complete: answer.complete, settledHidden: settled)
                let restored = self.mergeTakenBack(back, settled: settled, scope: scope)
                if merged || restored {
                    onChanged()
                }
            } catch {
                if Self.isNotFound(error) { self.missingScopes.insert(scope) }
            }
        }
    }

    /// [proactivity-080] `version` from a `/status` answer.
    nonisolated static func version(in data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return root["version"] as? String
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
        defer { sendingScopes.remove(scope); inFlight[scope] = nil }
        let query = profile.map { [URLQueryItem(name: "profile", value: $0)] } ?? []
        while let action = waiting(scope: scope).first {
            let path = ProactiveDeckCards.taskPath(action.id, action.start ? "start" : "hide")
            inFlight[scope] = action
            do {
                _ = try await client.rest("POST", path, query: query, body: nil)
            } catch {
                guard Self.isRefusedForGood(error) else {
                    AppLog.trace("proactive", "deck \(action.start ? "start" : "hide") not delivered yet; \(waiting(scope: scope).count) waiting")
                    return
                }
            }
            inFlight[scope] = nil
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
        let decks = messages.filter { m in
            m.role == .assistant && m.parts.contains { part in
                guard case .tool(let call) = part else { return false }
                return call.name == ProactiveDeckCards.tool
            }
        }.map(\.id)
        return ProactiveDeckRowsInput.redraw(decks, now: now, shown: &proactiveDecksShown)
    }

    func syncProactiveDeckIfConnected() {
        guard let live = session as? LiveChatSession else { return }
        ProactiveDeckStore.shared.sync(client: live.client, profile: live.profileParam, scope: proactiveDeckScope) { [weak self] in
            self?.rebuildProactiveDecks()
        }
    }

    /// Every deck in the chat drawn again when what they show has changed. [proactivity-080] `also` is drawn again
    /// either way (once). Every redraw goes through here, so `proactiveDecksShown` always matches what is on screen:
    /// a Hide drawn without recording it left the old state recorded, and the Undo that put that state back then
    /// looked like no change, so the card stayed drawn as hidden.
    func rebuildProactiveDecks(also messageId: String? = nil) {
        let changed = proactiveDeckMessagesToRebuild()
        for mid in changed + ProactiveDeckRowsInput.also(messageId, after: changed) { rebuildMessage(mid) }
    }

    // MARK: ChatPromptCellHandling

    func proactiveDeck(_ card: ProactiveDeckRow, start task: ProactiveDeckCards.Task) -> Bool {
        guard composer.viewOnlyReason == nil else {
            rebuildProactiveDecks(also: card.messageId)
            return false
        }
        let scope = proactiveDeckScope
        // Only a card this deck holds, and only once: a second Start for it (a late tap, another device got there
        // first) sends no second message. [proactivity-080] Never a card from an older deck, or one that expired.
        let shown = ProactiveDeckStore.shared.rowsInput(session.messages, queued: proactiveDeckQueuedTexts, scope: scope)
        guard card.deck.tasks.contains(where: { $0.id == task.id }), !shown.startedIds.contains(task.id),
              !shown.expiredIds.contains(task.id), shown.newestDeck == nil || shown.newestDeck == card.rowId else {
            rebuildProactiveDecks(also: card.messageId)
            return false
        }
        // No markStarted or POST /start here: the sent (or queued) message is the start, so deleting it from the
        // queue undoes it, and the plugin records the real start when the turn reaches it.
        AppLog.trace("proactive", "deck card \(AppLog.tag(task.id)) start \(logTag)")
        let payload = ProactiveDeckCards.startMessage(task)
        // Queue behind a running reply rather than steering into it, so rapid-starting multiple cards runs each cleanly.
        (session as? ChatSendQueueing)?.queuesNextSend = true
        sendFromCard(payload, display: task.title, holding: card.rowId)
        rebuildProactiveDecks(also: card.messageId)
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
            rebuildProactiveDecks(also: card.messageId)
            return false
        }
        // [deck-undo] Hidden here and told to the plugin at once; "Hidden · Fewer like this" (with Undo when the
        // plugin can take it back) stands in the intro's place for a few seconds.
        let live = session as? LiveChatSession
        ProactiveDeckStore.shared.hide(task.id, scope: scope, client: live?.client, profile: live?.profileParam) { [weak self] in
            self?.rebuildProactiveDecks()
        }
        AppLog.trace("proactive", "deck card \(AppLog.tag(task.id)) hide \(logTag)")
        rebuildProactiveDecks(also: card.messageId)
        return true
    }

    /// [proactivity-080] Undo on the deck's pill: the card is back in its deck once the Undo is through (at once when
    /// the Hide had not gone out); if the plugin would not take it back, it stays hidden and the chat says so.
    func proactiveDeckUndoHide(_ card: ProactiveDeckRow) {
        guard let id = card.undoId, card.canUndo else {
            rebuildProactiveDecks(also: card.messageId)
            return
        }
        let live = session as? LiveChatSession
        Haptics.play(.selection)
        AppLog.trace("proactive", "deck card \(AppLog.tag(id)) undo hide \(logTag)")
        ProactiveDeckStore.shared.undoHide(id, client: live?.client, profile: live?.profileParam, scope: proactiveDeckScope) { [weak self] restored in
            guard let self else { return }
            self.rebuildProactiveDecks(also: card.messageId)
            if !restored {
                HQToast.show(ProactivityBeta.undoFailedWords, in: self, identifier: "proactive.deck.hidden")
            }
        }
        // The pill goes now, even while the plugin is still answering (no-op when the card is already back).
        rebuildProactiveDecks()
    }

    // MARK: [proactivity-080] Opening the chat at its newest deck

    /// Scrolls to the newest deck when it is not already on screen. False while the chat has no deck yet (its
    /// history may still be loading).
    @discardableResult func revealNewestProactiveDeck() -> Bool {
        guard let newest = ProactiveDeckCards.newestDeckRowId(in: session.messages),
              let index = rows.firstIndex(where: { $0.id == newest }) else { return false }
        let path = IndexPath(row: index, section: 0)
        if let cell = tableView.cellForRow(at: path) {
            let rect = view.convert(cell.bounds, from: cell)
            if rect.minY >= view.safeAreaInsets.top && rect.maxY <= composer.frame.minY { return true }
        }
        tableView.scrollToRow(at: path, at: .middle, animated: !HQMotion.reduced)
        return true
    }
}
