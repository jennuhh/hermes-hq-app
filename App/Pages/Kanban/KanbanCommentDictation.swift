// Dictation into a Kanban task's comment box (docs/spec/3x-talk.md §8, 1x-pages.md §4.6): the comment field carries a
// mic beside Send. It uses the app's single `DictationController` under the `.dictation` audio owner, so the audio
// session, Words From, Language, Live Words, limit, warm-up lease and failure cards match the chat composer and the
// question card; only where the words land differs. Each take's owner is this task's `KanbanCommentDictation`, so no
// chat composer row shows for it.
//
//     [ Live words heard so far (or "Listening…") ]
//     ( ✕ )   ● Dictating  0:07   ▂▅█▅▂                    [ Done ]
//
// It ends as the composer's does (Done, ✕, the limit, a call, a conversation taking the mic), and also when the task
// leaves the screen, opens a linked task, switches away from Comments, or is archived/deleted. One dictation runs
// app-wide: while another records, this mic is dimmed.

import SwiftUI
import UIKit

/// Gateway context for dictating into a Kanban task's comments (uses the gateway's default Speech to Text profile).
@MainActor final class KanbanDictationSource: DictationSource {
    let memoScope: String
    let profile = ""
    let voiceClient: any GatewayClient

    init(accountId: String, taskId: String, client: any GatewayClient) {
        self.memoScope = "\(accountId)|kanban|\(taskId)"
        self.voiceClient = client
    }
}

/// One Kanban task sheet/panel's dictation into its comment field. Owned by `KanbanTaskModel`.
@MainActor @Observable
final class KanbanCommentDictation {
    @ObservationIgnored var controller: DictationController
    @ObservationIgnored var source: () -> (any DictationSource)?
    @ObservationIgnored var isAvailable: () -> Bool
    @ObservationIgnored var isOnScreen: () -> Bool
    @ObservationIgnored var currentTaskKey: () -> String
    @ObservationIgnored var commentRevision: () -> Int
    @ObservationIgnored var onDeliver: (String) -> Void
    @ObservationIgnored var onOpenVoiceSettings: () -> Void
    /// Tests swap this so starting a fake dictation never triggers a real SpeechAnalyzer model check.
    @ObservationIgnored var prepareWords: () -> Void = { LiveWords.prepare() }

    private(set) var phase: DictationController.Phase = .idle
    private(set) var startingShown = false
    private(set) var otherActive = false
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Double = 0
    private(set) var limit: Double = 0
    private(set) var heard: (words: LiveWordsText, listening: Bool)?
    /// Persistent warning or failure card (stays until dismissed, acted on, or the task changes).
    var notice: MemoNotice?

    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var wasShowingRow = false

    init(
        controller: DictationController = .shared,
        source: @escaping () -> (any DictationSource)?,
        isAvailable: @escaping () -> Bool,
        isOnScreen: @escaping () -> Bool,
        currentTaskKey: @escaping () -> String,
        commentRevision: @escaping () -> Int,
        onDeliver: @escaping (String) -> Void,
        onOpenVoiceSettings: @escaping () -> Void = {}
    ) {
        self.controller = controller
        self.source = source
        self.isAvailable = isAvailable
        self.isOnScreen = isOnScreen
        self.currentTaskKey = currentTaskKey
        self.commentRevision = commentRevision
        self.onDeliver = onDeliver
        self.onOpenVoiceSettings = onOpenVoiceSettings
        observe()
        refresh()
    }

    isolated deinit {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: DictationController.didChange, object: controller, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        })
        observers.append(center.addObserver(forName: DictationController.levelChanged, object: controller, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.showsRow else { return }
                self.elapsed = self.controller.elapsed
                self.level = self.controller.level
                self.limit = self.controller.limit
            }
        })
        observers.append(center.addObserver(forName: DictationController.wordsChanged, object: controller, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.showsRow else { return }
                self.heard = self.controller.heardRow
            }
        })
    }

    // MARK: Reading

    /// A take records or transcribes for this task's comment box.
    var isActive: Bool { controller.isActive(for: self) }

    /// The inline row shows once the microphone records, or as "Starting…" when a slow gateway delays the start.
    var showsRow: Bool { isActive && (phase != .starting || startingShown) }

    /// Can start a new dictation here now (voice available, task on screen, and no other dictation running app-wide).
    var canBegin: Bool { isAvailable() && isOnScreen() && !controller.isActive && source() != nil }

    /// The mic button is interactive when no dictation is running here or elsewhere.
    var micEnabled: Bool { !otherActive && !isActive }

    // MARK: Actions

    func begin() {
        notice = nil
        guard canBegin, let source = source() else { return }
        let key = currentTaskKey()
        prepareWords()
        AppLog.trace("pages", "dictating into kanban comment")
        let revision = commentRevision()
        let scope = source.memoScope
        let draft = DictationDraft { [weak self] in
            guard let self else { return false }
            return self.currentTaskKey() == key && self.commentRevision() == revision &&
                self.source()?.memoScope == scope && self.isOnScreen() && self.isAvailable()
        }
        controller.start(in: source, for: self, draft: draft, onNotice: { [weak self] notice in
            guard let self, self.currentTaskKey() == key else { return }
            self.notice = notice
        }) { [weak self] words in
            guard let self, self.currentTaskKey() == key, self.isOnScreen() else { return }
            self.onDeliver(words)
        }
    }

    func done() {
        guard isActive else { return }
        controller.done()
    }

    func cancel(why: String = "cancelled") {
        controller.cancel(for: self, why: why)
    }

    func dismissNotice() {
        notice = nil
    }

    func handleNoticeAction(_ action: MemoNotice.Action) {
        notice = nil
        switch action {
        case .openSettings:
            PrivacySettingsLink.open(.microphone)
        case .voiceSettings:
            onOpenVoiceSettings()
        case .retryDictation:
            begin()
        case .retry, .retryTalk:
            break
        }
    }

    // MARK: Pure helpers

    /// Appends dictated `words` to `current` comment text using the composer's exact spacing rules.
    nonisolated static func insert(_ words: String, into current: String) -> String {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return current }
        return ComposerView.dictationInsert(
            into: current,
            selection: NSRange(location: (current as NSString).length, length: 0),
            words: trimmed
        ).text
    }

    /// Splits live words into settled/firm text and up to `LiveWordsView.freshWords` trailing tentative words.
    static func liveWordsParts(_ text: LiveWordsText) -> (firm: String, fresh: String) {
        let unsure = text.pending.split(separator: " ").map(String.init)
        let fresh = unsure.suffix(LiveWordsView.freshWords).joined(separator: " ")
        let firm = LiveWordsText.join(text.settled, unsure.dropLast(LiveWordsView.freshWords).joined(separator: " "))
        return (firm, fresh)
    }

    // MARK: Sync

    private func refresh() {
        let mine = isActive
        otherActive = controller.isActive && !mine
        if mine {
            phase = controller.phase
            startingShown = controller.startingShown
            elapsed = controller.elapsed
            level = controller.level
            limit = controller.limit
            heard = controller.heardRow
        } else {
            phase = .idle
            startingShown = false
            elapsed = 0
            level = 0
            limit = 0
            heard = nil
        }
        let showing = showsRow
        if showing != wasShowingRow {
            wasShowingRow = showing
            if showing {
                HQAnnounce.say(DictationController.spoken(phase: phase, elapsed: elapsed, limit: limit))
            }
        }
    }
}

// MARK: - Inline dictation row

/// The dictation row in the Kanban comment box's place, with live words heard above it.
struct KanbanDictationRowView: View {
    var dictation: KanbanCommentDictation
    var panel: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private var transcribing: Bool { dictation.phase == .starting || dictation.phase == .transcribing }
    private var titleText: String {
        switch dictation.phase {
        case .starting: "Starting…"
        case .transcribing: "Transcribing"
        case .recording, .idle: "Dictating"
        }
    }
    private var countdown: Bool {
        !transcribing && DictationController.secondsLeft(elapsed: dictation.elapsed, limit: dictation.limit) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            if let heard = dictation.heard {
                liveWordsPreview(heard)
            }
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: dp(8)) {
                    HStack(spacing: dp(8)) {
                        cancelButton
                        statusView
                        Spacer(minLength: 4)
                    }
                    if dictation.phase == .recording {
                        HStack {
                            Spacer()
                            doneButton
                        }
                    }
                }
            } else {
                HStack(spacing: panel ? dp(6) : dp(8)) {
                    cancelButton
                    statusView
                    Spacer(minLength: 4)
                    if dictation.phase == .recording {
                        doneButton
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dictation.row")
    }

    @ViewBuilder
    private func liveWordsPreview(_ heard: (words: LiveWordsText, listening: Bool)) -> some View {
        let parts = KanbanCommentDictation.liveWordsParts(heard.words)
        let isEmpty = parts.firm.isEmpty && parts.fresh.isEmpty
        Group {
            if isEmpty {
                if heard.listening {
                    Text("Listening…")
                        .hqItalic(panel ? InspectorLook.textFont : nil)
                        .foregroundStyle(Color.hqLabel3)
                }
            } else {
                liveWordsText(firm: parts.firm, fresh: parts.fresh)
            }
        }
        .font(panel ? Font.inspectorText : Font.hq(.body))
        .lineLimit(4)
        .truncationMode(.head)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("voice.words")
        .accessibilityLabel("What You Said")
        .accessibilityValue(isEmpty ? (heard.listening ? "Listening" : "") : heard.words.whole)
    }

    private func liveWordsText(firm: String, fresh: String) -> Text {
        var result = AttributedString()
        if !firm.isEmpty {
            var a = AttributedString(firm)
            a.foregroundColor = Color.hqLabel
            result.append(a)
        }
        if !fresh.isEmpty {
            var b = AttributedString(firm.isEmpty ? fresh : " " + fresh)
            b.foregroundColor = Color.hqLabel2
            result.append(b)
        }
        return Text(result).hqItalic(panel ? InspectorLook.textFont : nil)
    }

    private var cancelButton: some View {
        Button {
            Haptics.play(.rigid)
            dictation.cancel(why: "cancelled")
        } label: {
            Image(systemName: "xmark")
                .hqSymbolFont(panel ? 12 : 14, weight: .semibold, cap: 22)
                .foregroundStyle(Color.hqLabel2)
                .frame(minWidth: panel ? dp(28) : dp(36), minHeight: panel ? dp(28) : dp(36))
                .contentShape(Rectangle())
        }
        .hqPointerFill(Circle())
        .hqIconLabel("Cancel dictation")
        .accessibilityIdentifier("dictation.cancel")
    }

    private var statusView: some View {
        HStack(spacing: dp(6)) {
            if transcribing {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: dp(18), height: dp(18))
            } else {
                Image(systemName: "mic.fill")
                    .hqSymbolFont(panel ? 12 : 14, weight: .semibold, cap: 20)
                    .foregroundStyle(Color.hqTint)
                    .frame(width: dp(18), height: dp(18))
            }
            Text(titleText)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
            if !transcribing {
                Text(DictationController.clock(dictation.elapsed))
                    .font(Font.hq(.subheadline))
                    .monospacedDigit()
                    .foregroundStyle(countdown ? Color.hqOrange : Color.hqLabel2)
                    .lineLimit(1)
                if !typeSize.isAccessibilitySize {
                    KanbanDictationBars(level: dictation.level)
                        .padding(.leading, dp(2))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DictationController.spoken(phase: dictation.phase, elapsed: dictation.elapsed, limit: dictation.limit))
        .accessibilityIdentifier("dictation.status")
    }

    private var doneButton: some View {
        let shape = HQPill(desktop: Theme.isDesktop)
        return Button {
            dictation.done()
        } label: {
            Text("Done")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqTint)
                .padding(.horizontal, panel ? dp(8) : dp(10))
                .frame(minHeight: panel ? dp(28) : dp(36))
                .contentShape(shape)
        }
        .hqPointerFill(shape)
        .accessibilityIdentifier("dictation.done")
    }
}

/// Five level bars following `DictationBars.weights` (`[0.5, 0.78, 1, 0.78, 0.5]`) and `DictationBars.share`.
private struct KanbanDictationBars: View {
    var level: Double

    var body: some View {
        HStack(spacing: dp(4)) {
            ForEach(Array(DictationBars.weights.enumerated()), id: \.offset) { _, weight in
                let height = max(3, DictationBars.height * CGFloat(DictationBars.share(weight: weight, level: level)))
                Capsule()
                    .fill(Color.hqTint)
                    .frame(width: dp(3), height: height)
            }
        }
        .frame(height: DictationBars.height)
        .animation(HQMotion.reduced ? nil : .linear(duration: 0.1), value: level)
        .accessibilityHidden(true)
    }
}

// MARK: - Persistent dictation notice card

/// Matches `MemoNoticeCard` inside the Kanban Comments section (never auto-dismisses).
struct KanbanDictationNoticeView: View {
    var notice: MemoNotice
    var onAction: (MemoNotice.Action) -> Void
    var onDismiss: () -> Void

    private var toneColor: Color {
        switch notice.tone {
        case .warning: .hqOrange
        case .error: .hqRed
        case .info: .hqTint
        }
    }

    private var symbolName: String {
        switch notice.tone {
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .info: "info.circle.fill"
        }
    }

    private var showsCopy: Bool {
        notice.copies && (notice.detail != nil || notice.tone == .error)
    }

    private var copyText: String {
        [notice.title, notice.message, notice.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Image(systemName: symbolName)
                    .foregroundStyle(toneColor)
                Text(notice.title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityIdentifier("kanban.task.dictation.notice.title")
                Spacer(minLength: 4)
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .hqSymbolFont(12, weight: .semibold, cap: 20)
                        .foregroundStyle(Color.hqLabel2)
                        .frame(minWidth: dp(28), minHeight: dp(28))
                        .contentShape(Rectangle())
                }
                .hqPointerFill(Circle())
                .hqIconLabel("Close")
                .accessibilityIdentifier("kanban.task.dictation.notice.close")
            }
            Text(notice.message)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .textSelection(.enabled)
                .accessibilityIdentifier("kanban.task.dictation.notice.message")
            if let detail = notice.detail, !detail.isEmpty {
                Text(detail)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
            if notice.actionTitle != nil || showsCopy {
                HStack(spacing: dp(14)) {
                    if let action = notice.action, let title = notice.actionTitle {
                        Button(title) {
                            onAction(action)
                        }
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqTint)
                        .accessibilityIdentifier("kanban.task.dictation.notice.action")
                    }
                    if showsCopy {
                        Button("Copy Details") {
                            VoiceClipboard.copy(copyText)
                            Haptics.play(.success)
                            HQToast.copied()   // [toast] the one "Copied"
                        }
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqTint)
                        .accessibilityIdentifier("kanban.task.dictation.notice.copy")
                    }
                }
                .padding(.top, dp(2))
            }
        }
        .padding(dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .kanbanTaskCard(tint: toneColor)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("kanban.task.dictation.notice")
    }
}
