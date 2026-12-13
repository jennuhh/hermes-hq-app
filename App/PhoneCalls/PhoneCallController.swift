// Phone Calls (Beta): one HQ account's calls and the one watcher per call. The controller (not the call sheet) polls
// each call from dial until its outcome is settled and its result has gone to the chat, whether the sheet is open or
// not. App-only: every read goes straight to samplehost (samplehostClient.swift) with the owner's key from this device's
// Keychain. Calls are kept per account on this device (PhoneHistory.swift).

import Foundation
import UIKit

// A retry must replay the exact approved intent, not reuse its id for edited fields.
nonisolated struct PhoneStartIntent: Equatable, Sendable {
    let session: String, destination: String, goal: String
    var voicemail: PhoneVoicemailChoice = .hangUp
    var name: String?
    var callingOwner: Bool = false
    var greeting: String? = nil
    var chatContext: String? = nil
    var profile: String?
    var botName: String?
    var settings = PhoneSettingsDraft()
    var sendResult = true
    var setupRevision: Int? = nil

    /// The same immutable values drive Review and the provider request. The snapshot contains
    /// no key, and an explicit “Someone Else” always wins over a name or purpose heuristic.
    static func review(setup: PhoneSetup, session: String, profile: String?, to: String, purpose: String,
                       voicemail: PhoneVoicemailChoice, name: String?, botName: String?, callingOwner: Bool?,
                       greeting: String?, chatContext: String?, sendResult: Bool, setupRevision: Int? = nil) throws -> Self {
        let destination = phoneDestination(to, from: setup.fromNumber)
        let goal = purpose.trimmingCharacters(in: .whitespacesAndNewlines)
        let person = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let opening = (greeting ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let context = (chatContext ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard setup.ready else { throw samplehostError.refused("Finish setting up Phone Calls first.") }
        guard phoneIsE164(destination) else { throw samplehostError.refused("Enter a valid phone number with its country code.") }
        guard !goal.isEmpty, goal.count <= PhoneProposal.maxGoal else {
            throw samplehostError.refused("Enter a purpose of up to \(PhoneProposal.maxGoal) characters.")
        }
        guard person.count <= PhoneProposal.maxName, !person.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw samplehostError.refused("Use a name of up to \(PhoneProposal.maxName) characters on one line.")
        }
        guard opening.count <= PhoneProposal.maxGreeting else {
            throw samplehostError.refused("Keep your opening line to \(PhoneProposal.maxGreeting) characters.")
        }
        let isSelf = callingOwner ?? PhoneAskOwner.infersCallingOwner(ownerName: setup.name, calleeName: person, purpose: goal)
        return Self(session: session, destination: destination, goal: goal, voicemail: voicemail,
                    name: person.isEmpty ? nil : person, callingOwner: isSelf,
                    greeting: opening.isEmpty ? nil : opening, chatContext: context.isEmpty ? nil : context,
                    profile: profile, botName: botName, settings: PhoneSettingsDraft(setup),
                    sendResult: sendResult && setup.sendsResults, setupRevision: setupRevision)
    }

    func request(commandID: String) -> PhoneDialRequest {
        PhoneDialRequest(to: destination, from: settings.number, connectionID: settings.connection, assistantID: settings.assistant,
                         purpose: goal, commandID: commandID, ownerName: settings.ownerName, calleeName: name ?? "",
                         botName: botName ?? "", callingOwner: callingOwner, greeting: greeting ?? "",
                         chatContext: chatContext ?? "", recorded: settings.recordCalls, voicemail: voicemail)
    }

    var openingLine: String { PhoneAskOwner.greeting(for: request(commandID: "")) }
}
struct PhoneStartRetry {
    private(set) var pending: (intent: PhoneStartIntent, id: String)?
    mutating func id(for intent: PhoneStartIntent) -> String {
        if let pending, pending.intent == intent { return pending.id }
        let id = UUID().uuidString
        pending = (intent, id)
        return id
    }
    mutating func completed() { pending = nil }
}

/// `+` and 7 to 15 digits, the first not 0.
nonisolated func phoneIsE164(_ value: String) -> Bool {
    value.wholeMatch(of: /\+[1-9][0-9]{6,14}/) != nil
}

/// What the To field means as a dialable number. Spaces, dashes, dots and brackets are dropped. Calling from a +1
/// (North American) number, a plain 10-digit number, or 11 digits starting with 1, is a +1 number (owner 2026-11-21:
/// a 10-digit number left Review Call greyed out). Anything else must be typed with its `+` country code.
nonisolated func phoneDestination(_ typed: String, from: String?) -> String {
    let kept = typed.filter { !$0.isWhitespace && !"-().".contains($0) }
    guard !kept.hasPrefix("+"), (from ?? "").hasPrefix("+1"), kept.allSatisfy({ ("0"..."9").contains($0) }) else { return kept }
    if kept.count == 10, kept.first != "0", kept.first != "1" { return "+1" + kept }
    if kept.count == 11, kept.first == "1" { return "+" + kept }
    return kept
}

/// When the app hangs up itself if samplehost's `time_limit_secs` somehow didn't: ring time + 30 minutes after dialing.
nonisolated func phoneHangupDeadline(placedAt: Date) -> Date {
    placedAt.addingTimeInterval(TimeInterval(PhoneLimits.ringSeconds + PhoneLimits.callSeconds))
}

// MARK: - A call

/// A question the assistant asked and the owner's answer (nil until answered).
nonisolated struct PhoneQA: Codable, Equatable, Sendable {
    let question: String
    var answer: String?
}

/// Item 9: whether the call's result went into its chat. `pending`: waiting for that chat to be open.
nonisolated enum PhoneResultState: String, Codable, Sendable { case none, pending, sent, off, failed }

/// In-flight command IDs only survive a retry of the very same payload.
nonisolated struct PhoneMessageCommand: Equatable, Sendable {
    let ids: [String]
    let words: String
    let id: String

    init(ids: [String] = [], words: String, retry: Self?) {
        self.ids = ids
        self.words = words
        if let retry, retry.ids == ids, retry.words == words { id = retry.id }
        else { id = UUID().uuidString }
    }
}

nonisolated enum PhoneFailedAction: Equatable, Sendable {
    case answer(PhoneTranscript.Question, String), tell(String), hangUp
}

nonisolated struct PhoneCallRecord: Identifiable, Equatable, Codable, Sendable {
    nonisolated enum State: String, Codable, Sendable { case calling, live, ending, ended }
    let id: String              // samplehost call_control_id
    /// The chat it was placed from (its stored id where known; migrated once a new chat gets its stored id).
    var sessionID: String
    var profile: String? = nil
    let to: String
    let purpose: String
    let placedAt: Date
    let hangupCommandID: String
    var legID: String? = nil
    var samplehostSessionID: String? = nil
    var recorded = false
    var voicemailChoice: PhoneVoicemailChoice = .hangUp
    var suggested = false
    var state: State = .calling
    var conversationID: String? = nil
    var liveAt: Date? = nil
    var answeredAt: Date? = nil
    var endedAt: Date? = nil
    /// When the app first knew the call was over (the event log is read for a minute after this).
    var overAt: Date? = nil
    var duration: Int? = nil
    var ringSeconds: Double? = nil
    var voicemail = false
    var outcome: PhoneOutcome? = nil
    var settled = false
    var settledAt: Date? = nil
    var localEnd: PhoneLocalEnd? = nil
    var endNote: String? = nil
    var seenAlive = false
    var events: [PhoneCallEvent] = []
    var lines: [PhoneTranscript.Line] = []
    var transcriptChangedAt: Date? = nil
    var question: PhoneTranscript.Question? = nil
    var answered: Set<String> = []
    var asked: [PhoneQA] = []
    var result: PhoneResultState = .none
    var resultFingerprint: String? = nil
    // While the app runs only.
    var answerCommand: PhoneMessageCommand?
    var messageCommand: PhoneMessageCommand?
    var failedAction: PhoneFailedAction?
    var sendingAnswer: String? = nil
    var lastAnswer: String? = nil
    var issue: String? = nil
    /// What the owner sent that the conversation hasn't returned yet (shown at once as "You" lines).
    var pendingYou: [String] = []
    var pendingAnswers: [Int]? = nil
    var name: String? = nil
    var botName: String? = nil
    var callingOwner: Bool? = nil
    var openingGreeting: String? = nil
    /// Only reuse the approved custom text. Regenerate the account name and recording disclosure on each redial.
    var customGreeting: String? = nil

    func repeatProposal(leave: Bool) -> PhoneProposal {
        PhoneProposal(to: to, goal: purpose, voicemail: leave ? .leaveMessage : voicemailChoice, name: name,
                      callingOwner: callingOwner == true, greeting: customGreeting)
    }
    var summary: String? = nil
    var summaryFinished: Bool? = nil
    var transcriptFinished: Bool? = nil
    var messageLeft: Bool {
        voicemailChoice == .leaveMessage && lines.contains { $0.speaker == .assistant && $0.followsVoicemail == true }
    }
    var watchIssue: String? = nil
    var sendingMessage = false
    /// In-memory status of samplehost's optional insights endpoint so empty results don't stall chat delivery.
    var insightState: samplehostInsightStatus? = nil

    nonisolated enum CodingKeys: String, CodingKey {
        case id, sessionID, profile, to, purpose, placedAt, hangupCommandID, legID, samplehostSessionID, recorded,
             voicemailChoice, suggested, state, conversationID, liveAt, answeredAt, endedAt, overAt, duration, ringSeconds,
             voicemail, outcome, settled, settledAt, localEnd, endNote, seenAlive, events, lines, transcriptChangedAt,
             question, answered, asked, result, resultFingerprint, pendingYou, pendingAnswers, name, botName,
             callingOwner, openingGreeting, customGreeting, summary, summaryFinished, transcriptFinished
    }

    func belongs(to profile: String?) -> Bool { (self.profile ?? "") == (profile ?? "") }
    var active: Bool { state != .ended }
    var statusText: String {
        switch state {
        case .calling: return "Ringing…"
        case .live: return voicemail ? "Voicemail Answered" : "On the Call"
        case .ending: return "Ending…"
        case .ended: return outcome.map { phoneOutcomeTitle($0, duration: duration) } ?? "Ended"
        }
    }
    /// Match only the visible record and its summary. Search never indexes a transcript or contacts.
    func matchesHistory(_ input: String) -> Bool {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return true }
        if [name ?? "", purpose, summary ?? "", statusText].contains(where: { $0.localizedStandardContains(query) }) {
            return true
        }
        guard query.allSatisfy({ $0.isNumber || $0.isWhitespace || "+().-".contains($0) }) else { return false }
        let digits = query.filter(\.isNumber)
        return !digits.isEmpty && to.contains(digits)
    }

    /// Item 12, under a voicemail call that picked up within 3 seconds.
    var straightToVoicemailNote: String? { phoneStraightToVoicemailNote(voicemail: voicemail, ringSeconds: ringSeconds) }
    /// The transcript as shown: what the conversation returned, then what the owner just sent.
    var shownLines: [PhoneTranscript.Line] {
        lines + pendingYou.enumerated().map { PhoneTranscript.Line(id: "pending|\($0.offset)", speaker: .you, text: $0.element, isAnswer: pendingAnswers?.contains($0.offset) == true ? true : nil) }
    }
    var theirLines: [String] { lines.filter { $0.speaker == .them }.map(\.text) }
    /// Watched until the outcome is settled and the result handled.
    var done: Bool { state == .ended && settled && result != .none && summaryFinished != false && transcriptFinished != false }
}

// MARK: - The controller

/// One HQ account's calls.
@MainActor @Observable final class PhoneCallController {
    private static var byAccount: [String: PhoneCallController] = [:]
    static func shared(for accountID: String) -> PhoneCallController {
        if let existing = byAccount[accountID] { return existing }
        let made = PhoneCallController(accountID: accountID)
        byAccount[accountID] = made
        made.resume()
        return made
    }
    /// The controllers made this run.
    static var all: [PhoneCallController] { Array(byAccount.values) }

    /// Sign Out / Remove Gateway: stops active pollers and watchdogs, evicts the cached controller, and removes
    /// the account's persisted call history and samplehost Keychain key.
    static func signOut(accountID: String, store: PhoneKeyStore = .app, history: PhoneHistoryStore = .app) {
        if let existing = byAccount.removeValue(forKey: accountID) {
            // The synchronous sign-out path must still erase the credentials immediately.
            // Retain just the client long enough to ask samplehost to stop any billable leg.
            let live = existing.calls.filter { $0.active && phoneHangupDeadline(placedAt: $0.placedAt) > existing.now() }
            if !live.isEmpty, let api = existing.api {
                for call in live {
                    let id = call.id, command = call.hangupCommandID
                    Task { try? await api.hangup(callControlID: id, commandID: command) }
                }
            }
            existing.signedOut = true
            existing.setupRevision += 1
            existing.stopAndClear()
            existing.history?.delete(for: accountID)
            existing.store.delete(for: accountID)
        }
        history.delete(for: accountID)
        store.delete(for: accountID)
        PhoneBackgroundWatch.update()
    }

    #if DEBUG
    /// Registers an existing controller instance for `accountID` (used by unit tests verifying sign-out eviction).
    static func registerForTesting(_ controller: PhoneCallController) {
        byAccount[controller.accountID] = controller
    }
    #endif

    let accountID: String
    let store: PhoneKeyStore
    let history: PhoneHistoryStore?
    /// The client for a key (tests swap in a stubbed URLSession).
    var makeAPI: (String) -> samplehostAPI = { samplehostAPI(key: $0) }
    var now: () -> Date = { Date() } { didSet { usesCustomClock = true } }
    @ObservationIgnored private var usesCustomClock = false
    var pollInterval: Duration = .milliseconds(900)
    var afterEndInterval: Duration = .milliseconds(1200)
    var afterDeliveredInterval: Duration = .seconds(3)
    /// The controller watches each call by itself (tests drive `refresh` by hand instead).
    var autoPoll = true
    /// How often the lagging event log is read while the call is on, and after it ended.
    var eventsEvery: TimeInterval = 3
    var eventsAfterEndEvery: TimeInterval = 1.5
    /// After the end, answered calls settle quickly if samplehost's event log lags; unanswered calls wait longer for cause.
    var answeredEventsGiveUp: TimeInterval = 5
    var eventsGiveUp: TimeInterval = 20
    /// Item 9: the result waits briefly for the transcript to stop changing after the call ends, or at most `resultDeadline`.
    var resultQuiet: TimeInterval = 2
    var resultDeadline: TimeInterval = 15
    /// Empty insight responses (most accounts have no insights configured) release chat delivery quickly; pending runs wait longer.
    var summaryEmptyWait: TimeInterval = 2
    var summaryResultWait: TimeInterval = 8
    var summaryDeadline: TimeInterval = 30
    private var placing = false
    private(set) var changingSetup = false
    private(set) var setupNeedsAttention = false
    private(set) var setupRevision = 0
    /// The chat a result goes into, when it is open now: a sender for it (PhoneChatDelivery).
    var chatSender: (_ call: PhoneCallRecord) -> ((PhoneResultMessage) -> Void)? = { _ in nil }
    /// Posts a local alert (PhoneAlerts).
    var alert: (PhoneAlert) -> Void = { PhoneAlerts.post($0) }
    var appActive: () -> Bool = { UIApplication.shared.applicationState == .active }
    private(set) var calls: [PhoneCallRecord] = []
    private(set) var historySaveFailed = false
    private var dialRetry = PhoneStartRetry()
    @ObservationIgnored private var watchdogs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var pollers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var sleepTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var refreshing: Set<String> = []
    @ObservationIgnored private var eventsReadAt: [String: Date] = [:]
    @ObservationIgnored private var alerted: [String: Set<String>] = [:]
    @ObservationIgnored private var sheets: [String: Int] = [:]
    @ObservationIgnored private var signedOut = false

    init(accountID: String, store: PhoneKeyStore = .app, history: PhoneHistoryStore? = .app) {
        self.accountID = accountID; self.store = store; self.history = history
        calls = history?.load(for: accountID) ?? []
        // A relaunch cannot resume an in-flight POST. Restore controls until status confirms the end.
        for i in calls.indices where calls[i].state == .ending {
            calls[i].state = calls[i].liveAt == nil && calls[i].answeredAt == nil ? .calling : .live
        }
        chatSender = { [weak self] call in
            guard let self else { return nil }
            return PhoneChatDelivery.sender(account: self.accountID, call: call)
        }
        PhoneBackgroundWatch.install()
    }

    var setup: PhoneSetup? { store.load(for: accountID) }
    func readSetup() throws -> PhoneSetup? { try store.read(for: accountID) }
    var ready: Bool { !signedOut && !setupNeedsAttention && setup?.ready == true }

    /// All settings windows and diagnostics for this account share this gate with Place Call.
    /// An operation suspended during sign-out must never recreate the deleted Keychain item.
    func changeSetup(from expected: PhoneSetup?, _ work: () async throws -> Void) async throws {
        guard !changingSetup, !hasActiveCall else {
            throw samplehostError.refused("Finish the current call or setup change first.")
        }
        try checkSetup(expected)
        changingSetup = true
        defer { changingSetup = false }
        try await work()
    }

    func checkSetup(_ expected: PhoneSetup?) throws {
        guard !signedOut, try readSetup() == expected else {
            throw samplehostError.refused("Phone settings changed. Reopen Phone Calls and try again.")
        }
    }

    func noteSetupProblem(_ problem: Bool, for expected: PhoneSetup) {
        guard !signedOut, setup == expected else { return }
        setupNeedsAttention = problem
    }

    func saveSetup(_ next: PhoneSetup, replacing expected: PhoneSetup?) throws {
        try checkSetup(expected)
        guard !hasActiveCall else { throw samplehostError.refused("Finish the current call first.") }
        try store.save(next, for: accountID)
        setupNeedsAttention = false
        if !next.sendsResults { cancelPendingResults() }
        if expected != next {
            setupRevision += 1
            dialRetry.completed()
        }
    }

    /// Result sharing is a local preference. A person can revoke consent even if samplehost
    /// is offline or a call is in progress. Re-enabling never requeues a previous result.
    func setSharing(_ enabled: Bool, replacing expected: PhoneSetup) throws -> PhoneSetup {
        try checkSetup(expected)
        guard !changingSetup, !placing else { throw samplehostError.refused("Wait for the current change to finish.") }
        var next = expected
        next.sendResults = enabled
        try store.save(next, for: accountID)
        if next != expected { setupRevision += 1 }
        if !enabled { cancelPendingResults() }
        return next
    }

    /// The UI has confirmed local deletion. Never lose the ability to end a call in progress.
    func disconnect(_ expected: PhoneSetup) throws {
        try checkSetup(expected)
        try eraseDisconnectedAccount()
    }

    /// Offer recovery only for damaged local data. Never clear a locked or newly recovered item.
    func disconnectUnreadableSetup() throws {
        do {
            _ = try readSetup()
            throw samplehostError.refused("Phone settings changed. Refresh before disconnecting.")
        } catch PhoneKeyStoreError.unreadable {
            try eraseDisconnectedAccount()
        }
    }

    private func eraseDisconnectedAccount() throws {
        guard !signedOut, !hasActiveCall, !changingSetup else {
            throw samplehostError.refused("Finish the current call or setup change before disconnecting.")
        }
        guard store.delete(for: accountID) else {
            throw samplehostError.refused("Couldn’t remove the key from this device. Try again.")
        }
        setupRevision += 1
        stopAndClear()
        forgetHistory()
        setupNeedsAttention = false
    }
    var hasActiveCall: Bool { placing || calls.contains(where: \.active) }
    /// Any call still watched (on, or its outcome or result not done yet).
    var watching: Bool { calls.contains { !$0.done } }
    func calls(for sessionID: String) -> [PhoneCallRecord] { calls.filter { $0.sessionID == sessionID } }
    func call(_ id: String) -> PhoneCallRecord? { calls.first { $0.id == id } }

    private var api: samplehostAPI? { setup.map { makeAPI($0.apiKey) } }
    private func index(_ id: String) -> Int? { calls.firstIndex { $0.id == id } }
    @discardableResult private func save() -> Bool {
        guard !signedOut else { return false }
        guard let history else { return true }
        let ok = calls.isEmpty ? history.delete(for: accountID) : history.save(calls, for: accountID)
        historySaveFailed = !ok
        return ok
    }

    func retryHistorySave() {
        guard historySaveFailed, save() else { return }
        for call in calls where call.result == .pending {
            guard let send = chatSender(call) else { continue }
            deliverPending(matching: { $0.id == call.id }, send: send)
        }
    }

    /// Calls left from an earlier run: one still going (or not settled) is checked again and watched to its end.
    func resume() {
        for call in calls where !call.done {
            if call.active { startWatchdog(call.id) }
            startPolling(call.id)
        }
    }

    /// Re-keys calls filed under a temporary runtime session id once the chat receives its durable `storedSessionId`.
    func migrateSession(from oldIDs: [String], to storedID: String, profile: String? = nil) {
        let targets = Set(oldIDs)
        var changed = false
        for i in calls.indices where calls[i].belongs(to: profile) && targets.contains(calls[i].sessionID) && calls[i].sessionID != storedID {
            calls[i].sessionID = storedID
            changed = true
        }
        if changed { save() }
    }

    // MARK: Dial

    @discardableResult
    func place(sessionID: String, profile: String? = nil, to: String, purpose: String,
               voicemail: PhoneVoicemailChoice = .hangUp, suggested: Bool = false, name: String? = nil,
               botName: String? = nil, callingOwner: Bool? = nil, greeting: String? = nil,
               chatContext: String? = nil) async throws -> String {
        guard let setup else { throw samplehostError.refused("Finish setting up Phone Calls first.") }
        let intent = try PhoneStartIntent.review(setup: setup, session: sessionID, profile: profile, to: to, purpose: purpose,
                                                 voicemail: voicemail, name: name, botName: botName, callingOwner: callingOwner,
                                                 greeting: greeting, chatContext: chatContext, sendResult: setup.sendsResults)
        return try await place(intent, suggested: suggested)
    }

    /// Never dial with settings that were changed in another window after the user reviewed the call.
    @discardableResult
    func place(_ intent: PhoneStartIntent, suggested: Bool) async throws -> String {
        guard !changingSetup else { throw samplehostError.refused("Wait for Phone Calls settings to finish saving.") }
        guard !signedOut, !setupNeedsAttention, let setup, setup.ready,
              intent.setupRevision == nil || intent.setupRevision == setupRevision,
              intent.settings == PhoneSettingsDraft(setup) else {
            throw samplehostError.refused("Phone settings changed. Go back and review the call again.")
        }
        guard !hasActiveCall else { throw samplehostError.refused("Another call is still going. Hang it up first.") }
        let checked = try PhoneStartIntent.review(setup: setup, session: intent.session, profile: intent.profile,
                                                  to: intent.destination, purpose: intent.goal, voicemail: intent.voicemail,
                                                  name: intent.name, botName: intent.botName, callingOwner: intent.callingOwner,
                                                  greeting: intent.greeting, chatContext: intent.chatContext, sendResult: intent.sendResult,
                                                  setupRevision: intent.setupRevision)
        guard checked == intent else { throw samplehostError.refused("Review the call again before dialing.") }
        let api = makeAPI(setup.apiKey)
        placing = true
        defer { placing = false }
        do {
            try await api.prepareAssistantForCall(assistantID: intent.settings.assistant, recording: setup.records)
        } catch {
            throw samplehostError.refused("The call wasn't placed. Couldn’t verify the assistant and recording preference. " + phoneMessage(error))
        }
        try checkSetup(setup)
        try Task.checkCancellation()
        let request = intent.request(commandID: dialRetry.id(for: intent))
        let dialed = try await api.dial(request, now: now())
        let id = dialed.call_control_id
        guard !signedOut else {
            // A sign-out racing the POST must not leave a newly billed call unattended.
            try? await api.hangup(callControlID: id, commandID: UUID().uuidString)
            throw samplehostError.refused("Signed out.")
        }
        dialRetry.completed()
        if index(id) == nil {
            var record = PhoneCallRecord(id: id, sessionID: intent.session, profile: intent.profile, to: intent.destination,
                                         purpose: intent.goal, placedAt: now(), hangupCommandID: UUID().uuidString)
            record.legID = dialed.call_leg_id
            record.samplehostSessionID = dialed.call_session_id
            record.recorded = setup.records
            if !intent.sendResult || !setup.sendsResults { record.result = .off }
            record.name = intent.name
            record.botName = intent.botName.flatMap { let t = $0.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty ? nil : t }
            record.callingOwner = intent.callingOwner
            record.openingGreeting = intent.openingLine
            record.customGreeting = intent.greeting
            record.voicemailChoice = intent.voicemail
            record.suggested = suggested
            calls.append(record)
            save()
        }
        startWatchdog(id)
        startPolling(id)
        return id
    }

    // MARK: Watching

    private func startPolling(_ id: String) {
        guard !signedOut, autoPoll, pollers[id] == nil else { return }
        pollers[id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let call = self.call(id), !call.done, self.setup != nil else { break }
                await self.refresh(id)
                guard let after = self.call(id), !after.done else { break }
                let delay: Duration = after.active
                    ? self.pollInterval
                    : (after.settled && after.result != .none ? self.afterDeliveredInterval : self.afterEndInterval)
                let sleeper = Task<Void, Never> { _ = try? await Task.sleep(for: delay, tolerance: PowerPolls.tolerance(for: delay)) }
                self.sleepTasks[id] = sleeper
                await sleeper.value
                self.sleepTasks[id] = nil
            }
            self?.sleepTasks[id] = nil
            self?.pollers[id] = nil
            PhoneBackgroundWatch.update()
        }
    }

    /// Cancels any inter-poll sleep so active or settling calls refresh immediately (e.g. returning from the iOS Phone app).
    func wake(_ id: String? = nil) {
        if let id {
            sleepTasks[id]?.cancel()
            if let call = call(id), !call.done { startPolling(id) }
        } else {
            for task in sleepTasks.values { task.cancel() }
            for call in calls where !call.done { startPolling(call.id) }
        }
    }

    /// One look at a call: reads conversation messages, call status, lagging event log, and optional summary in
    /// parallel, then updates the verdict and delivers the result to its chat as soon as it is ready.
    func refresh(_ id: String) async {
        guard let api, let start = call(id), !start.done, refreshing.insert(id).inserted else { return }
        defer { refreshing.remove(id) }

        // A hangup event can arrive before the final batch of speech. Keep reading during
        // the quiet window even when the outcome is final or chat delivery was opted out.
        let shouldReadConversation = start.active || !start.settled || start.transcriptFinished == false || start.result == .none
            || (start.summaryFinished == false && start.conversationID == nil)
        let shouldReadStatus = start.active || (start.state == .ended && start.duration == nil)
        let every = start.active ? eventsEvery : eventsAfterEndEvery
        let eventsDue = start.legID != nil && !start.settled
            && (eventsReadAt[id].map { now().timeIntervalSince($0) >= every } ?? true)
        let legForEvents = eventsDue ? start.legID : nil
        if legForEvents != nil { eventsReadAt[id] = now() }

        let elapsedSinceOver = start.overAt.map { now().timeIntervalSince($0) } ?? 0
        let shouldReadSummaryNow = start.state == .ended && start.summaryFinished == false
            && start.conversationID != nil && elapsedSinceOver < summaryDeadline
        let knownConversation = start.conversationID

        async let conversationTask: (id: Result<String?, Error>, messages: Result<[samplehostMessage], Error>?)? = {
            guard shouldReadConversation else { return nil }
            let found: Result<String?, Error>
            if let known = knownConversation {
                found = .success(known)
            } else {
                found = await Result.of { try await api.conversationID(callControlID: id) }
            }
            guard case .success(let conv?) = found else { return (found, nil) }
            let msgs = await Result.of { try await api.messages(conversationID: conv) }
            return (found, msgs)
        }()
        async let statusTask: Result<samplehostCallStatus?, Error>? = shouldReadStatus
            ? await Result.of { try await api.callStatus(callControlID: id) } : nil
        async let eventsTask: Result<[PhoneCallEvent], Error>? = {
            guard let leg = legForEvents else { return nil }
            return await Result.of { try await api.callEvents(legID: leg) }
        }()
        async let summaryTask: Result<samplehostInsightStatus, Error>? = {
            guard shouldReadSummaryNow, let conv = knownConversation else { return nil }
            return await Result.of { try await api.conversationInsightStatus(conversationID: conv) }
        }()

        let conversationResult = await conversationTask
        let statusResult = await statusTask
        let eventsResult = await eventsTask
        let summaryResult = await summaryTask

        if let conversationResult {
            applyConversation(conversationResult.id, messages: conversationResult.messages, to: id)
        }

        var justOver = false
        if let statusResult, let i = index(id) {
            switch statusResult {
            case .success(let found):
                if calls[i].active {
                    if found?.is_alive == true {
                        calls[i].seenAlive = true
                    } else {
                        let ringOver = now().timeIntervalSince(calls[i].placedAt) > TimeInterval(PhoneLimits.ringSeconds + 10)
                        if calls[i].seenAlive || calls[i].conversationID != nil || ringOver {
                            if let found, found.call_duration != nil { calls[i].endedStatus = found }
                            markOver(id, local: nil)
                            justOver = true
                        }
                    }
                } else if calls[i].duration == nil, let found, found.call_duration != nil {
                    calls[i].endedStatus = found
                    save()
                }
            case .failure(let error):
                if calls[i].active { calls[i].watchIssue = phoneMessage(error) }
            }
        }

        if let eventsResult, case .success(let events) = eventsResult, let i = index(id) {
            calls[i].events = events
        }

        // If the call just transitioned to ended during this refresh, fetch the event log and insight right away.
        if justOver, let current = call(id), !current.settled {
            let needFollowUpEvents = legForEvents == nil && current.legID != nil
            let needFollowUpStatus = current.duration == nil
            if needFollowUpEvents { eventsReadAt[id] = now() }
            async let followEvents: Result<[PhoneCallEvent], Error>? = {
                guard needFollowUpEvents, let leg = current.legID else { return nil }
                return await Result.of { try await api.callEvents(legID: leg) }
            }()
            async let followStatus: Result<samplehostCallStatus?, Error>? = {
                guard needFollowUpStatus else { return nil }
                return await Result.of { try await api.callStatus(callControlID: id) }
            }()
            if let fetched = await followEvents, case .success(let events) = fetched, let i = index(id) {
                calls[i].events = events
            }
            if let fetched = await followStatus, case .success(let status) = fetched, let status, status.call_duration != nil,
               let i = index(id) {
                calls[i].endedStatus = status
            }
        }

        judge(id)
        await hangupOrphanedAssistant(id, api)
        if call(id)?.active == true {
            alertIfUnseen(id)
            await answerRepeat(id, api)
        }

        if let summaryResult {
            applySummary(summaryResult, to: id)
        } else {
            await readSummary(id, api)
        }
        await finishResult(id)
    }

    /// On Call Control, `call.conversation.start_failed` or `call.conversation.ended` stops the AI assistant without
    /// hanging up the underlying phone leg, leaving dead air billing until hung up. Close any orphaned leg cleanly.
    private func hangupOrphanedAssistant(_ id: String, _ api: samplehostAPI) async {
        guard let i = index(id), calls[i].active, calls[i].state != .ending,
              !calls[i].events.contains(where: { $0.name == "call.hangup" }) else { return }
        let startFailed = calls[i].events.contains { $0.name == "call.conversation.start_failed" }
        let staleConversationEnded = calls[i].events.first(where: { $0.name == "call.conversation.ended" })
            .flatMap(\.occurredAt).map { now().timeIntervalSince($0) >= 15 } ?? false
        guard startFailed || staleConversationEnded else { return }
        let commandID = calls[i].hangupCommandID
        let before = calls[i].state
        calls[i].state = .ending
        do {
            try await api.hangup(callControlID: id, commandID: commandID)
        } catch {
            guard let j = index(id), calls[j].state == .ending else { return }
            calls[j].state = before
            calls[j].issue = "Couldn’t end the call. It may still be billed. " + phoneMessage(error)
            calls[j].failedAction = .hangUp
            return
        }
        guard let j = index(id) else { return }
        if startFailed, calls[j].endNote == nil { calls[j].endNote = "Voice Assistant Couldn't Start" }
        markOver(id, local: nil)
        judge(id)
    }

    private func readSummary(_ id: String, _ api: samplehostAPI) async {
        guard let call = call(id), call.state == .ended, call.summaryFinished == false else { return }
        let elapsed = now().timeIntervalSince(call.overAt ?? call.placedAt)
        if elapsed >= summaryDeadline {
            if let i = index(id) { calls[i].summaryFinished = true; save() }
            return
        }
        guard let conversation = call.conversationID else { return }
        let result = await Result.of { try await api.conversationInsightStatus(conversationID: conversation) }
        applySummary(result, to: id)
    }

    private func applySummary(_ result: Result<samplehostInsightStatus, Error>, to id: String) {
        guard let i = index(id), calls[i].state == .ended, calls[i].summaryFinished == false else { return }
        let elapsed = now().timeIntervalSince(calls[i].overAt ?? calls[i].placedAt)
        if elapsed >= summaryDeadline {
            calls[i].summaryFinished = true
            save()
            return
        }
        guard case .success(let status) = result else { return }
        calls[i].insightState = status
        switch status {
        case .completed(let summary):
            calls[i].summary = summary
            calls[i].summaryFinished = true
            save()
        case .pending:
            break
        case .empty:
            if elapsed >= summaryResultWait {
                calls[i].summaryFinished = true
                save()
            }
        }
    }

    private func applyConversation(_ found: Result<String?, Error>, messages read: Result<[samplehostMessage], Error>?,
                                   to id: String) {
        guard case .success(let conversation?) = found else {
            if case .failure(let error) = found, let i = index(id) { calls[i].watchIssue = phoneMessage(error) }
            else if let i = index(id) { calls[i].watchIssue = nil }
            return
        }
        guard let i = index(id) else { return }
        var stateChanged = false
        if calls[i].conversationID == nil { calls[i].conversationID = conversation; stateChanged = true }
        if calls[i].liveAt == nil { calls[i].liveAt = now(); stateChanged = true }
        if calls[i].state == .calling { calls[i].state = .live; stateChanged = true }
        if stateChanged { save() }
        guard let read else { return }
        switch read {
        case .failure(let error): calls[i].watchIssue = phoneMessage(error)
        case .success(let messages):
            calls[i].watchIssue = nil
            apply(PhoneTranscript.read(messages, answered: calls[i].answered), to: id)
        }
    }

    private func apply(_ transcript: PhoneTranscript, to id: String) {
        guard let i = index(id) else { return }
        var call = calls[i]
        // What the owner sent and the conversation now returns stops being "pending" (each new You line takes one).
        var fresh: [PhoneTranscript.OwnerWords: Int] = [:]
        for line in transcript.lines where line.speaker == .you { fresh[.init(text: line.text, isAnswer: line.isAnswer == true), default: 0] += 1 }
        for line in call.lines where line.speaker == .you { fresh[.init(text: line.text, isAnswer: line.isAnswer == true), default: 0] -= 1 }
        var remainingAnswers: [Int] = []
        var remainingCount = 0
        call.pendingYou = call.pendingYou.enumerated().compactMap { offset, text in
            let isAnswer = call.pendingAnswers?.contains(offset) == true
            let words = PhoneTranscript.OwnerWords(text: text, isAnswer: isAnswer)
            if (fresh[words] ?? 0) > 0 {
                fresh[words]! -= 1
                return nil
            }
            if isAnswer { remainingAnswers.append(remainingCount) }
            remainingCount += 1
            return text
        }
        if call.pendingAnswers != nil { call.pendingAnswers = remainingAnswers }
        if transcript.lines != call.lines { call.lines = transcript.lines; call.transcriptChangedAt = now() }
        call.answered.formUnion(transcript.answeredInConversation)
        if call.sendingAnswer == nil, call.active, call.state != .ending {
            call.question = transcript.question
            if case let .answer(previous, _) = call.failedAction, previous.id != call.question?.id {
                call.failedAction = nil
                call.issue = nil
                call.answerCommand = nil
            }
        }
        for asked in transcript.asked where !call.asked.contains(where: { PhoneTranscript.normalized($0.question) == PhoneTranscript.normalized(asked.text) }) {
            call.asked.append(PhoneQA(question: asked.text, answer: nil))
        }
        // An answer read back from the conversation (sent before a relaunch) fills its question's answer.
        for (toolCallID, text) in transcript.answers {
            guard let asked = transcript.asked.first(where: { $0.id == toolCallID }),
                  let k = call.asked.firstIndex(where: { PhoneTranscript.normalized($0.question) == PhoneTranscript.normalized(asked.text) }),
                  call.asked[k].answer == nil else { continue }
            call.asked[k].answer = text
        }
        if call.state == .calling, !call.lines.isEmpty { call.state = .live }
        let humanDetected = call.events.contains(where: \.isHumanDetection)
        if !call.voicemail, !(humanDetected && call.theirLines.count >= 3),
           call.theirLines.prefix(2).contains(where: phoneSoundsLikeVoicemail) {
            call.voicemail = true
        }
        let changed = call != calls[i]
        calls[i] = call
        if changed { save() }
    }

    /// A question asked again after the owner already answered it (the model repeated itself, or the repeat arrived in
    /// a later batch): it is not shown again; the same answer goes back quietly to its tool call.
    private func answerRepeat(_ id: String, _ api: samplehostAPI) async {
        guard let i = index(id), calls[i].active, calls[i].state != .ending, let question = calls[i].question,
              calls[i].sendingAnswer == nil,
              let answer = calls[i].asked.first(where: { PhoneTranscript.normalized($0.question) == PhoneTranscript.normalized(question.text) })?.answer
        else { return }
        let ids = question.ids.filter { !calls[i].answered.contains($0) }
        calls[i].question = nil
        guard !ids.isEmpty else { return }
        let command = PhoneMessageCommand(ids: ids, words: answer, retry: calls[i].answerCommand)
        calls[i].answerCommand = command
        do {
            try await api.deliverAnswer(callControlID: id, toolCallIDs: ids, question: question.text, answer: answer,
                                        commandID: command.id, quiet: true)
            guard let j = index(id) else { return }
            calls[j].answered.formUnion(ids)
            calls[j].answerCommand = nil
            save()
        } catch samplehostError.callEnded {
            markOver(id, local: nil)
        } catch {
            // A later poll may return the same open question. Reuse this command ID.
        }
    }

    /// What the reads say about the call (PhoneVerdict.derive), applied to it.
    private func judge(_ id: String) {
        guard let i = index(id) else { return }
        if calls[i].active, calls[i].events.contains(where: { $0.name == "call.hangup" }) {
            markOver(id, local: nil)
        }
        guard let idx = index(id) else { return }
        var call = calls[idx]
        let over = call.state == .ended
        let answeredAlready = call.answeredAt != nil || call.liveAt != nil || !call.theirLines.isEmpty
            || call.conversationID != nil || (call.duration ?? 0) > 0
        let giveUpLimit = answeredAlready ? answeredEventsGiveUp : eventsGiveUp
        let gaveUp = over && (call.overAt.map { now().timeIntervalSince($0) >= giveUpLimit } ?? true)
        let verdict = PhoneVerdict.derive(events: call.events, status: call.endedStatus, theirLines: call.theirLines,
                                          ended: over, localEnd: call.localEnd, gaveUp: gaveUp)
        if let answered = verdict.answeredAt { call.answeredAt = answered }
        if let ended = verdict.endedAt { call.endedAt = ended }
        if let ring = verdict.ringSeconds { call.ringSeconds = ring }
        if let duration = verdict.duration { call.duration = duration }
        if verdict.voicemail { call.voicemail = true }
        if call.state == .calling, verdict.answeredAt != nil { call.state = .live }
        if verdict.settled, !call.settled {
            call.settled = true
            call.settledAt = now()
            call.outcome = verdict.outcome
            AppLog.note("phone", "call settled")
        }
        let changed = call != calls[idx]
        calls[idx] = call
        if changed { save() }
    }

    /// Item 9: once settled and the transcript is quiet after the call ended (or `resultDeadline` passed), the result
    /// goes into the call's chat: now if that chat is open, else the next time it opens (`deliverPending`). Marked
    /// before it is sent, so it is sent at most once, also across relaunches.
    func finishResult(_ id: String) async {
        guard let i = index(id), calls[i].state == .ended, calls[i].settled else { return }
        let overAt = calls[i].overAt ?? calls[i].settledAt ?? now()
        let quietSince = max(calls[i].transcriptChangedAt ?? overAt, overAt)
        let finalRead = now().timeIntervalSince(overAt) >= resultDeadline
        guard finalRead || (calls[i].watchIssue == nil && now().timeIntervalSince(quietSince) >= resultQuiet) else { return }
        if calls[i].transcriptFinished == false {
            calls[i].transcriptFinished = true
            save()
        }
        guard calls[i].result == .none, let setup else { return }
        guard setup.sendsResults else { cancelPendingResults(); return }
        if calls[i].summaryFinished == false, calls[i].conversationID != nil {
            let summaryWait = calls[i].insightState == .pending ? summaryResultWait : summaryEmptyWait
            if now().timeIntervalSince(overAt) < summaryWait { return }
        }
        let message = PhoneResultMessage(calls[i])
        if let send = chatSender(calls[i]) {
            guard recordDelivery(i, message: message) else { return }
            AppLog.note("phone", "call result sent to its chat")
            send(message)
        } else {
            calls[i].result = .pending
            save()
            AppLog.note("phone", "call result waits for its chat to open")
        }
    }

    /// A previous on-disk copy can still be pending. Persist the decision before giving the result to chat.
    private func recordDelivery(_ i: Int, message: PhoneResultMessage) -> Bool {
        calls[i].result = .sent
        calls[i].resultFingerprint = PhoneResultCard.fingerprint(message.text)
        if save() { return true }
        calls[i].result = .pending
        calls[i].resultFingerprint = nil
        return false
    }

    /// Chat refused or withdrew a submitted result. Leave the detail in history without auto-retrying.
    func resultRejected(_ text: String, matching matches: (PhoneCallRecord) -> Bool) {
        let fingerprint = PhoneResultCard.fingerprint(text)
        guard !signedOut, let i = calls.lastIndex(where: {
            $0.result == .sent && $0.resultFingerprint == fingerprint && matches($0)
        }) else { return }
        calls[i].result = .failed
        save()
    }

    /// Disabling sharing also cancels unsent results. Turning it back on only affects future calls.
    private func cancelPendingResults() {
        var changed = false
        for i in calls.indices where calls[i].result == .pending || calls[i].result == .none {
            calls[i].result = .off
            changed = true
        }
        if changed { save() }
    }

    /// A chat came on screen (its open settled): results waiting for it go in now.
    func deliverPending(matching matches: (PhoneCallRecord) -> Bool, send: (PhoneResultMessage) -> Void) {
        guard calls.contains(where: { $0.result == .pending }), let setup, !signedOut else { return }
        guard setup.sendsResults else { cancelPendingResults(); return }
        for i in calls.indices where calls[i].result == .pending && matches(calls[i]) {
            let message = PhoneResultMessage(calls[i])
            guard recordDelivery(i, message: message) else { return }
            AppLog.note("phone", "waiting call result sent to its chat")
            send(message)
        }
    }

    // MARK: The sheet and alerts

    func sheetAppeared(_ callID: String) {
        sheets[callID, default: 0] += 1
        if let question = call(callID)?.question { alerted[callID, default: []].formUnion(question.ids) }
    }

    func sheetDisappeared(_ callID: String) {
        let count = (sheets[callID] ?? 0) - 1
        sheets[callID] = count > 0 ? count : nil
        wake(callID)
    }

    func sheetOnScreen(_ callID: String) -> Bool { (sheets[callID] ?? 0) > 0 && appActive() }

    /// A new question while that call's sheet isn't on screen: a local alert (PhoneAlerts), once per question.
    private func alertIfUnseen(_ id: String) {
        guard let call = call(id), call.state != .ending, let question = call.question,
              !question.ids.allSatisfy({ alerted[id]?.contains($0) == true }) else { return }
        alerted[id, default: []].formUnion(question.ids)
        // A repeat of a question already answered goes back on its own (answerRepeat): nothing to ask.
        let key = PhoneTranscript.normalized(question.text)
        guard !call.asked.contains(where: { PhoneTranscript.normalized($0.question) == key && $0.answer != nil }) else { return }
        guard !sheetOnScreen(id) else { return }
        alert(.question(account: accountID, session: call.sessionID, profile: call.profile, call: id, text: question.text))
    }

    // MARK: Talking to the assistant

    /// Sends the owner's answer to the assistant on the call: one tool result per tool call that asked this question,
    /// and one system note, with trigger_response.
    func answer(_ id: String, question: PhoneTranscript.Question, with text: String) async {
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, let i = index(id), calls[i].active, calls[i].state != .ending, !answer.isEmpty,
              calls[i].sendingAnswer == nil, calls[i].question?.id == question.id,
              !calls[i].answered.contains(question.id) else { return }
        let ids = (calls[i].question?.ids ?? question.ids).filter { !calls[i].answered.contains($0) }
        let command = PhoneMessageCommand(ids: ids, words: answer, retry: calls[i].answerCommand)
        calls[i].answerCommand = command
        calls[i].sendingAnswer = question.id
        let sent = await Result.of {
            try await api.deliverAnswer(callControlID: id, toolCallIDs: ids, question: question.text, answer: answer, commandID: command.id)
        }
        guard let j = index(id) else { return }
        calls[j].sendingAnswer = nil
        switch sent {
        case .success:
            calls[j].answered.formUnion(ids)
            calls[j].question = nil
            calls[j].lastAnswer = answer
            calls[j].answerCommand = nil
            if case .answer = calls[j].failedAction { calls[j].issue = nil; calls[j].failedAction = nil }
            calls[j].pendingAnswers = (calls[j].pendingAnswers ?? []) + [calls[j].pendingYou.count]
            calls[j].pendingYou.append(answer)
            let key = PhoneTranscript.normalized(question.text)
            if let k = calls[j].asked.firstIndex(where: { PhoneTranscript.normalized($0.question) == key }) {
                calls[j].asked[k].answer = answer
            } else {
                calls[j].asked.append(PhoneQA(question: question.text, answer: answer))
            }
            save()
        case .failure(let error):
            if case samplehostError.callEnded = error { markOver(id, local: nil) }
            else if calls[j].question?.id == question.id {
                calls[j].issue = "Answer didn’t send. " + phoneMessage(error)
                calls[j].failedAction = .answer(question, answer)
            }
        }
    }

    /// Item 6: "Tell the assistant". Shows the words as a "You" line at once; answers whether they went.
    @discardableResult
    func tell(_ id: String, _ text: String) async -> Bool {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api, let i = index(id), calls[i].active, calls[i].state != .ending, !words.isEmpty,
              !calls[i].sendingMessage else { return false }
        calls[i].sendingMessage = true
        let command = PhoneMessageCommand(words: words, retry: calls[i].messageCommand)
        calls[i].messageCommand = command
        calls[i].pendingYou.append(words)
        let sent = await Result.of { try await api.sendOwnerMessage(callControlID: id, text: words, commandID: command.id) }
        guard let j = index(id) else { return false }
        calls[j].sendingMessage = false
        switch sent {
        case .success:
            calls[j].messageCommand = nil
            if case .tell = calls[j].failedAction { calls[j].issue = nil; calls[j].failedAction = nil }
            calls[j].transcriptChangedAt = now()
            save()
            return true
        case .failure(let error):
            if let k = calls[j].pendingYou.indices.last(where: {
                calls[j].pendingYou[$0] == words && calls[j].pendingAnswers?.contains($0) != true
            }) {
                calls[j].pendingYou.remove(at: k)
                calls[j].pendingAnswers = calls[j].pendingAnswers?.map { $0 > k ? $0 - 1 : $0 }
            }
            if case samplehostError.callEnded = error { markOver(id, local: nil) }
            else if calls[j].active {
                calls[j].issue = "Message didn’t send. " + phoneMessage(error)
                calls[j].failedAction = .tell(words)
            }
            return false
        }
    }

    /// Hangs up once. Repeated taps while it's ending and taps after it ended send nothing.
    func hangup(_ id: String, automatic: Bool = false) async {
        guard let api, let i = index(id), calls[i].active, calls[i].state != .ending else { return }
        let before = calls[i].state
        calls[i].state = .ending
        let command = calls[i].hangupCommandID
        let done = await Result.of { try await api.hangup(callControlID: id, commandID: command) }
        guard let j = index(id) else { return }
        switch done {
        case .success: markOver(id, local: automatic ? .safetyStop : .youHungUp)
        case .failure(let error):
            guard calls[j].state == .ending else { return }
            calls[j].state = before
            calls[j].issue = "Couldn’t end the call. It may still be billed. " + phoneMessage(error)
            calls[j].failedAction = .hangUp
        }
    }

    /// Stops all active watchdogs, pollers, and sleep timers and clears in-memory call state without network calls.
    func stopAndClear() {
        for task in watchdogs.values { task.cancel() }
        for task in sleepTasks.values { task.cancel() }
        for task in pollers.values { task.cancel() }
        watchdogs = [:]; sleepTasks = [:]; pollers = [:]
        refreshing = []; eventsReadAt = [:]; alerted = [:]; sheets = [:]
        placing = false
        dialRetry.completed()
        calls = []
    }

    /// Hangs up every live call (Disconnect), then forgets them.
    func endAll() async {
        for call in calls where call.active { await hangup(call.id) }
        if !hasActiveCall { stopAndClear() }
    }

    /// Settings › Clear call history: every ended call goes (one still on stays).
    func clearHistory() {
        for call in calls where !call.active {
            sleepTasks.removeValue(forKey: call.id)?.cancel()
            pollers.removeValue(forKey: call.id)?.cancel()
        }
        calls.removeAll { !$0.active }
        save()
    }

    func deleteCall(_ id: String) {
        guard let i = index(id), !calls[i].active else { return }
        sleepTasks.removeValue(forKey: id)?.cancel()
        pollers.removeValue(forKey: id)?.cancel()
        eventsReadAt[id] = nil
        calls.remove(at: i)
        save()
    }

    /// Settings › Disconnect: the account's saved calls go with its key.
    func forgetHistory() {
        historySaveFailed = history?.delete(for: accountID) == false
    }

    /// The call is over: as samplehost says (`local` nil) or because the app hung up. Its outcome is read after this.
    private func markOver(_ id: String, local: PhoneLocalEnd?) {
        guard let i = index(id) else { return }
        calls[i].state = .ended
        if calls[i].overAt == nil {
            calls[i].overAt = now()
            calls[i].summaryFinished = false
            calls[i].transcriptFinished = false
        }
        if let local, calls[i].localEnd == nil { calls[i].localEnd = local; calls[i].endNote = local.note }
        calls[i].question = nil
        calls[i].issue = nil
        calls[i].failedAction = nil
        calls[i].messageCommand = nil
        calls[i].answerCommand = nil
        alerted[id] = nil
        watchdogs.removeValue(forKey: id)?.cancel()
        save()
        wake(id)
    }

    /// The app-side backup for `time_limit_secs`: hangs up at `phoneHangupDeadline` while the app runs.
    private func startWatchdog(_ id: String) {
        guard !signedOut else { return }
        watchdogs[id]?.cancel()
        watchdogs[id] = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let call = self.calls.first(where: { $0.id == id }), call.active else { return }
                let remaining = phoneHangupDeadline(placedAt: call.placedAt).timeIntervalSince(self.now())
                if remaining <= 0 {
                    await self.hangup(id, automatic: true)
                    if self.calls.first(where: { $0.id == id })?.active != true { return }
                    try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
                    continue
                }
                let wait: Duration = self.usesCustomClock
                    ? .milliseconds(500)
                    : Duration.seconds(max(0.5, remaining))
                try? await Task.sleep(for: wait, tolerance: self.usesCustomClock ? .zero : PowerPolls.tolerance(for: wait))
            }
        }
    }
}

extension PhoneCallRecord {
    /// retrieve-a-call-status after the end (its `call_duration`), kept for the verdict.
    var endedStatus: samplehostCallStatus? {
        get { duration.map { samplehostCallStatus(call_duration: $0) } }
        set { if let seconds = newValue?.call_duration { duration = seconds } }
    }
}

// MARK: - In the background

/// With a call on, the app asks iOS for background time and keeps polling for as long as it allows. Honest limit:
/// once iOS suspends the app nothing is polled (no server can do it for us); the owner gets one alert when the time
/// runs out, and the watch resumes when the app is opened again.
@MainActor enum PhoneBackgroundWatch {
    private static var installed = false
    /// `BackgroundTime` always ends the task: here, or when iOS takes the time back (it stays set until the app
    /// is opened again, so one stretch in the background asks once).
    private static var time: BackgroundTime?

    static func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { begin() }
        }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                end()
                for controller in PhoneCallController.all { controller.wake() }
            }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                for controller in PhoneCallController.all { controller.wake() }
            }
        }
    }

    private static func begin() {
        guard time == nil, PhoneCallController.all.contains(where: \.watching) else { return }
        AppLog.note("phone", "background watch began")
        time = BackgroundTime.begin("hq.phone-call") {
            AppLog.note("phone", "background time ran out")
            for controller in PhoneCallController.all {
                guard let call = controller.calls.first(where: \.active) else { continue }
                controller.alert(.stillGoing(account: controller.accountID, session: call.sessionID,
                                             profile: call.profile, call: call.id))
            }
        }
    }

    /// Ends the background time once nothing is watched any more.
    static func update() {
        guard time != nil, !PhoneCallController.all.contains(where: \.watching) else { return }
        end()
    }

    private static func end() {
        time?.end()
        time = nil
    }
}
