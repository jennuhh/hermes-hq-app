// Dictation (docs/spec/3x-talk.md §8, row L541): "Dictate with Hermes" records the person, sends the take to the
// gateway's speech to text and types the words into the composer's field. Nothing is sent to the bot. One dictation
// app-wide; a conversation starting anywhere, the chat leaving the screen, the app leaving the screen or a phone call
// cancels it without a card. [live words] With Live Words on, the words show above the row as they are said and are
// the words typed: the gateway transcribes only when this device heard none (docs/spec/3x-live-words.md §3.3). With
// Words From set to Hermes, the words come from the gateway's live speech to text as the take records (§2.3).
// [question-dictate] #438: a take types into the composer's field, or into a bot's question card's answer field
// (`QuestionDictation`); its `owner` says which, so neither one's row shows for the other's take.

import AVFoundation
import UIKit

/// A character edit invalidates even a pending Send, including edit-then-undo. Attribute-only
/// TextKit passes (theme, autocorrect highlighting) do not change the draft revision.
@MainActor final class DictationDraft: NSObject {
    private let matches: @MainActor () -> Bool
    private var edited = false
    private var trayObservation: AttachmentCenter.Observation?

    init(_ field: UITextView? = nil, isCurrent: @escaping @MainActor () -> Bool = { true }) {
        if let field {
            let original = field.text ?? ""
            matches = { [weak field] in field?.text == original && isCurrent() }
        } else {
            matches = isCurrent
        }
        super.init()
        guard let field else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(changed(_:)),
            name: NSTextStorage.didProcessEditingNotification, object: field.textStorage)
    }

    @objc func invalidate() { edited = true }

    @objc private func changed(_ note: Notification) {
        if let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) { edited = true }
    }

    /// Remember membership changes even if the user removes the new chip again.
    /// Upload progress alone does not change the draft.
    func observeTray(_ center: AttachmentCenter, scope: String) {
        let ids = center.draft(scope).attachments.map(\.id)
        trayObservation = center.observeDraft(scope) { [weak self, weak center] in
            if center?.draft(scope).attachments.map(\.id) != ids { self?.edited = true }
        }
    }

    var unchanged: Bool { !edited && matches() }
}

@MainActor final class DictationController {
    static let shared = DictationController()
    /// Started, stopped, or moved between phases (object: the controller).
    static let didChange = Notification.Name("hq.dictation.changed")
    /// The elapsed time and the meter, about 15 times a second while recording.
    static let levelChanged = Notification.Name("hq.dictation.level")
    /// [live words] The words heard so far changed (object: the controller).
    static let wordsChanged = Notification.Name("hq.dictation.words")

    nonisolated enum Phase: Equatable, Sendable { case idle, starting, recording, transcribing }

    // MARK: Words (`V:app/chat/composer/hooks/use-voice-recorder.ts`)

    /// Try Again starts a new dictation, as after a failed transcription: recording again is the next step.
    static let noSpeech = MemoNotice(tone: .warning, title: "No Speech Detected", message: "Try recording again.", action: .retryDictation)
    static let speechToTextOff = MemoNotice(
        tone: .warning, title: "Voice Unavailable",
        message: "Speech to Text is off on your gateway. Turn it on in Settings › Voice › Speech to Text, then try again.",
        action: .voiceSettings)

    static func microphoneOff(app: String = MemoNotice.appName) -> MemoNotice {
        MemoNotice(tone: .warning, title: "Microphone Access Is Off",
                   message: "Turn on Microphone for \(app) in \(PrivacySettingsLink.place) to dictate.", action: .openSettings)
    }

    static func recordingFailed(_ reason: String) -> MemoNotice {
        MemoNotice(tone: .error, title: "Voice Recording Failed", message: reason)
    }

    static func transcriptionFailed(_ raw: VoiceFailure) -> MemoNotice {
        let failure = VoicePlainWords.plain(raw, .transcription)
        return MemoNotice(tone: .error, title: "Voice Transcription Failed", message: failure.reason, detail: failure.detail, action: .retryDictation)
    }

    // MARK: What tests swap

    var makeRecorder: @MainActor () -> any DictationCapturing = { DictationRecorder() }
    var loadConfig: @MainActor (any DictationSource) async -> TalkConfig = { source in
        await VoiceGateway.config(client: source.voiceClient, profile: source.profile.isEmpty ? nil : source.profile)
    }
    var transcribe: @MainActor (any DictationSource, DictationTake) async -> Result<String, VoiceFailure> = { source, take in
        await VoiceGateway.transcribe(client: source.voiceClient, file: take.url, mime: take.mime, profile: source.profile.isEmpty ? nil : source.profile)
    }
    /// Whether on-device Live Words is already ready to listen without calling gateway STT.
    var canListenLocally: @MainActor () -> Bool = { LiveWords.isOn && LiveWords.source == .device && LiveWords.canListen }
    var holdsLeases = true
    /// [live words] What hears a take as it's recorded, and whether the microphone is tapped for it (as for memos).
    /// nil: `LiveWords.listen`, with the gateway behind it when Words From is Hermes.
    var makeWords: (@MainActor (@escaping @MainActor (LiveWordsText) -> Void) -> (any LiveWordsListening)?)?
    var tapsMicrophone = true
    var isOnScreen: @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    var now: @MainActor () -> TimeInterval = { CACurrentMediaTime() }
    var haptics = true
    /// A card for the chat that dictated (the memo recorder's notice card shows it).
    var onNotice: @MainActor (_ scope: String, _ notice: MemoNotice) -> Void = { MemoController.shared.post($1, scope: $0) }
    /// Seconds counted per real second (the stress runs shorten the limit with it).
    var clockScale = 1.0

    @MainActor private final class Take {
        let source: any DictationSource
        /// [question-dictate] What the words are for: nil, the chat's composer; else the question card's or Kanban
        /// comment's dictation host.
        let owner: AnyObject?
        let recorder: any DictationCapturing
        let onNotice: (@MainActor (MemoNotice) -> Void)?
        let onSend: (@MainActor (String) -> Void)?
        let onLimit: (@MainActor () -> Void)?
        let deliver: @MainActor (String) -> Void
        var phase = Phase.starting
        var wantsSend = false
        var draft: DictationDraft?
        let scope: String
        let profile: String
        let sessionID: String?
        var canDeliver: Bool {
            source.memoScope == scope && source.profile == profile &&
                (source as? any ChatVoiceTurns)?.storedSessionId == sessionID && draft?.unchanged != false
        }
        var finishing: Task<Void, Never>?
        var skippedConfigCheck = false
        var heldBackground = false
        var limit = Double(TalkConfig().maxRecordingSeconds)
        var startedAt: TimeInterval?
        /// The length when recording stopped.
        var stoppedAt: TimeInterval?
        var leased = false
        /// The last seconds' warning was given (`secondsLeft`).
        var warned = false
        /// Still starting after `startingShownAfter`: the row shows "Starting…".
        var startingShown = false
        var file: URL?
        /// [live words] What hears the take, and the microphone tap that feeds it.
        var listener: (any LiveWordsListening)?
        var mic: LiveWordsMic?

        init(source: any DictationSource, owner: AnyObject?, recorder: any DictationCapturing,
             onNotice: (@MainActor (MemoNotice) -> Void)?, onSend: (@MainActor (String) -> Void)?,
             onLimit: (@MainActor () -> Void)?, deliver: @escaping @MainActor (String) -> Void) {
            self.source = source
            scope = source.memoScope
            profile = source.profile
            sessionID = (source as? any ChatVoiceTurns)?.storedSessionId
            self.owner = owner
            self.recorder = recorder
            self.onNotice = onNotice
            self.onSend = onSend
            self.onLimit = onLimit
            self.deliver = deliver
        }
    }

    private var take: Take?
    private var ticker: Timer?
    private var observers: [any NSObjectProtocol] = []
    /// Dictations ever started and words ever delivered (tests and the probe read them).
    private(set) var started = 0
    private(set) var delivered = 0
    private(set) var lastWords = ""
    /// [live words] Preview only, including while the gateway settles after Stop.
    private(set) var words = LiveWordsText()
    /// Dictations whose words came from this device, not the gateway (tests read them).
    private(set) var heardHere = 0
    /// One level per 100 ms of the take (for the live waveform), newest last; the newest 600 are kept.
    private(set) var levels: [Double] = []
    private var levelSamples = 0

    init(eventCenter center: NotificationCenter = .default) {
        // [#602] Keep an active recording running when switching to another app (UIBackgroundModes includes audio).
        // Only cancel if the app left the screen before recording actually started (iOS won't start new mic input in background).
        observers.append(center.addObserver(forName: UIScene.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleDidEnterBackground() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            MainActor.assumeIsolated {
                guard raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                self?.cancelRecording(why: "a call or Siri took the microphone")
            }
        })
        observers.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelRecording(why: "\(DeviceWord.system) reset its audio services") }
        })
    }

    // MARK: Reading

    var phase: Phase { take?.phase ?? .idle }
    var isActive: Bool { take != nil }
    func isActive(in source: (any DictationSource)?) -> Bool { source != nil && take?.source === source }
    /// [question-dictate] A take for `source` types into `owner` (nil: the chat's composer).
    func isActive(in source: (any DictationSource)?, for owner: AnyObject?) -> Bool { isActive(in: source) && take?.owner === owner }
    /// [question-dictate] A take types into `owner`, whatever its source.
    func isActive(for owner: AnyObject) -> Bool { take?.owner === owner }
    /// The limit of the dictation that runs, in seconds.
    var limit: Double { take?.limit ?? 0 }

    /// Seconds recorded so far (it stands still while the words are fetched).
    var elapsed: TimeInterval {
        guard let take, let startedAt = take.startedAt else { return 0 }
        return max(0, ((take.stoppedAt ?? now()) - startedAt) * clockScale)
    }

    var level: Double { take?.phase == .recording ? take?.recorder.level ?? 0 : 0 }

    /// A start that takes a while (the voice settings read from a slow gateway, nothing saved yet) shows the row as
    /// "Starting…" after this long: nothing showed at all, and tapping again did nothing. A quick start never flashes it.
    static let startingShownAfter: Duration = .milliseconds(400)
    var startingShown: Bool { take?.startingShown ?? false }

    /// [live words] This device listens to the take: the composer's words row opens at once ("Listening…").
    var hearsWords: Bool { take?.listener != nil }

    /// [live words] What the words row above a dictation row shows now (docs/spec/3x-live-words.md §3.3):
    /// "Listening…" until the first word while this device listens; once it stops, only words keep the row. nil: no row.
    /// The composer's row and [question-dictate] the question card's read it alike.
    var heardRow: (words: LiveWordsText, listening: Bool)? {
        guard take != nil else { return nil }
        switch phase {
        case .recording:
            let listening = hearsWords
            return listening || !words.isEmpty ? (words, listening) : nil
        case .transcribing:
            // The entire preview is provisional. Only finish() or file STT may supply a Send.
            return words.isEmpty ? nil : (LiveWordsText(pending: words.whole), false)
        case .idle, .starting:
            return nil
        }
    }

    /// "0:07".
    nonisolated static func clock(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.isFinite ? seconds : 0))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    /// What VoiceOver reads for the row.
    nonisolated static func spoken(phase: Phase, elapsed: TimeInterval, limit: Double = 0) -> String {
        if phase == .transcribing { return "Finishing" }
        if phase == .starting { return "Starting dictation" }
        guard let left = secondsLeft(elapsed: elapsed, limit: limit) else { return "Dictating, \(clock(elapsed))" }
        return "Dictating, \(clock(elapsed)), \(left) \(left == 1 ? "second" : "seconds") left"
    }

    /// The last seconds before the limit (ten, or half of a shorter limit), whole and rounded up; nil before them. The
    /// row counts them down and a warning is felt once: it stopped at 2:00 with no warning at all.
    nonisolated static func secondsLeft(elapsed: TimeInterval, limit: Double) -> Int? {
        guard limit > 0, elapsed.isFinite else { return nil }
        let left = limit - elapsed
        guard left > 0, left <= min(10, limit / 2) else { return nil }
        return Int(left.rounded(.up))
    }

    // MARK: Asking

    /// "Dictate with Hermes" or the composer mic in Dictate mode. `deliver` gets the words (trimmed, never empty) when
    /// stopped for editing; `onSend` (when provided and `send()` is called) gets them to send right away. `owner`: what
    /// they are typed into, nil for the chat's composer ([question-dictate] the question card and Kanban comments pass
    /// their own host). `onNotice`: non-chat surfaces handle failure/warning cards themselves; nil posts through
    /// `self.onNotice`.
    func start(in source: any DictationSource, for owner: AnyObject? = nil,
               draft: DictationDraft? = nil,
               onNotice: (@MainActor (MemoNotice) -> Void)? = nil,
               onSend: (@MainActor (String) -> Void)? = nil,
               onLimit: (@MainActor () -> Void)? = nil,
               deliver: @escaping @MainActor (String) -> Void) {
        guard take == nil else { return }
        guard isOnScreen() else {
            VoiceEvents.note("dictation did not start: the app is not on screen")
            AppLog.note("talk", "dictation \(AppLog.tag(source.memoScope)) refused: app not on screen")
            return
        }
        levels = []
        levelSamples = 0
        let take = Take(source: source, owner: owner, recorder: makeRecorder(), onNotice: onNotice, onSend: onSend, onLimit: onLimit, deliver: deliver)
        take.draft = draft
        self.take = take
        started += 1
        KeepAwake.hold(.dictation)
        // If local Live Words isn't ready yet (or had a transient error earlier), retry preparing it for the next take.
        if LiveWords.isOn, LiveWords.source == .device, !LiveWords.canListen { LiveWords.prepare(.use) }
        VoiceEvents.note("dictation: starting")
        AppLog.trace("talk", "dictation \(AppLog.tag(source.memoScope)) starting")
        publish()
        Task { [weak self] in await self?.begin(take) }
        Task { [weak self, weak take] in
            try? await Task.sleep(for: Self.startingShownAfter)
            guard let self, let take, self.take === take, take.phase == .starting else { return }
            take.startingShown = true
            self.publish()
        }
    }

    private func begin(_ take: Take) async {
        // When on-device Live Words is already ready, start recording right away without blocking on gateway config
        // or requiring gateway Speech to Text to be enabled. If local hears nothing, `finish` checks gateway STT then.
        if canListenLocally() {
            take.skippedConfigCheck = true
            let profile = take.source.profile.isEmpty ? nil : take.source.profile
            let known = VoiceGateway.knownConfig(client: take.source.voiceClient, profile: profile)
            take.limit = Double((known ?? TalkConfig()).maxRecordingSeconds)
        } else {
            let config = await loadConfig(take.source)
            guard self.take === take else { return }
            guard config.sttEnabled else {
                fail(take, Self.speechToTextOff, why: "Speech to Text is off")
                return
            }
            take.limit = Double(config.maxRecordingSeconds)
        }
        do {
            // The microphone prompt, then the audio session. A conversation that holds it ends first (§2.4).
            try await take.recorder.begin()
        } catch {
            guard self.take === take else { return }
            switch error as? DictationCaptureError {
            case .denied: fail(take, Self.microphoneOff(), why: "microphone access is off")
            case .cancelled: close(take)
            case .failed(let reason): fail(take, Self.recordingFailed(reason), why: reason)
            case nil: fail(take, Self.recordingFailed(error.localizedDescription), why: error.localizedDescription)
            }
            return
        }
        guard self.take === take else {
            take.recorder.cancel()
            return
        }
        guard isOnScreen() else {
            cancel(why: "the app left the screen while it started")
            return
        }
        // Start Live Words and its mic tap before switching to `.recording` so initial spoken words aren't clipped
        // and a tap failure never leaves a stuck "Listening…" bar with zero words.
        await startWords(take)   // [live words]
        guard self.take === take else { return }
        guard isOnScreen() else {
            cancel(why: "the app left the screen while it started")
            return
        }
        take.phase = .recording
        take.startedAt = now()
        take.heldBackground = true
        take.source.voiceClient.holdThroughBackground(true)
        if holdsLeases && !take.skippedConfigCheck {
            take.leased = true
            VoiceGateway.lease(client: take.source.voiceClient, kind: .stt, lease: .voiceInput, active: true, profile: take.source.profile.isEmpty ? nil : take.source.profile)
        }
        if haptics { Haptics.play(.selection) }
        VoiceEvents.note("dictation: recording (limit \(Int(take.limit)) s)")
        AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) recording (limit \(Int(take.limit))s)")
        startTicker()
        publish()
    }

    /// Stop on the row (■), Done, or the limit: finishes recording and delivers the words to the field to edit.
    func done() { stopAndFinish(wantsSend: false) }

    /// Primary Send (↑) or Send on Release: finishes recording, settles/transcribes the words, and sends them right away.
    func send() { stopAndFinish(wantsSend: true) }

    private func stopAndFinish(wantsSend: Bool) {
        guard let take else { return }
        switch take.phase {
        case .starting:
            cancel(why: "stopped before it started")
        case .recording:
            take.wantsSend = wantsSend
            take.phase = .transcribing
            take.stoppedAt = now()
            stopTicker()
            publish()
            guard self.take === take else { return }
            take.finishing = Task { [weak self] in await self?.finish(take) }
        case .transcribing, .idle:
            break
        }
    }

    private func finish(_ take: Take) async {
        // [#602] Hold a short background task so hitting the limit while in another app still finishes transcribing.
        let bgTask = BackgroundTaskHolder()
        _ = bgTask.begin(name: "hq.dictation.finish") {}
        defer { bgTask.end() }
        // [live words] Drain the mic tap BEFORE closing the listener so trailing spoken buffers are never dropped.
        if let mic = take.mic {
            take.mic = nil
            await AudioWork.perform { mic.stop() }
        }
        guard self.take === take else { return }
        let heard = take.listener
        let settling = Task { await Self.settledWords(heard) }
        let recorded = await take.recorder.finish()
        let said = await settling.value
        guard self.take === take else {
            if let recorded { TalkCaptureCore.discard(recorded.url) }
            return
        }
        take.listener = nil
        if let recorded { take.file = recorded.url }
        let result: Result<String, VoiceFailure>
        if let said {
            // The words on screen are the words typed: no gateway speech to text.
            heardHere += 1
            // "as it recorded": this device's words, or Hermes' live ones (Voice Diagnostics' Live words row says which).
            VoiceEvents.note("dictation: words heard as it recorded")
            AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)): words heard as it recorded (\(LiveWords.diagnosticsLine))")
            result = .success(said)
        } else {
            guard let recorded else {
                fail(take, Self.recordingFailed("Nothing was recorded."), why: "nothing was recorded")
                return
            }
            if take.skippedConfigCheck {
                let config = await loadConfig(take.source)
                guard self.take === take else { return }
                guard config.sttEnabled else {
                    fail(take, Self.speechToTextOff, why: "Speech to Text is off")
                    return
                }
            }
            VoiceEvents.note("dictation: transcribing \(Int(recorded.seconds.rounded())) s\(heard == nil ? "" : " (this device heard no words)")")
            AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) transcribing \(Int(recorded.seconds.rounded()))s")
            result = await transcribe(take.source, recorded)
            // Cancelled while the words were on their way: they are dropped, and `close` already deleted the file.
            guard self.take === take else { return }
        }
        let scope = take.source.memoScope
        close(take)
        switch result {
        case .success(let words):
            guard take.canDeliver else { return }
            let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                VoiceEvents.note("dictation: no speech detected")
                AppLog.trace("talk", "dictation \(AppLog.tag(scope: scope)): no speech detected")
                if haptics { Haptics.play(.warning) }
                postNotice(for: take, Self.noSpeech)
            } else if take.wantsSend, let onSend = take.onSend {
                VoiceEvents.note("dictation: \(trimmed.count) characters sent")
                AppLog.trace("talk", "dictation \(AppLog.tag(scope: scope)): \(trimmed.count) characters sent")
                delivered += 1
                lastWords = trimmed
                onSend(trimmed)
            } else {
                VoiceEvents.note("dictation: \(trimmed.count) characters typed")
                AppLog.trace("talk", "dictation \(AppLog.tag(scope: scope)): \(trimmed.count) characters typed")
                delivered += 1
                lastWords = trimmed
                take.deliver(trimmed)
                if haptics { Haptics.play(.success) }
            }
        case .failure(let failure):
            VoiceEvents.note("dictation: transcription failed: \(failure.reason)")
            AppLog.note("talk", "dictation \(AppLog.tag(scope: scope)) transcription failed: \(AppLog.scrub(failure.reason))")
            if haptics { Haptics.play(.error) }
            postNotice(for: take, Self.transcriptionFailed(failure))
        }
    }

    /// ✕ on the row, and everything that takes the microphone or the screen away: the audio is thrown away and nothing
    /// is typed. No card.
    func cancel() { cancel(why: "cancelled") }

    /// Cancels a dictation that belongs to `source` (its screen left, a question took the composer's place), whatever
    /// field it types into.
    func cancel(in source: (any DictationSource)?) {
        guard isActive(in: source) else { return }
        cancel(why: "its chat gave up the composer")
    }

    /// [question-dictate] Cancels the take that types into `owner` (the question card or Kanban task was sent, skipped,
    /// minimized, switched or left the screen), and no other.
    func cancel(for owner: AnyObject, why: String) {
        guard isActive(for: owner) else { return }
        cancel(why: why)
    }

    /// [#602] Entering background keeps an active recording (or transcribing take) alive under UIBackgroundModes=audio,
    /// so the user can keep dictating while switching to another app. A take still starting before the mic opened is cancelled.
    private func handleDidEnterBackground() {
        guard let take else { return }
        switch take.phase {
        case .starting:
            cancel(why: "the app left the screen before recording started")
        case .recording:
            VoiceEvents.note("dictation continuing in background")
            AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) continuing in background")
        case .transcribing:
            VoiceEvents.note("dictation kept: the app left the screen after it finished recording")
            AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) kept while transcribing in background")
        case .idle:
            break
        }
    }

    /// A call, Siri, or the audio services reset: one that is Transcribing has finished with the microphone and goes on;
    /// one that is recording with Live Words already heard puts those words safely into the field (never sending);
    /// otherwise it cancels cleanly without a card.
    private func cancelRecording(why: String) {
        if let take, take.phase == .transcribing {
            VoiceEvents.note("dictation kept: \(why) after it finished recording")
            AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) kept: \(AppLog.scrub(why)) while transcribing")
            return
        }
        if let take, take.phase == .recording {
            let heard = words.whole.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty {
                VoiceEvents.note("dictation interrupted (\(why)): keeping \(heard.count) heard characters")
                AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) interrupted (\(AppLog.scrub(why))): keeping \(heard.count) heard characters")
                take.recorder.cancel()
                close(take)
                guard take.canDeliver else { return }
                delivered += 1
                heardHere += 1
                lastWords = heard
                take.deliver(heard)
                return
            }
        }
        cancel(why: why)
    }

    private func cancel(why: String) {
        guard let take else { return }
        VoiceEvents.note("dictation cancelled: \(why)")
        AppLog.trace("talk", "dictation \(AppLog.tag(take.source.memoScope)) cancelled: \(AppLog.scrub(why))")
        take.finishing?.cancel()
        take.recorder.cancel()
        close(take)
    }

    private func fail(_ take: Take, _ notice: MemoNotice, why: String) {
        VoiceEvents.note("dictation stopped: \(why)")
        AppLog.note("talk", "dictation \(AppLog.tag(take.source.memoScope)) failed to start: \(AppLog.scrub(why))")
        take.recorder.cancel()
        close(take)
        if haptics { Haptics.play(notice.tone == .error ? .error : .warning) }
        postNotice(for: take, notice)
    }

    private func postNotice(for take: Take, _ notice: MemoNotice) {
        if let custom = take.onNotice { custom(notice) } else { onNotice(take.scope, notice) }
    }

    /// Always at the end: the lease, the background socket hold, the screen lock, the ticker and the take's file.
    private func close(_ take: Take) {
        guard self.take === take else { return }
        self.take = nil
        take.finishing = nil
        stopTicker()
        levels = []
        levelSamples = 0
        dropWords(take)   // [live words]
        if take.heldBackground {
            take.heldBackground = false
            take.source.voiceClient.holdThroughBackground(false)
        }
        if take.leased { VoiceGateway.lease(client: take.source.voiceClient, kind: .stt, lease: .voiceInput, active: false, profile: take.source.profile.isEmpty ? nil : take.source.profile) }
        KeepAwake.release(.dictation)
        if let file = take.file { TalkCaptureCore.discard(file) }
        publish()
    }

    // MARK: [live words] Words as the take is recorded (docs/spec/3x-live-words.md §3.3)

    /// A listener and its microphone tap for the take that just started recording (nothing when Live Words can't run:
    /// the gateway transcribes it then). Awaits mic tap activation so first words aren't clipped and a failed tap
    /// drops the listener cleanly instead of leaving a dead "Listening…" row.
    private func startWords(_ take: Take) async {
        let source = take.source
        let make = makeWords ?? { LiveWords.listen(hermes: GatewayWordsLink.forTake(client: source.voiceClient, profile: source.profile), onText: $0) }
        guard let listener = make({ [weak self, weak take] text in
            guard let self, let take, self.take === take, take.listener != nil else { return }
            if take.phase == .transcribing && text.isEmpty { return }
            self.words = text
            NotificationCenter.default.post(name: Self.wordsChanged, object: self)
        }) else { return }
        take.listener = listener
        guard tapsMicrophone else {
            NotificationCenter.default.post(name: Self.wordsChanged, object: self)
            return
        }
        #if DEBUG
        if LiveWords.debugScript != nil {
            NotificationCenter.default.post(name: Self.wordsChanged, object: self)
            return   // the stand-in hears its script without a microphone
        }
        #endif
        let mic = LiveWordsMic()
        take.mic = mic
        #if DEBUG
        if let file = LiveWords.debugFile {
            let started = await AudioWork.perform { mic.start(file: file, listener) }
            guard self.take === take else { AudioWork.later { mic.stop() }; return }
            if !started {
                take.mic = nil
                take.listener = nil
                listener.cancel()
            } else {
                NotificationCenter.default.post(name: Self.wordsChanged, object: self)
            }
            return
        }
        #endif
        let started = await AudioWork.perform { mic.start(listener) }
        guard self.take === take else {
            AudioWork.later { mic.stop() }
            return
        }
        if !started {
            VoiceEvents.note("dictation words: the microphone tap didn’t start")
            take.mic = nil
            take.listener = nil
            listener.cancel()
            return
        }
        NotificationCenter.default.post(name: Self.wordsChanged, object: self)
    }

    private func stopMic(_ take: Take) {
        guard let mic = take.mic else { return }
        take.mic = nil
        AudioWork.later { mic.stop() }
    }

    /// The take is over: its listener (if still held) is cancelled and the words row clears.
    private func dropWords(_ take: Take) {
        stopMic(take)
        take.listener?.cancel()
        take.listener = nil
        guard !words.isEmpty else { return }
        words = LiveWordsText()
        NotificationCenter.default.post(name: Self.wordsChanged, object: self)
    }

    /// What `heard` settled on (nil: nothing heard it, or no words; the gateway transcribes then).
    private nonisolated static func settledWords(_ heard: (any LiveWordsListening)?) async -> String? {
        guard let heard else { return nil }
        let said = await heard.finish().trimmingCharacters(in: .whitespacesAndNewlines)
        return said.isEmpty ? nil : said
    }

    // MARK: The clock

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard let take, take.phase == .recording else { return }
        let seconds = elapsed
        if seconds >= take.limit {
            VoiceEvents.note("dictation: reached the \(Int(take.limit)) s limit")
            if let onLimit = take.onLimit { onLimit() } else { done() }
            return
        }
        let current = take.recorder.level
        let want = Int(seconds * 10)
        if want > levelSamples {
            levels.append(contentsOf: repeatElement(current, count: min(want - levelSamples, 64)))
            levelSamples = want
            if levels.count > 600 { levels.removeFirst(levels.count - 600) }
        }
        if !take.warned, let left = Self.secondsLeft(elapsed: seconds, limit: take.limit) {
            take.warned = true
            VoiceEvents.note("dictation: \(left) s before the limit")
            if haptics { Haptics.play(.warning) }
            HQAnnounce.say("\(left) seconds left")
        }
        NotificationCenter.default.post(name: Self.levelChanged, object: self)
    }

    private func publish() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    // MARK: Tests and screenshots

    #if DEBUG
    func resetForTests() {
        cancel(why: "reset")
        started = 0
        delivered = 0
        heardHere = 0
        lastWords = ""
        levels = []
        levelSamples = 0
        clockScale = 1
    }

    var debugSnapshot: [String: Any] {
        let name = switch phase {
        case .idle: "idle"
        case .starting: "starting"
        case .recording: "recording"
        case .transcribing: "transcribing"
        }
        return ["dictation": name, "dictations": started, "dictated": delivered, "dictationWords": lastWords,
                "dictationLimit": Int(limit)]
    }
    #endif
}
