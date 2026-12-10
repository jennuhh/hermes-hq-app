import UIKit

// [proactive-deck] Tactile swipeable "Tasks I could help with:" stacked card deck inside chat.
// Mirrors the calm, high-contrast Chief-of-Staff flow:
//   - Soft left-aligned intro bubble ("Tasks I could help with:")
//   - Stacked card deck showing peeking edges of upcoming cards behind the top card
//   - Top card: icon badge, bold imperative title, grounded 2-3 line pitch, Hide + Start pill buttons
//   - Horizontal swipe right (green Start overlay + play icon) or swipe left (muted Hide overlay),
//     spring fly-out animation that pops the next card forward cleanly while yielding to vertical scroll.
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
}

nonisolated enum ProactiveDeckLayout {
    static let side: CGFloat = MacIdiom.pt(16)
    static let maxCardWidth: CGFloat = MacIdiom.pt(460)
    static let padH: CGFloat = MacIdiom.pt(18)
    static let padV: CGFloat = MacIdiom.pt(18)
    static let iconBox: CGFloat = MacIdiom.pt(38)
    static let buttonHeight: CGFloat = MacIdiom.pt(46)
    static let buttonGap: CGFloat = MacIdiom.pt(10)
    /// Between a card's pitch and its source caption.
    static let sourceGap: CGFloat = MacIdiom.pt(6)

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

        let cardW = min(maxCardWidth, max(220, width - 2 * side))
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

        // Intro bubble pill ("Tasks I could help with:")
        let introPadH: CGFloat = dp(14)
        let introPadV: CGFloat = dp(9)
        let introMeasured = TextKitLayout(PromptLayout.text(row.deck.intro, introFont, ChatPalette.label), width: cardW - 2 * introPadH)
        let introW = min(cardW, ceil(introMeasured.size.width) + 2 * introPadH)
        let introH = ceil(introMeasured.size.height) + 2 * introPadV
        let introFrame = CGRect(x: side, y: top, width: introW, height: introH)

        // Size the card tall enough for the tallest remaining task so the deck never jumps awkwardly as cards pop.
        let innerW = cardW - 2 * padH
        var maxContentH: CGFloat = 0
        for task in row.pendingTasks {
            let (tLayout, _) = PromptLayout.clamped(PromptLayout.text(task.title, titleFont, ChatPalette.label), width: innerW, maxLines: 2)
            // The whole pitch (the plugin caps it at 320 characters): it is what the user agrees to.
            let pLayout = TextKitLayout(PromptLayout.text(task.pitch, pitchFont, ChatPalette.label2), width: innerW)
            let caption = task.source == nil ? 0 : sourceGap + sourceHeight(sourceFont)
            let h = padV + iconBox + 14 + ceil(tLayout.size.height) + dp(8) + ceil(pLayout.size.height) + caption + 20 + buttonHeight + padV
            maxContentH = max(maxContentH, h)
        }
        let cardH = max(210, maxContentH)
        let peek: CGFloat = row.pendingTasks.count >= 3 ? 12 : (row.pendingTasks.count == 2 ? 7 : 0)
        // [deck-undo] "Hidden · Fewer like this" takes the intro's place, so the deck stays put when it comes and goes.
        var undoFrame: CGRect?
        if row.undoId != nil {
            let measured = TextKitLayout(PromptLayout.text(undoLabel(row), settledFont, ChatPalette.label2), width: cardW - 44)
            undoFrame = CGRect(x: side, y: top, width: min(cardW, ceil(measured.size.width) + dp(50)), height: pillH)
        }
        let deckFrame = CGRect(x: side, y: top + max(introH, pillH) + dp(10), width: cardW, height: cardH + peek)

        return ProactiveDeckGeometry(
            introFrame: introFrame,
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
            totalHeight: deckFrame.maxY + dp(14)
        )
    }

    /// One line of the source caption.
    static func sourceHeight(_ font: UIFont) -> CGFloat { ceil(font.lineHeight) }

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
    private let hideButton = UIButton(type: .system).hqPad()
    private let startButton = UIButton(type: .system).hqPad()

    // Swipe feedback overlay (green Start / muted Hide)
    private let swipeOverlay = UIView()
    private let swipeIconCircle = UIView()
    private let swipeIconView = UIImageView()
    private let swipeTextLabel = UILabel()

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

        // Swipe overlay inside front card (clipped independently so frontCard keeps its drop shadow)
        swipeOverlay.isUserInteractionEnabled = false
        swipeOverlay.alpha = 0
        swipeOverlay.layer.cornerCurve = .continuous
        swipeOverlay.clipsToBounds = true
        swipeIconCircle.layer.cornerCurve = .continuous
        swipeIconView.contentMode = .scaleAspectFit
        swipeIconCircle.addSubview(swipeIconView)
        swipeTextLabel.font = HQFont.scaled(18, weight: .semibold, like: .headline, cap: 20)
        swipeOverlay.addSubview(swipeIconCircle)
        swipeOverlay.addSubview(swipeTextLabel)
        frontCard.addSubview(swipeOverlay)

        pan.delegate = self
        frontCard.addGestureRecognizer(pan)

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
    }

    /// The deck at rest: nothing in the air, the top card in the middle. A flight under way is dropped first, so its
    /// ending (which UIKit reports at once, unfinished, when the motion is removed) sends nothing.
    private func rest() {
        flight = nil
        animatingOut = false
        frontCard.layer.removeAllAnimations()
        backCard1.layer.removeAllAnimations()
        frontCard.transform = .identity
        frontCard.alpha = 1
        backCard1.transform = .identity
        backCard1.alpha = 0.88
        swipeOverlay.alpha = 0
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
        introPill.isHidden = g.undoFrame != nil   // [deck-undo] the Undo pill stands in its place
        deckHost.isHidden = false

        // Intro bubble
        introPill.frame = g.introFrame
        introPill.layer.cornerRadius = Theme.isDesktop ? HQShape.radius(8, .card) : min(18, g.introFrame.height / 2)
        introLabel.font = g.introFont
        introLabel.text = row.deck.intro
        introLabel.frame = introPill.bounds.insetBy(dx: dp(14), dy: dp(8))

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

        // Icon badge
        let box = ProactiveDeckLayout.iconBox
        iconBadge.frame = CGRect(x: padH, y: padV, width: box, height: box)
        iconBadge.layer.cornerRadius = Theme.isDesktop ? 6 : 11
        let symCfg = UIImage.SymbolConfiguration(pointSize: MacIdiom.half(18), weight: .semibold)
        iconGlyph.image = UIImage(systemName: ProactiveDeckCards.glyph(for: top.icon), withConfiguration: symCfg)
        iconGlyph.frame = iconBadge.bounds.insetBy(dx: dp(8), dy: dp(8))

        // Subtle deck counter ("1 of 3")
        if remaining > 1 {
            countLabel.isHidden = false
            countLabel.font = g.countFont
            let handled = row.deck.tasks.count - remaining
            countLabel.text = "\(handled + 1) of \(row.deck.tasks.count)"
            countLabel.frame = CGRect(x: w - padH - 80, y: padV + (box - 20) / 2, width: dp(80), height: dp(20))
        } else {
            countLabel.isHidden = true
        }

        // Title & pitch
        titleLabel.font = g.titleFont
        titleLabel.text = top.title
        let titleY = padV + box + 14
        let titleSize = titleLabel.sizeThatFits(CGSize(width: innerW, height: dp(80)))
        titleLabel.frame = CGRect(x: padH, y: titleY, width: innerW, height: ceil(titleSize.height))

        pitchLabel.font = g.pitchFont
        pitchLabel.text = top.pitch
        let pitchY = titleLabel.frame.maxY + dp(8)
        let btnY = h - padV - ProactiveDeckLayout.buttonHeight
        let sourceH = top.source == nil ? 0 : ProactiveDeckLayout.sourceHeight(g.sourceFont)
        let maxPitchH = max(24, btnY - pitchY - 14 - (top.source == nil ? 0 : sourceH + ProactiveDeckLayout.sourceGap))
        let pitchSize = pitchLabel.sizeThatFits(CGSize(width: innerW, height: maxPitchH))
        pitchLabel.frame = CGRect(x: padH, y: pitchY, width: innerW, height: min(maxPitchH, ceil(pitchSize.height)))

        // Where it came from ("Calendar · Thu 10:00"), quiet under the pitch; no line at all without one.
        sourceLabel.isHidden = top.source == nil
        sourceLabel.font = g.sourceFont
        sourceLabel.text = top.source
        sourceLabel.frame = CGRect(x: padH, y: pitchLabel.frame.maxY + ProactiveDeckLayout.sourceGap, width: innerW, height: sourceH)

        // Hide & Start capsule buttons side by side
        let btnW = floor((innerW - ProactiveDeckLayout.buttonGap) / 2)
        hideButton.frame = CGRect(x: padH, y: btnY, width: btnW, height: ProactiveDeckLayout.buttonHeight)
        startButton.frame = CGRect(x: hideButton.frame.maxX + ProactiveDeckLayout.buttonGap, y: btnY, width: innerW - btnW - ProactiveDeckLayout.buttonGap, height: ProactiveDeckLayout.buttonHeight)

        configureButtons(font: g.buttonFont)

        // Swipe overlay layout
        swipeOverlay.frame = frontCard.bounds
        swipeOverlay.layer.cornerRadius = cardRadius
        swipeIconCircle.frame = CGRect(x: dp(20), y: dp(20), width: dp(42), height: dp(42))
        swipeIconCircle.layer.cornerRadius = dp(22)
        swipeIconView.frame = swipeIconCircle.bounds.insetBy(dx: dp(10), dy: dp(10))
        swipeTextLabel.frame = CGRect(x: dp(22), y: swipeIconCircle.frame.maxY + dp(10), width: dp(120), height: dp(24))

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
        let highContrast = traitCollection.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let edge = ChatPalette.decisionEdge.resolvedColor(with: traitCollection)
        let fallbackEdge = ChatPalette.separator.resolvedColor(with: traitCollection).withAlphaComponent(0.32)
        let strokeColor = edge.cgColor.alpha > 0 ? edge.cgColor : fallbackEdge.cgColor
        let cardRadius = ChatMetrics.insetCardRadius
        let badgeRadius: CGFloat = Theme.isDesktop ? 6 : 11

        introPill.backgroundColor = ChatPalette.botBubble
        introLabel.textColor = ChatPalette.label

        settledPill.backgroundColor = ChatPalette.fill3
        settledLabel.textColor = ChatPalette.label2

        frontCard.backgroundColor = ChatPalette.decisionCard
        frontCard.layer.borderColor = strokeColor
        frontCard.layer.borderWidth = hair

        let showElevation = !deckHost.isHidden && !Theme.isDesktop && !highContrast
        if showElevation, !frontCard.bounds.isEmpty {
            frontCard.layer.shadowColor = (isDark ? UIColor.black : UIColor(hex: 0x1F2328)).cgColor
            frontCard.layer.shadowOpacity = isDark ? 0.36 : 0.11
            frontCard.layer.shadowRadius = 14
            frontCard.layer.shadowOffset = CGSize(width: 0, height: dp(6))
            frontCard.layer.shadowPath = UIBezierPath(roundedRect: frontCard.bounds, cornerRadius: cardRadius).cgPath
        } else {
            frontCard.layer.shadowOpacity = 0
            frontCard.layer.shadowPath = nil
        }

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
        if showElevation, !iconBadge.bounds.isEmpty {
            iconBadge.layer.shadowColor = amber.cgColor
            iconBadge.layer.shadowOpacity = isDark ? 0.34 : 0.42
            iconBadge.layer.shadowRadius = 7
            iconBadge.layer.shadowOffset = CGSize(width: 0, height: dp(3))
            iconBadge.layer.shadowPath = UIBezierPath(roundedRect: iconBadge.bounds, cornerRadius: badgeRadius).cgPath
        } else {
            iconBadge.layer.shadowOpacity = 0
            iconBadge.layer.shadowPath = nil
        }

        countLabel.textColor = ChatPalette.label3
        titleLabel.textColor = ChatPalette.label
        pitchLabel.textColor = ChatPalette.label2
        sourceLabel.textColor = ChatPalette.label3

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

        switch Self.swipe(g.state, translationX: t.x, velocityX: v.x) {
        case .follow:
            let angle = (t.x / 2400.0)
            frontCard.transform = CGAffineTransform(translationX: t.x, y: abs(t.x) * 0.04).rotated(by: angle)
            updateSwipeOverlay(start: t.x >= 0, progress: progress)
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
            self.swipeOverlay.alpha = 0
            self.backCard1.transform = .identity
            self.backCard1.alpha = 0.88
        }
    }

    private func updateSwipeOverlay(start: Bool, progress: CGFloat) {
        let w = frontCard.bounds.width
        if start {
            swipeOverlay.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.24)
            swipeIconCircle.backgroundColor = UIColor.systemGreen
            swipeIconCircle.frame = CGRect(x: dp(20), y: dp(20), width: dp(42), height: dp(42))
            swipeIconView.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(17), weight: .bold))
            swipeIconView.tintColor = .white
            swipeTextLabel.text = "Start"
            swipeTextLabel.textAlignment = .left
            swipeTextLabel.textColor = UIColor.systemGreen.resolvedColor(with: traitCollection)
            swipeTextLabel.frame = CGRect(x: dp(22), y: swipeIconCircle.frame.maxY + dp(10), width: dp(120), height: dp(24))
        } else {
            swipeOverlay.backgroundColor = ChatPalette.fill3.withAlphaComponent(0.8)
            swipeIconCircle.backgroundColor = ChatPalette.label3
            swipeIconCircle.frame = CGRect(x: max(20, w - 62), y: dp(20), width: dp(42), height: dp(42))
            swipeIconView.image = UIImage(systemName: "eye.slash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(16), weight: .bold))
            swipeIconView.tintColor = ChatPalette.page
            swipeTextLabel.text = "Hide"
            swipeTextLabel.textAlignment = .right
            swipeTextLabel.textColor = ChatPalette.label2
            swipeTextLabel.frame = CGRect(x: max(20, w - 142), y: swipeIconCircle.frame.maxY + dp(10), width: dp(120), height: dp(24))
        }
        swipeOverlay.alpha = min(1.0, progress * 1.15)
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
                self.swipeOverlay.alpha = 0
            } completion: { [weak self] finished in
                self?.land(leaving, finished: finished)
            }
            return
        }
        updateSwipeOverlay(start: start, progress: 1.0)
        UIView.animate(withDuration: 0.26, delay: 0, options: [.curveEaseIn]) {   // motion-ok: Reduce Motion took the crossfade above
            self.frontCard.transform = CGAffineTransform(translationX: targetX, y: 18).rotated(by: dir * 0.14)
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
