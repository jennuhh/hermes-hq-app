// Dictation on one chat screen (docs/spec/3x-talk.md §8): the row that takes the field's place inside the field's own
// glass (matching the hands-free Voice Memo row in `.composer` style, and keeping the compact inline row in `.inline`
// style for question cards), plus the host that wires Stop (insert to edit), Send (send immediately), and hold-to-dictate.
//
//   composer:  [ 🗑 ]   ● 0:07  ▂▃▆█▅▄▂▅█▆▃▂   [ ■ ]    ( ↑ )
//   inline:    ( ✕ )   ● Dictating  0:07  ▂▅█▅▂          [ Done ]

import UIKit

final class DictationRow: UIView {
    enum Style { case inline, composer }

    var onCancel: (() -> Void)?
    var onDone: (() -> Void)?

    let style: Style
    private let cancelButton: UIButton
    private let glyph = UIImageView()
    private let dot = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let title = UILabel()
    private let time = UILabel()
    private let bars = DictationBars()
    private let liveWave = MemoLiveWave()
    private let doneButton: UIButton
    /// The status region VoiceOver reads ("Dictating, 0:07", "Finishing").
    private let status = UIView()
    private var phase = DictationController.Phase.recording
    private var shownTime = ""

    convenience override init(frame: CGRect) {
        self.init(style: .inline, frame: frame)
    }

    init(style: Style = .inline, frame: CGRect = .zero) {
        self.style = style
        if style == .composer {
            cancelButton = MemoRecorderStyle.button(symbol: "trash", size: 20, color: ChatPalette.red, label: "Cancel dictation",
                                                    id: "dictation.cancel")
            doneButton = MemoRecorderStyle.button(symbol: "stop.fill", size: 18, color: ChatPalette.red, label: "Stop Dictation",
                                                  id: "dictation.done")
        } else {
            cancelButton = MemoRecorderStyle.button(symbol: "xmark", size: 15, color: ChatPalette.label2, label: "Cancel dictation",
                                                    id: "dictation.cancel")
            doneButton = UIButton(configuration: .plain()).hqPad()
        }
        super.init(frame: frame)
        accessibilityIdentifier = "dictation.row"
        glyph.image = UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(14), weight: .semibold))
        glyph.tintColor = ChatPalette.tint
        glyph.contentMode = .center
        dot.backgroundColor = ChatPalette.alertRed
        dot.layer.cornerRadius = dp(4)
        dot.layer.shadowColor = ChatPalette.alertRed.resolvedColor(with: traitCollection).cgColor
        dot.layer.shadowOpacity = 0.9
        dot.layer.shadowRadius = 4
        dot.layer.shadowOffset = .zero
        dot.layer.shadowPath = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: dp(8), height: dp(8)), transform: nil)
        spinner.hidesWhenStopped = true
        title.textColor = ChatPalette.label
        title.lineBreakMode = .byTruncatingTail
        time.textColor = style == .composer ? ChatPalette.label : ChatPalette.label2
        bars.tintColor = ChatPalette.tint
        status.isAccessibilityElement = true
        status.accessibilityIdentifier = "dictation.status"
        status.accessibilityTraits = .staticText
        status.isUserInteractionEnabled = false
        if style == .composer {
            for view in [dot, spinner, title, time, liveWave] { status.addSubview(view) }
            title.isHidden = true
        } else {
            for view in [glyph, spinner, title, time, bars] { status.addSubview(view) }
        }
        addSubview(status)
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        addSubview(cancelButton)
        if style == .inline {
            var config = UIButton.Configuration.plain()
            config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: dp(10), bottom: 0, trailing: dp(12))
            config.baseForegroundColor = ChatPalette.tint
            doneButton.configuration = config
            doneButton.accessibilityIdentifier = "dictation.done"
        }
        doneButton.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .touchUpInside)
        addSubview(doneButton)
        applyFonts()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (row: DictationRow, _) in
            row.applyFonts()
            row.setNeedsLayout()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (row: DictationRow, _) in
            row.dot.layer.shadowColor = ChatPalette.alertRed.resolvedColor(with: row.traitCollection).cgColor
        }
        show(phase: .recording, elapsed: 0, level: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if style == .composer && window != nil && phase == .recording {
            MemoRecorderStyle.pulse(dot.layer)
        }
    }

    private func applyFonts() {
        title.font = MemoRecorderStyle.capped(.subheadline, 20, weight: .semibold)
        time.font = MemoRecorderStyle.timerFont(cap: 20, base: .subheadline)
        if style == .inline {
            var done = AttributedString("Done")
            done.font = MemoRecorderStyle.capped(.subheadline, 20, weight: .semibold)
            doneButton.configuration?.attributedTitle = done
        }
    }

    /// In composer style Stop (■) is distinct from primary Send (↑), so it stays visible at every text size.
    /// In inline style Done gives way at accessibility text sizes.
    private var showsDone: Bool {
        guard phase == .recording else { return false }
        return style == .composer || !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    }

    /// `limit`: the take's (the last seconds count down before it).
    func show(phase: DictationController.Phase, elapsed: TimeInterval, level: Double, levels: [Double] = [], limit: Double = 0) {
        // Starting (a slow start, `DictationController.startingShown`) draws as Transcribing does: a spinner, no clock.
        let transcribing = phase == .transcribing || phase == .starting
        if phase != self.phase || title.text == nil {
            self.phase = phase
            title.text = phase == .starting ? "Starting…" : phase == .transcribing ? "Finishing…" : "Dictating"
            if style == .composer {
                title.isHidden = !transcribing
                dot.isHidden = transcribing
                if transcribing {
                    dot.layer.removeAllAnimations()
                    spinner.startAnimating()
                } else {
                    spinner.stopAnimating()
                    if window != nil { MemoRecorderStyle.pulse(dot.layer) }
                }
                time.isHidden = transcribing
                liveWave.isHidden = transcribing
            } else {
                glyph.isHidden = transcribing
                if transcribing { spinner.startAnimating() } else { spinner.stopAnimating() }
                time.isHidden = transcribing
                bars.isHidden = transcribing
            }
            setNeedsLayout()
        }
        let left = transcribing ? nil : DictationController.secondsLeft(elapsed: elapsed, limit: limit)
        let text = DictationController.clock(elapsed)
        if text != shownTime {
            shownTime = text
            time.text = text
            setNeedsLayout()
        }
        // The last seconds before the limit: orange, as the memo recorder's last ten (the controller's warning is felt).
        let baseColor = style == .composer ? ChatPalette.label : ChatPalette.label2
        let timeColor = left == nil ? baseColor : ChatPalette.orange
        if time.textColor != timeColor { time.textColor = timeColor }
        if style == .composer {
            liveWave.feed(level: transcribing ? 0 : level, levels: levels, running: !transcribing)
        } else {
            bars.setLevel(transcribing ? 0 : level)
        }
        status.accessibilityLabel = DictationController.spoken(phase: phase, elapsed: elapsed, limit: limit)
        doneButton.isHidden = !showsDone
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = bounds.height
        cancelButton.frame = CGRect(x: 0, y: (height - dp(44)) / 2, width: dp(44), height: dp(44))
        doneButton.isHidden = !showsDone
        if style == .composer {
            let trailing: CGFloat = doneButton.isHidden ? bounds.width - dp(12) : bounds.width - dp(44)
            doneButton.frame = CGRect(x: bounds.width - dp(44), y: (height - dp(44)) / 2, width: dp(44), height: dp(44))
            let pillH = max(36, min(height - dp(4), 36))
            let statusW = max(0, trailing - dp(44))
            status.frame = CGRect(x: dp(44), y: (height - pillH) / 2, width: statusW, height: pillH)
            let mid = pillH / 2
            if phase == .transcribing || phase == .starting {
                let lead = CGRect(x: dp(10), y: mid - 10, width: dp(20), height: dp(20))
                spinner.center = CGPoint(x: lead.midX, y: lead.midY)
                let titleFit = title.sizeThatFits(CGSize(width: statusW, height: pillH))
                title.frame = CGRect(x: lead.maxX + dp(8), y: 0, width: min(ceil(titleFit.width), max(0, statusW - (lead.maxX + dp(8)))), height: pillH)
            } else {
                dot.frame = CGRect(x: dp(12), y: mid - 4, width: dp(8), height: dp(8))
                let timerW = ceil(time.sizeThatFits(CGSize(width: dp(200), height: pillH)).width)
                time.frame = CGRect(x: dot.frame.maxX + dp(8), y: 0, width: timerW, height: pillH)
                let waveX = time.frame.maxX + dp(8)
                let waveH = max(24, min(34, height - dp(6)))
                liveWave.frame = CGRect(x: waveX, y: mid - waveH / 2, width: max(0, statusW - 6 - waveX), height: waveH)
            }
            accessibilityElements = doneButton.isHidden ? [cancelButton, status] : [cancelButton, status, doneButton]
            return
        }
        var trailing = bounds.width
        if !doneButton.isHidden {
            let fit = doneButton.sizeThatFits(CGSize(width: bounds.width, height: dp(44)))
            let width = max(44, ceil(fit.width))
            doneButton.frame = CGRect(x: bounds.width - width, y: (height - dp(44)) / 2, width: width, height: dp(44))
            trailing = doneButton.frame.minX
        } else {
            trailing -= 12
        }
        status.frame = CGRect(x: dp(44), y: 0, width: max(0, trailing - dp(44)), height: height)
        let room = status.bounds.width
        let lead = CGRect(x: 0, y: (height - dp(20)) / 2, width: dp(20), height: dp(20))
        glyph.frame = lead
        spinner.center = CGPoint(x: lead.midX, y: lead.midY)
        var x = lead.maxX + dp(6)
        // The time and the bars give way before the title is cut.
        let timeSize = time.isHidden ? .zero : time.sizeThatFits(CGSize(width: room, height: height))
        let barsWidth: CGFloat = bars.isHidden ? 0 : DictationBars.width
        let titleFit = title.sizeThatFits(CGSize(width: room, height: height))
        var wanted = x + ceil(titleFit.width)
        let showTime = !time.isHidden && wanted + 8 + ceil(timeSize.width) <= room
        if showTime { wanted += 8 + ceil(timeSize.width) }
        let showBars = !bars.isHidden && showTime && wanted + 10 + barsWidth <= room
        title.frame = CGRect(x: x, y: 0, width: min(ceil(titleFit.width), max(0, room - x)), height: height)
        x = title.frame.maxX
        if showTime {
            time.frame = CGRect(x: x + 8, y: 0, width: ceil(timeSize.width), height: height)
            x = time.frame.maxX
        } else {
            time.frame = .zero
        }
        bars.frame = showBars ? CGRect(x: x + 10, y: (height - DictationBars.height) / 2, width: barsWidth, height: DictationBars.height) : .zero
        accessibilityElements = doneButton.isHidden ? [cancelButton, status] : [cancelButton, status, doneButton]
    }
}

/// Five bars, weights 0.5, 0.78, 1, 0.78, 0.5 (`V:app/chat/composer/voice-activity.tsx`), driven by the recorder's meter.
final class DictationBars: UIView {
    static let weights: [Double] = [0.5, 0.78, 1, 0.78, 0.5]
    static let width: CGFloat = 5 * 3 + 4 * 3
    static let height: CGFloat = MacIdiom.pt(18)

    /// A bar's share of the full height at `level` (0…1): a quarter at rest, never over 93 %.
    nonisolated static func share(weight: Double, level: Double) -> Double {
        let level = max(0, min(1, level.isFinite ? level : 0))
        return 0.25 + min(0.68, level * weight)
    }

    private let layers: [CALayer] = (0..<5).map { _ in CALayer() }
    private var level = 0.0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for bar in layers {
            bar.cornerRadius = dp(2)
            bar.backgroundColor = tintColor.cgColor
            layer.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        for bar in layers { bar.backgroundColor = tintColor.cgColor }
    }

    func setLevel(_ level: Double) {
        self.level = max(0, min(1, level.isFinite ? level : 0))
        place(animated: !HQMotion.reduced)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place(animated: false)
    }

    private func place(animated: Bool) {
        guard bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.1)
        var x: CGFloat = 0
        for (index, bar) in layers.enumerated() {
            let height = max(3, bounds.height * CGFloat(Self.share(weight: Self.weights[index], level: level)))
            bar.frame = CGRect(x: x, y: (bounds.height - height) / 2, width: dp(3), height: height)
            x += 6
        }
        CATransaction.commit()
    }
}

// MARK: - The host

/// Owned by the screen's `ChatVoiceHost`, which stays the one thing that touches the composer for voice.
@MainActor final class ChatDictationHost: NSObject {
    private weak var screen: ChatViewController?
    private weak var voice: ChatVoiceHost?
    private weak var chat: (any ChatVoiceTurns)?
    private lazy var row: DictationRow = {
        let row = DictationRow(style: .composer)
        row.onCancel = { [weak self] in self?.requestCancel() }
        row.onDone = { DictationController.shared.done() }
        return row
    }()
    private var shown = false
    /// Hold-to-dictate gesture state when started from the composer mic in Dictate mode (reuses `MemoGesture`).
    private var holdState = MemoGestureState.idle
    private var holdingKeyboardWasUp = false
    private var confirmingDelete = false

    init(screen: ChatViewController, voice: ChatVoiceHost) {
        self.screen = screen
        self.voice = voice
        chat = screen.session as? ChatVoiceTurns
        super.init()
    }

    private var controller: DictationController { DictationController.shared }
    private var composer: ComposerView? { screen?.composer }
    /// A dictation records or transcribes for this chat's composer ([question-dictate] not one for its question card).
    var isActive: Bool { controller.isActive(in: chat, for: nil) }
    /// Currently showing the hold-to-dictate overlay (so Live Words stops short of the red circle and lock).
    var isHolding: Bool { holdState.phase == .holding }

    func install() {
        composer?.onStopDictation = { DictationController.shared.done() }
        composer?.onSendDictation = { DictationController.shared.send() }
        composer?.onDictate = { [weak self] in self?.begin() }   // [composer-expand]
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(changed), name: DictationController.didChange, object: nil)
        center.addObserver(self, selector: #selector(levelChanged), name: DictationController.levelChanged, object: nil)
        center.addObserver(self, selector: #selector(wordsChanged), name: DictationController.wordsChanged, object: nil)   // [live words]
    }

    /// [live words] What this chat's dictation has heard, for the composer's words row above the dictation row
    /// (docs/spec/3x-live-words.md §3.3): "Listening…" until the first word while this device listens; once it stops,
    /// only words keep the row.
    var heard: ComposerView.Heard? {
        guard isActive, let row = controller.heardRow else { return nil }
        return ComposerView.Heard(words: row.words, listening: row.listening)
    }

    /// "Dictate with Hermes" in the voice options menu, Try Again on its failure card, and [composer-expand] the mic
    /// beside Send while typing in the two-row bar.
    func begin() {
        // [question-dictate] While a bot's question card stands in the composer's place, its answer field takes the
        // words (#438): Dictate with Hermes (⇧⌘D on the Mac) and a failure card's Try Again never record for a field
        // that can't be seen.
        if let card = screen?.promptsUI, card.coversComposer {
            card.dictateIntoCard()
            return
        }
        guard let chat, let voice, voice.isAvailable, voice.isOnScreen, let composer, !composer.memoActive, !controller.isActive else { return }
        startTake(chat: chat, held: false)
    }

    // MARK: Hold-to-dictate (composer mic when Mic Button = Dictate)

    func micDown(a11y: Bool) {
        if a11y { begin(); return }
        guard let chat, let voice, voice.isAvailable, voice.isOnScreen, let composer, !composer.memoActive, !controller.isActive else { return }
        holdingKeyboardWasUp = composer.textView.isFirstResponder
        let (next, _) = MemoGesture.reduce(.idle, .down(at: CACurrentMediaTime() * 1000, width: Double(composer.bounds.width)),
                                           sendOnRelease: MemoController.shared.sendOnRelease)
        holdState = next
        composer.mic.pressed = true
        startTake(chat: chat, held: true)
    }

    func micMove(dx: CGFloat, dy: CGFloat) {
        guard holdState.phase == .pressing || holdState.phase == .holding else { return }
        let (next, effects) = MemoGesture.reduce(holdState, .move(dx: Double(dx), dy: Double(dy)),
                                                 sendOnRelease: MemoController.shared.sendOnRelease)
        holdState = next
        if effects.contains(.haptic(.cancelArmed)) { Haptics.play(.light) }
        if holdState.phase == .locked {
            Haptics.play(.medium)
            endHoldUI()
            holdState = .idle
            refresh()
        } else if holdState.phase == .holding {
            updateHoldUI()
        }
    }

    func micUp() {
        guard holdState.phase == .pressing || holdState.phase == .holding else { return }
        let (next, effects) = MemoGesture.reduce(holdState, .up(at: CACurrentMediaTime() * 1000),
                                                 sendOnRelease: MemoController.shared.sendOnRelease)
        holdState = next
        guard holdState.phase != .pressing else { return }
        endHoldUI()
        holdState = .idle
        if effects.contains(.end(.cancel)) {
            Haptics.play(.rigid)
            controller.cancel()
        } else if effects.contains(.end(.send)) {
            Haptics.play(.light)
            controller.send()
        } else if effects.contains(.end(.review)) {
            controller.done()
        } else {
            // Short tap (< 1 s): keep dictating hands-free in the unified row.
            Haptics.play(.medium)
            refresh()
        }
    }

    func micCancel() {
        guard holdState.phase == .pressing || holdState.phase == .holding else { return }
        if holdState.phase == .pressing {
            let (next, _) = MemoGesture.reduce(holdState, .pointerCancel, sendOnRelease: MemoController.shared.sendOnRelease)
            holdState = next
            return
        }
        endHoldUI()
        holdState = .idle
        // A system gesture/banner took the touch mid-hold: keep spoken words safely in the composer, never auto-send.
        if controller.elapsed >= 1.0 || !controller.words.isEmpty {
            controller.done()
        } else {
            controller.cancel()
        }
    }

    private func startTake(chat: any ChatVoiceTurns, held: Bool) {
        // The field's keyboard stays as it is; Stop (■) inserts at the cursor to edit, Send (↑) merges and sends.
        guard let composer else { return }
        let tray = screen?.attachments
        let scope = tray?.scope
        let memo = composer.memoChip
        let editingQueued = composer.editingQueued
        let attachmentCount = composer.attachmentCount
        let draft = DictationDraft(composer.textView) { [weak self, weak composer, weak chat] in
            guard let self, let composer, let chat, self.chat === chat, self.composer === composer else { return false }
            return self.screen?.attachments === tray && tray?.scope == scope &&
                composer.memoChip === memo && composer.editingQueued == editingQueued &&
                composer.attachmentCount == attachmentCount
        }
        if let tray, let scope { draft.observeTray(tray.center, scope: scope) }
        controller.start(
            in: chat, draft: draft,
            onSend: { [weak self] words in self?.sendWords(words, wasHeld: held) },
            onLimit: { [weak self] in self?.hitLimit() },
            deliver: { [weak self] words in self?.type(words) }
        )
    }

    private func hitLimit() {
        if holdState.phase == .holding {
            let armed = holdState.cancelArmed
            endHoldUI()
            holdState = .idle
            if armed {
                controller.cancel()
            } else if MemoController.shared.sendOnRelease {
                controller.send()
            } else {
                controller.done()
            }
        } else {
            controller.done()
        }
    }

    private func requestCancel() {
        if controller.phase == .recording, controller.elapsed >= MemoGesture.deleteConfirmSeconds {
            guard !confirmingDelete, let screen, screen.presentedViewController == nil else { return }
            confirmingDelete = true
            let length = DictationController.clock(controller.elapsed)
            let alert = UIAlertController(title: "Delete This \(length) Dictation?", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Keep Dictating", style: .cancel) { [weak self] _ in
                self?.confirmingDelete = false
            })
            alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
                self?.confirmingDelete = false
                Haptics.play(.rigid)
                DictationController.shared.cancel()
            })
            alert.view.accessibilityIdentifier = "dictation.confirm-delete"
            screen.present(alert, animated: true)
            return
        }
        Haptics.play(.rigid)   // the recording thrown away, as a memo's cancel
        controller.cancel()
    }

    private func type(_ words: String) {
        guard let composer, voice?.isOnScreen == true else { return }
        composer.insertDictation(words)
    }

    private func sendWords(_ words: String, wasHeld: Bool) {
        guard let composer, voice?.isOnScreen == true else { return }
        let keyboardWasUp = wasHeld ? holdingKeyboardWasUp : composer.textView.isFirstResponder
        composer.insertDictation(words, focus: false)
        if !keyboardWasUp { composer.focusSuppressedUntil = CACurrentMediaTime() + 1.5 }
        guard composer.primary == .send, !composer.editingQueued else { return }
        if composer.memoChip != nil {
            composer.onMemoSend?()
        } else {
            composer.submit()
        }
    }

    private func updateHoldUI() {
        guard let voice, let composer else { return }
        if composer.recorderContent !== voice.holdRow { composer.recorderContent = voice.holdRow }
        composer.dictationPrimaryHidden = true
        composer.dictationBusy = false
        composer.dictating = true
        voice.holdRow.update(seconds: controller.elapsed, limit: controller.limit, dx: holdState.dx, armed: holdState.cancelArmed)
        voice.overlay.move(dx: holdState.dx, dy: holdState.dy, lockNear: holdState.lockNear)
        voice.overlay.setLevel(controller.level)
    }

    private func endHoldUI() {
        voice?.overlay.hide()
        composer?.dictationPrimaryHidden = false
    }

    /// The chat left the screen, or a question dock took the composer's place: the audio is thrown away (§8).
    func composerGone() {
        if holdState.phase != .idle {
            endHoldUI()
            composer?.mic.pressed = false
            holdState = .idle
        }
        controller.cancel(in: chat)
    }

    @objc private func changed() { refresh() }

    @objc private func wordsChanged() { voice?.refreshWords() }

    @objc private func levelChanged() {
        guard shown else { return }
        if holdState.phase == .holding {
            updateHoldUI()
        } else {
            row.show(phase: controller.phase, elapsed: controller.elapsed, level: controller.level, levels: controller.levels, limit: controller.limit)
        }
    }

    private func refresh() {
        guard let composer, let voice else { return }
        if !isActive {
            if holdState.phase != .idle {
                composer.mic.pressed = false
                endHoldUI()
                holdState = .idle
            }
            if shown {
                shown = false
                if composer.recorderContent === row || composer.recorderContent === voice.holdRow { composer.recorderContent = nil }
                composer.dictating = false
                composer.dictationBusy = false
                composer.dictationPrimaryHidden = false
                voice.dictationEnded()
            }
            voice.refreshWords()
            return
        }
        if holdState.phase == .pressing, controller.phase == .recording {
            composer.mic.pressed = false
            let (next, effects) = MemoGesture.reduce(holdState, .started(at: CACurrentMediaTime() * 1000),
                                                     sendOnRelease: MemoController.shared.sendOnRelease)
            holdState = next
            if effects.contains(.end(.cancel)) {
                holdState = .idle
                controller.cancel()
                return
            }
            if holdState.phase == .locked {
                Haptics.play(.medium)
                holdState = .idle
            } else if holdState.phase == .holding {
                Haptics.play(.selection)
                voice.overlay.show()
                updateHoldUI()
                voice.layout()
                if !shown {
                    shown = true
                    voice.dictationShown()
                }
                voice.refreshWords()
                return
            }
        }
        if holdState.phase == .holding && controller.phase == .recording {
            updateHoldUI()
            voice.refreshWords()
            return
        }
        if holdState.phase == .holding {
            endHoldUI()
            holdState = .idle
        }
        // The row shows once the microphone records (never for a start that the permission prompt or a failure ends at
        // once), or as "Starting…" when the start takes a while.
        let mine = isActive && (controller.phase != .starting || controller.startingShown)
        if mine {
            composer.mic.pressed = false
            composer.dictationPrimaryHidden = false
            voice.overlay.hide()
            row.show(phase: controller.phase, elapsed: controller.elapsed, level: controller.level, levels: controller.levels, limit: controller.limit)
            if composer.recorderContent !== row { composer.recorderContent = row }
            composer.dictationBusy = controller.phase == .transcribing
            composer.dictating = true
            if !shown {
                shown = true
                voice.dictationShown()
            }
        } else if shown {
            shown = false
            endHoldUI()
            if composer.recorderContent === row || composer.recorderContent === voice.holdRow { composer.recorderContent = nil }
            composer.dictating = false
            composer.dictationBusy = false
            composer.dictationPrimaryHidden = false
            voice.dictationEnded()
        }
        voice.refreshWords()   // [live words] "Listening…" with the row, the words alone once it stops
    }
}
