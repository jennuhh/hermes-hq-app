// [m9/composer] What the composer stream adds to a chat with a queue (docs/spec/3x-composer.md §1, §16). The chat
// screen checks for it the way it checks `ChatQueueing`; the live session adopts it.

import Foundation

/// ⌘Return while a reply runs: the next send waits in the queue instead of going into the reply.
protocol ChatSendQueueing: AnyObject {
    var queuesNextSend: Bool { get set }
}

protocol ChatQueueResuming: AnyObject {
    /// "Resume" on a paused queue: it drains again, now when the chat is idle, after the reply when one is running.
    func resumeQueue()
    /// A hardware Return in the empty field while idle: the head row goes out now. Nothing while the queue is paused
    /// (that needs Resume), a reply runs or nothing waits. Returns whether a message went out.
    @discardableResult func sendNextQueued() -> Bool
}

extension LiveChatSession: ChatSendQueueing {}

extension LiveChatSession: ChatQueueResuming {
    func resumeQueue() {
        if serverQueueHeld { resumeServerQueue(); return }
        guard isQueueParked, !queuedMessages.isEmpty else { return }
        unparkQueue()
        changes.markState()
        scheduleFlush()
        // Idle: the head goes now. A reply running: the turn's end drains it, as any unparked queue.
        if !turn.busy { drainQueueHead() }
    }

    @discardableResult
    func sendNextQueued() -> Bool {
        guard EmptyReturn.decide(running: turn.busy, waiting: queuedMessages.count, paused: isQueueParked || serverQueueHeld,
                                 canAct: isLive && prompts.isEmpty) == .sendNext else { return false }
        drainQueueHead()
        scheduleFlush()
        return true
    }
}

// MARK: L463 · Send Now steers a queued message into the running reply (spec §15.3, §15.4)

nonisolated enum SteerRule {
    /// `^\/[^\s/]*(?:\s|$)`: a slash command.
    static func isSlashCommand(_ text: String) -> Bool {
        text.range(of: #"^\/[^\s/]*(?:\s|$)"#, options: .regularExpression) != nil
    }

    /// Steerable: visible text, nothing attached, not a memo, not a slash command, not a Voice Chat record.
    static func steerable(_ m: QueuedMessage) -> Bool {
        let t = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !m.hidden && !t.isEmpty && m.attachments.isEmpty && m.memo == nil
            && !isSlashCommand(t) && !VoiceChatRecord.isRecord(t)
    }

    static let summarizingNotice = "The bot is summarizing. This joins the reply at its next step."
    static let failedNotice = "Couldn’t add this to the running reply. It’ll send after this reply."
}

extension LiveChatSession {
    var isReplyRunning: Bool { turn.busy }

    func canSteer(_ id: String) -> Bool {
        if isServerQueueItem(id) { return canSteerServerQueued(id) }
        guard turn.busy, !turn.interrupted, !turn.stopTerminalPending, !turn.submitHeld, prompts.isEmpty,
              turn.waitingForOwner == nil, turn.preparingSendId == nil, !serverQueueHeld, !redirectUnsupported,
              steeringIds.isEmpty, id != submittingQueueId, id != queueEditingId,
              let item = queuedMessages.first(where: { $0.id == id }) else { return false }
        return SteerRule.steerable(item)
    }

    /// Only a definite refusal leaves the row available for automatic delivery.
    func steerQueued(_ id: String) async -> Bool {
        if isServerQueueItem(id) { return await steerServerQueued(id) }
        guard canSteer(id), let item = queuedMessages.first(where: { $0.id == id }) else {
            if !turn.busy, !turn.interrupted, !turn.stopTerminalPending, !serverQueueHeld, !isQueueParked,
               prompts.isEmpty, id != submittingQueueId, id != queueEditingId { sendQueuedNow(id) }
            return false
        }
        steeringIds.insert(id)
        changes.markState()   // the row's "Sending…" caption
        defer {
            steeringIds.remove(id)
            changes.markState()
            scheduleFlush()
            if !turn.busy { scheduleQueueDrain(after: .zero) }
        }
        let steer = beginSteer(shown: item.display ?? item.text)
        let outcome = await finishSteer(steer, text: item.text)
        switch outcome {
        case .redirected, .nextTurn, .unconfirmed:
            if let index = queuedMessages.firstIndex(where: { $0.id == id }) { queuedMessages.remove(at: index) }
            if queuedMessages.isEmpty, !serverQueueHeld { unparkQueue() }
            return outcome != .unconfirmed
        case .failed:
            if !isQueueParked, turn.busy { onNotice?(SteerRule.failedNotice) }
            return false
        }
    }
}

// MARK: Typing while a reply runs adds to it (desktop parity, owner 2026-10-28)

/// The desktop app sends plain text typed while a reply runs straight into that reply (`session.redirect`, its
/// "stop-and-correct": the bubble lands under what the bot already said and the bot carries on with it in mind). Photos
/// and files, slash commands, a skill or titled request, an open approval / password / question, a Stop still
/// unwinding, and a send still waiting on another process all keep to the queue, as on the desktop
/// (`V/app/chat/composer/hooks/use-composer-submit.ts:280-307`). A confirmed refusal joins the queue.
/// An uncertain correction stays in the transcript with a Check action.
nonisolated enum ReplySteerOutcome: Equatable, Sendable {
    /// Part of the running reply now.
    case redirected
    /// The redirect gateway holds it for the next turn (the turn was still being built).
    case nextTurn
    /// The gateway may have taken it. Leave one checkable bubble and never send a second copy.
    case unconfirmed
    /// Definitely not taken. The caller can safely queue or submit the message.
    case failed
}

/// What `beginSteer` set up: the pending bubble, and the live reply it sealed (put back if the steer isn't taken).
struct SteerHandle {
    let localId: String
    let auto: Bool
    let inlineQueueId: String?
    let sealedStreamId: String?
    let sealedWasStreaming: Bool
    let turnStartedAt: Date?
    let stopEpoch: Int
    let admissionId: String?
    let generation: Int?
}

extension LiveChatSession {
    func isConversationText(_ text: String, display: String?, attachments: [DraftAttachment]) -> Bool {
        let trimmed = ChatText.trimmed(text)
        return !client.account.isOpenClaw && display == nil && attachments.isEmpty && !trimmed.isEmpty
            && !SteerRule.isSlashCommand(trimmed) && !CardWire.isAnswer(text) && !VoiceChatRecord.isRecord(text)
    }

    /// A message typed now goes into the running reply instead of waiting behind it.
    func steersTyped(_ text: String, display: String?, attachments: [DraftAttachment]) -> Bool {
        let trimmed = ChatText.trimmed(text)
        return turn.busy && !turn.interrupted && !turn.stopTerminalPending && !turn.submitHeld
            && turn.waitingForOwner == nil && turn.preparingSendId == nil
            && !serverQueueHeld && !redirectUnsupported && display == nil && attachments.isEmpty
            && !trimmed.isEmpty && !SteerRule.isSlashCommand(trimmed) && prompts.isEmpty
    }

    /// Keep the chat and its queue alive across navigation, including while waiting behind another correction.
    func steerTask(_ send: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        typedSteerCount += 1
        return Task {
            defer {
                self.typedSteerCount -= 1
                self.scheduleFlush()
            }
            await send()
        }
    }

    /// Show the bubble immediately. Deliver corrections in typing order, even if the first response is slow.
    func steerTyped(_ text: String, auto: Bool = false) {
        let queuedId = isConversationText(text, display: nil, attachments: []) ? nextQueuedId(inline: true, auto: auto) : nil
        let steer = beginSteer(shown: text, queuedId: queuedId, auto: auto)
        let previous = typedSteerChain
        typedSteerChain = steerTask {
            await previous?.value
            guard await self.finishSteer(steer, text: text) == .failed else { return }
            self.queueRefusedSteer(steer, text: text)
        }
    }

    func queueRefusedSteer(_ steer: SteerHandle, text: String, memo: MemoFile? = nil) {
        let protectReport = steer.auto && turn.reportingHelper
        let id = steer.inlineQueueId ?? nextQueuedId(inline: protectReport, auto: protectReport)
        let item = QueuedMessage(id: id, text: text, memo: memo)
        if stopEpoch != steer.stopEpoch {
            // Stop overtook this correction. Nothing behind the stopped turn is allowed to start on its own.
            queuedMessages.append(item)
            parkQueue()
            changes.markState()
            scheduleFlush()
        } else {
            enqueueAfterFailedSteer(item)
        }
    }

    /// Seals the live reply where it stands and adds the pending bubble under it, so whatever the bot says after the
    /// correction lands below it (the desktop's `appendMidTurnUserMessage`). A tool still running in the sealed bubble
    /// finishes there (`toolOwner` finds it by id).
    func beginSteer(shown: String, voiceDelegated: Bool = false, queuedId: String? = nil, auto: Bool = false) -> SteerHandle {
        flushDeltas()
        if !voiceDelegated && liveVoiceTurnActive {
            // A typed steer into a running live-voice turn makes the whole turn visible so the typed question and its
            // answer stay paired in chat.
            liveVoiceTurnActive = false
            unhideRunningLiveVoiceTurn()
        }
        let sealed = turn.streamId.flatMap { indexById[$0] != nil ? $0 : nil }
        let wasStreaming = sealed.flatMap { indexById[$0] }.map { messages[$0].isStreaming } ?? false
        if let sealed { updateMessage(sealed) { $0.isStreaming = false } }
        turn.streamId = nil
        turn.openPart = nil
        localCounter += 1
        let localId = "local-user-" + (queuedId ?? "\(localCounter)-\(UInt32.random(in: 0...UInt32.max))")
        var bubble = ChatMessage(id: localId, role: .user, parts: [.text(shown)], timestamp: Date(), rowId: nil)
        bubble.isPending = true
        appendMessage(bubble)
        turn.correctionIds.insert(localId)
        AppLog.trace("send", "steer \(AppLog.tag(localId)) on \(logIds): bubble under \(sealed.map { "sealed live row \(AppLog.tag($0))" } ?? "the reply (no live row)")")
        changes.markState()
        scheduleFlush()
        return SteerHandle(localId: localId, auto: auto, inlineQueueId: queuedId, sealedStreamId: sealed, sealedWasStreaming: wasStreaming,
                           turnStartedAt: turn.turnStartedAt, stopEpoch: stopEpoch, admissionId: activeAdmissionId,
                           generation: activeExecutionGeneration)
    }

    /// A delayed send (including a staged memo) must never correct the reply that replaced its target.
    func sameSteerTurn(_ steer: SteerHandle) -> Bool {
        stopEpoch == steer.stopEpoch && turn.turnStartedAt == steer.turnStartedAt
            && (steer.admissionId == nil || steer.admissionId == activeAdmissionId)
            && (steer.generation == nil || steer.generation == activeExecutionGeneration)
    }

    private func canDeliverSteer(_ steer: SteerHandle) -> Bool {
        // A resume during upload may be the first time we learn this is a helper's report.
        !(steer.auto && turn.reportingHelper) && sameSteerTurn(steer) && turn.correctionIds.contains(steer.localId)
            && !turn.interrupted && !turn.stopTerminalPending && !turn.submitHeld
            && !chatGone && !serverQueueHeld && prompts.isEmpty
    }

    /// A redirect has no submission ID. Once the call might have reached the agent, the only safe
    /// recovery is to check the transcript. A confirmed pre-send failure can still be queued.
    private func sendSteer(_ steer: SteerHandle, text: String) async -> ReplySteerOutcome {
        for attempt in 0..<2 {
            guard canDeliverSteer(steer), !redirectUnsupported else { return .failed }
            if runtimeSessionId == nil { _ = try? await resumeNow() }
            guard let rid = runtimeSessionId, canDeliverSteer(steer) else { return .failed }
            let authority = ModelMutation.isAuthority(client)
            // An earlier typed correction may have fallen back while this one waited on
            // typedSteerChain. Don't let the second jump ahead of it into the running reply.
            if authority, steer.inlineQueueId != nil, !inlineFollowUps.isEmpty { return .failed }
            var params: [String: JSONValue] = ["session_id": .string(rid), "text": .string(text)]
            if let profileParam { params["profile"] = .string(profileParam) }
            // The network actor may already have received a newer turn than the one visible when
            // the user sent this. Preserve the original generation through AuthorityWire.
            if authority, let generation = steer.generation { params["execution_generation"] = .number(Double(generation)) }
            var fallback = false
            do {
                let result = try await client.call("session.redirect", .object(params), timeout: .seconds(20))
                let status = result["status"]?.string
                AppLog.trace("send", "steer \(AppLog.tag(steer.localId)) on \(logIds): \(status ?? "no status")")
                if status == "redirected" || result["voice_stopped"]?.bool == true { return .redirected }
                if status == "queued" { return .nextTurn }
                if authority {
                    // "Rejected" can also be a lost ACK. Try the non-interrupting path only
                    // after a definite refusal, for the very same execution we targeted.
                    guard result["delivered"]?.bool == false else { return .unconfirmed }
                    guard steer.inlineQueueId != nil, let generation = steer.generation, generation > 0 else { return .failed }
                    if let reported = result["execution_generation"], reported.int != generation { return .failed }
                } else {
                    // An older sidecar can reject a redirect during compression.
                    if result["delivered"]?.bool == false { return .failed }
                    if result["delivered"]?.bool == true { return .unconfirmed }
                }
                guard status == "rejected", turn.busy, canDeliverSteer(steer), !steerUnsupported,
                      runtimeSessionId == rid, ModelMutation.isAuthority(client) == authority else { return .failed }
                fallback = true
                let response = try await client.call("session.steer", .object(params), timeout: .seconds(20))
                if response["status"]?.string == "queued" || response["status"]?.string == "redirected" {
                    if !authority, canDeliverSteer(steer) { onNotice?(SteerRule.summarizingNotice) }
                    return .redirected
                }
                if authority, response["delivered"]?.bool != false { return .unconfirmed }
                return response["delivered"]?.bool == true ? .unconfirmed : .failed
            } catch let error as RPCError {
                if error.isTimeout || error.isConnectionLost || Self.isOwnerUnconfirmed(error) { return .unconfirmed }
                if authority, error.code == -32603 || error.code >= 5000 || error.data?["reason"]?.string == "runtime_draining" {
                    return .unconfirmed
                }
                if error.code == 4010 || error.code == -32601 {
                    if fallback { steerUnsupported = true } else { redirectUnsupported = true }
                }
                // Only the sidecar's stale runtime needs a rebind. Authority 4001 includes
                // stale_generation, which must never be retried against the next execution.
                guard error.code == 4001, !authority, !fallback, attempt == 0, canDeliverSteer(steer),
                      runtimeSessionId == rid else { return .failed }
                runtimeSessionId = nil
            } catch {
                return .unconfirmed
            }
        }
        return .failed
    }

    func finishSteer(_ steer: SteerHandle, text: String) async -> ReplySteerOutcome {
        let outcome = await sendSteer(steer, text: text)
        return applySteerOutcome(outcome, to: steer)
    }

    func applySteerOutcome(_ outcome: ReplySteerOutcome, to steer: SteerHandle) -> ReplySteerOutcome {
        let id = steer.localId
        // History can confirm the message while the RPC is still in flight.
        if let index = indexById[id], messages[index].rowId != nil {
            updateMessage(id) { $0.isPending = false }
            scheduleFlush()
            return .redirected
        }
        switch outcome {
        case .redirected:
            updateMessage(id) { $0.isPending = false }
        case .nextTurn:
            // Carry on in the original reply bubble. A late response must not move the prompt
            // underneath a newer turn or reopen a stopped reply.
            let move = canDeliverSteer(steer)
            turn.correctionIds.remove(id)
            unsealSteer(steer)
            updateMessage(id) { $0.isPending = false }
            if move, let index = indexById[id], index != messages.count - 1 {
                let bubble = messages[index]
                removeMessage(id)
                appendMessage(bubble)
            }
        case .unconfirmed:
            // The running reply still belongs to its original prompt. Keep its state and any
            // other queued work intact while this correction offers the normal Check action.
            updateMessage(id) { message in
                message.isPending = false
                message.error = Self.unconfirmedMark
            }
            noteLostSend(id, memo: memoSends[id] != nil)
        case .failed:
            turn.correctionIds.remove(id)
            removeMessage(id)
            unsealSteer(steer)
        }
        changes.markState()
        scheduleFlush()
        return outcome
    }

    /// The steer wasn't part of this reply after all: the reply carries on in the bubble it was sealed out of, unless the
    /// turn ended or the bot already went on in a new one.
    private func unsealSteer(_ steer: SteerHandle) {
        guard let sid = steer.sealedStreamId, indexById[sid] != nil, turn.busy, turn.streamId == nil,
              sameSteerTurn(steer) else { return }
        turn.streamId = sid
        turn.openPart = nil
        if steer.sealedWasStreaming { updateMessage(sid) { $0.isStreaming = true } }
    }

    /// Where the running turn's rows end: the next prompt after its anchor that isn't one of its own steers.
    func turnScopeEnd(after anchor: Int) -> Int {
        guard anchor + 1 < messages.count else { return messages.count }
        return messages[(anchor + 1)...].firstIndex { $0.role == .user && !turn.correctionIds.contains($0.id) } ?? messages.count
    }
}

/// `inflight.corrections` (+ `correction_offsets`, only when every steer has one) of a resume snapshot
/// (`H/tui_gateway/session_auto_continue.py` `_inflight_snapshot`). Nil when the turn has none.
nonisolated struct InflightCorrections: Sendable {
    let texts: [String]
    let offsets: [Int]?

    init?(_ inflight: [String: JSONValue]) {
        let texts = (inflight["corrections"]?.array ?? []).compactMap { $0.string }.filter { !ChatText.trimmed($0).isEmpty }
        guard !texts.isEmpty else { return nil }
        self.texts = texts
        let offsets = (inflight["correction_offsets"]?.array ?? []).compactMap { $0.int }
        self.offsets = offsets.count == texts.count && offsets.allSatisfy({ $0 >= 0 }) ? offsets : nil
    }

    /// Hermes joins steers that reached the model together into one stored prompt.
    static let joinMarker = "[Additional user correction]"

    /// The row shows this steer: its words, or a joined row holding them.
    func covers(_ row: String, _ text: String) -> Bool {
        let r = ChatText.flat(row), t = ChatText.flat(text)
        if r == t || (row.contains(Self.joinMarker) && r.contains(t)) { return true }
        // [phone-calls] The bubble shows a message's short form (a call result's line, words without the call note).
        return ChatText.flat(PhoneChatText.shown(row)) == ChatText.flat(PhoneChatText.shown(text))
    }

    func isCorrection(_ row: String) -> Bool { texts.contains { covers(row, $0) } }
}
