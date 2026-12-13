// [quick-thinking] Swipe up from the chat message box to adjust the active model's thinking level in one motion.
// Hold and slide left/right to scrub with the full ThinkingDrive (Lightspeed / Afterburner) visuals and revving
// haptics, then release to commit and dismiss; or flick up quickly to pin the compact card open above the composer
// without dismissing the keyboard.

import UIKit

/// What happens when the finger lifts from the swipe-up gesture that opened `QuickThinkingOverlay`.
enum QuickThinkingRelease: Equatable {
    case commitAndClose
    case pinOpen
    case cancelAndClose
}

/// One writer per chat and model. ModelSwitcher updates the chat optimistically and rolls it
/// back on failure, so overlapping writes would give the second write a speculative baseline.
/// Keep the latest request while a save runs, even if the card closes and opens again.
@MainActor
final class QuickThinkingSaves {
    private(set) var pending: String?
    private(set) var task: Task<Void, Never>?
    weak var overlay: QuickThinkingOverlay?

    func choose(_ level: String, from initial: String, save: @escaping (String) async -> Bool) {
        guard level != (pending ?? initial) else { return }
        pending = level
        guard task == nil else { return }
        task = Task { @MainActor [self] in
            var confirmed = initial
            while let requested = pending, requested != confirmed {
                if await save(requested) { confirmed = requested }
                if pending == requested { break }
            }
            pending = nil
            task = nil
            overlay?.settled(on: confirmed)
        }
    }
}

/// Compact floating thinking-level slider presented above the chat composer.
final class QuickThinkingOverlay: UIView {
    struct Actions {
        var saves = QuickThinkingSaves()
        var setEffort: (String) async -> Bool
        var openFullPanel: (() -> Void)? = nil
        var closed: () -> Void
    }

    static let horizontalDeadzone: CGFloat = dp(6)
    static let holdThreshold: CFTimeInterval = 0.35
    private static let driveDelay: CFTimeInterval = 0.09
    private static let confirmationDuration: TimeInterval = 0.14
    private static let minimumPull: CGFloat = dp(14)
    private static let detachPull: CGFloat = dp(36)
    private static let flickSpeed: CGFloat = dp(320)
    static let radius: CGFloat = MacIdiom.pt(28)
    private static let padX: CGFloat = MacIdiom.pt(16)
    private static let padTop: CGFloat = MacIdiom.pt(12)
    private static let padBottom: CGFloat = MacIdiom.pt(16)
    private static let headerHeight: CGFloat = MacIdiom.pt(22)
    private static let headerGap: CGFloat = MacIdiom.pt(6)
    private static let maxCardWidth: CGFloat = MacIdiom.pt(420)
    private static let sideMargin: CGFloat = MacIdiom.pt(16)

    static func classifyRelease(
        cancelled: Bool,
        pulledBack: Bool = false,
        didScrubHorizontally: Bool,
        stopChanged: Bool,
        holdDuration: CFTimeInterval
    ) -> QuickThinkingRelease {
        if cancelled || pulledBack { return .cancelAndClose }
        if didScrubHorizontally || stopChanged || holdDuration >= holdThreshold {
            return .commitAndClose
        }
        return .pinOpen
    }

    /// Keep the first few points of travel when switching from a vertical pull to a scrub.
    static func scrubOffset(_ translation: CGFloat) -> CGFloat {
        let t = min(1, abs(translation) / (2 * horizontalDeadzone))
        return translation * t * t * (3 - 2 * t)
    }

    static func dismissTarget(from y: CGFloat) -> CGFloat {
        max(y + dp(28), dp(36))
    }

    private let actions: Actions
    private let floorProvider: () -> CGFloat
    private var state: ModelPanelState
    private let modelId: String

    private let dim = UIView()
    private var backdrop: ThinkingBackdrop?
    // Separate the opening spring from the motion that follows the finger.
    private let cardMotion = UIView()
    private let card = BackedGlassCard(effect: nil)
    private let starsView = ThinkingCard()
    private let headerLogo = UIImageView()
    private let headerName = UILabel()
    private let moreButton = UIButton(type: .system)
    let thinking = ThinkingBar()

    private var closing = false
    private var confirming = false
    private(set) var isPinned = false
    private var openedAt: CFTimeInterval = 0
    private var panOrigin: CGPoint?
    private var lift: CGFloat = 0
    private var reachedPullThreshold = false
    private var detachedLift: CGFloat?
    private var scrubOriginX: CGFloat = 0
    private var lastScrubOffset: CGFloat = 0
    private var didScrubHorizontally = false
    private var scrubActive = false
    private var driveTask: Task<Void, Never>?
    private var driveDeadline: CFTimeInterval = 0
    private var pinnedPanStart: CGFloat = 0
    private var initialStop = 0
    private var heldSwipes: [(recognizer: UIGestureRecognizer, wasEnabled: Bool)] = []
    private var keyboardObserver: NSObjectProtocol?
    private weak var messageField: UITextView?
    private var messageFieldTap: UITapGestureRecognizer?

    /// Presents the quick thinking overlay inside `host` directly under `composer`.
    @discardableResult
    static func present(
        in host: UIView,
        under composer: UIView,
        messageField: UITextView? = nil,
        state: ModelPanelState,
        modelId: String,
        pinned: Bool,
        floor: @escaping () -> CGFloat,
        actions: Actions
    ) -> QuickThinkingOverlay {
        let overlay = QuickThinkingOverlay(state: state, modelId: modelId, floor: floor, actions: actions)
        overlay.messageField = messageField
        overlay.frame = host.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        if composer.superview === host {
            host.insertSubview(overlay, belowSubview: composer)
        } else {
            host.addSubview(overlay)
        }
        overlay.holdSwipeBack(true)
        overlay.layoutIfNeeded()
        overlay.open(pinned: pinned)
        return overlay
    }

    init(state: ModelPanelState, modelId: String, floor: @escaping () -> CGFloat, actions: Actions) {
        self.state = state
        self.modelId = modelId
        self.floorProvider = floor
        self.actions = actions
        super.init(frame: .zero)

        dim.backgroundColor = UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark ? UIColor.black.withAlphaComponent(0.32) : UIColor.black.withAlphaComponent(0.12)
        }
        dim.alpha = 0
        dim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tappedOutside)))
        addSubview(dim)

        if thinking.drive != .calm, !Theme.isDesktop {
            let sky = ThinkingBackdrop(drive: thinking.drive)
            addSubview(sky)
            backdrop = sky
        }

        card.clipsToBounds = true
        card.accessibilityIdentifier = "quick.thinking"
        addSubview(cardMotion)
        cardMotion.addSubview(card)

        starsView.isHidden = Theme.isDesktop || thinking.drive == .calm
        card.contentView.addSubview(starsView)

        headerLogo.contentMode = .scaleAspectFit
        headerLogo.isUserInteractionEnabled = false
        card.contentView.addSubview(headerLogo)

        headerName.font = HQFont.face(ofSize: min(HQFont.preferred(.caption1).pointSize, 15), weight: .medium)
        headerName.textColor = ChatPalette.label2
        headerName.lineBreakMode = .byTruncatingTail
        headerName.isUserInteractionEnabled = false
        card.contentView.addSubview(headerName)

        moreButton.setImage(
            UIImage(systemName: "ellipsis.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)),
            for: .normal
        )
        moreButton.tintColor = ChatPalette.label2
        moreButton.accessibilityLabel = "More model options"
        moreButton.accessibilityIdentifier = "quick.thinking.more"
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.isHidden = actions.openFullPanel == nil
        moreButton.alpha = 0
        card.contentView.addSubview(moreButton)

        thinking.accessibilityIdentifier = "quick.thinking.bar"
        thinking.addTarget(self, action: #selector(levelMoved), for: .valueChanged)
        thinking.addTarget(self, action: #selector(effortChosen), for: .primaryActionTriggered)
        thinking.onDrive = { [weak self] frame, beat in self?.driveMoved(frame, beat) }
        thinking.onTrackOverscroll = { [weak self] overscroll in self?.pinnedOverscroll(overscroll) }
        card.contentView.addSubview(thinking)

        let cardPan = UIPanGestureRecognizer(target: self, action: #selector(cardPanned(_:)))
        cardPan.delegate = self
        card.addGestureRecognizer(cardPan)

        actions.saves.overlay = self
        applyState(state)
        restyle()

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) { (view: QuickThinkingOverlay, _) in
            view.restyle()
            view.setNeedsLayout()
        }

        keyboardObserver = NotificationCenter.default.addObserver(
            forName: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.closing else { return }
                self.setNeedsLayout()
                guard !HQMotion.reduced else {
                    self.layoutIfNeeded()
                    return
                }
                UIView.animate(withDuration: HQMotion.move, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    self.layoutIfNeeded()
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil {
            driveTask?.cancel()
            holdSwipeBack(false)
            removeMessageFieldTap()
        }
    }

    // MARK: State & Look

    private func applyState(_ next: ModelPanelState) {
        state = next
        headerName.text = next.name
        thinking.stops = next.efforts
        let stopIndex = next.efforts.firstIndex(of: actions.saves.pending ?? next.effort) ?? 0
        thinking.setStop(stopIndex, animated: false)
        thinking.isEnabled = !next.offline
        initialStop = thinking.stop
        starsView.show(level: thinking.level ?? "none", fraction: thinking.levelFraction)
        updateHeaderLogo()
    }

    private func updateHeaderLogo() {
        let side = dp(14)
        headerLogo.image = ProviderLogo.image(provider: state.provider, modelId: modelId, size: side, traits: traitCollection)
    }

    private func restyle() {
        updateHeaderLogo()
        if Theme.isDesktop {
            card.effect = nil
            card.backgroundColor = ChatPalette.editor
            card.layer.borderWidth = HQShape.hairline
            card.layer.borderColor = ChatPalette.strokeSecondary.resolvedColor(with: traitCollection).cgColor
            card.layer.cornerRadius = HQShape.desktopRadius(.card)
            card.layer.cornerCurve = .continuous
            starsView.isHidden = true
        } else {
            if card.effect == nil {
                let glass = UIGlassEffect(style: .regular)
                glass.isInteractive = true
                card.effect = glass
            }
            card.backgroundColor = nil
            card.layer.borderWidth = 0
            card.cornerConfiguration = .capsule(maximumRadius: Self.radius)
            starsView.isHidden = thinking.drive == .calm
        }
    }

    // MARK: Layout

    private func restingCardFrame() -> CGRect {
        let safe = safeAreaInsets
        let availW = max(0, bounds.width - safe.left - safe.right - 2 * Self.sideMargin)
        let cardW = min(Self.maxCardWidth, availW)
        let innerW = max(0, cardW - 2 * Self.padX)
        let barH = thinking.preferredHeight(width: innerW)
        let cardH = Self.padTop + Self.headerHeight + Self.headerGap + barH + Self.padBottom
        let x = safe.left + ((bounds.width - safe.left - safe.right - cardW) / 2).rounded()
        let floorY = floorProvider()
        let topLimit = safe.top + dp(12)
        let y = max(topLimit, floorY - cardH)
        return CGRect(x: x, y: y, width: cardW, height: cardH)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        dim.frame = bounds
        backdrop?.frame = bounds
        let target = restingCardFrame()
        cardMotion.bounds.size = target.size
        cardMotion.center = CGPoint(x: target.midX, y: target.midY)
        card.bounds.size = target.size
        card.center = CGPoint(x: target.width / 2, y: target.height / 2)
        if !isPinned, detachedLift == nil, !closing { updateReveal() }
        layoutCardContents()
    }

    private func layoutCardContents() {
        let b = card.contentView.bounds
        starsView.frame = b
        let innerW = max(0, b.width - 2 * Self.padX)
        let logoSide = dp(14)
        let headerMidY = Self.padTop + Self.headerHeight / 2
        headerLogo.frame = CGRect(x: Self.padX, y: (headerMidY - logoSide / 2).rounded(), width: logoSide, height: logoSide)

        let moreSide = dp(28)
        let moreRoom: CGFloat = moreButton.isHidden ? 0 : (moreSide + dp(6))
        if !moreButton.isHidden {
            moreButton.frame = CGRect(x: b.width - Self.padX - moreSide + dp(4), y: (headerMidY - moreSide / 2).rounded(), width: moreSide, height: moreSide)
        }
        let nameX = headerLogo.frame.maxX + dp(6)
        let nameW = max(0, b.width - nameX - Self.padX - moreRoom)
        headerName.frame = CGRect(x: nameX, y: Self.padTop, width: nameW, height: Self.headerHeight)

        let barY = Self.padTop + Self.headerHeight + Self.headerGap
        let barH = thinking.preferredHeight(width: innerW)
        thinking.frame = CGRect(x: Self.padX, y: barY, width: innerW, height: barH)
    }

    // MARK: Open / Close

    private func open(pinned: Bool) {
        updateReveal()
        if pinned {
            pinOpen(upSpeed: 0)
            thinking.fillUp(after: 0.14)
        } else {
            card.isUserInteractionEnabled = false
        }
    }

    private func updateReveal() {
        let progress = min(1, max(0, lift / dp(48)))
        card.alpha = min(1, progress * 1.25)
        dim.alpha = min(1, max(0, lift / Self.detachPull))
        guard !HQMotion.reduced else { return }
        let remaining = 1 - progress
        card.transform = bloomTransform(amount: remaining, translation: dp(24) * remaining)
    }

    private func bloomTransform(amount: CGFloat, translation: CGFloat) -> CGAffineTransform {
        let scaleY = 1 - 0.28 * amount
        let bottomAnchor = (1 - scaleY) * card.bounds.height / 2
        return CGAffineTransform(translationX: 0, y: translation + bottomAnchor)
            .scaledBy(x: 1 - 0.14 * amount, y: scaleY)
    }

    private func springOpen(upSpeed: CGFloat) {
        let remainingTravel = max(dp(16), card.transform.ty)
        HQMotion.spring(duration: 0.39, damping: 0.70, velocity: min(4, max(0, upSpeed) / remainingTravel)) { [self] in
            card.alpha = 1
            card.transform = .identity
        }
    }

    private func pinOpen(upSpeed: CGFloat) {
        if detachedLift == nil {
            Haptics.play(.selection)
            springOpen(upSpeed: upSpeed)
        }
        isPinned = true
        if let messageField {
            let tap = UITapGestureRecognizer(target: self, action: #selector(tappedOutside))
            tap.cancelsTouchesInView = false
            tap.delaysTouchesEnded = false
            tap.delegate = self
            messageField.addGestureRecognizer(tap)
            messageFieldTap = tap
        }
        card.isUserInteractionEnabled = true
        accessibilityViewIsModal = true
        HQMotion.spring(duration: 0.36, damping: 0.72) { [self] in
            cardMotion.transform = .identity
            dim.alpha = 1
        }
        if !moreButton.isHidden {
            HQMotion.animate(HQMotion.quick) { self.moreButton.alpha = 1 }
        }
        UIAccessibility.post(notification: .screenChanged, argument: thinking)
    }

    func close(then: (() -> Void)? = nil) {
        close(downwardVelocity: nil, then: then)
    }

    private func close(downwardVelocity: CGFloat?, then: (() -> Void)? = nil) {
        guard !closing else { return }
        closing = true
        removeMessageFieldTap()
        driveTask?.cancel()
        card.isUserInteractionEnabled = false
        thinking.endExternalScrub(commit: false)
        holdSwipeBack(false)
        let finish = { [self] in
            removeFromSuperview()
            actions.closed()
            then?()
        }
        if HQMotion.reduced {
            HQMotion.animate(HQMotion.quick, changes: { [self] in
                card.alpha = 0
                dim.alpha = 0
                backdrop?.alpha = 0
            }, completion: { _ in finish() })
        } else {
            let y = downwardVelocity == nil
                ? cardMotion.layer.presentation()?.affineTransform().ty ?? cardMotion.transform.ty
                : cardMotion.transform.ty
            let target = downwardVelocity != nil ? Self.dismissTarget(from: y) : max(y + dp(12), dp(24))
            let springVelocity = min(12, max(0, downwardVelocity ?? 0) / (target - y))
            HQMotion.spring(duration: 0.30, damping: 0.92, velocity: springVelocity, changes: { [self] in
                card.alpha = 0
                cardMotion.transform = CGAffineTransform(translationX: 0, y: target)
                if downwardVelocity == nil {
                    card.transform = bloomTransform(amount: 1, translation: 0)
                }
                dim.alpha = 0
                backdrop?.alpha = 0
            }, completion: { _ in finish() })
        }
    }

    // MARK: External Pan Forwarding

    /// Feeds the composer pan from recognition through release, in a coordinate space that stays still.
    func updateExternalPan(_ pan: UIPanGestureRecognizer, origin: CGPoint? = nil) {
        guard !closing, !confirming, !isPinned else { return }
        let point = pan.location(in: self)
        let velocity = pan.velocity(in: self)
        let upSpeed = -velocity.y
        switch pan.state {
        case .began:
            let travel = pan.translation(in: self)
            let start = origin ?? CGPoint(x: point.x - travel.x, y: point.y - travel.y)
            panOrigin = start
            scrubOriginX = start.x
            openedAt = CACurrentMediaTime()
            followPull(to: point, velocity: velocity, holding: true)
        case .changed:
            followPull(to: point, velocity: velocity, holding: true)
        case .ended, .cancelled, .failed:
            driveTask?.cancel()
            let cancelled = pan.state != .ended
            if !cancelled { followPull(to: point, velocity: velocity, holding: false) }
            let pulledBack = reachedPullThreshold && lift <= 0
            let shortPull = !reachedPullThreshold && !(lift > 0 && upSpeed >= Self.flickSpeed)
            let decision = Self.classifyRelease(
                cancelled: cancelled || shortPull,
                pulledBack: pulledBack,
                didScrubHorizontally: didScrubHorizontally,
                stopChanged: thinking.stop != initialStop,
                holdDuration: CACurrentMediaTime() - openedAt
            )
            switch decision {
            case .commitAndClose:
                let changed = thinking.stop != initialStop
                thinking.endExternalScrub(commit: true)
                if changed { confirmAndClose() } else { close() }
            case .pinOpen:
                thinking.endExternalScrub(commit: false)
                pinOpen(upSpeed: upSpeed)
            case .cancelAndClose:
                if pulledBack && !cancelled { Haptics.play(.light) }
                close()
            }
        default:
            break
        }
    }

    private func followPull(to point: CGPoint, velocity: CGPoint, holding: Bool) {
        guard let panOrigin else { return }
        lift = panOrigin.y - point.y
        let upSpeed = -velocity.y
        // Ignore sideways drift during the upward stroke. Accumulate travel once the thumb turns across the bar.
        if !didScrubHorizontally, lift < Self.minimumPull || upSpeed > max(dp(60), abs(velocity.x)) {
            scrubOriginX = point.x
        }
        if lift >= Self.minimumPull { reachedPullThreshold = true }
        let dx = point.x - scrubOriginX
        if detachedLift == nil { updateReveal() }
        if lift >= Self.detachPull { detach(upSpeed: upSpeed) }

        var overscroll: CGFloat = 0
        if lift >= Self.minimumPull, thinking.isEnabled, thinking.stops.count > 1 {
            if abs(dx) >= Self.horizontalDeadzone { didScrubHorizontally = true }
            if didScrubHorizontally {
                detach(upSpeed: upSpeed)
                beginScrub()
            } else if holding, !scrubActive {
                armDrive(upSpeed: upSpeed)
            }
        }
        if scrubActive, didScrubHorizontally, lift > 0 {
            let offset = Self.scrubOffset(dx)
            overscroll = thinking.scrubExternal(byDeltaX: offset - lastScrubOffset)
            lastScrubOffset = offset
        }
        updateHeldMotion(overscroll: overscroll)
    }

    private func detach(upSpeed: CGFloat) {
        guard detachedLift == nil else { return }
        detachedLift = min(lift, Self.detachPull)
        Haptics.play(.selection)
        springOpen(upSpeed: upSpeed)
    }

    private func armDrive(upSpeed: CGFloat) {
        let now = CACurrentMediaTime()
        if driveTask == nil || upSpeed >= dp(240) { driveDeadline = now + Self.driveDelay }
        guard driveTask == nil else { return }
        driveTask = Task { [weak self] in
            while let deadline = self?.driveDeadline {
                let remaining = deadline - CACurrentMediaTime()
                guard remaining > 0 else { break }
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled else { return }
            }
            guard let self, lift >= Self.minimumPull else {
                self?.driveTask = nil
                return
            }
            detach(upSpeed: 0)
            beginScrub()
            updateHeldMotion(overscroll: 0)
        }
    }

    private func beginScrub() {
        guard !scrubActive else { return }
        driveTask?.cancel()
        driveTask = nil
        scrubActive = true
        thinking.beginExternalScrub()
    }

    private func updateHeldMotion(overscroll: CGFloat) {
        guard let detachedLift else { return }
        let rise = lift - detachedLift
        let tuck = min(1, max(0, -rise / detachedLift))
        dim.alpha = min(1, max(0, lift / Self.detachPull))
        guard !HQMotion.reduced else { return }
        let y = dp(30) * tuck - min(dp(24), dp(10) * log1p(max(0, rise) / dp(22)))
        cardMotion.transform = stretch(overscroll, y: y, scaleY: 1 - 0.12 * tuck)
    }

    private func stretch(_ overscroll: CGFloat, y: CGFloat = 0, scaleY: CGFloat = 1) -> CGAffineTransform {
        let elasticity = overscroll / (0.24 + abs(overscroll))
        let bend = 0.08 * abs(elasticity)
        return CGAffineTransform(translationX: dp(9) * elasticity, y: y)
            .scaledBy(x: 1 + bend, y: scaleY * (1 - bend * 0.35))
    }

    private func pinnedOverscroll(_ overscroll: CGFloat?) {
        guard isPinned, !closing, !HQMotion.reduced else { return }
        if let overscroll {
            cardMotion.transform = stretch(overscroll)
        } else {
            HQMotion.spring(duration: 0.34, damping: 0.69) { self.cardMotion.transform = .identity }
        }
    }

    private func confirmAndClose() {
        confirming = true
        let duration = Self.confirmationDuration
        if !HQMotion.reduced {
            HQMotion.spring(duration: duration, damping: 0.69) { self.cardMotion.transform = .identity }
            HQMotion.animate(0.05, changes: { [self] in
                card.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
            }, completion: { [self] _ in
                guard !closing else { return }
                HQMotion.spring(duration: duration - 0.05, damping: 0.76) { self.card.transform = .identity }
            })
        }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            self?.close()
        }
    }

    // MARK: Actions & Gestures

    @objc private func levelMoved() {
        starsView.show(level: thinking.level ?? "none", fraction: thinking.levelFraction)
    }

    @objc private func effortChosen() {
        guard !closing, thinking.isEnabled, let level = thinking.level else { return }
        actions.saves.choose(level, from: state.effort, save: actions.setEffort)
    }

    fileprivate func settled(on level: String) {
        guard !closing, let index = state.efforts.firstIndex(of: level) else { return }
        state.effort = level
        initialStop = index
        thinking.reconcileStop(index)
        levelMoved()
    }

    private func driveMoved(_ frame: ThinkingFrame, _ beat: ThinkingBeat?) {
        guard let backdrop, backdrop.window != nil else { return }
        if let beat { return backdrop.beat(beat, frame) }
        let knob: CGPoint
        let cardRect: CGRect
        if let liveBar = thinking.layer.presentation(),
           let liveCard = card.layer.presentation(),
           let liveBackdrop = backdrop.layer.presentation() {
            knob = liveBar.convert(frame.knob, to: liveBackdrop)
            cardRect = liveCard.convert(liveCard.bounds, to: liveBackdrop)
        } else {
            knob = thinking.convert(frame.knob, to: backdrop)
            cardRect = card.convert(card.bounds, to: backdrop)
        }
        backdrop.render(
            frame,
            knob: knob,
            card: cardRect,
            cardRadius: Theme.isDesktop ? HQShape.desktopRadius(.card) : Self.radius
        )
    }

    @objc private func tappedOutside() {
        guard isPinned else { return }
        close()
    }

    private func removeMessageFieldTap() {
        guard let messageFieldTap else { return }
        messageFieldTap.view?.removeGestureRecognizer(messageFieldTap)
        self.messageFieldTap = nil
    }

    @objc private func moreTapped() {
        guard let openFullPanel = actions.openFullPanel else { return }
        Haptics.play(.selection)
        close(then: openFullPanel)
    }

    @objc private func cardPanned(_ pan: UIPanGestureRecognizer) {
        guard isPinned, !closing else { return }
        let translation = pan.translation(in: self).y
        switch pan.state {
        case .began:
            let transform = cardMotion.layer.presentation()?.affineTransform() ?? cardMotion.transform
            pinnedPanStart = transform.ty
            cardMotion.layer.removeAllAnimations()
            dim.layer.removeAllAnimations()
            updatePinnedDrag(pinnedPanStart + translation)
        case .changed:
            updatePinnedDrag(pinnedPanStart + translation)
        case .ended, .cancelled, .failed:
            let downSpeed = pan.velocity(in: self).y
            let y = pinnedPanStart + translation
            if pan.state == .ended, y > dp(56) || downSpeed > dp(700) {
                updatePinnedDrag(y)
                close(downwardVelocity: downSpeed)
            } else {
                HQMotion.spring(duration: 0.36, damping: 0.72) { [self] in
                    cardMotion.transform = .identity
                    dim.alpha = 1
                }
            }
        default:
            break
        }
    }

    private func updatePinnedDrag(_ y: CGFloat) {
        dim.alpha = max(0, 1 - max(0, y) / dp(280))
        guard !HQMotion.reduced else { return }
        let shift = y >= 0 ? y : -dp(24) * (-y / (dp(22) - y))
        cardMotion.transform = CGAffineTransform(translationX: 0, y: shift)
    }

    override func accessibilityPerformEscape() -> Bool {
        close()
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === card else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        guard isPinned, !closing, !thinking.keepsTouch else { return false }
        let v = pan.velocity(in: self)
        return abs(v.y) > abs(v.x)
    }

    // MARK: Navigation swipe-back guard

    private func holdSwipeBack(_ hold: Bool) {
        guard hold else {
            for held in heldSwipes { held.recognizer.isEnabled = held.wasEnabled }
            heldSwipes = []
            return
        }
        guard heldSwipes.isEmpty else { return }
        var responder: UIResponder? = superview
        while let next = responder {
            if let navigation = next as? UINavigationController {
                for recognizer in [navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
                    heldSwipes.append((recognizer, recognizer.isEnabled))
                    recognizer.isEnabled = false
                }
            }
            responder = next.next
        }
    }
}

extension QuickThinkingOverlay: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === messageFieldTap
    }
}
