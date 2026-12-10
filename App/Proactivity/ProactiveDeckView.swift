import UIKit

// [proactive-deck] Tactile swipeable "Tasks I could help with:" stacked card deck inside chat.
// Mirrors the calm, high-contrast Chief-of-Staff flow:
//   - Stacked card deck showing peeking edges of upcoming cards behind the top card
//   - Top card, laid out like the other chat cards (drafts, asks): a header row with a small badge, where the task came
//     from and "1 of 3"; the bold imperative title and the pitch; a hairline; trailing Hide and Start.
//   [deck-polish] No intro bubble of its own (the bot's words lead into it, and its intro is still spoken), no badge
//   on a row by itself, no half-width buttons and no drop shadow (owner, 2026-12-10: "This card isn't optimized").
//   - [deck-swipe] Swipe as a shortcut for the buttons, the way Mail's rows swipe: the card slides aside (no tilt) and
//     uncovers a labeled lane behind it (Start with a play icon on the left, Hide with an eye on the right), never
//     drawn over the card. The lane firms up with a tick once the swipe is far enough to count (owner, 2026-12-10:
//     "nothing indicates you should swipe", "swiping to the left doesn't indicate what it's going to do", the Start
//     overlay "is not legible").
//   - [deck-spring] The card behaves like a thing on a spring, so it reads as movable without instructions: the first
//     deck ever shown gets one flick (out toward Start, back past the middle to a sliver of Hide, settled) once it
//     sits whole on screen and the chat is still; a tap on the card bumps it; Start and Hide leave the way a swipe
//     would, their lane readable (owner: "you can do a much better job of more naturally showing that you can
//     swipe").
//   - Once every card is handled, collapses cleanly into a compact settled pill.

// MARK: - Layout

nonisolated struct ProactiveDeckGeometry: @unchecked Sendable {
    var introFrame: CGRect
    var introFont: UIFont
    var deckFrame: CGRect
    var cardHeight: CGFloat
    var stackPeekHeight: CGFloat
    var titleFont: UIFont
    var pitchFont: UIFont
    var buttonFont: UIFont
    var countFont: UIFont
    /// The quiet caption under a card's pitch saying where the task came from ("Calendar · Thu 10:00").
    var sourceFont: UIFont
    var settledFrame: CGRect?
    var settledFont: UIFont
    /// [deck-undo] "Hidden · Fewer like this · Undo" right after a Hide: in the intro's place, or in the
    /// settled pill's place once nothing is left.
    var undoFrame: CGRect? = nil
    var totalHeight: CGFloat
    /// [deck-polish] The header row: the badge's side, the row's height, and its words' font.
    var headerFont: UIFont = HQFont.preferred(.subheadline)
    var headerBoldFont: UIFont = HQFont.preferred(.subheadline)
    var markSide: CGFloat = 0
    var headerHeight: CGFloat = 0
    /// [deck-polish] Hide and Start inside the card (trailing, or stacked with Start first at accessibility sizes), and
    /// the hairline above them.
    var hideFrame: CGRect = .zero
    var startFrame: CGRect = .zero
    var dividerY: CGFloat = 0
}

nonisolated enum ProactiveDeckLayout {
    // [deck-polish] The other cards' measures (PromptLayout: side, width, padding, the action row).
    static let side: CGFloat = PromptLayout.cardSide
    static let padH: CGFloat = 14
    static let padV: CGFloat = 12
    static let buttonGap: CGFloat = 8
    /// Header row to title, title to pitch.
    static let headerGap: CGFloat = 10
    static let titleGap: CGFloat = 4
    /// Above and below the hairline over the buttons (as a draft's).
    static let aboveDivider: CGFloat = 13
    static let belowDivider: CGFloat = 11

    static func make(_ row: ProactiveDeckRow, gap: CGFloat, width: CGFloat, category: UIContentSizeCategory) -> RowLayout {
        let g = geometry(row, gap: gap, width: width, category: category)
        let spoken: String
        if let top = row.pendingTasks.first {
            spoken = "\(row.deck.intro) \(top.title). \(top.pitch)" + (top.source.map { " \($0)." } ?? "")
        } else {
            // The pill's own words.
            spoken = row.undoId == nil ? settledLabel(for: row) : undoLabel(row)
        }
        let layout = PromptRowLayout(
            cardFrame: nil,
            texts: [],
            approval: nil,
            proactiveDeck: g,
            accessibility: spoken
        )
        return RowLayout(height: g.totalHeight, content: .prompt(layout))
    }

    static func geometry(_ row: ProactiveDeckRow, gap: CGFloat, width: CGFloat, category: UIContentSizeCategory) -> ProactiveDeckGeometry {
        let introFont = PromptFonts.font(.subheadline, category, weight: .regular, cap: 22)
        let titleFont = PromptFonts.font(.headline, category, weight: .semibold, cap: 26)
        let pitchFont = PromptFonts.font(.subheadline, category, cap: 22)
        let buttonFont = PromptFonts.font(.subheadline, category, weight: .semibold, cap: 22)
        let countFont = PromptFonts.font(.caption1, category, weight: .medium, cap: 18)
        let sourceFont = PromptFonts.font(.caption1, category, cap: 18)
        let settledFont = PromptFonts.font(.footnote, category, weight: .medium, cap: 20)

        let cardW = max(220, PromptLayout.cardWidth(for: width))
        let top = gap + dp(4)

        // All cards handled: compact single-line settled pill.
        let pillH = max(32, ceil(settledFont.lineHeight) + MacIdiom.pt(14))
        if row.pendingTasks.isEmpty {
            let settledText = row.undoId == nil ? settledLabel(for: row) : undoLabel(row)
            let measured = TextKitLayout(PromptLayout.text(settledText, settledFont, ChatPalette.label2), width: cardW - 44)
            let pillW = min(cardW, ceil(measured.size.width) + dp(row.undoId == nil ? 42 : 50))
            let settledFrame = CGRect(x: side, y: top, width: pillW, height: pillH)
            return ProactiveDeckGeometry(
                introFrame: .zero,
                introFont: introFont,
                deckFrame: .zero,
                cardHeight: 0,
                stackPeekHeight: 0,
                titleFont: titleFont,
                pitchFont: pitchFont,
                buttonFont: buttonFont,
                countFont: countFont,
                sourceFont: sourceFont,
                settledFrame: settledFrame,
                settledFont: settledFont,
                undoFrame: row.undoId == nil ? nil : settledFrame,
                totalHeight: settledFrame.maxY + dp(6)
            )
        }

        // [deck-polish] The header row: badge, where it came from, "1 of 3".
        let headerFont = PromptFonts.font(.subheadline, category, cap: 26)
        let headerBoldFont = PromptFonts.font(.subheadline, category, weight: .semibold, cap: 26)
        let mark = ceil(min(28, max(22, headerFont.pointSize * 1.4)))
        let headerH = max(mark, ceil(headerFont.lineHeight))
        let innerW = cardW - 2 * padH

        // The action row: Hide and Start trailing, as a draft's Don't Send and Send; stacked full width (Start first)
        // when they don't fit on one line.
        let buttonH = max(44, ceil(buttonFont.lineHeight) + MacIdiom.pt(16))
        let hideW = ceil(("Hide" as NSString).size(withAttributes: [.font: buttonFont]).width) + dp(32)
        let startW = ceil(("Start" as NSString).size(withAttributes: [.font: buttonFont]).width) + dp(32)
        let stacked = category.isAccessibilityCategory || hideW + buttonGap + startW > innerW
        let buttonsH = stacked ? 2 * buttonH + buttonGap : buttonH
        let footerH = aboveDivider + belowDivider + buttonsH

        // Size the card tall enough for the tallest remaining task so the deck never jumps awkwardly as cards pop.
        var maxContentH: CGFloat = 0
        for task in row.pendingTasks {
            let (tLayout, _) = PromptLayout.clamped(PromptLayout.text(task.title, titleFont, ChatPalette.label), width: innerW, maxLines: 2)
            // The whole pitch (the plugin caps it at 320 characters): it is what the user agrees to.
            let pLayout = TextKitLayout(PromptLayout.text(task.pitch, pitchFont, ChatPalette.label2), width: innerW)
            let h = padV + headerH + headerGap + ceil(tLayout.size.height) + titleGap + ceil(pLayout.size.height) + footerH + padV
            maxContentH = max(maxContentH, h)
        }
        let cardH = ceil(maxContentH)
        let peek: CGFloat = row.pendingTasks.count >= 3 ? 12 : (row.pendingTasks.count == 2 ? 7 : 0)
        let deckFrame = CGRect(x: side, y: top, width: cardW, height: cardH + peek)

        let buttonsTop = cardH - padV - buttonsH
        let startFrame: CGRect, hideFrame: CGRect
        if stacked {
            startFrame = CGRect(x: padH, y: buttonsTop, width: innerW, height: buttonH)
            hideFrame = CGRect(x: padH, y: startFrame.maxY + buttonGap, width: innerW, height: buttonH)
        } else {
            startFrame = CGRect(x: padH + innerW - startW, y: buttonsTop, width: startW, height: buttonH)
            hideFrame = CGRect(x: startFrame.minX - buttonGap - hideW, y: buttonsTop, width: hideW, height: buttonH)
        }

        // [deck-undo] "Hidden · Fewer like this · Undo" sits at the trailing end of the header row, in "1 of 3"'s
        // place, so the deck stays put when it comes and goes.
        var undoFrame: CGRect?
        if row.undoId != nil {
            let measured = TextKitLayout(PromptLayout.text(undoLabel(row), settledFont, ChatPalette.label2), width: cardW - 44)
            let w = min(innerW - mark - dp(40), ceil(measured.size.width) + dp(50))
            undoFrame = CGRect(x: deckFrame.maxX - padH - w + dp(6), y: top + padV + ((headerH - pillH) / 2).rounded(),
                               width: w, height: pillH)
        }

        return ProactiveDeckGeometry(
            introFrame: .zero,
            introFont: introFont,
            deckFrame: deckFrame,
            cardHeight: cardH,
            stackPeekHeight: peek,
            titleFont: titleFont,
            pitchFont: pitchFont,
            buttonFont: buttonFont,
            countFont: countFont,
            sourceFont: sourceFont,
            settledFrame: nil,
            settledFont: settledFont,
            undoFrame: undoFrame,
            totalHeight: deckFrame.maxY + dp(14),
            headerFont: headerFont,
            headerBoldFont: headerBoldFont,
            markSide: mark,
            headerHeight: headerH,
            hideFrame: hideFrame,
            startFrame: startFrame,
            dividerY: buttonsTop - belowDivider
        )
    }

    /// [deck-polish] The header's words: where the task came from ("Mail · Dec 9 6:43 PM", its first part in the
    /// label colour and semibold, as an ask card's "Slack · …"), or, without a source, the deck's intro.
    static func headerText(_ task: ProactiveDeckCards.Task, intro: String, font: UIFont, bold: UIFont) -> NSAttributedString {
        guard let source = task.source?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty else {
            var words = intro.trimmingCharacters(in: .whitespacesAndNewlines)
            if words.isEmpty { words = ProactiveDeckCards.defaultIntro }
            while words.hasSuffix(":") { words.removeLast() }
            return PromptLayout.text(words, bold, ChatPalette.label)
        }
        let parts = source.components(separatedBy: " · ")
        let out = NSMutableAttributedString(attributedString: PromptLayout.text(parts[0], bold, ChatPalette.label))
        if parts.count > 1 {
            out.append(PromptLayout.text(" · " + parts.dropFirst().joined(separator: " · "), font, ChatPalette.label2))
        }
        return out
    }

    /// [deck-undo] The pill shown right after a Hide: "Hidden · Fewer like this · Undo" (ProactivityBeta's words, as on
    /// the Favorites card), or without Undo when the plugin can't take a Hide back.
    static func undoLabel(_ row: ProactiveDeckRow) -> String {
        row.canUndo ? "\(ProactivityBeta.hiddenWords) · \(ProactivityBeta.undoTitle)" : ProactivityBeta.hiddenWords
    }

    /// The settled pill, and what VoiceOver says for it: "Task hidden", "Tasks hidden", "Started: <title> · 2 hidden".
    /// [proactivity-080] A deck nothing was done to says why it is settled: an older deck, or cards the plugin expired.
    static func settledLabel(for row: ProactiveDeckRow) -> String {
        let started = row.startedTasks
        let hidden = row.hiddenCount
        let lead: String
        if started.count == 1 {
            lead = "Started: \(started[0].title)"
        } else if started.count > 1 {
            lead = "Started \(started.count) tasks"
        } else if hidden > 0, row.settled != .outdated {
            return hidden == 1 ? "Task hidden" : "Tasks hidden"
        } else {
            // [proactivity-080] An older deck with untouched cards, or cards the plugin expired: said plainly, never
            // "hidden".
            return row.superseded ? "Replaced by newer suggestions" : "No longer current"
        }
        return hidden > 0 ? "\(lead) · \(hidden) hidden" : lead
    }

    /// [proactivity-080] The settled pill's symbol: a check for started, a crossed eye for hidden, a clock for old.
    static func settledSymbol(for row: ProactiveDeckRow) -> String {
        switch row.settled {
        case .started?: "checkmark.circle.fill"
        case .outdated?: "clock"
        default: "eye.slash"
        }
    }
}

// MARK: - Interactive Stacked Card Deck View

@MainActor final class ProactiveDeckView: UIView, UIGestureRecognizerDelegate {
    /// The row the card was on when it left, and the card. The row is the one the swipe began on, never whatever
    /// the cell shows by the time the motion ends. True when the action was taken; false puts the card back.
    var onStart: ((ProactiveDeckRow, ProactiveDeckCards.Task) -> Bool)?
    var onHide: ((ProactiveDeckRow, ProactiveDeckCards.Task) -> Bool)?
    /// [deck-undo] Undo on the "Hidden · Fewer like this" pill tapped.
    var onUndoHide: ((ProactiveDeckRow) -> Void)?

    /// What a pan does at this moment.
    nonisolated enum Swipe: Equatable, Sendable {
        /// Still under the finger: the card follows it.
        case follow
        case start
        case hide
        /// Back to the middle, nothing done.
        case back
        case nothing
    }

    /// A card on its way off the deck: the row and card it was, and which way. Its action is sent only if the view
    /// still shows that same card of that same deck when the motion ends.
    nonisolated struct Flight: Equatable, Sendable {
        var rowId: String
        var deckId: String
        var taskId: String
        var start: Bool
    }

    /// Far enough, or fast enough over at least half that way, to count.
    nonisolated static let swipeDistance: CGFloat = MacIdiom.pt(88)
    nonisolated static let swipeSpeed: CGFloat = 550

    /// A pan's outcome. Only a pan that ENDED under the finger can start or hide a card: one the system cancelled
    /// (a scroll took over, an alert, a call, the app going to the background) or that failed always goes back to the
    /// middle, however far it had travelled.
    nonisolated static func swipe(_ state: UIGestureRecognizer.State, translationX: CGFloat, velocityX: CGFloat) -> Swipe {
        switch state {
        case .began, .changed: return .follow
        case .ended:
            if translationX > swipeDistance && velocityX < -swipeSpeed { return .back }
            if translationX < -swipeDistance && velocityX > swipeSpeed { return .back }
            // A flick needs real travel too: a quick sideways twitch while reading (or the drag that peeks at the
            // times) never starts or hides a card.
            let flick = abs(translationX) >= swipeDistance / 2
            if translationX > swipeDistance || (flick && translationX > 0 && velocityX > swipeSpeed) { return .start }
            if translationX < -swipeDistance || (flick && translationX < 0 && velocityX < -swipeSpeed) { return .hide }
            return .back
        case .cancelled, .failed: return .back
        default: return .nothing
        }
    }

    /// Whether a flight that has ended may send its action: its motion ran to the end (not cut off by a reused cell,
    /// a rebuilt row or a view taken off screen), and the view still shows that deck with that card on top.
    nonisolated static func lands(_ flight: Flight, finished: Bool, on row: ProactiveDeckRow?) -> Bool {
        guard finished, let row else { return false }
        return row.rowId == flight.rowId && row.deck.id == flight.deckId && row.pendingTasks.first?.id == flight.taskId
    }

    private(set) var row: ProactiveDeckRow?
    private var geometry: ProactiveDeckGeometry?
    private var animatingOut = false
    /// The card in the air, if any.
    private(set) var flight: Flight?
    /// When the current top card came up after another left: a tap landing within `ApprovalTapGuard.settle` (the
    /// approval stack's wait, so every card waits the same) was meant for the card before it (a "did it take?" re-tap,
    /// a VoiceOver double-tap repeated) and is ignored.
    private var surfacedAt: CFTimeInterval = 0
    /// An action was just taken here: VoiceOver moves to whatever comes up next.
    private var focusAfterAction = false

    // Intro bubble ("Tasks I could help with:")
    private let introPill = UIView()
    private let introLabel = UILabel()

    // Settled state pill (shown once all cards in the deck are started/hidden)
    private let settledPill = UIView()
    private let settledIcon = UIImageView()
    private let settledLabel = UILabel()

    // [deck-undo] "Hidden · Fewer like this · Undo" for a few seconds after a Hide.
    private let undoButton = UIButton(type: .system).hqPad()

    // Deck container + peeking back cards + interactive front card
    private let deckHost = UIView()
    private let backCard2 = UIView()
    private let backCard1 = UIView()
    private let frontCard = UIView()

    // Front card contents
    private let iconBadge = UIView()
    private let iconGlyph = UIImageView()
    private let countLabel = UILabel()
    private let titleLabel = UILabel()
    private let pitchLabel = UILabel()
    private let sourceLabel = UILabel()
    /// [deck-polish] The hairline over Hide and Start.
    private let dividerLine = UIView()
    private let hideButton = UIButton(type: .system).hqPad()
    private let startButton = UIButton(type: .system).hqPad()

    // [deck-swipe] The lane the card uncovers as it slides: Start on the left, Hide on the right.
    private let revealLane = UIView()
    /// The lane's colour over an opaque card-coloured base, so the peeking cards never show through a faint lane.
    private let revealFill = UIView()
    private let revealIcon = UIImageView()
    private let revealLabel = UILabel()
    /// Past the distance that counts: the lane is solid and a tick was felt. Back under it: faint again.
    private var revealArmed = false

    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))

    /// Solid warm amber badge accent so proactive cards anchor the eye without altering their layout.
    private static let badgeAmber = UIColor.chatDynamic(
        light: UIColor(hex: 0xF59E0B),
        dark: UIColor(hex: 0xFF9F0A),
        highLight: UIColor(hex: 0xB45309),
        highDark: UIColor(hex: 0xFFB340)
    )

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        setupViews()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: ProactiveDeckView, _) in
            view.applyColors()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func setupViews() {
        // Intro pill
        introPill.layer.cornerCurve = .continuous
        introLabel.numberOfLines = 2
        introPill.addSubview(introLabel)
        addSubview(introPill)

        // Settled pill
        settledPill.layer.cornerCurve = .continuous
        settledIcon.contentMode = .scaleAspectFit
        settledLabel.numberOfLines = 1
        // "Started: <title> · 2 hidden": a long title gives way in the middle so the count stays.
        settledLabel.lineBreakMode = .byTruncatingMiddle
        settledPill.addSubview(settledIcon)
        settledPill.addSubview(settledLabel)
        addSubview(settledPill)

        undoButton.isHidden = true
        undoButton.accessibilityIdentifier = "proactive.deck.undo"
        undoButton.accessibilityLabel = "Undo Hide"
        undoButton.addAction(UIAction { [weak self] _ in
            guard let self, let row = self.row, row.undoId != nil, row.canUndo else { return }
            self.focusAfterAction = true
            self.onUndoHide?(row)
        }, for: .primaryActionTriggered)
        addSubview(undoButton)
        #if targetEnvironment(macCatalyst)
        PointerEffects.button(undoButton)
        #endif

        // Deck host
        deckHost.clipsToBounds = false
        addSubview(deckHost)

        for back in [backCard2, backCard1] {
            back.layer.cornerCurve = .continuous
            back.isUserInteractionEnabled = false
            deckHost.addSubview(back)
        }

        frontCard.layer.cornerCurve = .continuous
        frontCard.clipsToBounds = false
        frontCard.accessibilityIdentifier = "proactive.deck.card"
        deckHost.addSubview(frontCard)

        iconBadge.layer.cornerCurve = .continuous
        iconBadge.clipsToBounds = false
        iconBadge.accessibilityIdentifier = "proactive.deck.badge"
        iconGlyph.contentMode = .scaleAspectFit
        iconBadge.addSubview(iconGlyph)
        frontCard.addSubview(iconBadge)

        countLabel.textAlignment = .right
        frontCard.addSubview(countLabel)

        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        frontCard.addSubview(titleLabel)

        pitchLabel.numberOfLines = 0
        pitchLabel.lineBreakMode = .byWordWrapping
        frontCard.addSubview(pitchLabel)

        sourceLabel.numberOfLines = 1
        sourceLabel.lineBreakMode = .byTruncatingTail
        sourceLabel.accessibilityIdentifier = "proactive.deck.source"
        frontCard.addSubview(sourceLabel)

        dividerLine.isUserInteractionEnabled = false
        frontCard.addSubview(dividerLine)

        hideButton.accessibilityIdentifier = "proactive.deck.hide"
        hideButton.addAction(UIAction { [weak self] _ in self?.triggerAction(start: false) }, for: .primaryActionTriggered)
        frontCard.addSubview(hideButton)

        startButton.accessibilityIdentifier = "proactive.deck.start"
        startButton.addAction(UIAction { [weak self] _ in self?.triggerAction(start: true) }, for: .primaryActionTriggered)
        frontCard.addSubview(startButton)

        #if targetEnvironment(macCatalyst)
        PointerEffects.button(hideButton)
        PointerEffects.button(startButton)
        #endif

        // [deck-swipe] The lane behind the top card (above the peeking cards), uncovered as it slides.
        revealLane.isUserInteractionEnabled = false
        revealLane.alpha = 0
        revealLane.layer.cornerCurve = .continuous
        revealLane.clipsToBounds = true
        revealLane.isAccessibilityElement = false
        revealLane.accessibilityIdentifier = "proactive.deck.reveal"
        revealLabel.accessibilityIdentifier = "proactive.deck.reveal.label"
        revealIcon.contentMode = .scaleAspectFit
        revealLabel.font = HQFont.scaled(15, weight: .semibold, like: .subheadline, cap: 20)
        revealLabel.textAlignment = .center
        revealFill.isUserInteractionEnabled = false
        revealLane.addSubview(revealFill)
        revealLane.addSubview(revealIcon)
        revealLane.addSubview(revealLabel)
        deckHost.insertSubview(revealLane, belowSubview: frontCard)

        pan.delegate = self
        frontCard.addGestureRecognizer(pan)
        // [deck-spring] A tap on the card (not a button) bumps it, so it always feels movable.
        tap.delegate = self
        tap.require(toFail: pan)
        frontCard.addGestureRecognizer(tap)

        applyColors()
    }

    func reset() {
        row = nil
        geometry = nil
        rest()
    }

    /// [deck-undo] The chat went away (or this deck left the screen) while the pill showed: it goes (under VoiceOver it
    /// has no timer). The Hide itself already went to the plugin.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, row?.undoId != nil { ProactiveDeckStore.shared.closeHideOffers() }
        if window != nil { nudgeIfFirstDeck() }
    }

    // MARK: [deck-spring] The card moves like a thing you can push

    /// Remembered once the first deck's flick has played (In-App Tips off: never plays).
    /// (`deckSpring`, not 1648's `deckSwipe`: the flick replaced that nudge, so it plays once even after the nudge.)
    nonisolated static let swipeHintKey = "hqn.tip.deckSpring"

    static var swipeHintDue: Bool {
        InAppTips.isOn && !UserDefaults.standard.bool(forKey: swipeHintKey)
            && ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
    }

    /// [deck-spring] The card on a spring: pushed sideways (a starting speed, points a second), it swings out, comes
    /// back a little past the middle and settles, the way a held thing does. Firm and well damped: one swing out, a
    /// small one back.
    nonisolated static let springStiffness: CGFloat = 190
    nonisolated static let springDamping: CGFloat = 0.5   // of critical
    /// The first deck's flick (toward Start) and a tap's smaller bump.
    nonisolated static let flickSpeed: CGFloat = 1720
    nonisolated static let tapSpeed: CGFloat = 800

    /// One step of the spring: where the card is and how fast it moves after `dt` seconds.
    nonisolated static func springStep(x: CGFloat, v: CGFloat, dt: CGFloat) -> (x: CGFloat, v: CGFloat) {
        let k = springStiffness, c = 2 * springDamping * sqrt(springStiffness)
        var x = x, v = v
        let steps = max(1, Int((dt / 0.004).rounded(.up)))
        let h = dt / CGFloat(steps)
        for _ in 0..<steps {
            v += (-k * x - c * v) * h
            x += v * h
        }
        return (x, v)
    }

    /// How far a push of `speed` swings the card out, and how far past the middle it comes back.
    nonisolated static func springReach(speed: CGFloat) -> (out: CGFloat, back: CGFloat) {
        var x: CGFloat = 0, v = speed, out: CGFloat = 0, back: CGFloat = 0
        for _ in 0..<600 {
            (x, v) = springStep(x: x, v: v, dt: 1.0 / 120)
            out = max(out, x); back = min(back, x)
        }
        return (out, back)
    }

    private var springLink: CADisplayLink?
    private var springX: CGFloat = 0
    private var springV: CGFloat = 0
    private var springLast: CFTimeInterval = 0
    private var waitingToFlick = false
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))

    /// Push the top card sideways and let the spring bring it home, the lane showing what that way would do as it
    /// passes. Nothing is started or hidden: it only moves.
    private func push(speed: CGFloat) {
        guard !HQMotion.reduced, flight == nil, !animatingOut, pan.state == .possible || pan.state == .failed,
              row?.pendingTasks.isEmpty == false else { return }
        springX = frontCard.transform.tx
        springV = speed
        springLast = CACurrentMediaTime()
        revealArmed = true   // a push never reaches the distance that counts: no tick
        if springLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(springTick(_:)))   // motion-ok: push() returns under Reduce Motion
            link.add(to: .main, forMode: .common)
            springLink = link
        }
    }

    @objc private func springTick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = CGFloat(min(1.0 / 30, max(0, now - springLast)))
        springLast = now
        (springX, springV) = Self.springStep(x: springX, v: springV, dt: dt)
        if abs(springX) < 0.3 && abs(springV) < 6 {
            stopSpring()
            return
        }
        frontCard.transform = CGAffineTransform(translationX: springX, y: 0)
        updateReveal(dx: springX)
    }

    /// The spring let go of: the card back in the middle (unless a finger or a flight has it now).
    private func stopSpring(settle: Bool = true) {
        springLink?.invalidate()
        springLink = nil
        springV = 0
        guard settle, flight == nil, !animatingOut else { return }
        frontCard.transform = .identity
        revealLane.alpha = 0
        revealArmed = false
    }

    /// A tap on the card itself (not a button): it gives a little, toward Start, and comes back.
    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        push(speed: Self.tapSpeed)
    }

    /// [deck-spring] The first deck ever shown, once it sits whole on screen and the chat has stopped moving, gets one
    /// push toward Start: it swings out showing Start, back past the middle showing a sliver of Hide, and settles.
    /// That is the whole lesson: it moves, both ways, and each way says what it does. Not with Reduce Motion or
    /// VoiceOver (they use the buttons), and never while scrolling.
    private func nudgeIfFirstDeck() {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "HQDemoDeckPeek") != nil { return }   // a held peek for screenshots
        #endif
        guard Self.swipeHintDue, window != nil, !HQMotion.reduced, !HQAccessibility.voiceOver, let deckId = row?.deck.id,
              row?.pendingTasks.isEmpty == false, !waitingToFlick else { return }
        waitingToFlick = true
        waitThenFlick(deckId: deckId, tries: 0)
    }

    private func waitThenFlick(deckId: String, tries: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + (tries == 0 ? 0.9 : 0.4)) { [weak self] in
            guard let self else { return }
            guard tries < 150, self.window != nil, self.row?.deck.id == deckId, Self.swipeHintDue,
                  self.row?.pendingTasks.isEmpty == false else { self.waitingToFlick = false; return }
            guard self.wholeOnScreenAndStill(), self.flight == nil, !self.animatingOut, self.pan.state == .possible else {
                self.waitThenFlick(deckId: deckId, tries: tries + 1)
                return
            }
            self.waitingToFlick = false
            UserDefaults.standard.set(true, forKey: Self.swipeHintKey)
            self.push(speed: Self.flickSpeed)
        }
    }

    /// The top card is all on screen (clear of the top bar and the message bar: the chat's own insets say where they
    /// are) and no scroll view around it moves.
    private func wholeOnScreenAndStill() -> Bool {
        guard window != nil, !deckHost.isHidden else { return false }
        var view: UIView? = superview
        var chat: UIScrollView?
        while let v = view {
            if let scroll = v as? UIScrollView {
                if scroll.isDragging || scroll.isDecelerating || scroll.isTracking { return false }
                if chat == nil { chat = scroll }
            }
            view = v.superview
        }
        guard let chat else { return false }
        let visible = chat.bounds.inset(by: chat.adjustedContentInset)
        return visible.contains(frontCard.convert(frontCard.bounds, to: chat))
    }

    /// The tap leaves the buttons their own taps.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === tap else { return true }
        var view = touch.view
        while let v = view, v !== frontCard {
            if v is UIControl { return false }
            view = v.superview
        }
        return true
    }

    /// The deck at rest: nothing in the air, the top card in the middle. A flight under way is dropped first, so its
    /// ending (which UIKit reports at once, unfinished, when the motion is removed) sends nothing.
    private func rest() {
        stopSpring(settle: false)
        flight = nil
        animatingOut = false
        frontCard.layer.removeAllAnimations()
        backCard1.layer.removeAllAnimations()
        frontCard.transform = .identity
        frontCard.alpha = 1
        backCard1.transform = .identity
        backCard1.alpha = 0.88
        revealLane.alpha = 0
        revealArmed = false
    }

    func configure(_ row: ProactiveDeckRow, _ g: ProactiveDeckGeometry) {
        let sameDeck = self.row?.rowId == row.rowId && self.row?.deck.id == row.deck.id
        let sameCard = sameDeck && self.row?.pendingTasks.first?.id == row.pendingTasks.first?.id
        self.row = row
        self.geometry = g

        // Another deck, or another card on top (the cell was reused, or the row was rebuilt): whatever was in the air
        // belonged to the old one. The same card drawn again (a relayout, a theme change) keeps its motion.
        if !sameCard { rest() }
        // The next card came up under the finger: a tap meant for the one that left is not taken for this one.
        if sameDeck && !sameCard { surfacedAt = CACurrentMediaTime() }

        configureUndo(row, g)

        if let settledRect = g.settledFrame {
            introPill.isHidden = true
            deckHost.isHidden = true
            settledPill.isHidden = row.undoId != nil
            settledPill.frame = settledRect
            settledPill.layer.cornerRadius = Theme.isDesktop ? HQShape.radius(8, .card) : settledRect.height / 2

            let hasStarted = !row.startedTasks.isEmpty
            let symName = ProactiveDeckLayout.settledSymbol(for: row)
            let cfg = UIImage.SymbolConfiguration(pointSize: MacIdiom.half(15), weight: .semibold)
            settledIcon.image = UIImage(systemName: symName, withConfiguration: cfg)
            settledIcon.tintColor = hasStarted ? .systemGreen : ChatPalette.label3
            settledIcon.frame = CGRect(x: dp(12), y: (settledRect.height - dp(18)) / 2, width: dp(18), height: dp(18))

            settledLabel.font = g.settledFont
            settledLabel.text = ProactiveDeckLayout.settledLabel(for: row)
            settledLabel.frame = CGRect(x: dp(36), y: 0, width: max(20, settledRect.width - dp(48)), height: settledRect.height)

            applyColors()
            let shown: UIView = row.undoId == nil ? settledPill : undoButton
            accessibilityElements = [shown]
            settledPill.isAccessibilityElement = true
            settledPill.accessibilityLabel = settledLabel.text
            announceIfActed(shown, sameCard: sameCard)
            return
        }

        settledPill.isHidden = true
        introPill.isHidden = true   // [deck-polish] the bot's words lead in; the intro is spoken with the card
        deckHost.isHidden = false

        // Deck container & peeking stack
        deckHost.frame = g.deckFrame
        let cardRadius = ChatMetrics.insetCardRadius
        let w = g.deckFrame.width
        let h = g.cardHeight
        let remaining = row.pendingTasks.count

        backCard2.isHidden = remaining < 3
        backCard1.isHidden = remaining < 2
        if remaining >= 3 {
            backCard2.frame = CGRect(x: dp(16), y: dp(12), width: w - 32, height: h)
            backCard2.layer.cornerRadius = cardRadius
        }
        if remaining >= 2 {
            backCard1.frame = CGRect(x: dp(8), y: dp(7), width: w - 16, height: h)
            backCard1.layer.cornerRadius = cardRadius
        }

        frontCard.frame = CGRect(x: 0, y: 0, width: w, height: h)
        frontCard.layer.cornerRadius = cardRadius

        guard let top = row.pendingTasks.first else { return }
        let padH = ProactiveDeckLayout.padH
        let padV = ProactiveDeckLayout.padV
        let innerW = w - 2 * padH

        // [deck-polish] Header row: a small badge, where the task came from, and "1 of 3" (or the Undo pill) trailing.
        let mark = g.markSide
        let headerMid = padV + g.headerHeight / 2
        iconBadge.frame = CGRect(x: padH, y: (headerMid - mark / 2).rounded(), width: mark, height: mark)
        iconBadge.layer.cornerRadius = Theme.isDesktop ? 6 : (mark * 0.26).rounded()
        let symCfg = UIImage.SymbolConfiguration(pointSize: (mark * 0.5).rounded(), weight: .semibold)
        iconGlyph.image = UIImage(systemName: ProactiveDeckCards.glyph(for: top.icon), withConfiguration: symCfg)
        iconGlyph.frame = iconBadge.bounds.insetBy(dx: (mark * 0.2).rounded(), dy: (mark * 0.2).rounded())

        var trailingX = padH + innerW
        if remaining > 1, g.undoFrame == nil {
            countLabel.isHidden = false
            countLabel.font = g.countFont
            let handled = row.deck.tasks.count - remaining
            countLabel.text = "\(handled + 1) of \(row.deck.tasks.count)"
            let size = countLabel.sizeThatFits(CGSize(width: dp(120), height: g.headerHeight))
            let cw = ceil(size.width)
            countLabel.frame = CGRect(x: padH + innerW - cw, y: (headerMid - ceil(size.height) / 2).rounded(), width: cw, height: ceil(size.height))
            trailingX = countLabel.frame.minX
        } else {
            countLabel.isHidden = true
        }
        if let undo = g.undoFrame { trailingX = undo.minX - g.deckFrame.minX }

        let headX = padH + mark + 9
        sourceLabel.isHidden = false
        sourceLabel.attributedText = ProactiveDeckLayout.headerText(top, intro: row.deck.intro, font: g.headerFont, bold: g.headerBoldFont)
        let headH = ceil(g.headerFont.lineHeight)
        sourceLabel.frame = CGRect(x: headX, y: (headerMid - headH / 2).rounded(), width: max(20, trailingX - 8 - headX), height: headH)

        // Title & pitch
        titleLabel.font = g.titleFont
        titleLabel.text = top.title
        let titleY = padV + g.headerHeight + ProactiveDeckLayout.headerGap
        let titleSize = titleLabel.sizeThatFits(CGSize(width: innerW, height: dp(80)))
        titleLabel.frame = CGRect(x: padH, y: titleY, width: innerW, height: ceil(titleSize.height))

        pitchLabel.font = g.pitchFont
        pitchLabel.text = top.pitch
        let pitchY = titleLabel.frame.maxY + ProactiveDeckLayout.titleGap
        let maxPitchH = max(24, g.dividerY - ProactiveDeckLayout.aboveDivider - pitchY)
        let pitchSize = pitchLabel.sizeThatFits(CGSize(width: innerW, height: maxPitchH))
        pitchLabel.frame = CGRect(x: padH, y: pitchY, width: innerW, height: min(maxPitchH, ceil(pitchSize.height)))

        // The hairline over the action row, and Hide & Start trailing (as a draft's Don't Send and Send).
        dividerLine.frame = CGRect(x: padH, y: g.dividerY, width: innerW, height: max(HQShape.pixel(traitCollection.displayScale), 0.5))
        hideButton.frame = g.hideFrame
        startButton.frame = g.startFrame

        configureButtons(font: g.buttonFont)

        // Swipe overlay layout
        revealLane.frame = frontCard.frame
        revealLane.layer.cornerRadius = cardRadius

        applyColors()

        // Accessibility
        frontCard.isAccessibilityElement = false
        introLabel.isAccessibilityElement = !introPill.isHidden
        countLabel.isAccessibilityElement = !countLabel.isHidden
        titleLabel.isAccessibilityElement = true
        titleLabel.accessibilityLabel = "\(top.title). \(top.pitch)" + (top.source.map { " \($0)." } ?? "")
        pitchLabel.isAccessibilityElement = false
        sourceLabel.isAccessibilityElement = false
        hideButton.accessibilityLabel = "Hide \(top.title)"
        startButton.accessibilityLabel = "Start \(top.title)"
        var spokenElements: [Any] = []
        if !introPill.isHidden { spokenElements.append(introLabel) }
        if !undoButton.isHidden { spokenElements.append(undoButton) }
        if !countLabel.isHidden { spokenElements.append(countLabel) }
        spokenElements.append(contentsOf: [titleLabel, hideButton, startButton])
        accessibilityElements = spokenElements
        announceIfActed(titleLabel, sameCard: sameCard)
        #if DEBUG
        // `-HQDemoDeckPeek <points>`: hold the top card slid that far (negative: left), for screenshots of the lane.
        if let peek = UserDefaults.standard.string(forKey: "HQDemoDeckPeek"),
           let dx = peek.hasPrefix("L") ? Double(peek.dropFirst()).map({ -$0 }) : Double(peek), dx != 0 {
            frontCard.transform = CGAffineTransform(translationX: dx, y: 0)
            updateReveal(dx: dx)
            return
        }
        #endif
        nudgeIfFirstDeck()
    }

    /// [deck-undo] The "Hidden · Fewer like this" pill right after a Hide, with a tinted Undo when the plugin can take
    /// the Hide back. Without Undo it is only words: not a button VoiceOver offers to press.
    private func configureUndo(_ row: ProactiveDeckRow, _ g: ProactiveDeckGeometry) {
        guard let frame = g.undoFrame, let undoId = row.undoId else {
            undoButton.isHidden = true
            return
        }
        undoButton.isHidden = false
        undoButton.frame = frame
        undoButton.isUserInteractionEnabled = row.canUndo
        undoButton.accessibilityLabel = row.canUndo ? "Undo Hide" : ProactivityBeta.hiddenWords
        undoButton.accessibilityTraits = row.canUndo ? .button : .staticText
        undoButton.accessibilityValue = row.deck.tasks.first { $0.id == undoId }?.title
        var c = UIButton.Configuration.plain()
        c.cornerStyle = Theme.isDesktop ? .fixed : .capsule
        c.background.cornerRadius = Theme.isDesktop ? HQShape.radius(8, .card) : frame.height / 2
        c.background.backgroundColor = ChatPalette.fill3
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: dp(12), bottom: 0, trailing: dp(12))
        c.image = UIImage(systemName: "eye.slash", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(15), weight: .semibold))
        c.imagePadding = dp(6)
        c.imageColorTransformer = UIConfigurationColorTransformer { _ in ChatPalette.label3 }
        var title = AttributedString(ProactivityBeta.hiddenWords,
                                     attributes: AttributeContainer([.font: g.settledFont, .foregroundColor: ChatPalette.label2]))
        if row.canUndo {
            title += AttributedString(" · ", attributes: AttributeContainer([.font: g.settledFont, .foregroundColor: ChatPalette.label2]))
            title += AttributedString(ProactivityBeta.undoTitle,
                                      attributes: AttributeContainer([.font: g.settledFont, .foregroundColor: ChatPalette.tint]))
        }
        c.attributedTitle = title
        c.titleLineBreakMode = .byTruncatingTail
        undoButton.configuration = c
    }

    /// After a Start, Hide or Undo here, VoiceOver lands on what came up (the next card's title, or the pill), rather
    /// than staying on a button that now belongs to another card.
    private func announceIfActed(_ element: UIView, sameCard: Bool) {
        guard focusAfterAction, !sameCard else { return }
        focusAfterAction = false
        UIAccessibility.post(notification: .layoutChanged, argument: element)
    }

    private func configureButtons(font: UIFont) {
        // The family's buttons: Start is the tinted primary capsule, Hide the plain secondary (as a draft's Send and
        // Don't Send).
        var hideCfg = UIButton.Configuration.plain()
        hideCfg.title = "Hide"
        hideCfg.cornerStyle = .capsule
        hideCfg.baseForegroundColor = ChatPalette.label2
        hideCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs; a.font = font; return a
        }
        hideButton.configuration = hideCfg

        var startCfg = UIButton.Configuration.filled()
        startCfg.title = "Start"
        startCfg.cornerStyle = .capsule
        startCfg.baseBackgroundColor = ChatPalette.tintFill
        startCfg.baseForegroundColor = ChatPalette.onTintFill
        startCfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs; a.font = font; return a
        }
        startButton.configuration = startCfg
    }

    private func applyColors() {
        let hair = max(HQShape.pixel(traitCollection.displayScale), 1)
        let isDark = traitCollection.userInterfaceStyle == .dark
        let edge = ChatPalette.decisionEdge.resolvedColor(with: traitCollection)
        let fallbackEdge = ChatPalette.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.32)
        let strokeColor = edge.cgColor.alpha > 0 ? edge.cgColor : fallbackEdge.cgColor

        introPill.backgroundColor = ChatPalette.botBubble
        introLabel.textColor = ChatPalette.label

        settledPill.backgroundColor = ChatPalette.fill3
        settledLabel.textColor = ChatPalette.label2

        frontCard.backgroundColor = ChatPalette.decisionCard
        frontCard.layer.borderColor = strokeColor
        frontCard.layer.borderWidth = hair

        // [deck-polish] Flat, as the other chat cards: no drop shadow (the peeking cards behind show it is a stack).
        frontCard.layer.shadowOpacity = 0
        frontCard.layer.shadowPath = nil
        dividerLine.backgroundColor = ChatPalette.separator

        backCard1.backgroundColor = ChatPalette.decisionCard
        backCard1.layer.borderColor = strokeColor
        backCard1.layer.borderWidth = hair
        backCard1.alpha = 0.88

        backCard2.backgroundColor = ChatPalette.decisionCard
        backCard2.layer.borderColor = strokeColor
        backCard2.layer.borderWidth = hair
        backCard2.alpha = 0.65

        let amber = Self.badgeAmber.resolvedColor(with: traitCollection)
        iconBadge.backgroundColor = amber
        iconGlyph.tintColor = isDark ? ChatPalette.decisionCard : .white
        iconBadge.layer.shadowOpacity = 0
        iconBadge.layer.shadowPath = nil

        countLabel.textColor = ChatPalette.label3
        titleLabel.textColor = ChatPalette.label
        pitchLabel.textColor = ChatPalette.label2

        if let font = geometry?.buttonFont {
            configureButtons(font: font)
        }
    }

    // MARK: Swipe & Button Physics

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan, !animatingOut else { return false }
        let v = pan.velocity(in: frontCard)
        return abs(v.x) > abs(v.y) * 1.15
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard !animatingOut, row?.pendingTasks.first != nil else { return }
        let t = g.translation(in: deckHost)
        let v = g.velocity(in: deckHost)
        let progress = min(1.0, abs(t.x) / 110.0)

        if g.state == .began, springLink != nil { stopSpring(settle: false); revealArmed = false }
        switch Self.swipe(g.state, translationX: t.x, velocityX: v.x) {
        case .follow:
            frontCard.transform = CGAffineTransform(translationX: t.x, y: 0)
            updateReveal(dx: t.x)
            // Smoothly lift and expand the peeking card behind to frontCard's size as the top card moves away.
            if !backCard1.isHidden {
                let w = max(1, deckHost.bounds.width)
                let scale = 1.0 + (16.0 / max(1.0, w - 16.0)) * progress
                backCard1.transform = CGAffineTransform(translationX: 0, y: -7 * progress).scaledBy(x: scale, y: 1.0)
                backCard1.alpha = 0.88 + 0.12 * progress
            }
        case .start:
            commitFlyOut(start: true)
        case .hide:
            commitFlyOut(start: false)
        case .back:
            springBack()
        case .nothing:
            break
        }
    }

    /// The top card back in the middle, nothing done.
    private func springBack() {
        guard !HQMotion.reduced else { rest(); return }
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0.4, options: [.allowUserInteraction]) {
            self.frontCard.transform = .identity
            self.backCard1.transform = .identity
            self.backCard1.alpha = 0.88
        } completion: { [weak self] _ in
            guard let self, self.flight == nil, self.frontCard.transform == .identity else { return }
            self.revealLane.alpha = 0
            self.revealArmed = false
        }
    }

    /// [deck-swipe] What the lane says for a card slid `dx` points: Start (tinted, play icon) in the space uncovered on
    /// the left when it moves right, Hide (grey, eye) on the right when it moves left. The words sit in that open
    /// space, centred in it once there is room, never over the card. Faint until the swipe would count, then solid
    /// with a tick.
    func updateReveal(dx: CGFloat) {
        let w = revealLane.bounds.width, h = revealLane.bounds.height
        guard w > 0, dx != 0 else { revealLane.alpha = 0; return }
        let start = dx > 0
        let open = abs(dx)
        let armed = open >= Self.swipeDistance
        if armed != revealArmed {
            revealArmed = armed
            if armed { Haptics.play(.selection) }
        }
        // Mail's grey for Hide (not a delete), the app's tint for Start; white or on-tint words on either.
        let fill = start ? ChatPalette.tintFill : UIColor.systemGray
        revealLane.backgroundColor = ChatPalette.decisionCard
        revealFill.frame = revealLane.bounds
        revealFill.backgroundColor = fill.withAlphaComponent(armed ? 1 : 0.55)
        let ink = start ? ChatPalette.onTintFill : UIColor.white
        let cfg = UIImage.SymbolConfiguration(pointSize: MacIdiom.half(18), weight: .semibold)
        revealIcon.image = UIImage(systemName: start ? "play.fill" : "eye.slash.fill", withConfiguration: cfg)
        revealIcon.tintColor = ink
        revealLabel.text = start ? "Start" : "Hide"
        revealLabel.textColor = ink

        // Icon over the word, as Mail's swipe actions; centred in the open strip, held 16 pt in from the edge until
        // the strip is wide enough.
        let labelSize = revealLabel.sizeThatFits(CGSize(width: 120, height: 40))
        let contentW = max(dp(28), ceil(labelSize.width))
        let iconSide = dp(24)
        let blockH = iconSide + dp(4) + ceil(labelSize.height)
        let inset = dp(16)
        let centerX: CGFloat
        if start {
            centerX = max(inset + contentW / 2, open / 2)
        } else {
            centerX = min(w - inset - contentW / 2, w - open / 2)
        }
        let top = ((h - blockH) / 2).rounded()
        revealIcon.frame = CGRect(x: (centerX - iconSide / 2).rounded(), y: top, width: iconSide, height: iconSide)
        revealLabel.frame = CGRect(x: (centerX - contentW / 2).rounded(), y: top + iconSide + dp(4), width: contentW, height: ceil(labelSize.height))
        // The words fade in as the strip opens wide enough to hold them.
        revealLane.alpha = 1
        let room = min(1, max(0, (open - dp(12)) / (contentW + inset)))
        revealIcon.alpha = room
        revealLabel.alpha = room
    }

    /// Start or Hide the top card, as its buttons do. Not on a card that came up a moment ago (the tap was for the one
    /// before it).
    func triggerAction(start: Bool) {
        guard CACurrentMediaTime() - surfacedAt >= ApprovalTapGuard.settle else { return }
        commitFlyOut(start: start)
    }

    /// The top card leaves: what is in the air from now until `land`. Nil with no card to send off, or one already
    /// in the air.
    func takeOff(start: Bool) -> Flight? {
        guard !animatingOut, let row, let top = row.pendingTasks.first else { return nil }
        let leaving = Flight(rowId: row.rowId, deckId: row.deck.id, taskId: top.id, start: start)
        flight = leaving
        animatingOut = true
        return leaving
    }

    private func commitFlyOut(start: Bool) {
        guard let leaving = takeOff(start: start) else { return }
        Haptics.play(.selection)
        let dir: CGFloat = start ? 1 : -1
        let w = max(1, deckHost.bounds.width)
        let targetX = dir * (w + 120)
        let scale = 1.0 + (16.0 / max(1.0, w - 16.0))
        // Reduce Motion: no fly-out, the card fades and the next one fades in (`land`).
        guard !HQMotion.reduced else {
            UIView.animate(withDuration: HQMotion.fade, delay: 0, options: [.curveEaseOut]) {
                self.frontCard.alpha = 0
                self.revealLane.alpha = 0
            } completion: { [weak self] finished in
                self?.land(leaving, finished: finished)
            }
            return
        }
        // [deck-swipe] The lane says what is happening as the card leaves (a button tap shows it too), then goes.
        let already = frontCard.transform.tx
        if already * dir < Self.swipeDistance { revealArmed = true }   // no second tick for a button tap
        updateReveal(dx: dir * max(abs(already), Self.swipeDistance))
        stopSpring(settle: false)
        // The lane stays readable while the card leaves its way, then fades: a button tap shows which way a swipe goes.
        UIView.animate(withDuration: 0.18, delay: 0.2, options: [.curveEaseOut]) {   // motion-ok: Reduce Motion took the crossfade above
            self.revealLane.alpha = 0
        }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseIn]) {   // motion-ok: Reduce Motion took the crossfade above
            self.frontCard.transform = CGAffineTransform(translationX: targetX, y: 0)
            self.frontCard.alpha = 0
            if !self.backCard1.isHidden {
                self.backCard1.transform = CGAffineTransform(translationX: 0, y: -7).scaledBy(x: scale, y: 1.0)
                self.backCard1.alpha = 1.0
            }
        } completion: { [weak self] finished in
            self?.land(leaving, finished: finished)
        }
    }

    /// A flight's end. Its action goes out only when this is still the flight in the air, its motion ran to the end,
    /// and the view still shows that card on top of that deck. Otherwise nothing is sent: a flight another deck or a
    /// reset replaced is ignored, and one cut short on its own deck puts the card back so it can be tried again.
    func land(_ leaving: Flight, finished: Bool) {
        guard flight == leaving else { return }
        flight = nil
        animatingOut = false
        guard Self.lands(leaving, finished: finished, on: row), let row,
              let task = row.pendingTasks.first(where: { $0.id == leaving.taskId }) else {
            rest()
            return
        }
        backCard1.transform = .identity
        backCard1.alpha = 0.88
        focusAfterAction = true
        let accepted = leaving.start ? (onStart?(row, task) ?? false) : (onHide?(row, task) ?? false)
        // Refused (a view-only room, already handled elsewhere): the card comes back. Taken: the card stays gone until
        // the rebuilt row brings the next one, even when that waits on a layout pass (no flash of the old card).
        guard accepted else {
            focusAfterAction = false
            rest()
            return
        }
        if HQMotion.reduced, self.row?.pendingTasks.first?.id != leaving.taskId, frontCard.alpha > 0.5 {
            frontCard.alpha = 0
            UIView.animate(withDuration: HQMotion.fade) { self.frontCard.alpha = 1 }
        }
    }
}
