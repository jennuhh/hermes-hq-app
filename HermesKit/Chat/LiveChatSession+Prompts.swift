// The live chat's server requests (spec 1x §3.6): `ChatPrompting` through the account's `ServerRequestCenter`, filtered
// to this chat's runtime id. The hooks in LiveChatSession.swift are marked [questions]: `promptLink` (stored),
// `bindRuntime` → `promptRuntimeBound()`, `computeStatus` → `promptStatusText`, start/stopObserving → `promptsObserving`.

import Foundation

extension LiveChatSession: ChatPrompting {
    /// Ties this chat to the account's centre (AppModel.wire). Idempotent.
    func attachPrompts(_ center: ServerRequestCenter) {
        guard promptLink == nil else { return }
        let link = PromptChatLink(center: center)
        // Only while the stopped turn is still unwinding (Stop sent, its terminal frame not seen yet): `interrupted`
        // stays set until this phone's next send, and a later turn another client, cron or a chained goal started in
        // this session must still get its cards (§2.3 "already Stopped").
        link.interruptedProbe = { [weak self] in
            guard let self else { return false }
            return self.turn.interrupted && self.turn.stopTerminalPending
        }
        link.onChange = { [weak self] in self?.promptsChangedForChat() }
        link.onTimedOut = { [weak self] in self?.appendApprovalTimedOutNotice() }
        // A login saved after the bot stopped waiting for it: the bot reads its vault only while a turn runs, so the
        // chat says so (a running reply takes it as a steer, an idle chat starts a turn).
        link.onLoginSavedLate = { [weak self] site in self?.send(LateLogin.message(site: site)) }
        let client = self.client
        link.onDetachActivity = { token in
            (client as? ClientActivityReporting)?.setVisibleActivitySession(nil, token: token)
        }
        promptLink = link
        if let rid = runtimeSessionId { promptRuntimeBound(rid) }
        link.isObserving = observing
        if observing { reportClientActivity(active: true, runtime: runtimeSessionId) }
    }

    /// Called from `bindRuntime` (rule 8 lives in the centre).
    func promptRuntimeBound(_ runtime: String) {
        guard let link = promptLink, !link.covers(runtime) else { return }
        link.bind(runtime: runtime, profile: profile, profileParam: profileParam, storedId: storedSessionId ?? resolvedStoredId)
        if observing {
            link.center?.replayApprovals(runtime)
            reportClientActivity(active: true, runtime: runtime)
        }
    }

    /// Header words while a request waits (§3.6), after the link states and before "Working…". [waiting-cards] Not a
    /// card that waits on you: it is on screen right under the header, so only the Bots row and Needs You say it.
    var promptStatusText: String? { promptLink?.prompts.needsInput?.statusText }

    /// [waiting-cards] Reads whether the newest reply holds a card that waits on you and tells the centre when that
    /// changed (the Bots row and Needs You show it once the chat is left). Nothing waits while a turn runs: an answer
    /// just sent, or the bot still at work. Cheap when nothing changed (keyed on the newest message's revision).
    func refreshWaitingCard() {
        guard let link = promptLink, let runtime = runtimeSessionId else { return }
        let busy = turn.busy || externalWork != nil
        let key = busy ? "busy|\(runtime)" : "\(runtime)|\(messages.count)|\(messages.last?.id ?? "")|\(messages.last?.revision ?? 0)"
        guard key != link.waitingCardKey else { return }
        link.waitingCardKey = key
        let detail = busy ? nil : WaitingCards.detail(in: messages)
        guard detail != link.waitingCard else { return }
        link.waitingCard = detail
        // After this frame's delivery: the centre's fan-out reaches the chat screen, which must not rebuild mid-delivery.
        DispatchQueue.main.async { [weak center = link.center] in
            MainActor.assumeIsolated { center?.noteWaitingCard(session: runtime, detail: detail) }
        }
    }

    /// `replay` false: a reconnect is about to confirm the runtime and replays the approvals itself (`approvalsConfirmed`).
    func promptsObserving(_ on: Bool, replay: Bool = true) {
        promptLink?.isObserving = on
        reportClientActivity(active: on, runtime: runtimeSessionId)
        if on { if replay { promptsCameOnScreen() } else { probeOpenPrompts() } }
    }

    /// [v0.23.4] Registers or clears this chat's visible session in the connection-wide `client.activity` aggregator.
    func reportClientActivity(active: Bool, runtime: String?) {
        guard let reporter = client as? ClientActivityReporting, let token = promptLink?.activityToken else { return }
        let session = active ? (runtime ?? storedSessionId) : nil
        reporter.setVisibleActivitySession(session, token: token)
    }

    /// A reconnect's `session.activate` answered for this runtime (or its `session.resume` bound the one the link already
    /// had, which `promptRuntimeBound` skips): the chat on screen reads the approval queue now.
    func approvalsConfirmed(_ runtime: String) {
        guard observing else { return }
        promptLink?.center?.replayApprovals(runtime)
    }

    private func promptsChangedForChat() {
        changes.markState()
        scheduleFlush()
        promptLink?.screenOnChange?()
    }

    /// `request.cancel {reason: timeout}` for one of this chat's approvals: a local notice, never cached (§4.2). It is
    /// the one record of that card (no receipt line repeats it), and names whom to ask as the card did.
    func appendApprovalTimedOutNotice() {
        localCounter += 1
        let id = "local-notice-approval-\(localCounter)"
        let text = Self.approvalTimedOutNotice(botName: botName)
        appendMessage(ChatMessage(id: id, role: .system, parts: [.text(text)], timestamp: Date(), rowId: nil))
        var meta = MessageMeta()
        meta.systemNotice = true
        meta.serverRowSpan = 0
        metaById[id] = meta
        scheduleFlush()
    }

    /// "Approval timed out — the command was not run. Ask otto to try again."
    nonisolated static func approvalTimedOutNotice(botName: String?) -> String {
        let who = botName?.trimmingCharacters(in: .whitespacesAndNewlines)
        return "Approval timed out — the command was not run. Ask \(who?.isEmpty == false ? who! : "the bot") to try again."
    }

    // MARK: ChatPrompting

    var prompts: ChatPrompts {
        var out = promptLink?.prompts ?? ChatPrompts()
        // [clarify-context] A gateway-forwarded card has the call's context in front of its question; the context is
        // its own bubble above the card, so the card keeps just the question.
        guard out.clarify != nil || !out.clarifies.isEmpty, let context = ClarifyContext.running(in: messages) else { return out }
        out.clarify = out.clarify.map { ClarifyContext.strip($0, context: context) }
        out.clarifies = out.clarifies.map { ClarifyContext.strip($0, context: context) }
        return out
    }

    var onPromptsChange: (() -> Void)? {
        get { promptLink?.screenOnChange }
        set { promptLink?.screenOnChange = newValue }
    }

    func answerApproval(_ id: String, _ choice: ApprovalChoice) async throws {
        try await promptLink?.center?.answerApproval(id, choice, reason: nil)
    }

    func answerApproval(_ id: String, _ choice: ApprovalChoice, reason: String?) async throws {
        try await promptLink?.center?.answerApproval(id, choice, reason: reason)
    }

    func answerApproval(_ id: String, _ choice: ApprovalChoice, reason: String?, expectedDigest: String?) async throws {
        try await promptLink?.center?.answerApproval(id, choice, reason: reason, expectedDigest: expectedDigest)
    }

    func approvalDisplayed(_ id: String) {
        promptLink?.center?.markApprovalDisplayed(id)
    }

    func dismissExpiredApproval(_ id: String) { promptLink?.center?.dismissExpiredApproval(id) }

    func approvalTimeout(fresh: Bool) async -> TimeInterval {
        await promptLink?.center?.approvalTimeout(profile: profileParam, fresh: fresh) ?? ApprovalExpiry.defaultTimeout
    }

    func clarifyDraft(_ requestId: String) -> ClarifyDraft? { promptLink?.center?.draft(requestId) }

    func saveClarifyDraft(_ requestId: String, _ draft: ClarifyDraft) { promptLink?.center?.saveDraft(requestId, draft) }

    func sendClarify(_ requestId: String, answers: [(qid: String, answer: String?)]) async throws {
        try await promptLink?.center?.sendClarify(requestId, answers: answers)
    }

    func skipClarify(_ requestId: String) async throws { try await promptLink?.center?.skipClarify(requestId) }

    func answerValue(_ requestId: String, _ value: String) async throws {
        try await promptLink?.center?.answerValue(requestId, value)
    }

    func reconnectNow() { client.reconnectNow() }

    /// The chat came on screen (or back to the foreground with it open): probe what is still open, replay approvals.
    func promptsCameOnScreen() {
        guard let center = promptLink?.center, let rid = runtimeSessionId else { return }
        probeOpenPrompts()
        center.replayApprovals(rid)
    }

    /// Probes what is still open (without the approvals replay).
    private func probeOpenPrompts() {
        guard let center = promptLink?.center, let rid = runtimeSessionId else { return }
        let prompts = center.prompts(for: [rid])
        if prompts.clarify != nil || !prompts.values.isEmpty || prompts.approvals.contains(where: { $0.id.hasPrefix("srq-") }) {
            center.probeSoon(rid)
        }
    }
}
