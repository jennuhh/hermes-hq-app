import UIKit

/// [refine 2026-12-08] The one surface of the small things that float over the Mac's transcript (the status capsule,
/// the notice, the jump arrow, the reply / edit banner). Owner: "we have AI-slopped the UI on the mac app". Each was
/// Liquid Glass laid over a page-coloured plate: glass, which exists to show what is behind it, on a backing put there
/// so nothing shows. The Mac draws the plate alone now, with one faint line so it reads on the page: the page's colour
/// and the message box's line in the iOS look; in the Desktop Look the fill, line and corner the look already gave
/// these once it had flattened their glass (`ThemeChrome.solidify`), so that look draws as before. No shadow.
/// The iPhone and the iPad keep their glass.
enum MacFloatSurface {
    /// The effect of the view that holds such a thing's words: none on the Mac, glass elsewhere.
    static func glass() -> UIVisualEffect? { DeviceWord.isMac ? nil : UIGlassEffect(style: .regular) }

    /// `radius`: the plate's own corner (half its height for a capsule). `fill`: the iOS look's surface (the page's
    /// colour; the menu surface for a list that opens over the chat). Called from the owner's layout pass, so the line
    /// follows light and dark and the look.
    static func style(_ plate: UIView, radius: CGFloat, traits: UITraitCollection, fill: UIColor = ChatPalette.page) {
        let desktop = Theme.isDesktop
        plate.backgroundColor = desktop ? ChatPalette.editor : fill
        plate.layer.borderWidth = desktop ? HQShape.hairline : HQShape.pixel(traits.displayScale)
        plate.layer.borderColor = (desktop ? ChatPalette.strokeSecondary : MacMessageBox.line).resolvedColor(with: traits).cgColor
        plate.layer.cornerRadius = desktop ? min(radius, HQShape.desktopRadius(.card)) : radius
        plate.layer.cornerCurve = .continuous
    }
}

/// Jump to latest (spec 06 §4.4): a 44 pt interactive glass circle with a down chevron. The spec shows no count and
/// no dot (the owner rejected unread numbers); `showsCount` exists for the brief's optional count, off by default.
final class JumpButton: UIView {
    static var showsCount = false
    var onTap: (() -> Void)?
    private let glass: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: JumpButton.jumpGlass(tinted: false))
        view.cornerConfiguration = .capsule()
        return view
    }()
    /// [refine 2026-12-08] The Mac's iOS look draws no glass here: the circle is `backing` alone (`MacFloatSurface`).
    private static func jumpGlass(tinted: Bool) -> UIVisualEffect? {
        guard !DeviceWord.isMac else { return nil }
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        if tinted { effect.tintColor = ChatPalette.tint }
        return effect
    }
    private let chevron = UIImageView()
    private let countLabel = UILabel()
    /// [Mac AAA 2026-11-17] The page's colour on the Mac (the iOS look), as the Find bar's and the activity pill's: over
    /// a dark message glass alone took its colour and its words read through. [refine 2026-12-08] It is the whole
    /// circle now, with one faint line; "Approval needed" and "Question waiting" are the accent's own capsule.
    private let backing = UIView()
    private(set) var isShown = false
    /// Called whenever `isShown` transitions, so paired centred bubbles can slide aside or re-centre smoothly.
    var onShownChange: ((_ shown: Bool, _ animated: Bool) -> Void)?
    /// When paired beside a centred pill, matches its visible height (e.g. 34 pt beside the folded activity pill,
    /// 44 pt beside a prompt chip) while keeping the 44×44 touch target. Nil uses each look's default diameter.
    var matchedVisualHeight: CGFloat? {
        didSet {
            guard matchedVisualHeight != oldValue else { return }
            updateArrowSymbol()
            setNeedsLayout()
        }
    }
    /// Capsule modes for the floating jump control: plain jump-to-latest circle, "Approval needed", or
    /// "Question waiting" when a live ask card is scrolled out of sight (no dot or badge count).
    enum Mode: Equatable {
        case latest
        case approval
        case ask(up: Bool)

        var isCapsule: Bool { self != .latest }
        var title: String {
            switch self {
            case .latest: ""
            case .approval: "Approval needed"
            case .ask(let up): up ? "↑ Question waiting" : "↓ Question waiting"
            }
        }
        var accessibilityLabel: String {
            switch self {
            case .latest: "Jump to Latest"
            case .approval: "Approval needed"
            case .ask: "Question waiting"
            }
        }
        var accessibilityHint: String? {
            switch self {
            case .latest: nil
            case .approval: "Scrolls to the request."
            case .ask: "Scrolls to the waiting question."
            }
        }
        var identifier: String {
            switch self {
            case .latest: "chat.jump"
            case .approval: "jump.approval"
            case .ask: "jump.ask"
            }
        }
    }

    private(set) var mode: Mode = .latest
    /// L422: true while in approval mode (kept for callers/tests).
    var approvalMode: Bool { mode == .approval }
    var onSizeChange: (() -> Void)?
    private let approvalLabel = UILabel()

    /// The width the button wants now: a circle, or a capsule around the words.
    var preferredWidth: CGFloat {
        guard mode.isCapsule else { return ChatMetrics.jumpSize }
        // [desktop-frost] The look's flat capsule around the words; off the look, the glass capsule.
        if desktop { return max(ChatMetrics.jumpSize, ceil(flatLabel.intrinsicContentSize.width) + dp(24)) }
        return ceil(approvalLabel.intrinsicContentSize.width) + dp(32)
    }

    // [desktop-frost] The Desktop Look's jump (owner, build 321): a small flat round button where the iOS look's sits,
    // sized like a desktop icon button (36 pt circle in the 44 pt tap area), a hairline border, the composer's fill over
    // a light blur (no Liquid Glass), a down arrow. An approval waiting out of sight widens it into a flat capsule of the
    // same fill with an accent border and "Approval needed" in the accent (no glass, no count). Look off: the glass
    // circle.
    static let desktopDiameter: CGFloat = MacIdiom.pt(36)
    /// The tap area (the whole button) holding the circle.
    private let flat = UIView()
    private let circle = DesktopFrostView()
    private let flatArrow = UIImageView()
    /// "Approval needed" inside the look's flat capsule.
    private let flatLabel = UILabel()
    private(set) var desktop = false

    /// The look's round button, or the glass circle again.
    func applyLook() {
        desktop = Theme.isDesktop
        glass.isHidden = desktop
        flat.isHidden = !desktop
        countLabel.alpha = desktop ? 0 : 1
        if desktop {
            let accent = mode.isCapsule
            let portal = ThemeTable.portalDesktop
            circle.color = portal ? ChatPalette.elevated : ChatPalette.editor
            circle.tintAlpha = portal ? 1 : 0.88
            circle.layer.borderWidth = accent ? 1.5 : HQShape.hairline
            let idleStroke = portal ? HQPalette.controlStroke : ChatPalette.strokeSecondary
            circle.layer.borderColor = (accent ? ChatPalette.tint : idleStroke).resolvedColor(with: traitCollection).cgColor
            flatArrow.image = UIImage(systemName: "arrow.down",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(15), weight: .semibold))
            flatArrow.tintColor = accent ? ChatPalette.tint : ChatPalette.label2
            flatArrow.isHidden = accent
            flatLabel.isHidden = !accent
            if portal {
                let shadow = PortalChrome.popoverShadow(dark: traitCollection.userInterfaceStyle == .dark)
                flat.layer.shadowColor = UIColor.black.cgColor
                flat.layer.shadowOpacity = shadow.opacity
                flat.layer.shadowOffset = CGSize(width: 0, height: 3)
                flat.layer.shadowRadius = 8
            } else {
                flat.layer.shadowOpacity = 0
            }
        }
        updateArrowSymbol()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private func updateArrowSymbol() {
        let glassD = matchedVisualHeight ?? ChatMetrics.jumpSize
        let glassSize: CGFloat = glassD <= MacIdiom.pt(36) ? MacIdiom.half(15) : MacIdiom.half(18)
        chevron.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: glassSize, weight: .semibold))
        if desktop {
            let flatD = matchedVisualHeight ?? Self.desktopDiameter
            let flatSize: CGFloat = flatD <= MacIdiom.pt(36) ? MacIdiom.half(15) : MacIdiom.half(17)
            flatArrow.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: flatSize, weight: .semibold))
        }
    }

    /// The tap area's height: 44 pt in both looks.
    var preferredHeight: CGFloat { ChatMetrics.jumpSize }

    /// The look's circle, in the button's coordinates (tests).
    var flatCircleFrame: CGRect { circle.frame }

    /// The visible glass/flat circle or capsule frame in the button's coordinates (tests).
    var visibleShapeFrame: CGRect { desktop ? circle.frame : glass.frame }

    func setApproval(_ on: Bool) {
        setMode(on ? .approval : .latest)
    }

    func setMode(_ next: Mode) {
        guard next != mode else { return }
        mode = next
        let capsule = next.isCapsule
        defer { if desktop { applyLook(); onSizeChange?() } }   // [desktop-frost] the round button's accent
        glass.effect = Self.jumpGlass(tinted: capsule)
        approvalLabel.text = next.title
        flatLabel.text = next.title
        approvalLabel.isHidden = !capsule
        chevron.isHidden = capsule
        isAccessibilityElement = true
        accessibilityLabel = next.accessibilityLabel
        accessibilityHint = next.accessibilityHint
        accessibilityIdentifier = next.identifier
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        onSizeChange?()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        if DeviceWord.isMac {
            backing.isUserInteractionEnabled = false
            addSubview(backing)
        }
        addSubview(glass)
        // An 18 pt down arrow (spec 06 §4.4).
        chevron.image = UIImage(systemName: "arrow.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(18), weight: .semibold))
        chevron.tintColor = ChatPalette.label2
        chevron.contentMode = .center
        glass.contentView.addSubview(chevron)
        approvalLabel.text = "Approval needed"
        approvalLabel.font = HQFont.preferred(.subheadline).withSize(min(HQFont.preferred(.subheadline).pointSize, 20))
        approvalLabel.adjustsFontForContentSizeCategory = true
        approvalLabel.textColor = ChatPalette.onTint
        approvalLabel.textAlignment = .center
        approvalLabel.isHidden = true
        glass.contentView.addSubview(approvalLabel)
        flatLabel.text = "Approval needed"
        flatLabel.font = approvalLabel.font
        flatLabel.adjustsFontForContentSizeCategory = true
        flatLabel.textColor = ChatPalette.tint
        flatLabel.textAlignment = .center
        flatLabel.isHidden = true
        countLabel.font = HQFont.digits(12, weight: .semibold, like: .caption1, cap: 18)
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.textColor = ChatPalette.onTintFill
        countLabel.backgroundColor = ChatPalette.tintFill
        countLabel.textAlignment = .center
        countLabel.layer.cornerRadius = dp(10)
        countLabel.layer.masksToBounds = true
        countLabel.isHidden = true
        addSubview(countLabel)
        // Tap on self so the entire 44×44 touch target stays tappable even when the drawn circle shrinks to match a 34 pt pill.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        addGestureRecognizer(tap)
        // [mac] Feel list B: the jump button lights under the pointer, in either look.
        PointerEffects.surface(glass, capsule: true, host: glass.contentView)
        PointerEffects.surface(flat, capsule: true, above: circle.backing, host: circle)
        flat.isHidden = true
        circle.isUserInteractionEnabled = false
        circle.layer.masksToBounds = true
        flatArrow.contentMode = .center
        circle.addSubview(flatArrow)
        circle.addSubview(flatLabel)
        flat.addSubview(circle)
        addSubview(flat)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "Jump to Latest"
        accessibilityIdentifier = "chat.jump"
        alpha = 0
        isHidden = true
        // The words grow with the text size (to their cap), so the capsule asks to be resized with them.
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: JumpButton, _) in
            guard view.mode.isCapsule else { return }
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
            view.onSizeChange?()
        }
        if DeviceWord.isMac {   // [refine 2026-12-08] the circle's line follows light and dark
            registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: JumpButton, _) in view.setNeedsLayout() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var intrinsicContentSize: CGSize { CGSize(width: preferredWidth, height: preferredHeight) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let glassD = min(matchedVisualHeight ?? bounds.height, bounds.width, bounds.height)
        let glassW = mode.isCapsule ? bounds.width : glassD
        glass.frame = CGRect(x: ((bounds.width - glassW) / 2).rounded(), y: ((bounds.height - glassD) / 2).rounded(), width: glassW, height: glassD)
        backing.frame = glass.frame
        backing.isHidden = desktop || !DeviceWord.isMac || glass.isHidden
        if !backing.isHidden {
            MacFloatSurface.style(backing, radius: glass.frame.height / 2, traits: traitCollection)
            if mode.isCapsule {   // the accent's capsule under the white words: no line
                backing.backgroundColor = ChatPalette.tint
                backing.layer.borderWidth = 0
            }
        }
        if desktop {
            flat.frame = bounds
            let d = min(matchedVisualHeight ?? Self.desktopDiameter, bounds.width, bounds.height)
            // The plain jump is the circle matching the paired pill (or 36 pt solo); an approval or waiting ask, a capsule.
            let w = mode.isCapsule ? max(d, bounds.width - (ChatMetrics.jumpSize - d)) : d
            circle.frame = CGRect(x: ((bounds.width - w) / 2).rounded(), y: ((bounds.height - d) / 2).rounded(), width: w, height: d)
            circle.layer.cornerRadius = d / 2
            flatArrow.frame = circle.bounds
            flatLabel.frame = circle.bounds.insetBy(dx: dp(8), dy: 0)
            if ThemeTable.portalDesktop {
                flat.layer.shadowPath = UIBezierPath(roundedRect: circle.frame, cornerRadius: d / 2).cgPath
            }
        }
        chevron.frame = glass.contentView.bounds
        approvalLabel.frame = glass.contentView.bounds
        // [a11y] The count's text grows with the text size (to 18 pt), so its pill grows with it.
        let h = max(18, ceil(countLabel.font.lineHeight) + MacIdiom.pt(2))
        let w = max(h, countLabel.intrinsicContentSize.width + 10)
        countLabel.frame = CGRect(x: (bounds.width - w) / 2, y: -h / 2, width: w, height: h)
        countLabel.layer.cornerRadius = h / 2
    }

    func setCount(_ count: Int) {
        countLabel.isHidden = !Self.showsCount || count <= 0
        countLabel.text = count > 99 ? "99+" : "\(count)"
        setNeedsLayout()
    }

    /// The desktop's `thread-jump-in` / `-out` (V:styles.css:2498): it arrives from 0.3 rem lower at 1.1× and settles
    /// to 1 over 200 ms on cubic-bezier(0.22, 1, 0.36, 1); it leaves 0.3 rem lower at 0.9× over 180 ms ease-in, always
    /// shrinking the way it travels. Reduce Motion: a 120 ms linear fade either way.
    private static let drop: CGFloat = MacIdiom.half(4.8)
    private static func away(_ scale: CGFloat) -> CGAffineTransform { CGAffineTransform(translationX: 0, y: drop).scaledBy(x: scale, y: scale) }

    func setShown(_ shown: Bool, animated: Bool = true) {
        guard shown != isShown else { return }
        isShown = shown
        onShownChange?(shown, animated)
        if shown {
            isHidden = false
            if animated && !HQMotion.reduced {
                transform = Self.away(1.1)
                let curve = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.22, y: 1), controlPoint2: CGPoint(x: 0.36, y: 1))
                let animator = UIViewPropertyAnimator(duration: HQMotion.fade, timingParameters: curve)
                animator.addAnimations { self.alpha = 1; self.transform = .identity }
                animator.startAnimation()
            } else if animated {
                transform = .identity
                UIView.animate(withDuration: HQMotion.quick, delay: 0, options: [.curveLinear, .beginFromCurrentState]) { self.alpha = 1 }   // motion-ok: Reduce Motion's fade
            } else {
                alpha = 1; transform = .identity
            }
        } else {
            let done = { [weak self] in guard let self, !self.isShown else { return }; self.isHidden = true }
            if animated {
                let moves = !HQMotion.reduced   // under Reduce Motion it only fades
                UIView.animate(withDuration: moves ? 0.18 : 0.12, delay: 0, options: [moves ? .curveEaseIn : .curveLinear, .beginFromCurrentState]) {
                    self.alpha = 0
                    if moves { self.transform = Self.away(0.9) }
                } completion: { _ in done() }
            } else {
                alpha = 0
                done()
            }
        }
    }

    @objc private func tapped() { onTap?() }

    override func accessibilityActivate() -> Bool { onTap?(); return true }
}

/// Pure horizontal/vertical placement solver for `JumpButton`:
/// - When no centred bubble is present, sits centred above the composer/dock.
/// - When a centred bubble is present (folded activity pill, tucked prompt chip, read-aloud strip, group paused or
///   continue capsule, away voice pill) and the combined `[ bubble ] + gap + [ jump ]` pair fits within the column
///   margins, treats the bubble and jump button as one combined centred entity: matches the jump circle's visible
///   height to the pill's height, shifts the bubble left when `jumpShown` is true (leaving it dead-centred when
///   hidden), and places the jump button immediately to its right.
/// - If the pair doesn't fit on one line, steps above all bubbles, centred.
struct JumpButtonLayout {
    enum BubbleID: Hashable {
        case activityShelf
        case promptChip
        case readAloudStrip
        case roomPaused
        case roomContinue
        case talkAwayPill
    }

    struct Bubble: Equatable {
        let id: BubbleID
        /// Natural (unshifted) horizontal centre in `chat.view` coordinates.
        let naturalCenterX: CGFloat
        /// Visible horizontal width of the bubble.
        let width: CGFloat
        /// Distance of the bubble's full frame bottom edge above `memoNotice.topAnchor`.
        let bottomAboveNotice: CGFloat
        /// Full frame height (e.g. 44 pt touch target).
        let height: CGFloat
        /// Visible glass/pill height (e.g. 34 pt for folded activity pill, 44 pt for prompt chip).
        let visualHeight: CGFloat
        /// Top edge above `memoNotice.topAnchor` (used if jump button must step above it).
        let topAboveNotice: CGFloat
    }

    struct Result: Equatable {
        /// Horizontal offset of `jumpButton` from `columnCenterX` (0 = centred).
        let centerXOffset: CGFloat
        /// Positive distance of `jumpButton.bottomAnchor` above `memoNotice.topAnchor`.
        let bottomAboveNotice: CGFloat
        /// Which bubble the jump button is paired beside, or nil when solo or stacked above.
        let pairedBubbleID: BubbleID?
        /// Horizontal shift applied to `pairedBubbleID` when `jumpShown` is true (negative = left); 0 when hidden.
        let pairedBubbleShiftX: CGFloat
        /// Target visible height for `jumpButton`'s drawn circle/capsule when paired, or nil for default size.
        let matchedVisualHeight: CGFloat?
    }

    static func solve(
        columnCenterX: CGFloat,
        minLeadingX: CGFloat,
        maxTrailingX: CGFloat,
        jumpWidth: CGFloat,
        jumpHeight: CGFloat,
        defaultCircleInset: CGFloat,
        isCapsule: Bool,
        jumpShown: Bool,
        soloBottomGap: CGFloat,
        aboveBubbleGap: CGFloat,
        bubbleHorizontalGap: CGFloat = ChatMetrics.jumpBubbleGap,
        minBottomMargin: CGFloat = 4,
        floorAboveNotice: CGFloat,
        bubbles: [Bubble]
    ) -> Result {
        let active = bubbles
            .filter { $0.topAboveNotice > floorAboveNotice + 0.5 }
            .sorted { $0.bottomAboveNotice < $1.bottomAboveNotice }

        guard !active.isEmpty else {
            return Result(centerXOffset: 0, bottomAboveNotice: floorAboveNotice + soloBottomGap,
                          pairedBubbleID: nil, pairedBubbleShiftX: 0, matchedVisualHeight: nil)
        }

        let minBottom = floorAboveNotice + minBottomMargin

        for candidate in active {
            let matchedHeight = min(jumpHeight, max(MacIdiom.pt(32), candidate.visualHeight.rounded()))
            let visualJumpW = isCapsule ? max(matchedHeight, jumpWidth - 2 * defaultCircleInset) : matchedHeight
            let pairWidth = candidate.width + bubbleHorizontalGap + visualJumpW
            let pairMinX = (columnCenterX - pairWidth / 2).rounded()
            let pairMaxX = pairMinX + pairWidth
            guard pairMinX >= minLeadingX - 0.5 && pairMaxX <= maxTrailingX + 0.5 else { continue }

            let bubbleTargetCenterX = pairMinX + candidate.width / 2
            let bubbleShiftX = (bubbleTargetCenterX - candidate.naturalCenterX).rounded()
            let jumpTargetCenterX = pairMaxX - visualJumpW / 2
            let jumpLeading = jumpTargetCenterX - visualJumpW / 2
            let jumpTrailing = jumpTargetCenterX + visualJumpW / 2

            let midY = candidate.bottomAboveNotice + candidate.height / 2
            let bottom = max(minBottom, (midY - jumpHeight / 2).rounded())
            let visualBottom = bottom + (jumpHeight - matchedHeight) / 2
            let visualTop = visualBottom + matchedHeight

            let collides = active.contains { other in
                guard other.id != candidate.id else { return false }
                let otherMinX = other.naturalCenterX - other.width / 2
                let otherMaxX = other.naturalCenterX + other.width / 2
                let hOverlap = jumpLeading < otherMaxX - 0.5 && jumpTrailing > otherMinX + 0.5
                let vOverlap = visualBottom < other.topAboveNotice - 0.5 && visualTop > other.bottomAboveNotice + 0.5
                return hOverlap && vOverlap
            }
            if !collides {
                return Result(
                    centerXOffset: (jumpTargetCenterX - columnCenterX).rounded(),
                    bottomAboveNotice: bottom,
                    pairedBubbleID: candidate.id,
                    pairedBubbleShiftX: jumpShown ? bubbleShiftX : 0,
                    matchedVisualHeight: matchedHeight
                )
            }
        }

        let highestTop = active.map(\.topAboveNotice).max() ?? floorAboveNotice
        return Result(centerXOffset: 0, bottomAboveNotice: highestTop + aboveBubbleGap,
                      pairedBubbleID: nil, pairedBubbleShiftX: 0, matchedVisualHeight: nil)
    }
}

/// A chat's project identity shown in the header subtitle for a project chat.
struct ChatProjectBadge: Equatable {
    var name: String
    var emoji: String? = nil
    var color: UIColor? = nil
    var key: String? = nil   // A label alone cannot distinguish two folders with the same name.
}

/// [compact-composer] The active model shown under the bot name in the full-capsule header pill, paired with its
/// proper vector provider logo (no effort text, no verbose context tags).
struct ChatModelBadge: Equatable {
    var providerSlug: String
    var modelId: String
    var name: String

    init(providerSlug: String, modelId: String, name: String) {
        self.providerSlug = providerSlug
        self.modelId = modelId
        self.name = ModelNames.spacesInsteadOfDashes(name)
    }
}

/// The title in the bar (spec 06 §4.1): a full-capsule glass pill (44 pt tall) holding the head (left of the
/// name, added at integration through `accessory`), the name, and an optional subtitle or model badge.
final class ChatTitleView: UIView {
    var onTap: (() -> Void)?
    /// [Mac UI check 2026-11-13] V24: what a click on the title opens, shown when the pointer rests on it (the Mac's
    /// sidebar buttons say theirs). Its words keep the window's own tip from naming it.
    var tip: String? {
        didSet {
            guard tip != oldValue else { return }
            if let tipInteraction { removeInteraction(tipInteraction) }
            tipInteraction = tip.map { UIToolTipInteraction(defaultToolTip: $0) }
            if let tipInteraction { addInteraction(tipInteraction) }
        }
    }
    private var tipInteraction: UIToolTipInteraction?
    private let glass: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .capsule()
        return view
    }()
    private let nameLabel = UILabel()
    var pullRequest: SessionPRStatus? {
        didSet {
            guard pullRequest != oldValue else { return }
            setName(); updateLabel(); invalidateIntrinsicContentSize(); setNeedsLayout(); onSizeChange?()
        }
    }
    /// The bot's name under a session's title (spec 06 §4.1: any session that isn't the bot's own chat), 13 pt capped
    /// at 18, label-2.
    private let subtitleLabel = UILabel()
    var subtitle: String? {
        didSet {
            guard subtitle != oldValue else { return }
            let had = oldValue != nil || subtitleProject != nil || subtitleModel != nil
            let has = hasSubtitle
            updateSubtitle()
            if had != has { updateFont() }   // [ui-sizing] the pair's fit
            updateLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// [new-chat-project] A project mark and name shown in the subtitle for a project chat, replacing the redundant
    /// bot name (and preceding any trailing Mac status/model suffix).
    var subtitleProject: ChatProjectBadge? {
        didSet {
            guard subtitleProject != oldValue else { return }
            let had = subtitle != nil || oldValue != nil || subtitleModel != nil
            let has = hasSubtitle
            updateSubtitle()
            if had != has { updateFont() }   // [ui-sizing] the pair's fit
            updateLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            onSizeChange?()
        }
    }
    /// [compact-composer] The active model shown under the bot name with its proper vector provider logo.
    var subtitleModel: ChatModelBadge? {
        didSet {
            guard subtitleModel != oldValue else { return }
            let hadModel = oldValue != nil
            let had = subtitle != nil || subtitleProject != nil || hadModel
            let has = hasSubtitle
            if had != has || hadModel != (subtitleModel != nil) { updateFont() }
            updateSubtitle()
            updateLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            onSizeChange?()
        }
    }
    /// [openclaw-chat] A small dot before the subtitle: the iPhone's "otto" over "• Main" (Main's blue, green while a
    /// turn runs). Nil draws no dot.
    var subtitleDot: UIColor? {
        didSet {
            guard subtitleDot != oldValue else { return }
            updateSubtitle()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// [openclaw-chat] The title is the bot over its chat ("otto" over "• Main" or a side chat's name): the tight pair
    /// the model line uses, with or without the dot.
    var crumbPair = false {
        didSet {
            guard crumbPair != oldValue else { return }
            updateFont()
            updateSubtitle()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// [openclaw-chat] The breadcrumb is one line: it says the bot itself, and its dot says a turn runs.
    private var hasSubtitle: Bool { crumb == nil && (subtitle != nil || subtitleProject != nil || subtitleModel != nil) }
    /// The rendered subtitle text (tests).
    var shownSubtitleText: String? { subtitleLabel.isHidden ? nil : (subtitleLabel.attributedText?.string ?? subtitleLabel.text) }
    /// Whether the rendered subtitle carries an inline glyph attachment (tests).
    var subtitleHasAttachment: Bool {
        guard !subtitleLabel.isHidden, let attributed = subtitleLabel.attributedText else { return false }
        return attributed.containsAttachments(in: NSRange(location: 0, length: attributed.length))
    }

    private func updateSubtitle() {
        subtitleLabel.isHidden = !hasSubtitle
        guard hasSubtitle else {
            subtitleLabel.attributedText = nil
            subtitleLabel.text = nil
            return
        }
        guard let font = subtitleLabel.font, subtitleProject != nil || subtitleModel != nil || subtitleDot != nil else {
            subtitleLabel.attributedText = nil
            subtitleLabel.text = subtitle
            return
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ChatPalette.label2]
        let out = NSMutableAttributedString()
        if let dot = subtitleDot {
            // The mock-up's 6 pt dot beside 11 pt words: the dot keeps that ratio to the line's size.
            let side = max(dp(5), (font.pointSize * 6 / 11).rounded())
            let color = dot.resolvedColor(with: traitCollection)
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                color.setFill()
                UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).fill()
            }
            let attachment = NSTextAttachment(image: image)
            attachment.bounds = CGRect(x: 0, y: ((font.capHeight - side) / 2).rounded(), width: side, height: side)
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: "\u{2005}", attributes: attrs))
        }
        if let project = subtitleProject {
            if let emoji = project.emoji, !emoji.isEmpty {
                out.append(NSAttributedString(string: emoji + "\u{2009}", attributes: attrs))
            } else if let icon = UIImage(systemName: "folder.fill",
                                         withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)) {
                let tint = (project.color ?? ChatPalette.label2).resolvedColor(with: traitCollection)
                out.append(NSAttributedString(attachment: NSTextAttachment(image: icon.withTintColor(tint, renderingMode: .alwaysOriginal))))
                out.append(NSAttributedString(string: "\u{2009}", attributes: attrs))
            }
            out.append(NSAttributedString(string: project.name, attributes: attrs))
        }
        if let subtitle, !subtitle.isEmpty {
            if out.length > 0, subtitleProject != nil { out.append(NSAttributedString(string: " · ", attributes: attrs)) }
            out.append(NSAttributedString(string: subtitle, attributes: attrs))
        }
        if let model = subtitleModel, !model.name.isEmpty {
            if out.length > 0 { out.append(NSAttributedString(string: " · ", attributes: attrs)) }
            let logoSide = ceil(font.pointSize)
            let logo = ProviderLogo.image(provider: model.providerSlug, modelId: model.modelId, size: logoSide, traits: traitCollection)
            let attachment = NSTextAttachment(image: logo)
            attachment.bounds = CGRect(x: 0, y: ((font.capHeight - logoSide) / 2).rounded(), width: logoSide, height: logoSide)
            out.append(NSAttributedString(attachment: attachment))
            out.append(NSAttributedString(string: "\u{2009}" + model.name, attributes: attrs))
        }
        subtitleLabel.attributedText = out
    }
    var accessory: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let accessory { glass.contentView.addSubview(accessory) }
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// At AX2 and larger the title drops the face (spec 06 §10).
    private var showsAccessory: Bool {
        guard accessory != nil else { return false }
        // The app's text size, not this view's: the bar caps its items' size category.
        let category = window?.windowScene?.traitCollection.preferredContentSizeCategory ?? UIApplication.shared.preferredContentSizeCategory
        return !category.isAccessibilityCategory || category == .accessibilityMedium
    }
    var title: String = "" {
        didSet {
            nameLabel.text = title
            applyLook()
            setName()
            updateLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// [tasks-first] A menu the title opens on a tap, in place of `onTap` (a task's page: the list the task is in,
    /// to move it; or in Compact mode the chat header's model switcher + Bot Info menu).
    var menu: UIMenu? {
        didSet {
            syncMenuButton()
            guard (menu == nil) != (oldValue == nil) else { return }
            accessibilityHint = menu == nil ? nil : "Shows a menu"
            setName()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    /// Draws a small up-and-down chevron after the title while `menu != nil` (on for task list selectors; off for the
    /// clean Compact chat header capsule).
    var showsMenuChevron = true {
        didSet {
            guard showsMenuChevron != oldValue else { return }
            setName()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }
    private let menuButton: UIButton = {
        let button = UIButton(type: .custom).hqPad()
        button.showsMenuAsPrimaryAction = true
        button.isHidden = true
        button.isAccessibilityElement = false
        return button
    }()

    /// UX study #248: the chat's bot is muted; a bell.slash follows the name and VoiceOver says "Muted".
    var muted = false {
        didSet {
            guard muted != oldValue else { return }
            setName()
            updateLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
    }

    // MARK: [openclaw-chat] The Mac's breadcrumb (App/Chat/ChatCrumb.swift)

    /// "otto / Main" in place of the name and its line; nil draws the title as ever.
    var crumb: ChatCrumb? {
        didSet {
            guard crumb != oldValue else { return }
            who.words = crumb?.helpersWords
            syncMenuButton()
            if (crumb == nil) != (oldValue == nil) {
                // The breadcrumb's first run (the bot, in grey) became the label's own colour: the plain title is
                // strong ink again.
                if crumb == nil { nameLabel.attributedText = nil; nameLabel.textColor = ChatPalette.label; nameLabel.text = title }
                updateSubtitle()
                updateFont()
            }
            setName()
            // The Desktop Look draws the name in `applyLook`: drawn now, so the bar measures the breadcrumb, not the
            // old title.
            if Theme.isDesktop { applyLook() }
            updateLabel()
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            onSizeChange?()
        }
    }
    /// The chat's menu, hung from the chat's name in the breadcrumb (a `menu` set for the whole title comes first).
    var crumbMenu: UIMenu? {
        didSet {
            syncMenuButton()
            guard (crumbMenu == nil) != (oldValue == nil), crumb != nil else { return }
            setName()
            if Theme.isDesktop { applyLook() }   // the chevron comes or goes before the bar measures the title
            invalidateIntrinsicContentSize()
            setNeedsLayout()
            onSizeChange?()
        }
    }
    /// The bot's small face among who is in the chat.
    var crumbFace: UIView? {
        get { who.face }
        set { who.face = newValue }
    }
    private let who = ChatCrumbWho()
    /// Where the chat's name starts in the breadcrumb's line (the menu hangs from there on).
    private var crumbLead: CGFloat = 0
    /// The breadcrumb as drawn (tests).
    var shownCrumbText: String? { crumb == nil ? nil : nameLabel.attributedText?.string }

    private var whoWidth: CGFloat {
        guard let crumb, crumb.helpers > 0 else { return 0 }
        return ChatCrumbWho.gap + ceil(who.intrinsicContentSize.width)
    }

    private func syncMenuButton() {
        let shown = menu ?? (crumb != nil ? crumbMenu : nil)
        menuButton.menu = shown
        menuButton.isHidden = shown == nil
    }

    /// The breadcrumb's line: the bot in grey, the slash, the chat's dot, then the chat's name in strong ink with the
    /// title's own marks (a pull request, the muted bell) and the chevron its menu hangs from.
    private func crumbText(_ crumb: ChatCrumb, size: CGFloat, system: Bool) -> NSAttributedString {
        let plain = system ? HQFont.system(ofSize: size, weight: .regular) : HQFont.face(ofSize: size, weight: .regular)
        let strong = system ? HQFont.system(ofSize: size, weight: .semibold) : HQFont.face(ofSize: size, weight: .semibold)
        let out = NSMutableAttributedString(attributedString: crumb.lead(font: plain, traits: traitCollection))
        crumbLead = ceil(out.size().width)
        out.append(nameText(crumb.chat, attributes: [.font: strong, .foregroundColor: ChatPalette.label]))
        if menu == nil, crumbMenu != nil,
           let mark = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(font: plain, scale: .small)) {
            out.append(NSAttributedString(string: "\u{2004}", attributes: [.font: plain]))
            out.append(NSAttributedString(attachment: NSTextAttachment(image: mark.withTintColor(ChatPalette.label2.resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal))))
        }
        return out
    }

    /// The breadcrumb's line as wide as its words, who is in the chat after it, and the menu over the chat's name.
    private func placeCrumb(from x: CGFloat, width: CGFloat) {
        guard crumb != nil else {
            who.isHidden = true
            return
        }
        let whoW = whoWidth
        let nameW = min(ceil(nameLabel.intrinsicContentSize.width), max(0, width - whoW))
        nameLabel.textAlignment = .natural
        nameLabel.frame = CGRect(x: x, y: 0, width: nameW, height: bounds.height)
        who.isHidden = whoW == 0
        if whoW > 0 {
            let size = who.intrinsicContentSize
            who.frame = CGRect(x: x + nameW + ChatCrumbWho.gap, y: ((bounds.height - size.height) / 2).rounded(),
                               width: max(0, min(size.width, bounds.width - x - nameW - ChatCrumbWho.gap)), height: size.height)
        }
        if menu == nil, crumbMenu != nil {
            let lead = min(crumbLead, nameW)
            menuButton.frame = CGRect(x: x + lead - dp(4), y: 0, width: nameW - lead + dp(8), height: bounds.height)
        }
    }

    private func updateLabel() {
        if let crumb {
            accessibilityLabel = (crumb.spoken + [pullRequest.map { "Pull request: " + $0.summary }, muted ? "Muted" : nil].compactMap { $0 })
                .joined(separator: ", ")
            return
        }
        accessibilityLabel = [title, pullRequest.map { "Pull request: " + $0.summary }, muted ? "Muted" : nil,
                              subtitleProject.map { "Project: \($0.name)" }, subtitle, subtitleModel?.name].compactMap { $0 }.joined(separator: ", ")
    }

    /// The name with the muted bell after it (Desktop Look draws its capitals in `applyLook`, on every layout).
    private func setName() {
        if Theme.isDesktop { setNeedsLayout(); return }
        if let crumb, let font = nameLabel.font {   // [openclaw-chat]
            nameLabel.attributedText = crumbText(crumb, size: font.pointSize, system: false)
            return
        }
        if muted || (menu != nil && showsMenuChevron) || pullRequest != nil, let font = nameLabel.font {
            nameLabel.attributedText = nameText(title, attributes: [.font: font, .foregroundColor: ChatPalette.label])
        } else if nameLabel.attributedText?.containsAttachments(in: NSRange(location: 0, length: nameLabel.attributedText?.length ?? 0)) == true
                    || nameLabel.text != title {
            nameLabel.text = title
        }
    }

    private func nameText(_ text: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let name = NSMutableAttributedString(string: text, attributes: attributes)
        guard let font = attributes[.font] as? UIFont else { return name }
        if let pr = pullRequest {
            let image = SessionPRGlyph.image(pr.state).withTintColor(SessionPRGlyph.color(pr.state).resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal)
            let mark = NSTextAttachment(image: image)
            let side = ceil(font.capHeight + dp(2))
            mark.bounds = CGRect(x: 0, y: -1, width: side, height: side)
            name.insert(NSAttributedString(string: " "), at: 0)
            name.insert(NSAttributedString(attachment: mark), at: 0)
        }
        // The muted bell, then the menu's chevron, each a hair after the name.
        for symbol in [muted ? "bell.slash" : nil, (menu != nil && showsMenuChevron) ? "chevron.up.chevron.down" : nil].compactMap({ $0 }) {
            guard let mark = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)) else { continue }
            name.append(NSAttributedString(string: "\u{2009}", attributes: attributes))
            name.append(NSAttributedString(attachment: NSTextAttachment(image: mark.withTintColor(ChatPalette.label2, renderingMode: .alwaysOriginal))))
        }
        return name
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(glass)
        nameLabel.textColor = ChatPalette.label
        nameLabel.lineBreakMode = .byTruncatingTail
        glass.contentView.addSubview(nameLabel)
        subtitleLabel.textColor = ChatPalette.label2
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.isHidden = true
        glass.contentView.addSubview(subtitleLabel)
        who.isHidden = true
        glass.contentView.addSubview(who)   // [openclaw-chat]
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        glass.addGestureRecognizer(tap)
        addSubview(menuButton)   // over the glass: with a menu, the tap is the menu's
        #if targetEnvironment(macCatalyst)
        MacHover.drawsOwnHover(menuButton)
        #endif
        isAccessibilityElement = true
        accessibilityTraits = .header
        accessibilityIdentifier = "chat.title"
        DesktopLayout.keepOwnLook(glass)          // [desktoplook2] the look draws this as the desktop's open tab
        PointerEffects.outline(self) { [weak self] in
            guard let self else { return nil }
            let box = self.bounds
            guard box.width > 0, box.height > 0 else { return nil }
            return PointerEffects.Outline(rect: box, radius: HQShape.radius(MacIdiom.on ? 10 : 6, .control), strong: false)
        }
        #if targetEnvironment(macCatalyst)
        islandChevron.image = UIImage(systemName: "chevron.right",
                                      withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        islandChevron.tintColor = ChatPalette.label3
        islandChevron.contentMode = .center
        islandChevron.alpha = 0
        islandChevron.isUserInteractionEnabled = false
        glass.contentView.addSubview(islandChevron)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(handleIslandHover(_:))))
        #endif
        layer.addSublayer(rule)
        updateFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: ChatTitleView, _) in
            view.updateFont()
            view.setNeedsLayout()
            view.onSizeChange?()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ChatTitleView, _) in
            if view.subtitleProject != nil || view.subtitleModel != nil || view.subtitleDot != nil { view.updateSubtitle() }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The title's size changed (Dynamic Type): the bar re-reads it.
    var onSizeChange: (() -> Void)?

    /// [Mac AAA 2026-11-16] The title's height and the face's side. The iPhone's glass is 44 pt with a 34 pt face; on
    /// the Mac both follow UI Scale (View › Make Text Bigger) as the window's other bars do, up to the bar's own 54 pt
    /// (at 150 % the name and the model line stayed at 100 % beside 22 pt sidebar rows).
    static var rowHeight: CGFloat {
        #if targetEnvironment(macCatalyst)
        min(54, (44 * macChrome).rounded())
        #else
        44
        #endif
    }
    /// The UI Scale percent alone on the Mac (`MacSidebar.chrome`); 1 elsewhere.
    static var macChrome: CGFloat {
        #if targetEnvironment(macCatalyst)
        MacGlyph.chromeScale   // [mac-idiom] in design points
        #else
        1
        #endif
    }
    /// [compact-composer] 28 pt inside the 44 pt full capsule leaves an even ~7–8 pt halo around the rounded-square
    /// bot face (matching Mac's 28 pt face and keeping corners clear of the 22 pt capsule curve).
    private var faceSide: CGFloat {
        min((28 * Self.macChrome).rounded(), Self.rowHeight - dp(6))
    }
    private var desktopFaceSide: CGFloat {
        #if targetEnvironment(macCatalyst)
        // [mac-polish-1209] An even 20 pt on the Mac (26 design points at 77 %): 22 × 0.77 drew a 17 pt face whose
        // odd side put its edges between pixels, a soft fringe on a 1x screen.
        return (26 * Self.macChrome / 2).rounded() * 2
        #else
        return (22 * Self.macChrome).rounded()
        #endif
    }
    #if targetEnvironment(macCatalyst)
    private let islandChevron = UIImageView()
    private var islandHovered = false
    @objc private func handleIslandHover(_ recognizer: UIHoverGestureRecognizer) {
        let inside = recognizer.state == .began || recognizer.state == .changed
        guard inside != islandHovered else { return }
        islandHovered = inside
        let showChevron = inside && !Theme.isDesktop && menu == nil && crumb == nil
        let targetAlpha: CGFloat = showChevron ? 1 : 0
        let targetShift: CGAffineTransform = showChevron ? .identity : CGAffineTransform(translationX: -4, y: 0)
        if HQMotion.reduced {
            islandChevron.alpha = targetAlpha
            islandChevron.transform = .identity
        } else {
            UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.islandChevron.alpha = targetAlpha
                self.islandChevron.transform = targetShift
            }
        }
    }
    #endif

    private func updateFont() {
        // [Mac AAA 2026-11-16] The caps grow with UI Scale on the Mac (22 and 18 at 100 %), or the name stopped at 22.
        let grow = max(MacIdiom.design, Self.macChrome)
        var size = min(HQFont.preferred(.headline, compatibleWith: traitCollection).pointSize, 22 * grow)
        // [ui-sizing 2026-11-09] The footnote as UIKit sizes it (Dynamic Type and UI Scale once, capped at 18). It was
        // scaled for UI Scale a second time, and with the name over it the pair outgrew the 44 pt glass from about
        // 125 %: the bot's line hung under the pill. With a subtitle both shrink together until they fit; 17 + 13 at
        // 100 % already does.
        // [openclaw-chat] The iPhone's "otto" over "• Main" takes the model line's tight pair too (the mock-up's 15 + 11).
        let tight = subtitleModel != nil || crumbPair
        let subStyle: UIFont.TextStyle = tight ? .caption1 : .footnote
        var sub = min(HQFont.preferred(subStyle, compatibleWith: traitCollection).pointSize, (tight ? 16 : 18) * grow)
        if tight, !DeviceWord.isMac {
            size = min(size, 15 * grow)   // tight, airy 2-line hierarchy inside the 44 pt full capsule
        }
        // [openclaw-chat] The chat's name is a clear step under the bot's, the mock-up's 11 to 15.
        if crumbPair { sub = min(sub, size * 11 / 15) }
        if hasSubtitle {
            let room: CGFloat = Self.rowHeight - 4, lines = (size + sub) * 1.2
            if lines > room { size *= room / lines; sub *= room / lines }
        }
        nameLabel.font = HQFont.face(ofSize: size, weight: .medium)
        subtitleLabel.font = HQFont.face(ofSize: sub, weight: .regular)
        if muted || pullRequest != nil || (menu != nil && showsMenuChevron) || crumb != nil { setName() }
        if subtitleProject != nil || subtitleModel != nil || subtitleDot != nil { updateSubtitle() }
        who.updateFont()
        invalidateIntrinsicContentSize()
    }

    /// The look or UI Scale changed: this look's fonts, before the bar measures the title again. Mac polish #80: the
    /// Desktop Look never refreshed them, so after a live switch the bot's line kept the iOS look's size (smaller on
    /// the Mac, whose looks start at different scales) and the accent rule under it came out short.
    func themeChanged() {
        updateFont()
        applyLook()
        setNeedsLayout()
    }

    private var maxWidth: CGFloat {
        let screen = window?.bounds.width ?? 402   // [m9/ipad] the window's width, not the screen's
        // [Mac AAA 2026-11-16] The phone's 300 pt cut a session's title off at about 25 characters in a 1280 pt
        // window with half its bar empty ("Compare three note-taking a…"). The Mac's title may take up to 480 pt of
        // a wide window, still clear of the bar's buttons; a narrow window keeps the phone's cap.
        if DeviceWord.isMac { return max(min(screen * 0.66, 300), min(screen * 0.28, 480)) }
        return min(screen * 0.66, 300)
    }

    override var intrinsicContentSize: CGSize {
        if Theme.isDesktop {   // [desktoplook2] 10 pt each side, a 22 pt face 7 pt before the name
            let accessoryW: CGFloat = showsAccessory ? desktopFaceSide + dp(7) : 0
            var nameW = ceil(nameLabel.intrinsicContentSize.width)
            if hasSubtitle { nameW = max(nameW, ceil(subtitleLabel.intrinsicContentSize.width)) }
            return CGSize(width: min(maxWidth, 10 + accessoryW + nameW + whoWidth + 10), height: Self.rowHeight)
        }
        let accessoryW: CGFloat = showsAccessory ? faceSide + (MacIdiom.on ? 8 : dp(9)) : 0
        let pad: CGFloat = showsAccessory ? (MacIdiom.on ? 6 : 11) : 16
        let trailingPad: CGFloat = MacIdiom.on ? 18 : 16
        var nameW = ceil(nameLabel.intrinsicContentSize.width)
        if hasSubtitle {
            var subW = ceil(subtitleLabel.intrinsicContentSize.width)
            if subtitleModel != nil, !DeviceWord.isMac {
                // Keep the capsule jewel-like even for an unusually long custom model name without restricting long
                // session titles (the full model name stays visible in the tap menu and + Model card).
                let modelCap: CGFloat = (subtitleProject == nil && subtitle == nil) ? dp(124) : dp(164)
                subW = min(subW, modelCap)
            }
            nameW = max(nameW, subW)
        }
        return CGSize(width: min(maxWidth, pad + accessoryW + nameW + whoWidth + trailingPad), height: Self.rowHeight)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { intrinsicContentSize }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        menuButton.frame = bounds
        applyLook()
        // [session-title-clean] Owner 2026-11-16: with no face (a session's title) the words sit centred in the title,
        // the name over the bot's name; beside a face they start after it. Set after `applyLook`, which may have just
        // replaced the name's attributed text.
        let alignment: NSTextAlignment = showsAccessory ? .natural : .center
        nameLabel.textAlignment = alignment
        subtitleLabel.textAlignment = alignment
        if Theme.isDesktop { layoutDesktop(); return }
        var x: CGFloat = showsAccessory ? (MacIdiom.on ? 6 : 11) : 16
        accessory?.isHidden = !showsAccessory
        if let accessory, showsAccessory {
            let side = faceSide
            accessory.frame = CGRect(x: x, y: (bounds.height - side) / 2, width: side, height: side)
            x += side + (MacIdiom.on ? 8 : dp(9))
        }
        let trailingPad: CGFloat = MacIdiom.on ? 18 : 16
        let width = max(0, bounds.width - x - trailingPad)
        if hasSubtitle, let nameFont = nameLabel.font, let subFont = subtitleLabel.font {
            // Name over the bot's name, centred as a pair in the 44 pt glass.
            let nameH = ceil(nameFont.lineHeight), subH = ceil(subFont.lineHeight)
            let top = max(0, (bounds.height - nameH - subH) / 2)
            nameLabel.frame = CGRect(x: x, y: top, width: width, height: nameH)
            subtitleLabel.frame = CGRect(x: x, y: top + nameH, width: width, height: subH)
        } else {
            nameLabel.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
        }
        placeCrumb(from: x, width: width)
        #if targetEnvironment(macCatalyst)
        let chevSize: CGFloat = 12
        islandChevron.frame = CGRect(x: bounds.width - chevSize - 4, y: (bounds.height - chevSize) / 2, width: chevSize, height: chevSize)
        islandChevron.isHidden = Theme.isDesktop || menu != nil || crumb != nil
        #endif
    }

    // MARK: [desktoplook2] The desktop's open tab (phone-ui-desktop.css:230-236): no box, the name in tracked
    // capitals over a 2 pt accent rule, a small face before it.

    private let rule = CALayer()
    private var desktopDrawn = false

    private func applyLook() {
        let desktop = Theme.isDesktop
        // [desktop-hard-edge] Owner 2026-11-15: with the bar's hard frosted band the accent rule was a second line 15 pt
        // over the band's foot ("is the blue line … too much now?" — yes). The name and face stay; the rule is off.
        rule.isHidden = true
        if desktop {
            if glass.effect != nil { glass.effect = nil }
            glass.backgroundColor = .clear
            glass.layer.borderWidth = 0
            rule.backgroundColor = HQPalette.tintText.resolvedColor(with: traitCollection).cgColor
            let font = HQFont.system(ofSize: 13.5 * HQFont.dynamicRatio(traitCollection), weight: .semibold)
            nameLabel.attributedText = crumb.map { crumbText($0, size: font.pointSize, system: true) }
                ?? nameText(title, attributes: [.font: font, .foregroundColor: ChatPalette.label])
            desktopDrawn = true
        } else if desktopDrawn {
            desktopDrawn = false
            let effect = UIGlassEffect(style: .regular)
            effect.isInteractive = true
            glass.effect = effect
            glass.backgroundColor = nil
            nameLabel.attributedText = nil
            nameLabel.text = title
            nameLabel.textColor = ChatPalette.label
            updateFont()
            if crumb != nil { setName() }   // [openclaw-chat] the breadcrumb again, in this look's type
        }
        #if targetEnvironment(macCatalyst)
        // [mac] Stress test 2026-10-28 #50: a Mac toolbar's title is plain words, not a glass pill (Kanban's and
        // Settings' have none): the face and name stay, the glass goes.
        if !desktop, glass.effect != nil { glass.effect = nil }
        #endif
    }

    private func layoutDesktop() {
        var x: CGFloat = dp(10)
        accessory?.isHidden = !showsAccessory
        if let accessory, showsAccessory {
            let side = desktopFaceSide
            // [mac-polish-1209] On the Mac the face's corner on a whole point, so its edges land on whole pixels.
            let faceX = MacIdiom.on ? x.rounded() : x, faceY = MacIdiom.on ? ((bounds.height - side) / 2).rounded() : (bounds.height - side) / 2
            accessory.frame = CGRect(x: faceX, y: faceY, width: side, height: side)
            x += side + dp(7)
        }
        let width = max(0, bounds.width - x - 10)
        if hasSubtitle, let nameFont = nameLabel.font, let subFont = subtitleLabel.font {
            let nameH = ceil(nameFont.lineHeight), subH = ceil(subFont.lineHeight)
            let top = max(0, (bounds.height - nameH - subH) / 2)
            nameLabel.frame = CGRect(x: x, y: top, width: width, height: nameH)
            subtitleLabel.frame = CGRect(x: x, y: top + nameH, width: width, height: subH)
        } else {
            nameLabel.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
        }
        placeCrumb(from: x, width: width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rule.frame = CGRect(x: 0, y: bounds.height - dp(2), width: bounds.width, height: dp(2))
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if Theme.isDesktop { applyLook() }
        // [openclaw-chat] The breadcrumb's dot and chevron are pictures in Light's or Dark's colour: drawn again.
        else if crumb != nil, previous?.hasDifferentColorAppearance(comparedTo: traitCollection) != false { setName() }
    }

    @objc private func tapped() {
        if DeviceWord.isMac {
            // [mac] The click is the hover's fill, deeper for a moment (`PointerEffects.surface`): no dimming.
            PointerEffects.press(self, true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in self.map { PointerEffects.press($0, false) } }
        } else {
            UIView.animate(withDuration: HQMotion.quick, animations: { self.alpha = 0.6 }) { _ in   // motion-ok: opacity only
                UIView.animate(withDuration: HQMotion.quick) { self.alpha = 1 }
            }
        }
        onTap?()
    }
}

/// The status line under the title (spec 06 §4.1): a small glass capsule with three working dots and the words.
/// The transcript reserves its height whether or not it shows, so it never moves anything.
final class ChatStatusPill: UIView {
    /// Weak registry of status pills currently attached to a window (lets `ConnectionBanner` check in O(1) instead of walking the full UIWindow tree).
    static let activePills = NSHashTable<ChatStatusPill>.weakObjects()
    private let glass: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: MacFloatSurface.glass())
        view.cornerConfiguration = .capsule()
        return view
    }()
    private let label = UILabel()
    private var dots: [UIView] = []
    private(set) var text: String?
    /// UX study #121: while signed out the pill is a button that signs in again (nil: never tappable).
    var onSignIn: (() -> Void)? { didSet { updateTappable() } }
    /// [Mac AAA 2026-11-17] The words came or went (the chat moves a notice under them).
    var onChange: (() -> Void)?
    /// [Mac AAA 2026-11-17] The page's colour on the Mac (the activity pill's backing). [refine 2026-12-08] It is the
    /// capsule's one surface there: no glass over it, and no band across the chat behind it (`MacFloatSurface`). It
    /// hugs the words, which is what keeps them readable over a message.
    private let backing = UIView()
    /// [Mac AAA 2026-11-17] The Mac's capsule is the activity pill's sibling: its height (34), padding (14), text size
    /// and weight, the working dots before the words with its glyph's 4 pt gap, the page under its glass. The owner:
    /// "Sized weird": a low strip hugging small words. The iPhone keeps its 22 pt line.
    private static var mac: Bool { DeviceWord.isMac }
    private static var pad: CGFloat { mac ? 14 : 10 }
    private var dotSize: CGFloat { Self.mac ? 4 : 3 }
    private var dotStep: CGFloat { Self.mac ? 6 : 5 }
    /// The gap after the dots: the activity pill's glyph-to-words gap as it reads (its glyph carries 2 pt of its own).
    private let dotsGap: CGFloat = dp(6)

    override init(frame: CGRect) {
        super.init(frame: frame)
        if Self.mac {
            backing.isUserInteractionEnabled = false
            addSubview(backing)
            registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ChatStatusPill, _) in view.setNeedsLayout() }
        }
        addSubview(glass)
        label.lineBreakMode = .byTruncatingTail
        glass.contentView.addSubview(label)
        for _ in 0..<3 {
            let d = UIView()
            d.layer.cornerRadius = dp(2)
            glass.contentView.addSubview(d)
            dots.append(d)
        }
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
        alpha = 0
        updateFont()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: ChatStatusPill, _) in view.updateFont() }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        visibilityObserver = NotificationCenter.default.addObserver(forName: AppVisibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncDots() }
        }
    }

    private var visibilityObserver: NSObjectProtocol?

    isolated deinit {
        if let visibilityObserver { NotificationCenter.default.removeObserver(visibilityObserver) }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            Self.activePills.add(self)
        } else {
            Self.activePills.remove(self)
        }
        syncDots()
    }

    private func syncDots() {
        if text != nil, dots.first?.isHidden == false, window != nil, AppVisibility.shared.isVisible {
            animateDots()
        } else {
            stopDots()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The pill reads "Signed Out" (HeaderLink) and a sign-in is wired.
    var offersSignIn: Bool { onSignIn != nil && text == "Signed Out" }

    private func updateTappable() {
        let on = offersSignIn
        isUserInteractionEnabled = on
        accessibilityTraits = on ? [.button, .updatesFrequently] : .updatesFrequently
        accessibilityHint = on ? "Signs in again." : nil
    }

    @objc private func tapped() {
        guard offersSignIn else { return }
        onSignIn?()
    }

    /// The pill is 22 pt tall: a tap a little above or below it still lands (44 pt in all).
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -dp(4), dy: -dp(11)).contains(point)
    }

    private func updateFont() {
        // [Mac AAA 2026-11-17] The Mac's: the activity pill's words (`ShelfHeader.updateFonts`), never under 15 on screen.
        let size = Self.mac ? min(HQFont.preferred(.subheadline, compatibleWith: traitCollection).pointSize, 22)
                            : min(HQFont.preferred(.footnote, compatibleWith: traitCollection).pointSize, 18)
        label.font = HQFont.face(ofSize: size)
        invalidateIntrinsicContentSize()
    }

    /// [ui-sizing] The look or UI Scale changed.
    func themeChanged() { updateFont(); setNeedsLayout() }

    /// Words that read as trouble take the orange tone; working words take the working tone.
    func set(_ text: String?) {
        guard text != self.text else { return }
        self.text = text
        accessibilityLabel = text
        let attention = text.map { $0.hasPrefix("Waiting for your") } ?? false
        let quiet = text.map { ["Offline", "Reconnecting…", "Can’t reach this bot", "Waking up…", "Still waking up…", "Connecting…"].contains($0)   /* [transcript] */ } ?? false
        let color = attention ? ChatPalette.orange : quiet ? ChatPalette.label2 : ChatPalette.statusWorking
        label.text = text
        updateTappable()
        // Verify round 2: the untinted glass takes on what is under it, and over one of your own blue bubbles blue words
        // fell under 4.5:1 (4.0). Working words are in the label colour; the dots keep the working tone.
        label.textColor = attention || quiet ? color : ChatPalette.label
        dots.forEach { $0.backgroundColor = color; $0.isHidden = quiet || attention }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
        // [perf] The dots' repeating animations stop once the pill has faded out (or while the dots are hidden), so an
        // idle chat runs none; `animateDots` restarts them when the working words come back.
        let targetAlpha: CGFloat = text == nil ? 0 : 1
        if window != nil && UIView.areAnimationsEnabled {
            UIView.animate(withDuration: HQMotion.fade, animations: { self.alpha = targetAlpha }, completion: { _ in   // motion-ok: opacity only
                if self.text == nil { self.stopDots() }
            })
        } else {
            alpha = targetAlpha
            if text == nil { stopDots() }
        }
        if text != nil && !(quiet || attention) { animateDots() } else if text != nil { stopDots() }
        onChange?()
    }

    /// The dots are animating (tests).
    var dotsAnimating: Bool { dots.contains { $0.layer.animation(forKey: "dot") != nil } }

    private func stopDots() { dots.forEach { $0.layer.removeAnimation(forKey: "dot") } }

    private var dotsWidth: CGFloat { dotStep * 2 + dotSize }

    override var intrinsicContentSize: CGSize {
        let dotsW: CGFloat = dots.first?.isHidden == false ? dotsWidth + dotsGap : 0
        // [ui-sizing 2026-11-09] 22 pt, or taller when its words are (up to 18 pt): at the cap they touched the capsule's
        // edges. The width limit follows UI Scale and the window, so long words aren't cut sooner at a larger scale.
        var most = min(HQFont.scaled(240), max(240, (window?.bounds.width ?? 375) - 32))
        if Self.mac, let pane = superview?.bounds.width, pane > 0 {
            // [Mac AAA 2026-11-17] One line, cut with "…" inside the reading column and the pane's side margins.
            most = min(ReadableColumn.fit(pane: pane).width, pane - 2 * ChatMetrics.composerSideDown)
        }
        let w = min(most, Self.pad + dotsW + ceil(label.intrinsicContentSize.width) + Self.pad)
        let tall: CGFloat = Self.mac ? ChatMetrics.statusLineHeight : 22
        return CGSize(width: w, height: max(tall, ceil(label.font.lineHeight) + MacIdiom.pt(4)))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.frame = bounds
        if Self.mac {
            backing.frame = bounds
            MacFloatSurface.style(backing, radius: bounds.height / 2, traits: traitCollection)
        }
        var x: CGFloat = Self.pad
        if dots.first?.isHidden == false {
            let mid = (bounds.height - dotSize) / 2
            for (i, d) in dots.enumerated() {
                d.frame = CGRect(x: x + CGFloat(i) * dotStep, y: mid, width: dotSize, height: dotSize)
                d.layer.cornerRadius = dotSize / 2
            }
            x += dotsWidth + dotsGap
        }
        label.frame = CGRect(x: x, y: 0, width: max(0, bounds.width - x - Self.pad), height: bounds.height)
    }

    private func animateDots() {
        guard !HQMotion.reduced, AppVisibility.shared.isVisible else { return }
        let now = CACurrentMediaTime()
        for (i, d) in dots.enumerated() where d.layer.animation(forKey: "dot") == nil {
            let a = CAKeyframeAnimation(keyPath: "opacity")
            a.values = [0.4, 1, 0.4, 0.4]
            a.keyTimes = [0, 0.3, 0.6, 1]
            a.duration = 1.2
            a.repeatCount = .infinity
            a.beginTime = now + Double(i) * 0.2
            a.fillMode = .backwards
            a.preferredFrameRateRange = HQMotion.pulseFrameRate
            d.layer.add(a, forKey: "dot")
        }
    }
}

/// A one-line notice under the title ("Couldn't stop — Hermes finished the reply.", a refused send's reason): the
/// app's toast (`HQToast`) in the chat's own place under its status line (owner 2026-11-15: it takes the status line's
/// place, and steps down under the words when they show). It wears the toast's look (`HQToastLook`) and keeps its
/// clock (`HQToast.seconds`): 2-5 s by its words, at least 4 s with an action, 8 s at accessibility text sizes.
/// VoiceOver reads it as an announcement. [questions] It can carry one action ("Reconnect" on the offline answers, spec
/// 1x §4.7): it then takes touches, held while a finger rests on it or VoiceOver focus is inside. It also holds the
/// chat's working notices ("Switching to …", with a spinner) until they are replaced.
final class ChatNoticeToast: UIView {
    private let glass: UIVisualEffectView = {
        let view = UIVisualEffectView(effect: MacFloatSurface.glass())
        view.cornerConfiguration = .capsule()
        return view
    }()
    private let label = UILabel()
    private let actionButton = NoticeActionButton(type: .system).hqPad()
    private var action: (() -> Void)?
    private var hideWork: DispatchWorkItem?
    /// [a11y] An actionable notice's clock (the Undo pill's rules); nil for a plain notice's fixed time.
    private var clock: UndoPillClock?
    private var focusObserver: NSObjectProtocol?

    isolated deinit {
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
    }
    /// MENUS (spec 1x §5.3): leads a notice that stays while something runs ("Switching to …").
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// [mac] Shown, until `hide()`: the chat steps the Earlier pill and the Find bar down under it meanwhile.
    private(set) var isShowing = false
    var onShowingChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        alpha = 0
        #if targetEnvironment(macCatalyst)
        // [Mac AAA 2026-11-17] The status capsule's sibling on the Mac: the page's colour, its height and its words (the
        // activity pill's), so a notice and the status line read as one family. [refine 2026-12-08] The page's colour
        // is its one surface: no glass over it (`MacFloatSurface`, styled in `layoutSubviews`).
        heightAnchor.constraint(greaterThanOrEqualToConstant: ChatMetrics.statusLineHeight).isActive = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ChatNoticeToast, _) in view.setNeedsLayout() }
        #endif
        addSubview(glass)
        glass.translatesAutoresizingMaskIntoConstraints = false
        // [Mac AAA 2026-11-17] The Mac keeps the status line's words (its sibling there); elsewhere the toast's.
        label.font = DeviceWord.isMac ? HQFont.face(ofSize: min(HQFont.preferred(.subheadline).pointSize, 22)) : HQToastLook.font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = ChatPalette.label
        label.numberOfLines = 2
        label.textAlignment = .center
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: dp(10), bottom: 0, trailing: 0)
        config.baseForegroundColor = ChatPalette.tintText
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
            var a = a; a.font = HQToastLook.actionFont; return a
        }
        actionButton.configuration = config
        actionButton.isHidden = true
        actionButton.accessibilityIdentifier = "chat.notice.action"
        actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        actionButton.setContentHuggingPriority(.required, for: .horizontal)
        actionButton.addAction(UIAction { [weak self] _ in self?.actionTapped() }, for: .primaryActionTriggered)
        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        let row = UIStackView(arrangedSubviews: [spinner, label, actionButton])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = dp(6)
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: glass.contentView.topAnchor, constant: HQToastLook.vertical),
            row.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor, constant: -HQToastLook.vertical),
            row.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: HQToastLook.side),
            row.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor, constant: -HQToastLook.side),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: dp(32)),   // touches 44 pt tall (NoticeActionButton)
        ])
        accessibilityIdentifier = "chat.notice"
        // [a11y] A resting finger holds an actionable notice; so does VoiceOver focus on it or its button.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holding(_:)))
        hold.minimumPressDuration = 0
        hold.cancelsTouchesInView = false
        hold.delegate = self
        addGestureRecognizer(hold)
        focusObserver = NotificationCenter.default.addObserver(forName: UIAccessibility.elementFocusedNotification, object: nil,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.setHold(.voiceOver, self.holdsFocus(UIAccessibility.focusedElement(using: .notificationVoiceOver) as AnyObject?))
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    #if targetEnvironment(macCatalyst)
    override func layoutSubviews() {
        super.layoutSubviews()
        // [Mac AAA 2026-11-17] A capsule (two lines: the same round ends). [refine 2026-12-08] Its one surface.
        MacFloatSurface.style(self, radius: bounds.height / 2, traits: traitCollection)
    }
    #endif

    /// [questions] With an action ("Reconnect"): tappable, held while touched or VoiceOver-focused. How long: the
    /// toast's one clock (`HQToast.seconds`; 8 s at accessibility sizes).
    func show(_ text: String, action: (title: String, handler: () -> Void)? = nil) {
        show(text, duration: HQToast.seconds(for: text, action: action != nil), spinner: false, action: action)
    }

    /// Settings stream: `seconds: nil` keeps the notice until it is tapped (New Bot without a model provider: the user
    /// may look away while the chat opens and must still learn why the bot didn't introduce itself); `lines` 0 wraps.
    func show(_ text: String, lines: Int, seconds: TimeInterval?) {
        show(text, duration: seconds, spinner: false, lines: lines, dismissOnTap: seconds == nil)
    }

    /// MENUS: `duration` nil keeps the notice until it is replaced or hidden (or, with `dismissOnTap`, tapped); a
    /// replacement keeps the capsule in place and swaps its words.
    func show(_ text: String, duration: TimeInterval?, spinner showsSpinner: Bool,
              action: (title: String, handler: () -> Void)? = nil, lines: Int = 2, dismissOnTap: Bool = false) {
        guard !text.isEmpty else { return }
        label.numberOfLines = lines
        label.text = text
        accessibilityLabel = text
        if showsSpinner { spinner.startAnimating() } else { spinner.stopAnimating() }
        self.action = action?.handler
        actionButton.configuration?.title = action?.title
        actionButton.isHidden = action == nil
        // A wrapping label beside an action has no width of its own: it wraps at the widest the capsule may be (the
        // screen less 48 pt, its 28 pt of padding and the action), never squeezed to a word ("Using the i…").
        let room = (superview?.bounds.width ?? window?.bounds.width ?? bounds.width) - dp(48) - 2 * HQToastLook.side   // the view's own room (an iPad pane)
        label.preferredMaxLayoutWidth = max(80, room - (action == nil ? 0 : 6 + max(64, actionButton.intrinsicContentSize.width)))
        label.invalidateIntrinsicContentSize()
        let sticky = dismissOnTap && action == nil
        isUserInteractionEnabled = action != nil || sticky
        isAccessibilityElement = sticky
        accessibilityHint = sticky ? "Dismisses it." : nil   // [macpass-chat] what it does, not a touch gesture (the Mac has none)
        if dismissOnTap, tapToDismiss == nil {
            let tap = UITapGestureRecognizer(target: self, action: #selector(dismissTapped))
            tap.delegate = self
            addGestureRecognizer(tap)
            tapToDismiss = tap
        }
        tapToDismiss?.isEnabled = dismissOnTap
        hideWork?.cancel()
        hideWork = nil
        layer.removeAllAnimations()
        UIView.animate(withDuration: HQMotion.fade, delay: 0, options: [.beginFromCurrentState]) { self.alpha = 1 }   // motion-ok: opacity only
        if !isShowing { isShowing = true; onShowingChange?() }
        if dismissOnTap, let action { HQAnnounce.say("\(text) \(action.title)") }
        else { HQAnnounce.say(text) }
        clock = nil
        guard let duration else { return }
        let category = traitCollection.preferredContentSizeCategory
        let large = category.isAccessibilityCategory || UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        // A plain notice at accessibility sizes stays as long as an actionable one (8 s): larger words take longer to
        // read (3 s left them half read).
        guard action != nil else { arm(UndoPillClock(duration: duration, accessibilitySize: large).remaining); return }
        var next = UndoPillClock(duration: duration, accessibilitySize: large)
        if holdsFocus(UIAccessibility.focusedElement(using: .notificationVoiceOver) as AnyObject?) { next.hold(.voiceOver, now: Date()) }
        clock = next
        if let left = clock?.resume(now: Date()) { arm(left) }
    }

    private func arm(_ seconds: TimeInterval) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hide() }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// [a11y] A hold stops an actionable notice's clock and keeps what is left; letting go runs the rest.
    private func setHold(_ hold: UndoPillClock.Hold, _ on: Bool) {
        guard var running = clock else { return }
        if on {
            guard !running.holds.contains(hold) else { return }
            running.hold(hold, now: Date())
            hideWork?.cancel(); hideWork = nil
            clock = running
        } else {
            guard running.holds.contains(hold) else { return }
            let left = running.release(hold, now: Date())
            clock = running
            if let left { arm(left) }
        }
    }

    @objc private func holding(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: setHold(.finger, true)
        case .ended, .cancelled, .failed: setHold(.finger, false)
        default: break
        }
    }

    private func holdsFocus(_ focused: AnyObject?) -> Bool {
        (focused as? UIView).map { $0.isDescendant(of: self) } ?? false
    }

    /// [a11y] The action's 44 pt touch area reaches past the row it sits in, so the capsule routes those touches to it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isUserInteractionEnabled, action != nil, !actionButton.isHidden,
           actionButton.point(inside: actionButton.convert(point, from: self), with: event) {
            return actionButton
        }
        return super.hitTest(point, with: event)
    }

    private var tapToDismiss: UITapGestureRecognizer?

    @objc private func dismissTapped() { hide() }

    override func accessibilityPerformEscape() -> Bool {
        guard isShowing, tapToDismiss?.isEnabled == true else { return false }
        hide()
        return true
    }

    override func accessibilityActivate() -> Bool {
        guard isAccessibilityElement, isUserInteractionEnabled else { return false }
        hide()
        return true
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        clock = nil
        isUserInteractionEnabled = false
        accessibilityHint = nil
        action = nil
        UIView.animate(withDuration: HQMotion.move, delay: 0, options: [.beginFromCurrentState]) { self.alpha = 0 } completion: { [weak self] done in   // motion-ok: opacity only
            if done, self?.alpha == 0 { self?.spinner.stopAnimating() }
        }
        if isShowing { isShowing = false; onShowingChange?() }
    }

    private func actionTapped() {
        let handler = action
        hide()
        handler?()
    }
}

extension ChatNoticeToast: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // A tap on the action must only invoke the button, even if it immediately presents Undo.
        gestureRecognizer !== tapToDismiss || touch.view?.isDescendant(of: actionButton) != true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// [a11y] The notice's action keeps its 32 pt look but takes touches 44 pt tall (and a little either side).
private final class NoticeActionButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dy = max(0, (44 - bounds.height) / 2)
        return bounds.insetBy(dx: -dp(6), dy: -dy).contains(point)
    }
}

/// UIKit draws a scroll view's edge effect only once a push has finished: the chat's soft top edge (the bar and the
/// status line, spec 06 §4.1) popped in at the end of every open, after the text had slid in sharp under the clock and
/// the title. This stands in for it during the push — the same region, blurred and fading into the page colour the
/// way the system's soft edge does — and fades out as the system's own edge takes over.
final class ChatEdgeStandIn: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
    private let blurMask = CAGradientLayer()
    private let wash = CAGradientLayer()
    private let hairline = CALayer()
    private var blurIsThin = false
    /// [edge-fade-height] On a chat background the fade runs into a lined-up copy of the picture instead of the page
    /// colour, so the picture still reaches the top of the screen behind the bar (as it did under the system's edge).
    private let picture = BackdropView(place: .chats)
    private let pictureMask = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        addSubview(blur)
        blurMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
        blurMask.locations = [0, 0.55, 1]
        blur.layer.mask = blurMask
        insertSubview(picture, aboveSubview: blur)   // under the wash (a sublayer added next)
        pictureMask.colors = blurMask.colors
        picture.layer.mask = pictureMask
        picture.onShowChange = { [weak self] _ in self?.updateColors() }
        layer.addSublayer(wash)
        wash.locations = [0, 0.45, 1]
        hairline.isHidden = true
        layer.addSublayer(hairline)
        updateColors()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: ChatEdgeStandIn, _) in view.updateColors() }
        a11yToken = NotificationCenter.default.addObserver(forName: HQAccessibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateColors() }
        }
    }

    private var a11yToken: NSObjectProtocol?   // [a11y] Reduce Transparency flips while the chat is open
    isolated deinit { if let a11yToken { NotificationCenter.default.removeObserver(a11yToken) } }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// [desktop-hard-edge] The Desktop Look's chat edge (and Native mode's extra-chats banner) is the hard one: the
    /// stand-in is a single frosted band cut off straight at its foot.
    var hard = false {
        didSet { if hard != oldValue { updateColors() } }
    }

    /// [openclaw-look] The OpenClaw Look's chat top (the Main chat mockup, chat.html: the bar stands on the page's own
    /// colour, the conversation and the contour lines start under it, "the top of the chat fades softly under the bar.
    /// No hard band"): the page colour whole down to the bar's foot, then run out to nothing over the last `tail` points.
    /// Zero: off (the iOS look's see-through fade).
    var pageBarTail: CGFloat = 0 {
        didSet { if pageBarTail != oldValue { updateColors(); setNeedsLayout() } }
    }

    /// Draws a whisper bottom hairline at the foot of the hard translucent sheet (used in Native mode when the
    /// extra-chats banner owns the header edge).
    var showsHairline = false {
        didSet { if showsHairline != oldValue { updateColors() } }
    }

    private func updateColors() {
        let solid = HQAccessibility.reduceTransparency
        if hard {
            let nativeSheet = !Theme.isDesktop
            if blurIsThin != nativeSheet {
                blurIsThin = nativeSheet
                blur.effect = UIBlurEffect(style: nativeSheet ? .systemThinMaterial : .systemUltraThinMaterial)
            }
            picture.alpha = 0
            blur.isHidden = solid
            blur.layer.mask = nil
            #if targetEnvironment(macCatalyst)
            let macGlass = traitCollection[MacGlassCanvasTrait.self] && MacGlassShell.isTransparencyEnabled
            let page = (macGlass ? MacGlassShell.canvasBaseColor : (nativeSheet ? ChatPalette.page : HQPalette.barSurface)).resolvedColor(with: traitCollection)
            #else
            let macGlass = false
            let page = (nativeSheet ? ChatPalette.page : HQPalette.barSurface).resolvedColor(with: traitCollection)
            #endif
            // [Mac AAA rest 2026-11-17] In Desktop Look the band carries `DesktopFrost.barTintAlpha`; in Native mode
            // with the extra-chats banner this is the sole frosted sheet (no `edgeHost.topEdgeEffect` stacked behind
            // it), so a slightly lighter page veil lets scrolled bubbles breathe through while keeping a clean sheet.
            let veil: CGFloat
            if solid {
                veil = 1
            } else if nativeSheet {
                veil = picture.showsOwnPicture ? 0.55 : 0.65
            } else if macGlass {
                veil = keeps ? 0.45 : 0.42
            } else {
                // [portal] The iPhone's and iPad's chat header is the canvas near whole in Portal (`DesktopFrost.barShare`).
                veil = DesktopFrost.barShare(DesktopFrost.barTintAlpha, portal: ThemeTable.portalDesktop,
                                             dark: traitCollection.userInterfaceStyle == .dark)
            }
            wash.colors = [page.withAlphaComponent(veil).cgColor, page.withAlphaComponent(veil).cgColor]
            wash.locations = [0, 1]
            hairline.isHidden = !showsHairline
            hairline.backgroundColor = (nativeSheet ? DesktopFrost.whisperLine : ChatPalette.strokeSecondary).resolvedColor(with: traitCollection).cgColor
            #if DEBUG
            accessibilityValue = solid ? "opaque=1" : "opaque=0"
            #endif
            return
        }
        if blurIsThin {
            blurIsThin = false
            blur.effect = UIBlurEffect(style: .systemUltraThinMaterial)
        }
        hairline.isHidden = true
        blur.layer.mask = blurMask
        let page = ChatPalette.page.resolvedColor(with: traitCollection)
        picture.alpha = 0   // only asked whether a picture shows; the real one is seen through the blur
        // [a11y] Reduce Transparency: a solid band of the page colour, nothing showing through (the web's chat bar takes
        // the page colour, phone-ui-chat.css:286-288). The band still ends in a short fade so no hard line is drawn.
        blur.isHidden = solid
        // [top-bar-soft] Owner 2026-11-17, of the kept band: "you can't even see through it. It's just solid … the whole
        // point is … a blur that fades away". Kept, it is the blur alone on a picture and a light veil of the page
        // colour over it otherwise (the clock stays readable); the conversation and the picture show through it.
        let veil: CGFloat = picture.showsOwnPicture ? 0 : 1
        if pageBarTail > 0 {
            // [openclaw-look] Whole under the clock and the bar (the mockup's nav is the page), soft under its foot.
            // No blur: its material's own tint outlived the wash in the tail, a lighter strip under the bar's foot.
            blur.isHidden = true
            wash.colors = [page.cgColor, page.cgColor, page.withAlphaComponent(0).cgColor]
            placeStops()
            #if DEBUG
            accessibilityValue = solid ? "opaque=1" : "opaque=0"
            #endif
            return
        }
        wash.colors = solid
            ? [page.cgColor, page.cgColor, page.withAlphaComponent(0).cgColor]
            : keeps ? [page.withAlphaComponent(0.5 * veil).cgColor, page.withAlphaComponent(0.25 * veil).cgColor, page.withAlphaComponent(0).cgColor]
            : [page.withAlphaComponent(0.92).cgColor, page.withAlphaComponent(0.56).cgColor, page.withAlphaComponent(0).cgColor]
        placeStops()
        #if DEBUG
        accessibilityValue = solid ? "opaque=1" : "opaque=0"
        #endif
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        blur.frame = bounds
        blurMask.frame = bounds
        picture.frame = bounds
        pictureMask.frame = bounds
        wash.frame = bounds
        let pixel = HQShape.pixel(traitCollection.displayScale)
        hairline.frame = CGRect(x: 0, y: max(0, bounds.height - pixel), width: bounds.width, height: pixel)
        placeStops()
        CATransaction.commit()
    }

    /// [top-bar-soft] Kept as the chat's edge, the blur is whole behind the clock and thins out from there through the
    /// bar's pills to nothing at its foot (held whole to the foot it read as a solid band, owner 2026-11-17). Reduce
    /// Transparency keeps the solid band, run out over its last `keptRun` points. During a push it keeps the
    /// proportions that match the system's edge it hands over to.
    private static let keptRun: CGFloat = MacIdiom.pt(26)
    private func placeStops() {
        guard !hard else { return }
        let solid = HQAccessibility.reduceTransparency
        if pageBarTail > 0, bounds.height > 0 {
            let foot = NSNumber(value: Double(max(0, (bounds.height - pageBarTail) / bounds.height)))
            blurMask.locations = [0, foot, 1]
            wash.locations = [0, foot, 1]
        } else if keeps, bounds.height > 0 {
            let whole = min((window?.safeAreaInsets.top ?? 0) * 0.75, bounds.height * 0.5)
            let hold = NSNumber(value: Double(solid ? max(0, (bounds.height - Self.keptRun) / bounds.height) : whole / bounds.height))
            blurMask.locations = [0, hold, 1]
            wash.locations = [0, solid ? hold : 0.5, 1]
        } else {
            blurMask.locations = [0, 0.55, 1]
            wash.locations = solid ? [0, 0.8, 1] : [0, 0.45, 1]
        }
    }

    /// [edge-fade-height] Owner 2026-11-17: "Our fade … from the top of the screen goes down too far" (Grok's is
    /// shorter). The system's soft edge runs a fixed ~30 pt tail past the bar whatever its element says, so in the iOS
    /// look this stays as the chat's top edge for good, ending where the element ends, and the system's is off
    /// (`ChatViewController.applyChatLook`). [Mac AAA rest 2026-11-17] The Desktop Look keeps it too, as the bar's veil
    /// over the system's hard edge (`updateColors`).
    var keeps = false {
        didSet {
            guard keeps != oldValue else { return }
            updateColors()
            guard keeps, handedOver else { return }
            handedOver = false
            layer.removeAllAnimations()
            alpha = 1
        }
    }
    private var handedOver = false

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        picture.alignedTo = superview
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        setNeedsLayout()   // the fade starts from the window's safe area
    }

    /// The system's edge is up: fade out (kept in place, so a switch back to the iOS look can show it again).
    func handOver() {
        guard !keeps, !handedOver else { return }
        handedOver = true
        UIView.animate(withDuration: HQMotion.fade, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {   // motion-ok: opacity only
            self.alpha = 0
        }
    }
}

/// [portal] The band under the message box on the iPhone and iPad in Portal: the stage itself (its colour and, in
/// light, its grain) from the screen's foot up to a short fade above the box, as the desktop docks its composer ("the
/// band under the card is the stage itself ... so the transcript never shows through beneath the edge", fading in
/// over `--portal-composer-dock-fade`, 1rem: app/chat/stage.css:26-34, :44-50; tokens/space.css:213). The system's
/// soft edge there blurred the rows into the gap under the box. The Mac ends its rows behind the box instead
/// (`macTranscriptOverlayBoundary`). The Hermes Look draws no chat picture, so the stage is all that is under it.
/// The desktop's fade is 16 px; the app's newest row rests 8 pt over the composer, 5 pt over the box, so the fade
/// has that room and no more, or the row's last line would stand dimmed inside it.
final class PortalDockBand: UIView {
    /// The box's rise over the composer's top (`ComposerView.boxRise` on the iPhone and iPad).
    static let boxRise: CGFloat = 3
    /// The run above the box over which the band comes in at rest (keeps the newest row crisp).
    static var fade: CGFloat { max(0, ChatMetrics.composerContentGap - boxRise) }
    /// Taller soft fade used while scrolled away from the bottom so lines scrolling behind the jump button soften
    /// cleanly into the stage instead of colliding sharply with the floating circle.
    static let scrolledFade: CGFloat = 48
    /// True while the transcript is scrolled up and the jump button floats above the composer.
    var scrolled = false {
        didSet {
            guard scrolled != oldValue else { return }
            setNeedsLayout()
        }
    }
    var activeFade: CGFloat { scrolled ? Self.scrolledFade : Self.fade }
    private let grain = PortalGrainView(.stage)
    private let fadeMask = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = ChatPalette.page
        grain.frame = bounds
        addSubview(grain)
        fadeMask.colors = [UIColor.clear.cgColor, UIColor.black.cgColor, UIColor.black.cgColor]
        layer.mask = fadeMask
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fadeMask.frame = bounds
        fadeMask.locations = [0, NSNumber(value: bounds.height > 0 ? min(1, Double(activeFade / bounds.height)) : 0), 1]
        CATransaction.commit()
    }
}
