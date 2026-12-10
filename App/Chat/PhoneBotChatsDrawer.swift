import UIKit

/// Pure geometry, physics, and row-decision rules for the iOS right-edge bot chats drawer.
nonisolated enum BotChatsDrawerRules {
    /// Width of the slide-over panel for a given container width.
    static func drawerWidth(containerWidth: CGFloat) -> CGFloat {
        guard containerWidth > 0 else { return 336 }
        let proportional = (containerWidth * 0.88).rounded()
        let clamped = min(376, max(280, proportional))
        // Always leave at least a slim tap-to-dismiss peek strip on very narrow containers.
        return min(clamped, max(220, containerWidth - 44))
    }

    /// Extra trailing width behind the panel so spring overshoot or rubber-band drag never exposes a gap.
    static let overscrollReserve: CGFloat = 44

    /// Maximum rubber-band travel past fully open, expressed in points.
    static let maxOverscroll: CGFloat = 18

    /// Maps an inward drag translation (`inwardDistance > 0` means dragging toward open) to progress.
    /// `0...1` tracks 1:1 with the finger; values past `1` softly rubber-band.
    static func progress(startProgress: CGFloat, inwardDistance: CGFloat, drawerWidth: CGFloat) -> CGFloat {
        guard drawerWidth > 0 else { return 0 }
        let raw = startProgress + inwardDistance / drawerWidth
        if raw <= 0 { return 0 }
        if raw <= 1 { return raw }
        let extraPoints = (raw - 1) * drawerWidth
        let dampedPoints = maxOverscroll * (1 - exp(-extraPoints / (maxOverscroll * 2.2)))
        return 1 + dampedPoints / drawerWidth
    }

    /// Decides whether releasing a drag should snap open (`true`) or closed (`false`).
    /// `inwardVelocity` is positive toward opening (e.g. `-velocity.x` in LTR).
    static func shouldOpen(progress: CGFloat, inwardVelocity: CGFloat, drawerWidth: CGFloat, wasOpen: Bool) -> Bool {
        if inwardVelocity >= 420 { return true }
        if inwardVelocity <= -420 { return false }
        let width = max(1, drawerWidth)
        let projected = progress + (inwardVelocity * 0.14) / width
        let threshold: CGFloat = wasOpen ? 0.58 : 0.38
        return projected >= threshold
    }

    /// Horizontal direction multiplier so inward drag is positive on both LTR (`.right` edge, drag left)
    /// and RTL (`.left` edge, drag right).
    static func inwardSign(isRTL: Bool) -> CGFloat {
        isRTL ? 1 : -1
    }

    /// Whether a pan gesture's velocity is predominantly horizontal enough to begin a drawer drag.
    static func isHorizontalIntent(velocity: CGPoint, requireInward: Bool, isRTL: Bool) -> Bool {
        let inward = velocity.x * inwardSign(isRTL: isRTL)
        if requireInward, inward <= 0 { return false }
        return abs(velocity.x) > abs(velocity.y) * 1.15
    }

    /// Subtitle shown under the bot's name in the drawer header.
    static func subtitle(otherChatCount: Int) -> String {
        switch otherChatCount {
        case 0: "No other chats yet"
        case 1: "1 other chat"
        default: "\(otherChatCount) other chats"
        }
    }
}

/// Right-edge interactive slide-over drawer showing the bot's main chat and every eligible chat the bot owns.
#if !targetEnvironment(macCatalyst)
@MainActor final class PhoneBotChatsDrawer: NSObject, UIGestureRecognizerDelegate {
    private weak var screen: ChatViewController?
    private weak var app: AppModel?
    private var edgePan: UIScreenEdgePanGestureRecognizer?
    private var overlay: DrawerOverlayView?
    private var animator: UIViewPropertyAnimator?
    private var watches: [NSObjectProtocol] = []

    /// Current drawer open fraction (`0` closed, `1` open, `>1` rubber-band).
    private(set) var progress: CGFloat = 0
    /// Whether the drawer is currently open (settled or dragging).
    var isPresented: Bool { overlay != nil }

    private var dragStartProgress: CGFloat = 0
    private var dragStartedOpen = false

    private init(screen: ChatViewController, app: AppModel) {
        self.screen = screen
        self.app = app
        super.init()
    }

    isolated deinit {
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        if let edgePan, let view = edgePan.view { view.removeGestureRecognizer(edgePan) }
        animator?.stopAnimation(true)
        overlay?.removeFromSuperview()
        app?.setChatList(self, shown: false)
    }

    /// Installs the right-edge swipe recognizer onto `screen.view`.
    @discardableResult
    static func install(on screen: ChatViewController, app: AppModel) -> PhoneBotChatsDrawer {
        let drawer = PhoneBotChatsDrawer(screen: screen, app: app)
        drawer.attachEdgeGesture(to: screen)
        return drawer
    }

    private func attachEdgeGesture(to screen: ChatViewController) {
        let isRTL = screen.view.effectiveUserInterfaceLayoutDirection == .rightToLeft
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.edges = isRTL ? .left : .right
        pan.delegate = self
        screen.view.addGestureRecognizer(pan)
        edgePan = pan
    }

    private var isRTL: Bool {
        (screen?.view.effectiveUserInterfaceLayoutDirection ?? .leftToRight) == .rightToLeft
    }

    private var canOpenFromEdge: Bool {
        guard let screen, let navigation = screen.navigationController else { return false }
        guard navigation.topViewController === screen,
              screen.presentedViewController == nil,
              screen.transitionCoordinator == nil,
              screen.menus?.isTaskChat != true,
              overlay == nil else { return false }
        return true
    }

    // MARK: Public controls

    func open(animated: Bool = true) {
        guard let screen, overlay == nil || progress < 1 else { return }
        screen.stowKeys()
        let overlay = ensureOverlay()
        overlay.reload()
        animate(to: 1, velocityX: 0, animated: animated)
    }

    func close(animated: Bool = true, completion: (() -> Void)? = nil) {
        guard overlay != nil else { completion?(); return }
        animate(to: 0, velocityX: 0, animated: animated, completion: completion)
    }

    func dismissImmediately() {
        animator?.stopAnimation(true)
        animator = nil
        teardownOverlay()
    }

    // MARK: Edge pan (open)

    @objc private func handleEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
        guard let hostView = hostView else { return }
        let sign = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
        switch pan.state {
        case .began:
            screen?.stowKeys()
            animator?.stopAnimation(true)
            animator = nil
            dragStartProgress = progress
            dragStartedOpen = false
            let overlay = ensureOverlay()
            overlay.reload()
            let inward = pan.translation(in: hostView).x * sign
            let width = overlay.drawerWidth
            applyProgress(BotChatsDrawerRules.progress(startProgress: dragStartProgress, inwardDistance: inward, drawerWidth: width))
        case .changed:
            guard let overlay else { return }
            let inward = pan.translation(in: hostView).x * sign
            applyProgress(BotChatsDrawerRules.progress(startProgress: dragStartProgress, inwardDistance: inward, drawerWidth: overlay.drawerWidth))
        case .ended, .cancelled, .failed:
            guard let overlay else { return }
            let velocityX = pan.velocity(in: hostView).x
            let shouldOpen: Bool
            if pan.state == .cancelled || pan.state == .failed {
                shouldOpen = false
            } else {
                shouldOpen = BotChatsDrawerRules.shouldOpen(progress: progress,
                                                            inwardVelocity: velocityX * sign,
                                                            drawerWidth: overlay.drawerWidth,
                                                            wasOpen: dragStartedOpen)
            }
            animate(to: shouldOpen ? 1 : 0, velocityX: velocityX, animated: true)
        default:
            break
        }
    }

    // MARK: Overlay pan (close / interrupt)

    fileprivate func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        guard let overlay, let hostView else { return }
        let sign = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
        switch pan.state {
        case .began:
            if let running = animator {
                running.stopAnimation(true)
                animator = nil
                progress = overlay.currentVisualProgress()
            }
            dragStartProgress = progress
            dragStartedOpen = progress >= 0.5
        case .changed:
            let inward = pan.translation(in: hostView).x * sign
            applyProgress(BotChatsDrawerRules.progress(startProgress: dragStartProgress, inwardDistance: inward, drawerWidth: overlay.drawerWidth))
        case .ended, .cancelled, .failed:
            let velocityX = pan.velocity(in: hostView).x
            let shouldOpen: Bool
            if pan.state == .cancelled || pan.state == .failed {
                shouldOpen = dragStartedOpen
            } else {
                shouldOpen = BotChatsDrawerRules.shouldOpen(progress: progress,
                                                            inwardVelocity: velocityX * sign,
                                                            drawerWidth: overlay.drawerWidth,
                                                            wasOpen: dragStartedOpen)
            }
            animate(to: shouldOpen ? 1 : 0, velocityX: velocityX, animated: true)
        default:
            break
        }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === edgePan, let pan = gestureRecognizer as? UIPanGestureRecognizer,
              canOpenFromEdge, let view = pan.view else { return false }
        let velocity = pan.velocity(in: view)
        // If velocity is still near zero on initial edge touch, allow; otherwise enforce horizontal inward intent
        // so vertical scrolling near the right edge never accidentally pulls the drawer out.
        if hypot(velocity.x, velocity.y) < 12 { return true }
        return BotChatsDrawerRules.isHorizontalIntent(velocity: velocity, requireInward: true, isRTL: isRTL)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === edgePan else { return false }
        // Right-edge swipe takes precedence over transcript scroll, timestamp peek, and own-bubble swipe-to-reply,
        // without touching system screen-edge or interactive pop gestures.
        guard otherGestureRecognizer is UIPanGestureRecognizer,
              !(otherGestureRecognizer is UIScreenEdgePanGestureRecognizer) else { return false }
        if let nav = screen?.navigationController {
            if otherGestureRecognizer === nav.interactivePopGestureRecognizer { return false }
            if otherGestureRecognizer === nav.interactiveContentPopGestureRecognizer { return false }
        }
        return true
    }

    // MARK: Overlay management & animation

    private var hostView: UIView? {
        screen?.navigationController?.view ?? screen?.view
    }

    private func ensureOverlay() -> DrawerOverlayView {
        if let overlay { return overlay }
        guard let screen, let app, let host = hostView else {
            fatalError("PhoneBotChatsDrawer requires an attached ChatViewController")
        }
        let view = DrawerOverlayView(frame: host.bounds, screen: screen, app: app, drawer: self, isRTL: isRTL)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
        view.layoutIfNeeded()
        view.setProgress(0)
        overlay = view
        app.setChatList(self, shown: true)
        startObserving()
        return view
    }

    private func teardownOverlay() {
        stopObserving()
        overlay?.removeFromSuperview()
        overlay = nil
        progress = 0
        app?.setChatList(self, shown: false)
    }

    private func startObserving() {
        guard watches.isEmpty else { return }
        for name in [SessionStrip.listChanged, Theme.didChange] {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.overlay?.reload()
                    if name == Theme.didChange { self?.overlay?.applyLook() }
                }
            })
        }
    }

    private func stopObserving() {
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        watches.removeAll()
    }

    private func applyProgress(_ value: CGFloat) {
        progress = value
        overlay?.setProgress(value)
    }

    private func animate(to target: CGFloat, velocityX: CGFloat, animated: Bool, completion: (() -> Void)? = nil) {
        animator?.stopAnimation(true)
        animator = nil
        guard let overlay else {
            progress = 0
            completion?()
            return
        }
        let closing = target <= 0.001
        if !animated {
            applyProgress(target)
            if closing { teardownOverlay() }
            completion?()
            return
        }
        if HQMotion.reduced {
            if !closing { applyProgress(1); overlay.alpha = 0 }
            UIView.animate(withDuration: HQMotion.fade, animations: {
                overlay.alpha = closing ? 0 : 1
            }, completion: { [weak self] _ in
                if closing { self?.teardownOverlay() }
                else { overlay.alpha = 1 }
                completion?()
            })
            return
        }

        let distance = max(1, abs(target - progress) * overlay.drawerWidth)
        let sign = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
        let directedVelocity = closing ? (-velocityX * sign) : (velocityX * sign)
        let normalizedVelocity = min(14, max(0, directedVelocity / distance))
        let timing = UISpringTimingParameters(dampingRatio: 0.94,
                                              initialVelocity: CGVector(dx: normalizedVelocity, dy: 0))
        // motion-ok: Reduce Motion took the cross-fade branch above (`HQMotion.reduced`); this is the full slide.
        let anim = UIViewPropertyAnimator(duration: closing ? 0.24 : 0.34, timingParameters: timing)
        anim.isUserInteractionEnabled = true
        anim.addAnimations { [weak self] in
            self?.applyProgress(target)
        }
        anim.addCompletion { [weak self] position in
            guard let self else { return }
            self.animator = nil
            if position == .end {
                if closing {
                    self.teardownOverlay()
                } else {
                    self.progress = 1
                    UIAccessibility.post(notification: .screenChanged, argument: self.overlay?.panelView)
                }
            }
            completion?()
        }
        animator = anim
        anim.startAnimation()
    }

    // MARK: Actions

    fileprivate func openBotChat() {
        guard let screen, let app else { return }
        let live = screen.session as? LiveChatSession
        if live?.isBotChat == true {
            close(animated: true)
            return
        }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        guard let bot = app.botStore?.bot(named: profile) else { close(animated: true); return }
        Haptics.play(.selection)
        close(animated: true) { [weak screen, weak app] in
            guard let screen, let app, let navigation = screen.navigationController else { return }
            // If this bot's canonical chat is already underneath on the stack, pop straight back to it
            // so we preserve its draft and scroll position without duplicating it.
            if let existing = navigation.viewControllers.dropLast().last(where: { vc in
                guard let chat = vc as? ChatViewController,
                      let session = chat.session as? LiveChatSession else { return false }
                return session.isBotChat && SessionStripRules.sameBot(session.profile, profile)
            }) {
                navigation.popToViewController(existing, animated: !HQMotion.reduced)
                AppModel.markPane(navigation)
                return
            }
            let entry = SessionStripEntry(id: bot.canonicalSessionId ?? "", title: bot.name, isBotChat: true,
                                          working: bot.isWorking, unread: bot.unread, current: false)
            SessionStrip.open(entry, from: screen, app: app)
        }
    }

    fileprivate func openChat(_ chat: SessionSummary) {
        guard let screen, let app else { return }
        let live = screen.session as? LiveChatSession
        let currentId = live?.isBotChat == true ? nil : (live?.storedSessionId ?? live?.resolvedStoredId)
        if chat.id == currentId {
            close(animated: true)
            return
        }
        Haptics.play(.selection)
        let entry = SessionStripEntry(id: chat.id, title: chat.title, isBotChat: false,
                                      working: chat.isRunning || chat.status == .working,
                                      unread: chat.unread, current: false)
        close(animated: true) { [weak screen, weak app] in
            guard let screen, let app else { return }
            SessionStrip.open(entry, from: screen, app: app)
        }
    }

    fileprivate func startNewChat() {
        guard let screen, let app else { return }
        Haptics.play(.selection)
        close(animated: true) { [weak screen, weak app] in
            guard let screen, let app else { return }
            let keepBot = !DeviceWord.isMac && (screen.session as? LiveChatSession)?.isBotChat == true
            guard let navigation = screen.navigationController, navigation.topViewController === screen,
                  app.openNewChat(like: screen.session, draft: "", replacing: screen, keepBot: keepBot) else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                (navigation.topViewController as? ChatViewController)?.focusComposer()
            }
        }
    }
}

// MARK: - Overlay & Drawer Panel

/// What one drawer row shows, worked out from the chat (or the bot) so the cell only lays it out.
private struct DrawerRowLook {
    enum Mark { case none, dot(UIColor) }
    var title: String
    var detail: String?
    var detailColor: UIColor
    var time: String?
    var pinned = false
    var mark: Mark = .none
    var emphasized = false
    var current = false
    var accessibilityValue: String?
}

private final class DrawerOverlayView: UIView, UITableViewDataSource, UITableViewDelegate, UIGestureRecognizerDelegate {
    private weak var screen: ChatViewController?
    private weak var app: AppModel?
    private weak var drawer: PhoneBotChatsDrawer?
    private let isRTL: Bool

    private let scrim = UIView()
    private let shadowHost = UIView()
    let panelView = UIView()
    private let leadingEdgeLine = UIView()
    private let header = UIView()
    private let headerDivider = UIView()
    private let headView = HeadView(side: 40)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let newChatButton = DrawerHitButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)

    private lazy var dismissPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        return pan
    }()

    private var groups: [BotChatGroup] = []
    private var totalOtherChats = 0
    private var lastProgress: CGFloat = 0
    private var lastBoundsSize: CGSize = .zero

    var drawerWidth: CGFloat {
        BotChatsDrawerRules.drawerWidth(containerWidth: bounds.width)
    }

    init(frame: CGRect, screen: ChatViewController, app: AppModel, drawer: PhoneBotChatsDrawer, isRTL: Bool) {
        self.screen = screen
        self.app = app
        self.drawer = drawer
        self.isRTL = isRTL
        super.init(frame: frame)
        accessibilityIdentifier = "bot-chats-drawer.overlay"
        accessibilityViewIsModal = true
        build()
        applyLook()
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        scrim.backgroundColor = .black
        scrim.alpha = 0
        scrim.accessibilityIdentifier = "bot-chats-drawer.scrim"
        scrim.isAccessibilityElement = true
        scrim.accessibilityLabel = "Close Chats Drawer"
        scrim.accessibilityTraits = .button
        scrim.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(scrimTapped)))
        addSubview(scrim)

        shadowHost.backgroundColor = .clear
        shadowHost.layer.shadowColor = UIColor.black.cgColor
        shadowHost.layer.shadowRadius = 24
        shadowHost.layer.shadowOffset = CGSize(width: isRTL ? 4 : -4, height: 0)
        shadowHost.layer.shadowOpacity = 0
        addSubview(shadowHost)

        panelView.clipsToBounds = true
        panelView.layer.cornerCurve = .continuous
        panelView.layer.maskedCorners = isRTL
            ? [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        panelView.accessibilityIdentifier = "bot-chats-drawer.panel"
        shadowHost.addSubview(panelView)

        leadingEdgeLine.isUserInteractionEnabled = false
        panelView.addSubview(leadingEdgeLine)

        // Header: the bot's face, its name and chat count, and a round New Chat button.
        headView.translatesAutoresizingMaskIntoConstraints = false
        headView.isAccessibilityElement = false
        titleLabel.font = HQFont.preferred(.title3).pagesWeight(.semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1
        titleLabel.accessibilityTraits = .header

        subtitleLabel.font = HQFont.preferred(.subheadline)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 1

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 1
        textStack.translatesAutoresizingMaskIntoConstraints = false

        var buttonConfig = UIButton.Configuration.tinted()
        buttonConfig.image = UIImage(systemName: "square.and.pencil",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        buttonConfig.cornerStyle = .capsule
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
        newChatButton.configuration = buttonConfig
        newChatButton.accessibilityLabel = "New Chat"
        newChatButton.accessibilityIdentifier = "bot-chats-drawer.new"
        newChatButton.addAction(UIAction { [weak self] _ in self?.drawer?.startNewChat() }, for: .touchUpInside)
        newChatButton.translatesAutoresizingMaskIntoConstraints = false
        newChatButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        header.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(headView)
        header.addSubview(textStack)
        header.addSubview(newChatButton)
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        headerDivider.alpha = 0
        header.addSubview(headerDivider)
        panelView.addSubview(header)

        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .none
        table.register(DrawerRowCell.self, forCellReuseIdentifier: DrawerRowCell.reuse)
        table.rowHeight = UITableView.automaticDimension
        table.estimatedRowHeight = 60
        table.sectionHeaderTopPadding = 0
        table.sectionHeaderHeight = UITableView.automaticDimension
        table.estimatedSectionHeaderHeight = 40
        table.sectionFooterHeight = UITableView.automaticDimension
        table.estimatedSectionFooterHeight = 0
        table.contentInset = UIEdgeInsets(top: 4, left: 0, bottom: 24, right: 0)
        table.accessibilityIdentifier = "bot-chats-drawer.list"
        table.translatesAutoresizingMaskIntoConstraints = false
        panelView.addSubview(table)
        panelView.bringSubviewToFront(leadingEdgeLine)   // keep the edge hairline above the opaque section headers

        let reserve = BotChatsDrawerRules.overscrollReserve
        // The reserve is always off-screen on the trailing side (right in LTR, left in RTL), and leading/trailing
        // anchors already flip with the layout direction.
        let contentLeading: CGFloat = 0
        let contentTrailing: CGFloat = -reserve

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: panelView.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: panelView.leadingAnchor, constant: contentLeading),
            header.trailingAnchor.constraint(equalTo: panelView.trailingAnchor, constant: contentTrailing),

            headView.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: DrawerRowCell.contentInset),
            headView.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),
            headView.widthAnchor.constraint(equalToConstant: 40),
            headView.heightAnchor.constraint(equalToConstant: 40),

            textStack.leadingAnchor.constraint(equalTo: headView.trailingAnchor, constant: 12),
            textStack.topAnchor.constraint(equalTo: header.topAnchor, constant: 14),
            textStack.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -14),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: newChatButton.leadingAnchor, constant: -12),
            textStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),

            newChatButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -DrawerRowCell.contentInset + 4),
            newChatButton.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),
            newChatButton.widthAnchor.constraint(equalToConstant: 40),
            newChatButton.heightAnchor.constraint(equalToConstant: 40),

            headerDivider.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            headerDivider.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            headerDivider.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            headerDivider.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale)),

            table.topAnchor.constraint(equalTo: header.bottomAnchor),
            table.leadingAnchor.constraint(equalTo: panelView.leadingAnchor, constant: contentLeading),
            table.trailingAnchor.constraint(equalTo: panelView.trailingAnchor, constant: contentTrailing),
            table.bottomAnchor.constraint(equalTo: panelView.bottomAnchor),
        ])

        addGestureRecognizer(dismissPan)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: DrawerOverlayView, _) in
            view.applyLook()
        }
    }

    func applyLook() {
        panelView.backgroundColor = HQPalette.plainPage
        panelView.layer.cornerRadius = HQShape.radius(28, .sheet)
        titleLabel.textColor = HQPalette.label
        subtitleLabel.textColor = HQPalette.label2
        leadingEdgeLine.backgroundColor = HQPalette.separator
        headerDivider.backgroundColor = HQPalette.separator
        if var cfg = newChatButton.configuration {
            cfg.baseForegroundColor = HQPalette.tint
            cfg.baseBackgroundColor = HQPalette.tint
            newChatButton.configuration = cfg
        }
        setProgress(lastProgress)
        table.reloadData()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrim.frame = bounds
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            positionPanel(progress: lastProgress)
        }
    }

    override func accessibilityPerformEscape() -> Bool {
        drawer?.close(animated: true)
        return true
    }

    func setProgress(_ progress: CGFloat) {
        lastProgress = progress
        let clamped = min(1, max(0, progress))
        let maxScrim: CGFloat = traitCollection.userInterfaceStyle == .dark ? 0.55 : 0.28
        scrim.alpha = clamped * maxScrim
        shadowHost.layer.shadowOpacity = Float(clamped * (traitCollection.userInterfaceStyle == .dark ? 0.5 : 0.18))
        positionPanel(progress: progress)
    }

    func currentVisualProgress() -> CGFloat {
        let width = max(1, drawerWidth)
        let currentX = shadowHost.layer.presentation()?.frame.minX ?? shadowHost.frame.minX
        if isRTL {
            let reserve = BotChatsDrawerRules.overscrollReserve
            return max(0, (currentX + width + reserve) / width)
        }
        return max(0, (bounds.width - currentX) / width)
    }

    private func positionPanel(progress: CGFloat) {
        let width = drawerWidth
        let reserve = BotChatsDrawerRules.overscrollReserve
        let panelTotalWidth = width + reserve
        let panelX: CGFloat
        if isRTL {
            panelX = -panelTotalWidth + progress * width
        } else {
            panelX = bounds.width - progress * width
        }
        shadowHost.frame = CGRect(x: panelX, y: 0, width: panelTotalWidth, height: bounds.height)
        panelView.frame = shadowHost.bounds
        let lineWidth = HQShape.pixel(traitCollection.displayScale)
        let lineX = isRTL ? (panelView.bounds.width - lineWidth) : 0
        leadingEdgeLine.frame = CGRect(x: lineX, y: 0, width: lineWidth, height: panelView.bounds.height)
    }

    func reload() {
        guard let screen, let app else { return }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        let bot = app.botStore?.bot(named: profile)
        let name = bot?.name ?? screen.session.title
        headView.configure(raw: screen.session.head, profile: profile, follows: false)
        titleLabel.text = name
        let chats = SessionStrip.phoneChats(app: app, model: screen.session)
        totalOtherChats = chats.count
        subtitleLabel.text = BotChatsDrawerRules.subtitle(otherChatCount: totalOtherChats)
        groups = SessionStripRules.groups(chats)
        table.reloadData()
    }

    @objc private func scrimTapped() {
        drawer?.close(animated: true)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        drawer?.handleDismissPan(pan)
    }

    // MARK: UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan else { return true }
        let velocity = dismissPan.velocity(in: self)
        // Allow horizontal drags (either closing right, or subtle left rubber-band), letting the table scroll vertically.
        return BotChatsDrawerRules.isHorizontalIntent(velocity: velocity, requireInward: false, isRTL: isRTL)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === dismissPan && otherGestureRecognizer === table.panGestureRecognizer
    }

    // MARK: Scroll edge

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // The header's hairline only shows once rows have slid under it.
        let scrolled = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        headerDivider.alpha = min(1, max(0, scrolled / 8))
    }

    // MARK: UITableViewDataSource / UITableViewDelegate

    private var onBotChat: Bool {
        (screen?.session as? LiveChatSession)?.isBotChat == true
    }

    private var currentSessionId: String? {
        guard !onBotChat, let live = screen?.session as? LiveChatSession else { return nil }
        return live.storedSessionId ?? live.resolvedStoredId
    }

    private var botName: String {
        guard let screen, let app else { return "Bot" }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        return app.botStore?.bot(named: profile)?.name ?? screen.session.title
    }

    private var currentBot: Bot? {
        guard let screen, let app else { return nil }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        return app.botStore?.bot(named: profile)
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        1 + groups.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 1 : groups[section - 1].chats.count
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section > 0 else { return nil }
        let title = groups[section - 1].title
        let container = UIView()
        container.backgroundColor = HQPalette.plainPage   // plain tables pin headers; cover the rows sliding under
        let label = UILabel()
        label.text = title
        label.font = HQFont.preferred(.footnote).pagesWeight(.semibold)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HQPalette.label2
        label.accessibilityTraits = .header
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: DrawerRowCell.contentInset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -DrawerRowCell.contentInset),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 18),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -4),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        section == 0 ? 0 : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 0, groups.isEmpty else { return nil }
        let container = UIView()
        let label = UILabel()
        label.text = "No other chats with \(botName) yet.\nStart one with the New Chat button."
        label.font = HQFont.preferred(.footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HQPalette.label2
        label.numberOfLines = 0
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 28),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -28),
            label.topAnchor.constraint(equalTo: container.topAnchor, constant: 28),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 0 && groups.isEmpty ? UITableView.automaticDimension : 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: DrawerRowCell.reuse, for: indexPath) as! DrawerRowCell
        if indexPath.section == 0 {
            let bot = currentBot
            let isCurrent = onBotChat
            let working = bot?.isWorking == true
            let unread = bot?.unread == true && !isCurrent
            var look = DrawerRowLook(title: "Bot Chat", detail: nil, detailColor: HQPalette.label2)
            look.current = isCurrent
            if working {
                look.detail = "Working…"
                look.detailColor = SessionStrip.workingColor
                look.mark = .dot(SessionStrip.workingColor)
                look.accessibilityValue = "Working"
            } else if unread {
                look.detail = "New reply"
                look.mark = .dot(SessionStrip.unreadColor)
                look.emphasized = true
                look.accessibilityValue = "Unread"
            } else {
                look.detail = "Main chat with \(botName)"
            }
            if isCurrent { look.accessibilityValue = [look.accessibilityValue, "Current"].compactMap { $0 }.joined(separator: ", ") }
            cell.configureBot(look)
            cell.accessibilityIdentifier = "bot-chats-drawer.bot"
        } else {
            let chat = groups[indexPath.section - 1].chats[indexPath.row]
            let isCurrent = chat.id == currentSessionId
            let needsInput = chat.status == .needsInput
            let working = !needsInput && (chat.isRunning || chat.status == .working)
            let unread = chat.unread && !isCurrent
            let time = ListTime.string(chat.lastActive)
            let preview = RosterPreview.cleanPreviewText(chat.preview)
            var look = DrawerRowLook(title: SessionRowView.title(chat),
                                     detail: preview.isEmpty ? nil : preview,
                                     detailColor: HQPalette.label2,
                                     time: time.isEmpty ? nil : time,
                                     pinned: chat.pinned)
            look.current = isCurrent
            if needsInput {
                look.detail = "Needs Your Input"
                look.detailColor = HQPalette.orange
                look.mark = .dot(HQPalette.orange)
                look.accessibilityValue = "Needs Your Input"
            } else if working {
                look.detail = chat.step ?? "Working…"
                look.detailColor = SessionStrip.workingColor
                look.mark = .dot(SessionStrip.workingColor)
                look.accessibilityValue = "Working"
            } else if unread {
                look.mark = .dot(SessionStrip.unreadColor)
                look.emphasized = true
                look.accessibilityValue = "Unread"
            }
            if isCurrent { look.accessibilityValue = [look.accessibilityValue, "Current"].compactMap { $0 }.joined(separator: ", ") }
            cell.configureChat(look)
            cell.accessibilityIdentifier = "bot-chats-drawer.chat.\(chat.id)"
        }
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if indexPath.section == 0 {
            drawer?.openBotChat()
        } else {
            let chat = groups[indexPath.section - 1].chats[indexPath.row]
            drawer?.openChat(chat)
        }
    }
}

// MARK: - Row cell

/// One drawer row: a rounded highlight that hugs the panel's edges, a leading mark (the bot's tile for Bot Chat, a
/// status dot for a chat), the title with its time across from it, and one line of detail underneath.
private final class DrawerRowCell: UITableViewCell {
    static let reuse = "DrawerRowCell"
    /// Inset of the rounded highlight from the panel's edges.
    static let pillInset: CGFloat = 10
    /// Where row content (and the section headers, and the header's face) starts.
    static let contentInset: CGFloat = 22

    private let pill = UIView()
    private let tile = UIView()
    private let tileGlyph = UIImageView()
    private let tileBadge = UIView()
    private let dotView = UIImageView()
    private let titleLabel = UILabel()
    private let timeLabel = UILabel()
    /// Title and time on one baseline; a hidden time takes no room, and at accessibility sizes the time drops below.
    private let titleRow = UIStackView()
    private let detailLabel = UILabel()
    private let textColumn = UIView()

    private var isCurrentRow = false
    private var tileWidth: NSLayoutConstraint!
    private var dotWidth: NSLayoutConstraint!
    private var markGap: NSLayoutConstraint!
    private var detailTop: NSLayoutConstraint!
    private var dotCenter: NSLayoutConstraint!

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        build()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (cell: DrawerRowCell, _) in
            cell.tileBadge.layer.borderColor = HQPalette.plainPage.resolvedColor(with: cell.traitCollection).cgColor
            cell.paintPill(pressed: cell.isHighlighted)
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (cell: DrawerRowCell, _) in
            cell.fitTitleRow()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func build() {
        pill.layer.cornerRadius = 14
        pill.layer.cornerCurve = .continuous
        pill.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(pill)

        tile.layer.cornerRadius = 20
        tile.layer.cornerCurve = .continuous
        tile.translatesAutoresizingMaskIntoConstraints = false
        tileGlyph.contentMode = .center
        tileGlyph.image = SessionStrip.robot(side: 20)
        tileGlyph.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(tileGlyph)
        tileBadge.layer.cornerRadius = 6
        tileBadge.layer.borderWidth = 2
        tileBadge.translatesAutoresizingMaskIntoConstraints = false
        tile.addSubview(tileBadge)
        contentView.addSubview(tile)

        dotView.contentMode = .center
        dotView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(dotView)

        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        timeLabel.font = HQFont.preferred(.footnote)
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleRow.addArrangedSubview(titleLabel)
        titleRow.addArrangedSubview(timeLabel)
        titleRow.spacing = 8
        titleRow.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = HQFont.preferred(.subheadline)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.numberOfLines = 1
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        textColumn.translatesAutoresizingMaskIntoConstraints = false
        textColumn.addSubview(titleRow)
        textColumn.addSubview(detailLabel)
        contentView.addSubview(textColumn)

        let inset = Self.contentInset
        tileWidth = tile.widthAnchor.constraint(equalToConstant: 40)
        dotWidth = dotView.widthAnchor.constraint(equalToConstant: 10)
        markGap = textColumn.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 8)
        detailTop = detailLabel.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 2)
        dotCenter = dotView.centerYAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor, constant: -5)

        NSLayoutConstraint.activate([
            pill.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: Self.pillInset),
            pill.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -Self.pillInset),
            pill.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            pill.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),

            tile.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            tile.centerYAnchor.constraint(equalTo: textColumn.centerYAnchor),
            tileWidth,
            tile.heightAnchor.constraint(equalTo: tile.widthAnchor),
            tileGlyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            tileGlyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            tileBadge.widthAnchor.constraint(equalToConstant: 12),
            tileBadge.heightAnchor.constraint(equalToConstant: 12),
            tileBadge.trailingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 1),
            tileBadge.topAnchor.constraint(equalTo: tile.topAnchor, constant: -1),

            dotView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: inset),
            dotWidth,
            dotCenter,

            markGap,
            textColumn.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -inset),
            textColumn.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            textColumn.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -11),

            titleRow.leadingAnchor.constraint(equalTo: textColumn.leadingAnchor),
            titleRow.trailingAnchor.constraint(equalTo: textColumn.trailingAnchor),
            titleRow.topAnchor.constraint(equalTo: textColumn.topAnchor),

            detailTop,
            detailLabel.leadingAnchor.constraint(equalTo: textColumn.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: textColumn.trailingAnchor),
            detailLabel.bottomAnchor.constraint(equalTo: textColumn.bottomAnchor),
        ])
    }

    /// The Bot Chat row: the bot's tile leads, with a corner badge while it works or has a reply not read.
    func configureBot(_ look: DrawerRowLook) {
        tile.isHidden = false
        tileWidth.constant = 40
        dotView.isHidden = true
        dotView.image = nil
        markGap.isActive = false
        markGap = textColumn.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 12)
        markGap.isActive = true
        if case .dot(let color) = look.mark {
            tileBadge.isHidden = false
            tileBadge.backgroundColor = color
        } else {
            tileBadge.isHidden = true
        }
        apply(look)
    }

    /// A chat's row: a status dot leads only when there is something to say (working, a reply not read, waiting on
    /// you); otherwise the slot stays empty so every title lines up.
    func configureChat(_ look: DrawerRowLook) {
        tile.isHidden = true
        tileBadge.isHidden = true
        dotView.isHidden = false
        if case .dot(let color) = look.mark {
            dotView.image = SessionStrip.dot(color, side: 8)
        } else {
            dotView.image = nil
        }
        markGap.isActive = false
        markGap = textColumn.leadingAnchor.constraint(equalTo: dotView.trailingAnchor, constant: 8)
        markGap.isActive = true
        apply(look)
    }

    private func apply(_ look: DrawerRowLook) {
        isCurrentRow = look.current
        let weight: UIFont.Weight = look.current || look.emphasized ? .semibold : .regular
        titleLabel.font = HQFont.preferred(.body).pagesWeight(weight)
        titleLabel.text = look.title
        titleLabel.textColor = HQPalette.label

        let timeColor = look.emphasized ? HQPalette.tint : HQPalette.label2
        timeLabel.attributedText = Self.timeText(look.time, pinned: look.pinned, color: timeColor,
                                                 font: HQFont.preferred(.footnote, compatibleWith: traitCollection))
        timeLabel.isHidden = timeLabel.attributedText == nil
        dotCenter.constant = -titleLabel.font.capHeight / 2
        fitTitleRow()

        detailLabel.text = look.detail
        detailLabel.textColor = look.detailColor
        detailLabel.isHidden = look.detail == nil
        detailTop.constant = look.detail == nil ? 0 : 2

        tile.backgroundColor = HQPalette.tint.withAlphaComponent(look.current ? 0.18 : 0.12)
        tileGlyph.tintColor = HQPalette.tint
        tileBadge.layer.borderColor = HQPalette.plainPage.resolvedColor(with: traitCollection).cgColor

        accessibilityValue = look.accessibilityValue
        accessibilityTraits = look.current ? [.button, .selected] : .button
        paintPill(pressed: isHighlighted)
    }

    /// The time, led by a small pin for a pinned chat; nil when there is neither.
    private static func timeText(_ time: String?, pinned: Bool, color: UIColor, font: UIFont) -> NSAttributedString? {
        guard time != nil || pinned else { return nil }
        let out = NSMutableAttributedString()
        if pinned, let pin = UIImage(systemName: "pin.fill",
                                     withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small)) {
            out.append(NSAttributedString(attachment: NSTextAttachment(image: pin.withTintColor(color, renderingMode: .alwaysOriginal))))
            if time != nil { out.append(NSAttributedString(string: " ")) }
        }
        if let time { out.append(NSAttributedString(string: time)) }
        out.addAttributes([.font: font, .foregroundColor: color], range: NSRange(location: 0, length: out.length))
        return out
    }

    /// Side by side normally; at accessibility text sizes the title gets the full width (two lines) and the time
    /// sits under it.
    fileprivate func fitTitleRow() {
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        titleRow.axis = large ? .vertical : .horizontal
        titleRow.alignment = large ? .leading : .firstBaseline
        titleRow.spacing = large ? 2 : 8
        titleLabel.numberOfLines = large ? 2 : 1
        if let font = titleLabel.font { dotCenter.constant = -font.capHeight / 2 }
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let paint = { self.paintPill(pressed: highlighted) }
        // motion-ok: a colour fade on release, no movement (allowed under Reduce Motion).
        if animated && !highlighted { UIView.animate(withDuration: 0.2, animations: paint) } else { paint() }
    }


    private func paintPill(pressed: Bool) {
        let dark = traitCollection.userInterfaceStyle == .dark
        if isCurrentRow {
            pill.backgroundColor = HQPalette.tint.withAlphaComponent(dark ? (pressed ? 0.30 : 0.22) : (pressed ? 0.16 : 0.10))
        } else {
            pill.backgroundColor = pressed ? HQPalette.cellPressed : .clear
        }
    }
}

/// A round button drawn at 40 pt that still takes a full 44 pt touch.
private final class DrawerHitButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}
#endif
