import UIKit

/// Pure geometry, physics, and row-decision rules for the iOS right-edge bot chats drawer.
nonisolated enum BotChatsDrawerRules {
    /// Width of the full-screen slide-over panel (fills the chat pane edge-to-edge).
    static func drawerWidth(containerWidth: CGFloat) -> CGFloat {
        containerWidth > 0 ? containerWidth : 393
    }

    /// Extra trailing width behind the panel so rubber-banding past open never exposes a gap on the trailing edge.
    static let overscrollReserve: CGFloat = 28

    /// Below the floating header, the strip over which rows fade back in as they scroll up and away.
    static let listFadeHeight: CGFloat = 14

    /// The full-screen panel's frame at `progress` (0 closed, 1 open, past 1 rubber-banding further in).
    static func cardFrame(progress: CGFloat, containerSize: CGSize, drawerWidth: CGFloat, isRTL: Bool) -> CGRect {
        let width = max(0, drawerWidth)
        let height = max(0, containerSize.height)
        let x = isRTL ? (-width + progress * width) : (containerSize.width - progress * width)
        return CGRect(x: x, y: 0, width: width, height: height)
    }

    /// The inverse of `cardFrame`: how far open a panel drawn at `cardFrame` is (used to catch a running animation).
    static func progress(cardFrame: CGRect, containerWidth: CGFloat, drawerWidth: CGFloat, isRTL: Bool) -> CGFloat {
        let width = max(1, drawerWidth)
        let raw = isRTL ? (cardFrame.minX + width) / width : (containerWidth - cardFrame.minX) / width
        return max(0, raw)
    }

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

    /// A swipe that opens something else (Side Question, Browser) commits once the finger has come this far in.
    static let actionCommitDistance: CGFloat = 64

    /// Live activity badge shown quietly on the right-edge tab when another chat of this bot wants attention.
    enum GrabberStatus: Equatable, Sendable {
        case none, unread, working, needsInput
    }

    /// Picks the highest-priority status across the bot's *other* chats (never the chat currently on screen).
    static func grabberStatus(chats: [SessionSummary], currentSessionId: String?, bot: Bot?, onBotChat: Bool) -> GrabberStatus {
        var working = false
        var unread = false
        if !onBotChat, let bot {
            if bot.isWorking { working = true }
            if bot.unread { unread = true }
        }
        for chat in chats {
            if !onBotChat, let currentSessionId, chat.id == currentSessionId { continue }
            if chat.status == .needsInput { return .needsInput }
            if chat.isRunning || chat.status == .working { working = true }
            else if chat.unread { unread = true }
        }
        if working { return .working }
        if unread { return .unread }
        return .none
    }

    /// Counts unread chats owned by this bot besides the chat currently on screen.
    static func grabberUnreadCount(chats: [SessionSummary], currentSessionId: String?, bot: Bot?, onBotChat: Bool) -> Int {
        var count = (!onBotChat && bot?.unread == true) ? 1 : 0
        for chat in chats {
            if !onBotChat, let currentSessionId, chat.id == currentSessionId { continue }
            if chat.unread { count += 1 }
        }
        return count
    }

    /// Compact badge label for the right-edge grabber (`nil` when nothing is unread).
    static func grabberBadgeText(unreadCount: Int) -> String? {
        guard unreadCount > 0 else { return nil }
        return unreadCount > 99 ? "99+" : "\(unreadCount)"
    }

    /// Header subtitle in Threads.
    static func threadsSubtitle(count: Int) -> String {
        switch count {
        case 0: "No threads yet"
        case 1: "1 thread"
        default: "\(count) threads"
        }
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

/// When the drawer taps the hand: once as soon as a pull begins from the edge (`pullStarted`), once as it locks
/// fully open (dragged to the end of travel, or let go and snapping open), and once, softer, when a drawer that
/// said "open" goes away. Open/close cues only fire when the announced state changes, so an abandoned pull stays
/// quiet on release, an interrupted animation never repeats a cue, and a drag back from open that snaps open again
/// stays quiet.
nonisolated struct BotChatsDrawerHaptics: Equatable {
    enum Cue: Equatable { case pullStarted, opened, closed }
    private(set) var announcedOpen = false

    mutating func beganPull() -> Cue {
        .pullStarted
    }

    mutating func dragged(to progress: CGFloat) -> Cue? {
        guard progress >= 1, !announcedOpen else { return nil }
        announcedOpen = true
        return .opened
    }

    mutating func settled(open: Bool) -> Cue? {
        guard open != announcedOpen else { return nil }
        announcedOpen = open
        return open ? .opened : .closed
    }
}

/// Right-edge interactive slide-over drawer showing the bot's main chat and every eligible chat the bot owns.
#if !targetEnvironment(macCatalyst)
@MainActor final class PhoneBotChatsDrawer: NSObject, UIGestureRecognizerDelegate {
    private weak var screen: ChatViewController?
    private weak var app: AppModel?
    private var edgePan: UIScreenEdgePanGestureRecognizer?
    private var grabber: DrawerEdgeGrabber?
    private var grabberTap: UITapGestureRecognizer?
    private var overlay: DrawerOverlayView?
    private var animator: UIViewPropertyAnimator?
    private var watches: [NSObjectProtocol] = []
    private var screenWatches: [NSObjectProtocol] = []
    private var transcriptScroll: NSKeyValueObservation?
    private var grabberReturn: DispatchWorkItem?

    /// Current drawer open fraction (`0` closed, `1` open, `>1` rubber-band).
    private(set) var progress: CGFloat = 0
    /// Whether the drawer is currently open (settled or dragging).
    var isPresented: Bool { overlay != nil }

    private var dragStartProgress: CGFloat = 0
    private var dragStartedOpen = false
    private var haptics = BotChatsDrawerHaptics()
    /// The page's back swipes, held while the card is out (its own right-drag closes it, and the full-width back
    /// swipe would otherwise pop the chat from under it), as `ModelPanel.holdSwipeBack`.
    private var heldSwipes: [(recognizer: UIGestureRecognizer, wasEnabled: Bool)] = []
    /// [keys-return] The keys were up when the drawer started out; they come back unless a pick leaves the chat.
    private var keysWereUp = false
    /// A pick is taking the user to another chat (or a new one): no keys back, no focus back to the grabber.
    private var navigatesAway = false
    /// A close is under way; its work (a pick's navigation) waits in `pendingAfterClose` so no interruption loses it.
    private var closing = false
    private var pendingAfterClose: [() -> Void] = []
    /// [swipe-left] A Side Question or Browser swipe in progress: crossed the commit distance yet.
    private var actionArmed = false

    /// What the swipe opens (Settings › Chat › Swipe Left in a Bot's Chat).
    private var mode: ChatSwipeLeft { ChatSwipeLeft.chosen }

    /// The card's modes slide a list over the chat; the others do one thing when the swipe commits.
    private static func slidesCard(_ mode: ChatSwipeLeft) -> Bool { mode == .chats || mode == .threads }

    /// Whether `mode` has anything to open on this chat.
    private func available(_ mode: ChatSwipeLeft) -> Bool {
        guard let screen else { return false }
        switch mode {
        case .chats: return true
        case .threads: return screen.threadsHost != nil
        case .browser: return screen.onToggleInAppBrowser != nil
        case .sideQuestion: return screen.session is LiveChatSession && !screen.composer.isHidden
        case .off: return false
        }
    }

    /// The tab and the swipe follow the setting (and what this chat can do).
    private func refreshMode() {
        let mode = mode
        grabber?.configure(for: mode)
        grabber?.setStepAside(!available(mode), for: .mode)
        edgePan?.isEnabled = available(mode)
        refreshGrabberStatus()
    }

    private func refreshGrabberStatus() {
        guard let grabber, let screen, let app else { return }
        guard mode == .chats, available(.chats) else {
            grabber.setStatus(.none, unreadCount: 0)
            return
        }
        let live = screen.session as? LiveChatSession
        let onBotChat = live?.isBotChat == true
        let currentId = onBotChat ? nil : (live?.storedSessionId ?? live?.resolvedStoredId)
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        let bot = app.botStore?.bot(named: profile)
        let chats = SessionStrip.phoneChats(app: app, model: screen.session)
        let status = BotChatsDrawerRules.grabberStatus(chats: chats, currentSessionId: currentId, bot: bot, onBotChat: onBotChat)
        let unreadCount = BotChatsDrawerRules.grabberUnreadCount(chats: chats, currentSessionId: currentId, bot: bot, onBotChat: onBotChat)
        grabber.setStatus(status, unreadCount: unreadCount)
    }

    private func play(_ cue: BotChatsDrawerHaptics.Cue?) {
        switch cue {
        case .pullStarted: Haptics.play(.selection)
        case .opened: Haptics.play(.light)
        case .closed: Haptics.play(.soft)
        case nil: break
        }
    }

    private init(screen: ChatViewController, app: AppModel) {
        self.screen = screen
        self.app = app
        super.init()
    }

    isolated deinit {
        watches.forEach { NotificationCenter.default.removeObserver($0) }
        screenWatches.forEach { NotificationCenter.default.removeObserver($0) }
        transcriptScroll?.invalidate()
        grabberReturn?.cancel()
        if let edgePan, let view = edgePan.view { view.removeGestureRecognizer(edgePan) }
        if let grabberTap, let view = grabberTap.view { view.removeGestureRecognizer(grabberTap) }
        for held in heldSwipes { held.recognizer.isEnabled = held.wasEnabled }
        grabber?.removeFromSuperview()
        animator?.stopAnimation(true)
        overlay?.removeFromSuperview()
        app?.setChatList(self, shown: false)
    }

    /// Installs the right-edge swipe recognizer onto `screen.view`.
    @discardableResult
    static func install(on screen: ChatViewController, app: AppModel) -> PhoneBotChatsDrawer {
        let drawer = PhoneBotChatsDrawer(screen: screen, app: app)
        drawer.attachEdgeGesture(to: screen)
        drawer.attachGrabber(to: screen)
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

    /// The tab on the trailing edge that says "something is here". It takes no touches itself (the transcript keeps
    /// its scrolling and long-presses under it); a plain tap in its strip opens the drawer, and VoiceOver, which
    /// can't edge-swipe, activates it. It sits between the bar and the composer, under the composer, steps aside
    /// while the keys are up or the transcript scrolls (the scroll indicator runs down the same edge), and the first
    /// few times a chat opens it nudges inward once to teach the swipe.
    private func attachGrabber(to screen: ChatViewController) {
        let grabber = DrawerEdgeGrabber(isRTL: isRTL) { [weak self] in self?.activate() }
        grabber.translatesAutoresizingMaskIntoConstraints = false
        screen.view.insertSubview(grabber, belowSubview: screen.composer)
        let centred = grabber.centerYAnchor.constraint(equalTo: screen.view.safeAreaLayoutGuide.centerYAnchor)
        centred.priority = .defaultHigh
        NSLayoutConstraint.activate([
            grabber.trailingAnchor.constraint(equalTo: screen.view.trailingAnchor),
            centred,
            grabber.bottomAnchor.constraint(lessThanOrEqualTo: screen.composer.topAnchor, constant: -8),
            grabber.topAnchor.constraint(greaterThanOrEqualTo: screen.view.safeAreaLayoutGuide.topAnchor, constant: 56),
            grabber.widthAnchor.constraint(equalToConstant: DrawerEdgeGrabber.touchWidth),
            grabber.heightAnchor.constraint(equalToConstant: DrawerEdgeGrabber.touchHeight),
        ])
        self.grabber = grabber

        let tap = UITapGestureRecognizer(target: self, action: #selector(grabberTapped))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        screen.view.addGestureRecognizer(tap)
        grabberTap = tap

        for name in [UIResponder.keyboardWillShowNotification, UIResponder.keyboardWillHideNotification] {
            screenWatches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                let keysUp = name == UIResponder.keyboardWillShowNotification
                MainActor.assumeIsolated { self?.grabber?.setStepAside(keysUp, for: .keys) }
            })
        }
        transcriptScroll = screen.tableView.observe(\.contentOffset, options: []) { [weak self] table, _ in
            MainActor.assumeIsolated {
                guard let self, table.isTracking || table.isDecelerating else { return }
                self.grabber?.setStepAside(true, for: .scroll)
                self.grabberReturn?.cancel()
                let back = DispatchWorkItem { [weak self] in self?.grabber?.setStepAside(false, for: .scroll) }
                self.grabberReturn = back
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: back)
            }
        }
        screenWatches.append(NotificationCenter.default.addObserver(forName: ChatSwipeLeft.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshMode() }
        })
        screenWatches.append(NotificationCenter.default.addObserver(forName: SessionStrip.listChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshGrabberStatus() }
        })
        screenWatches.append(NotificationCenter.default.addObserver(forName: HQAccessibility.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.grabber?.applyLook() }
        })
        refreshMode()
        if available(mode) { grabber.nudgeIfNew() }
    }

    @objc private func grabberTapped() {
        activate()
    }

    /// The tab (a tap, or VoiceOver) does what the swipe does.
    func activate() {
        refreshMode()
        guard available(mode) else { return }
        if Self.slidesCard(mode) { open() } else if canOpenFromEdge { perform(mode) }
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
              screen.menus?.modelPanelOpen != true,
              overlay == nil else { return false }
        return available(mode)
    }

    // MARK: Public controls

    func open(animated: Bool = true) {
        // A pick's close can't be turned back into an open (its navigation is already promised).
        guard screen != nil, pendingAfterClose.isEmpty else { return }
        if overlay == nil {
            guard canOpenFromEdge, Self.slidesCard(mode) else { return }
            putKeysDown()
        } else if progress >= 1 && !closing {
            return
        }
        closing = false
        let overlay = ensureOverlay()
        overlay.reload()
        play(haptics.settled(open: true))
        animate(to: 1, velocityX: 0, animated: animated)
    }

    /// `haptic` is off when the close is the side effect of picking a row (that tap already ticked). `completion`
    /// runs once the card has gone, whatever interrupts the close on the way.
    func close(animated: Bool = true, haptic: Bool = true, completion: (() -> Void)? = nil) {
        guard overlay != nil else { completion?(); return }
        if let completion { pendingAfterClose.append(completion) }
        guard !closing else { return }
        closing = true
        let cue = haptics.settled(open: false)
        if haptic { play(cue) }
        animate(to: 0, velocityX: 0, animated: animated)
    }

    /// The chat is going away under the drawer (a push, a pop): gone at once, no keys, no promised navigation.
    func dismissImmediately() {
        animator?.stopAnimation(true)
        animator = nil
        pendingAfterClose = []
        keysWereUp = false
        navigatesAway = true
        teardownOverlay()
    }

    /// [keys-return] Down for the drawer, remembering whether they were up. Not `stowKeys()`: the drawer isn't a
    /// presented controller, so the chat's owed-keys stamp would be left for the next sheet to spend wrongly.
    private func putKeysDown() {
        guard let screen, overlay == nil else { return }
        keysWereUp = screen.composer.textView.isFirstResponder
        screen.view.endEditing(true)
    }

    // MARK: Edge pan (open)

    @objc private func handleEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
        guard let hostView = hostView else { return }
        let sign = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
        if !Self.slidesCard(mode) || (overlay == nil && pan.state != .began && actionArmedPan) {
            handleActionPan(pan, in: hostView, sign: sign)
            return
        }
        switch pan.state {
        case .began:
            putKeysDown()
            play(haptics.beganPull())
            Haptics.prepare(.light)
            Haptics.prepare(.soft)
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
            play(haptics.dragged(to: progress))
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
            play(haptics.settled(open: shouldOpen))
            closing = !shouldOpen
            animate(to: shouldOpen ? 1 : 0, velocityX: velocityX, animated: true)
        default:
            break
        }
    }

    /// Set while an edge pan is driving a Side Question or Browser swipe (not the card).
    private var actionArmedPan = false

    /// [swipe-left] Side Question and Browser: the tab stretches in with the finger; past the commit distance one
    /// light tick says "let go to open", and letting go there opens it (a quick flick does too).
    private func handleActionPan(_ pan: UIScreenEdgePanGestureRecognizer, in hostView: UIView, sign: CGFloat) {
        let inward = max(0, pan.translation(in: hostView).x * sign)
        let commit = BotChatsDrawerRules.actionCommitDistance
        switch pan.state {
        case .began:
            actionArmedPan = true
            actionArmed = false
            play(.pullStarted)
            Haptics.prepare(.light)
            grabber?.setPull(min(1, inward / commit), armed: false)
        case .changed:
            let past = inward >= commit
            grabber?.setPull(min(1.2, inward / commit), armed: past)
            if past != actionArmed {
                actionArmed = past
                if past { Haptics.play(.light) }
            }
        case .ended:
            actionArmedPan = false
            let flick = pan.velocity(in: hostView).x * sign >= 600 && inward >= commit / 3
            grabber?.setPull(0, armed: false)
            if actionArmed || flick {
                if !actionArmed { Haptics.play(.light) }
                perform(mode)
            }
            actionArmed = false
        default:
            actionArmedPan = false
            actionArmed = false
            grabber?.setPull(0, armed: false)
        }
    }

    /// Side Question and Browser, as Hermes does them from the chat itself.
    private func perform(_ mode: ChatSwipeLeft) {
        guard let screen else { return }
        switch mode {
        case .sideQuestion:
            guard let live = screen.session as? LiveChatSession else { return }
            if live.client.account.isOpenClaw {
                // OpenClaw's own Side Chat sheet, as ⋯ › Side Chat opens it.
                let key = live.readSessionId ?? live.storedSessionId ?? live.runtimeSessionId ?? ""
                guard !key.isEmpty else { return }
                NotificationCenter.default.post(name: .hqOpenClawOpenSideChat, object: nil,
                                                userInfo: ["sessionKey": key, "title": live.title])
                return
            }
            // Hermes: `/btw` in the message bar with the keys up, the draft (if any) kept as the question.
            let draft = screen.composer.text
            if !draft.hasPrefix("/btw") {
                let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                screen.composer.text = words.isEmpty ? "/btw " : "/btw " + words
            }
            screen.focusComposer()
        case .browser:
            screen.onToggleInAppBrowser?()
            screen.refreshInAppBrowserButton()
        case .chats, .threads:
            open()
        case .off:
            break
        }
    }

    // MARK: Overlay pan (close / interrupt)

    fileprivate func handleDismissPan(_ pan: UIPanGestureRecognizer) {
        guard let overlay, let hostView else { return }
        let sign = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
        switch pan.state {
        case .began:
            Haptics.prepare(.soft)
            Haptics.prepare(.light)
            if let running = animator {
                running.stopAnimation(true)
                animator = nil
                progress = overlay.currentVisualProgress()
                applyProgress(progress)
            }
            closing = false
            dragStartProgress = progress
            dragStartedOpen = progress >= 0.5
        case .changed:
            let inward = pan.translation(in: hostView).x * sign
            applyProgress(BotChatsDrawerRules.progress(startProgress: dragStartProgress, inwardDistance: inward, drawerWidth: overlay.drawerWidth))
            play(haptics.dragged(to: progress))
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
            play(haptics.settled(open: shouldOpen))
            closing = !shouldOpen
            animate(to: shouldOpen ? 1 : 0, velocityX: velocityX, animated: true)
        default:
            break
        }
    }

    // MARK: UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === grabberTap { return canOpenFromEdge }
        guard gestureRecognizer === edgePan, let pan = gestureRecognizer as? UIPanGestureRecognizer,
              canOpenFromEdge, let view = pan.view else { return false }
        let velocity = pan.velocity(in: view)
        // If velocity is still near zero on initial edge touch, allow; otherwise enforce horizontal inward intent
        // so vertical scrolling near the right edge never accidentally pulls the drawer out.
        if hypot(velocity.x, velocity.y) < 12 { return true }
        return BotChatsDrawerRules.isHorizontalIntent(velocity: velocity, requireInward: true, isRTL: isRTL)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === grabberTap else { return true }
        // Only a touch in the grabber's strip, and only while it shows.
        guard let grabber, !grabber.isHidden, grabber.alpha > 0.5, grabber.isShowing else { return false }
        return grabber.hitStripContains(touch.location(in: grabber))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === grabberTap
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
        let view = DrawerOverlayView(frame: host.bounds, screen: screen, app: app, drawer: self, isRTL: isRTL,
                                     content: mode == .threads ? .threads : .chats)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.addSubview(view)
        view.layoutIfNeeded()
        view.setProgress(0)
        overlay = view
        navigatesAway = false
        holdSwipeBack(true)
        app.setChatList(self, shown: true)
        startObserving()
        return view
    }

    private func teardownOverlay() {
        let hadOverlay = overlay != nil
        stopObserving()
        overlay?.removeFromSuperview()
        overlay = nil
        progress = 0
        closing = false
        grabber?.setCardProgress(0)
        haptics = BotChatsDrawerHaptics()
        holdSwipeBack(false)
        app?.setChatList(self, shown: false)
        let after = pendingAfterClose
        pendingAfterClose = []
        pickCommitted = false
        let keysBack = keysWereUp && !navigatesAway
        let stayed = !navigatesAway
        keysWereUp = false
        after.forEach { $0() }
        guard hadOverlay else { return }
        if keysBack {
            screen?.focusComposer()
        } else if stayed, let grabber, grabber.isShowing {
            UIAccessibility.post(notification: .layoutChanged, argument: grabber)
        }
    }

    private func holdSwipeBack(_ hold: Bool) {
        guard hold else {
            for held in heldSwipes { held.recognizer.isEnabled = held.wasEnabled }
            heldSwipes = []
            return
        }
        guard heldSwipes.isEmpty, let navigation = screen?.navigationController else { return }
        for recognizer in [navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
            heldSwipes.append((recognizer, recognizer.isEnabled))
            recognizer.isEnabled = false
        }
    }

    private func startObserving() {
        guard watches.isEmpty else { return }
        for name in [SessionStrip.listChanged, Theme.didChange, HQAccessibility.didChange] {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.overlay?.reload()
                    if name != SessionStrip.listChanged { self?.overlay?.applyLook() }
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
        grabber?.setCardProgress(value)
    }

    /// Settled fully open, by whichever path: VoiceOver moves in, Esc can close it.
    private func didSettleOpen() {
        progress = 1
        UIAccessibility.post(notification: .screenChanged, argument: overlay?.panelView)
        overlay?.becomeFirstResponder()
    }

    private func animate(to target: CGFloat, velocityX: CGFloat, animated: Bool) {
        animator?.stopAnimation(true)
        animator = nil
        guard let overlay else {
            progress = 0
            return
        }
        let closing = target <= 0.001
        if !animated {
            applyProgress(target)
            if closing { teardownOverlay() } else { didSettleOpen() }
            return
        }
        if HQMotion.reduced {
            if closing {
                UIView.animate(withDuration: HQMotion.fade, animations: {
                    overlay.alpha = 0
                }, completion: { [weak self] _ in
                    self?.teardownOverlay()
                })
                return
            }
            // Fade in only a drawer that wasn't showing yet (a tap on the grabber); one already dragged partway
            // out just settles, rather than vanishing and fading back.
            let wasShowing = progress > 0.01 && overlay.alpha > 0.99
            applyProgress(1)
            if wasShowing { didSettleOpen(); return }
            overlay.alpha = 0
            // motion-ok: the Reduce Motion path itself, a cross-fade in place of the slide.
            UIView.animate(withDuration: HQMotion.fade, animations: {
                overlay.alpha = 1
            }, completion: { [weak self] _ in
                self?.didSettleOpen()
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
            guard position == .end else { return }
            if closing { self.teardownOverlay() } else { self.didSettleOpen() }
        }
        animator = anim
        anim.startAnimation()
    }

    /// A pick that leaves this chat: nothing more can be dragged, tapped or picked in the card while it goes. (Not
    /// by turning the card's touches off: done under the picking finger, that stalled the close animation for good.)
    private func commitPick() {
        navigatesAway = true
        pickCommitted = true
    }

    /// Set from a pick until the card is gone.
    fileprivate private(set) var pickCommitted = false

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
        commitPick()
        close(animated: true, haptic: false) { [weak screen, weak app] in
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
        commitPick()
        close(animated: true, haptic: false) { [weak screen, weak app] in
            guard let screen, let app else { return }
            SessionStrip.open(entry, from: screen, app: app)
        }
    }

    fileprivate func openThread(_ key: String) {
        guard let screen else { return }
        Haptics.play(.selection)
        commitPick()
        close(animated: true, haptic: false) { [weak screen] in
            screen?.openThread(key: key)
        }
    }

    fileprivate func startNewChat() {
        guard let screen, let app else { return }
        Haptics.play(.selection)
        commitPick()
        close(animated: true, haptic: false) { [weak screen, weak app] in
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
    /// Full-screen translucent frosted surface so the bot chat stays softly felt underneath.
    let panelView = DrawerPanelView()
    private let glass = UIVisualEffectView()
    private let veil = UIView()
    private let leadingEdgeLine = UIView()
    /// Floats over the top of the list; mirrors HQ's chat bar (`[✕]` · centered glass pill · `[✎]`).
    private let header = UIView()
    private var headerTopConstraint: NSLayoutConstraint?
    private let closeButton = SheetCloseButton(.close, action: nil)
    private let titlePill = UIVisualEffectView()
    private let headView = HeadView(side: 28)
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let newChatButton = DrawerHitButton(type: .system)
    /// Grouped so the section headers scroll away with their rows instead of pinning (pinned headers over a
    /// see-through card would need a backing, and the rows showed through the gap above them).
    private let table = UITableView(frame: .zero, style: .grouped)
    /// Holds the list still while it scrolls, so a fade mask can sit on it: rows dissolve completely before they
    /// reach the header's text (the system's soft edge alone left them readable behind it on glass).
    private let listClip = UIView()
    private let listFade = CAGradientLayer()

    private lazy var dismissPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        return pan
    }()

    /// What the card lists: the bot's chats, or this chat's threads.
    enum Content { case chats, threads }
    private let content: Content
    private var groups: [BotChatGroup] = []
    private var threads: [ChatThread] = []
    private var totalOtherChats = 0
    private var lastProgress: CGFloat = 0
    private var lastBoundsSize: CGSize = .zero

    var drawerWidth: CGFloat {
        BotChatsDrawerRules.drawerWidth(containerWidth: bounds.width)
    }

    init(frame: CGRect, screen: ChatViewController, app: AppModel, drawer: PhoneBotChatsDrawer, isRTL: Bool, content: Content) {
        self.screen = screen
        self.app = app
        self.drawer = drawer
        self.isRTL = isRTL
        self.content = content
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
        shadowHost.layer.shadowOffset = CGSize(width: isRTL ? 6 : -6, height: 0)
        shadowHost.layer.shadowOpacity = 0
        addSubview(shadowHost)

        panelView.clipsToBounds = true
        panelView.accessibilityIdentifier = "bot-chats-drawer.panel"
        panelView.onLayout = { [weak self] in self?.syncHeaderInsets() }
        shadowHost.addSubview(panelView)

        glass.frame = panelView.bounds
        glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        glass.isUserInteractionEnabled = false
        panelView.addSubview(glass)
        veil.frame = panelView.bounds
        veil.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        veil.isUserInteractionEnabled = false
        panelView.addSubview(veil)

        leadingEdgeLine.isUserInteractionEnabled = false
        panelView.addSubview(leadingEdgeLine)

        // Header: mirrors HQ's chat bar — native Liquid Glass ✕ disc on the left, centered 44 pt glass pill with the
        // bot face + count in the middle, and a matching 44 pt Liquid Glass New Chat disc on the right.
        closeButton.accessibilityIdentifier = "bot-chats-drawer.close"
        closeButton.addAction(UIAction { [weak self] _ in self?.drawer?.close(animated: true) }, for: .primaryActionTriggered)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        DesktopLayout.keepOwnLook(titlePill)
        titlePill.cornerConfiguration = .capsule()
        titlePill.minimumContentSizeCategory = SheetCloseDisc.smallest
        titlePill.maximumContentSizeCategory = SheetCloseDisc.largest
        titlePill.translatesAutoresizingMaskIntoConstraints = false

        headView.translatesAutoresizingMaskIntoConstraints = false
        headView.isAccessibilityElement = false
        titleLabel.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.accessibilityTraits = .header

        subtitleLabel.font = HQFont.preferred(.caption2)
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.numberOfLines = 1
        subtitleLabel.lineBreakMode = .byTruncatingTail

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = 0.5
        textStack.translatesAutoresizingMaskIntoConstraints = false
        titlePill.contentView.addSubview(headView)
        titlePill.contentView.addSubview(textStack)

        newChatButton.accessibilityLabel = "New Chat"
        newChatButton.accessibilityIdentifier = "bot-chats-drawer.new"
        newChatButton.minimumContentSizeCategory = SheetCloseDisc.smallest
        newChatButton.maximumContentSizeCategory = SheetCloseDisc.largest
        newChatButton.addAction(UIAction { [weak self] _ in self?.drawer?.startNewChat() }, for: .primaryActionTriggered)
        newChatButton.translatesAutoresizingMaskIntoConstraints = false
        newChatButton.setContentCompressionResistancePriority(.required, for: .horizontal)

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
        table.sectionFooterHeight = 0
        table.estimatedSectionFooterHeight = 60   // the empty-list note sizes itself; a 0 estimate collapsed it
        // A grouped table pads its top and bottom when these are nil.
        table.tableHeaderView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNormalMagnitude))
        table.tableFooterView = UIView(frame: CGRect(x: 0, y: 0, width: 0, height: CGFloat.leastNormalMagnitude))
        table.contentInsetAdjustmentBehavior = .never   // insets come from the floating header (`layoutSubviews`)
        table.topEdgeEffect.isHidden = true      // `listFade` does this job, fully, on glass
        table.bottomEdgeEffect.isHidden = true
        table.accessibilityIdentifier = "bot-chats-drawer.list"
        table.translatesAutoresizingMaskIntoConstraints = false
        listClip.translatesAutoresizingMaskIntoConstraints = false
        listClip.layer.mask = listFade
        listClip.addSubview(table)
        panelView.addSubview(listClip)

        header.translatesAutoresizingMaskIntoConstraints = false
        header.backgroundColor = .clear
        header.addSubview(closeButton)
        header.addSubview(titlePill)
        header.addSubview(newChatButton)
        panelView.addSubview(header)

        let reserve = BotChatsDrawerRules.overscrollReserve
        let contentLeading: CGFloat = isRTL ? reserve : 0
        let contentTrailing: CGFloat = isRTL ? 0 : -reserve
        let topConstraint = titlePill.topAnchor.constraint(equalTo: header.topAnchor, constant: safeAreaInsets.top + 6)
        headerTopConstraint = topConstraint
        let pillCenterX = titlePill.centerXAnchor.constraint(equalTo: header.centerXAnchor)
        pillCenterX.priority = .defaultHigh

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: panelView.topAnchor),
            header.leadingAnchor.constraint(equalTo: panelView.leadingAnchor, constant: contentLeading),
            header.trailingAnchor.constraint(equalTo: panelView.trailingAnchor, constant: contentTrailing),

            closeButton.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: SheetCloseDisc.inset),
            closeButton.centerYAnchor.constraint(equalTo: titlePill.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: SheetCloseDisc.side),
            closeButton.heightAnchor.constraint(equalToConstant: SheetCloseDisc.side),

            topConstraint,
            pillCenterX,
            titlePill.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 10),
            titlePill.trailingAnchor.constraint(lessThanOrEqualTo: newChatButton.leadingAnchor, constant: -10),
            titlePill.heightAnchor.constraint(greaterThanOrEqualToConstant: SheetCloseDisc.side),
            titlePill.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -10),

            headView.leadingAnchor.constraint(equalTo: titlePill.contentView.leadingAnchor, constant: 10),
            headView.centerYAnchor.constraint(equalTo: titlePill.contentView.centerYAnchor),
            headView.widthAnchor.constraint(equalToConstant: 28),
            headView.heightAnchor.constraint(equalToConstant: 28),

            textStack.leadingAnchor.constraint(equalTo: headView.trailingAnchor, constant: 8),
            textStack.trailingAnchor.constraint(equalTo: titlePill.contentView.trailingAnchor, constant: -16),
            textStack.centerYAnchor.constraint(equalTo: titlePill.contentView.centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: titlePill.contentView.topAnchor, constant: 5),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: titlePill.contentView.bottomAnchor, constant: -5),

            newChatButton.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -SheetCloseDisc.inset),
            newChatButton.centerYAnchor.constraint(equalTo: titlePill.centerYAnchor),
            newChatButton.widthAnchor.constraint(equalToConstant: SheetCloseDisc.side),
            newChatButton.heightAnchor.constraint(equalToConstant: SheetCloseDisc.side),

            listClip.topAnchor.constraint(equalTo: panelView.topAnchor),
            listClip.leadingAnchor.constraint(equalTo: panelView.leadingAnchor, constant: contentLeading),
            listClip.trailingAnchor.constraint(equalTo: panelView.trailingAnchor, constant: contentTrailing),
            listClip.bottomAnchor.constraint(equalTo: panelView.bottomAnchor),
            table.topAnchor.constraint(equalTo: listClip.topAnchor),
            table.leadingAnchor.constraint(equalTo: listClip.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: listClip.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: listClip.bottomAnchor),
        ])

        addGestureRecognizer(dismissPan)
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: DrawerOverlayView, _) in
            view.applyLook()
        }
    }

    /// Glass unless Reduce Transparency asks for solid surfaces.
    private var seeThrough: Bool { !HQAccessibility.reduceTransparency }

    func applyLook() {
        let dark = traitCollection.userInterfaceStyle == .dark
        if seeThrough {
            // Soft frosted translucency so the bot chat stays gently visible underneath while keeping rows crisp.
            glass.effect = UIBlurEffect(style: .systemThinMaterial)
            glass.isHidden = false
            panelView.backgroundColor = .clear
            veil.backgroundColor = HQPalette.plainPage.withAlphaComponent(dark ? 0.34 : 0.42)
        } else {
            glass.effect = nil
            glass.isHidden = true
            panelView.backgroundColor = HQPalette.plainPage
            veil.backgroundColor = .clear
        }
        leadingEdgeLine.backgroundColor = HQPalette.separator
        titleLabel.textColor = HQPalette.label
        subtitleLabel.textColor = HQPalette.label2
        closeButton.restyle()

        let glassHeader = !Theme.isDesktop && !Theme.solidChrome && seeThrough
        titlePill.clipsToBounds = !glassHeader
        if glassHeader {
            if !(titlePill.effect is UIGlassEffect) { titlePill.effect = UIGlassEffect(style: .regular) }
            titlePill.backgroundColor = .clear
            titlePill.layer.borderWidth = 0
        } else {
            titlePill.effect = nil
            titlePill.backgroundColor = Theme.isDesktop ? .clear : HQPalette.barSurface
            titlePill.layer.borderWidth = Theme.isDesktop ? 0 : HQShape.pixel(traitCollection.displayScale)
            titlePill.layer.borderColor = HQPalette.stroke.resolvedColor(with: traitCollection).cgColor
        }

        var composeConfig: UIButton.Configuration = Theme.isDesktop ? .plain() : .hqGlass()
        composeConfig.image = UIImage(systemName: "square.and.pencil", withConfiguration: SheetCloseDisc.symbol)
        composeConfig.baseForegroundColor = HQPalette.tint
        composeConfig.cornerStyle = .capsule
        composeConfig.contentInsets = .zero
        if Theme.isDesktop { composeConfig.background.backgroundColor = .clear }
        newChatButton.configuration = composeConfig
        setProgress(lastProgress)
        table.reloadData()
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        syncHeaderTop()
        setNeedsLayout()
    }

    private func syncHeaderTop() {
        let safeTop = max(safeAreaInsets.top, window?.safeAreaInsets.top ?? 0)
        let target = safeTop + 6
        if headerTopConstraint?.constant != target {
            headerTopConstraint?.constant = target
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrim.frame = bounds
        syncHeaderTop()
        if bounds.size != lastBoundsSize {
            lastBoundsSize = bounds.size
            positionPanel(progress: lastProgress)
        }
        panelView.layoutIfNeeded()
        syncHeaderInsets()
    }

    private func syncHeaderInsets() {
        // The list starts cleanly under the floating header and ends above the home indicator, scrolling behind both.
        let headerBottom = header.frame.maxY
        guard headerBottom > 0 else { return }
        let safeBottom = max(safeAreaInsets.bottom, window?.safeAreaInsets.bottom ?? 0)
        let top = headerBottom + BotChatsDrawerRules.listFadeHeight
        let bottom = safeBottom + 16
        if table.contentInset.top != top || table.contentInset.bottom != bottom {
            let atTop = table.contentOffset.y <= -table.contentInset.top + 0.5
            table.contentInset = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
            table.verticalScrollIndicatorInsets = UIEdgeInsets(top: top, left: 0, bottom: safeBottom, right: 0)
            if atTop { table.contentOffset.y = -top }
        }
        updateListFade(headerBottom: headerBottom, bottomInset: safeBottom)
    }

    /// Clear behind the whole header, fading in over the strip just below it (where the list rests, so the first row
    /// is never dimmed); a short fade at the foot.
    private func updateListFade(headerBottom: CGFloat, bottomInset: CGFloat) {
        let height = max(1, listClip.bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        listFade.frame = listClip.bounds
        let clearEnd = max(0, headerBottom) / height
        let solidStart = max(clearEnd, headerBottom + BotChatsDrawerRules.listFadeHeight) / height
        let footFade = max(solidStart, height - bottomInset - 20) / height
        // Eased: a third of the way in by 10 pt, so a row going under dissolves rather than wipes.
        let easeMid = min(solidStart, max(clearEnd, headerBottom + 10) / height)
        listFade.colors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.35).cgColor,   // scale-ok: a mask stop, not a colour
                           UIColor.black.cgColor, UIColor.black.cgColor, UIColor.black.withAlphaComponent(0.15).cgColor]   // scale-ok: a mask stop
        listFade.locations = [0, NSNumber(value: Double(clearEnd)), NSNumber(value: Double(easeMid)),
                              NSNumber(value: Double(solidStart)), NSNumber(value: Double(footFade)), 1]
        CATransaction.commit()
    }

    override func accessibilityPerformEscape() -> Bool {
        drawer?.close(animated: true)
        return true
    }

    // A hardware keyboard's Esc closes it (iPad, or a phone with a keyboard).
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(title: "Close", action: #selector(escapePressed), input: UIKeyCommand.inputEscape)
        escape.wantsPriorityOverSystemBehavior = true
        return [escape]
    }

    @objc private func escapePressed() {
        drawer?.close(animated: true)
    }

    func setProgress(_ progress: CGFloat) {
        lastProgress = progress
        let clamped = min(1, max(0, progress))
        let dark = traitCollection.userInterfaceStyle == .dark
        // Light dim while sliding across; fades seamlessly with progress.
        let maxScrim: CGFloat = seeThrough ? (dark ? 0.28 : 0.12) : (dark ? 0.48 : 0.24)
        scrim.alpha = clamped * maxScrim
        // Edge shadow and hairline show while gliding across the chat, then melt away cleanly once full-screen.
        let edgeFactor = min(1, max(0, sin(clamped * .pi)))
        shadowHost.layer.shadowOpacity = Float(edgeFactor * (dark ? 0.38 : 0.16))
        leadingEdgeLine.alpha = edgeFactor
        positionPanel(progress: progress)
    }

    func currentVisualProgress() -> CGFloat {
        let width = max(1, drawerWidth)
        let frame = shadowHost.layer.presentation()?.frame ?? shadowHost.frame
        let logicalMinX = isRTL ? frame.minX + BotChatsDrawerRules.overscrollReserve : frame.minX
        let logical = CGRect(x: logicalMinX, y: frame.minY, width: width, height: frame.height)
        return BotChatsDrawerRules.progress(cardFrame: logical, containerWidth: bounds.width, drawerWidth: width, isRTL: isRTL)
    }

    private func positionPanel(progress: CGFloat) {
        let logical = BotChatsDrawerRules.cardFrame(progress: progress, containerSize: bounds.size,
                                                    drawerWidth: drawerWidth, isRTL: isRTL)
        let reserve = BotChatsDrawerRules.overscrollReserve
        let hostX = isRTL ? logical.minX - reserve : logical.minX
        shadowHost.frame = CGRect(x: hostX, y: logical.minY, width: logical.width + reserve, height: logical.height)
        panelView.frame = shadowHost.bounds
        let lineWidth = HQShape.pixel(traitCollection.displayScale)
        let lineX = isRTL ? (panelView.bounds.width - lineWidth) : 0
        leadingEdgeLine.frame = CGRect(x: lineX, y: 0, width: lineWidth, height: panelView.bounds.height)
        shadowHost.layer.shadowPath = UIBezierPath(rect: shadowHost.bounds).cgPath
    }

    func reload() {
        guard let screen, let app else { return }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        let bot = app.botStore?.bot(named: profile)
        let name = bot?.name ?? screen.session.title
        headView.configure(raw: screen.session.head, profile: profile, follows: false)
        if content == .threads {
            // Newest first, by their last word.
            threads = (screen.threadsHost?.threads() ?? []).sorted {
                ($0.messages.last?.timestamp ?? $0.startedAt) > ($1.messages.last?.timestamp ?? $1.startedAt)
            }
            titleLabel.text = "Threads"
            subtitleLabel.text = BotChatsDrawerRules.threadsSubtitle(count: threads.count)
            newChatButton.isHidden = true
            table.reloadData()
            return
        }
        titleLabel.text = name
        let chats = SessionStrip.phoneChats(app: app, model: screen.session)
        totalOtherChats = chats.count
        subtitleLabel.text = BotChatsDrawerRules.subtitle(otherChatCount: totalOtherChats)
        let next = SessionStripRules.groups(chats)
        // Never reshuffle rows under a finger: a change that lands mid-scroll or mid-tap waits for it to end.
        if table.isTracking || table.isDragging || table.isDecelerating || table.indexPathsForSelectedRows?.isEmpty == false {
            pendingGroups = next
            return
        }
        pendingGroups = nil
        groups = next
        table.reloadData()
    }

    private var pendingGroups: [BotChatGroup]?

    private func flushPendingReload() {
        guard let next = pendingGroups, !table.isTracking, !table.isDragging, !table.isDecelerating else { return }
        pendingGroups = nil
        groups = next
        table.reloadData()
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { flushPendingReload() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { flushPendingReload() }
    }

    @objc private func scrimTapped() {
        guard drawer?.pickCommitted != true else { return }
        drawer?.close(animated: true)
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        drawer?.handleDismissPan(pan)
    }

    // MARK: UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan else { return true }
        guard drawer?.pickCommitted != true else { return false }
        let velocity = dismissPan.velocity(in: self)
        // Allow horizontal drags (either closing right, or subtle left rubber-band), letting the table scroll vertically.
        return BotChatsDrawerRules.isHorizontalIntent(velocity: velocity, requireInward: false, isRTL: isRTL)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === dismissPan && otherGestureRecognizer === table.panGestureRecognizer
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
        content == .threads ? 1 : 1 + groups.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if content == .threads { return threads.count }
        return section == 0 ? 1 : groups[section - 1].chats.count
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard section > 0, content == .chats else { return nil }
        let title = groups[section - 1].title
        let container = UIView()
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
        section == 0 ? .leastNormalMagnitude : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 0, content == .threads ? threads.isEmpty : groups.isEmpty else { return nil }
        let container = UIView()
        let label = UILabel()
        label.text = content == .threads
            ? "No threads in this chat yet.\nHold a message and choose Reply in Thread."
            : "No other chats with \(botName) yet.\nStart one with the New Chat button."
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
        section == 0 && (content == .threads ? threads.isEmpty : groups.isEmpty) ? UITableView.automaticDimension : .leastNormalMagnitude
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: DrawerRowCell.reuse, for: indexPath) as! DrawerRowCell
        if content == .threads {
            let thread = threads[indexPath.row]
            let last = thread.spoken.last
            let time = ListTime.string(last?.timestamp ?? thread.startedAt)
            let preview = RosterPreview.cleanPreviewText(last?.plainText)
            var look = DrawerRowLook(title: thread.title ?? "Thread", detail: preview.isEmpty ? nil : preview,
                                     detailColor: HQPalette.label2, time: time.isEmpty ? nil : time)
            if let problem = thread.problem {
                look.detail = problem
                look.detailColor = HQPalette.orange
                look.mark = .dot(HQPalette.orange)
                look.accessibilityValue = "Didn't Start"
            } else if thread.running {
                look.detail = "Working…"
                look.detailColor = SessionStrip.workingColor
                look.mark = .dot(SessionStrip.workingColor)
                look.accessibilityValue = "Working"
            }
            cell.configureChat(look)
            cell.accessibilityIdentifier = "bot-chats-drawer.thread.\(thread.id)"
            return cell
        }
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
        guard drawer?.pickCommitted != true else { return }
        if content == .threads {
            drawer?.openThread(threads[indexPath.row].id)
            return
        }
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
/// `panelView` subclass that notifies the overlay whenever Auto Layout repositions the header.
private final class DrawerPanelView: UIView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

private final class DrawerHitButton: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(point)
    }
}

/// The resting hint on the chat's trailing edge: a sculpted Liquid Glass ear tucked flush into the bezel inside
/// the transcript's 16 pt side gutter, with a quiet inward chevron and an optional live status dot when another
/// chat of this bot needs input, is working, or has unread replies. It takes no touches itself (`PhoneBotChatsDrawer`
/// owns a tap on its trailing strip, leaving transcript touches untouched) and is a button to VoiceOver.
private final class DrawerEdgeGrabber: UIView {
    /// Width of the clipping host (gives room for pull/nudge travel inward while clipping cleanly at the screen edge).
    static let touchWidth: CGFloat = 44
    /// Trailing edge strip that responds to a direct tap on the tab.
    static let tapStripWidth: CGFloat = 26
    static let touchHeight: CGFloat = 88

    private static let visibleDepth: CGFloat = 15
    private static let tabWidth: CGFloat = visibleDepth * 2
    private static let tabHeight: CGFloat = 52

    /// How many chat opens still get the teaching nudge (per install).
    private static let nudgesKey = "hqn.botChatsDrawer.nudgesLeft"
    private static var nudgedThisLaunch = false

    enum Aside: Hashable { case keys, scroll, mode }

    private let tab = UIView()
    private let glass = UIVisualEffectView()
    private let solidBack = UIView()
    private let contentStack = UIStackView()
    private let statusDot = UIView()
    private let chevron = UIImageView()
    private let unreadBadge = UIView()
    private let unreadBadgeGlass = UIVisualEffectView()
    private let unreadLabel = UILabel()

    private let isRTL: Bool
    private let onActivate: () -> Void
    private var asides: Set<Aside> = []
    private var status: BotChatsDrawerRules.GrabberStatus = .none
    private var unreadCount = 0
    private var armed = false

    /// Showing, as opposed to stepped aside for the keys or a scroll.
    var isShowing: Bool { asides.isEmpty }

    init(isRTL: Bool, onActivate: @escaping () -> Void) {
        self.isRTL = isRTL
        self.onActivate = onActivate
        super.init(frame: .zero)
        clipsToBounds = true

        tab.isUserInteractionEnabled = false
        tab.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tab)

        DesktopLayout.keepOwnLook(glass)
        glass.isUserInteractionEnabled = false
        glass.cornerConfiguration = .capsule()
        glass.translatesAutoresizingMaskIntoConstraints = false
        tab.addSubview(glass)

        solidBack.isUserInteractionEnabled = false
        solidBack.layer.cornerCurve = .continuous
        solidBack.layer.cornerRadius = Self.visibleDepth
        solidBack.layer.borderWidth = 0.5
        solidBack.layer.shadowColor = UIColor.black.cgColor
        solidBack.layer.shadowRadius = 6
        solidBack.layer.shadowOffset = CGSize(width: isRTL ? 2 : -2, height: 2)
        solidBack.layer.shadowOpacity = 0.08
        solidBack.translatesAutoresizingMaskIntoConstraints = false
        tab.addSubview(solidBack)

        statusDot.isUserInteractionEnabled = false
        statusDot.layer.cornerRadius = 2.5   // scale-ok: half the 5pt status dot
        statusDot.isHidden = true
        statusDot.translatesAutoresizingMaskIntoConstraints = false

        let symbolName = isRTL ? "chevron.compact.right" : "chevron.compact.left"
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        chevron.image = UIImage(systemName: symbolName, withConfiguration: symbolConfig)
        chevron.contentMode = .center
        chevron.isUserInteractionEnabled = false
        chevron.translatesAutoresizingMaskIntoConstraints = false

        contentStack.axis = .vertical
        contentStack.alignment = .center
        contentStack.spacing = 3
        contentStack.isUserInteractionEnabled = false
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(statusDot)
        contentStack.addArrangedSubview(chevron)
        tab.addSubview(contentStack)

        unreadBadge.isUserInteractionEnabled = false
        unreadBadge.layer.shadowColor = UIColor.black.cgColor
        unreadBadge.layer.shadowRadius = 3
        unreadBadge.layer.shadowOffset = CGSize(width: 0, height: 1)
        unreadBadge.isHidden = true
        unreadBadge.accessibilityIdentifier = "bot-chats-drawer.grabber.badge"
        unreadBadge.translatesAutoresizingMaskIntoConstraints = false

        DesktopLayout.keepOwnLook(unreadBadgeGlass)
        unreadBadgeGlass.isUserInteractionEnabled = false
        unreadBadgeGlass.clipsToBounds = true
        unreadBadgeGlass.layer.cornerCurve = .continuous
        unreadBadgeGlass.layer.cornerRadius = 8   // scale-ok: half the 16pt subtle corner badge
        unreadBadgeGlass.layer.borderWidth = 0.5
        unreadBadgeGlass.translatesAutoresizingMaskIntoConstraints = false
        unreadBadge.addSubview(unreadBadgeGlass)

        unreadLabel.font = HQFont.monoDigit(ofSize: 10, weight: .semibold)
        unreadLabel.textAlignment = .center
        unreadLabel.isUserInteractionEnabled = false
        unreadLabel.translatesAutoresizingMaskIntoConstraints = false
        unreadBadgeGlass.contentView.addSubview(unreadLabel)
        tab.addSubview(unreadBadge)

        NSLayoutConstraint.activate([
            // Half the 30 pt capsule sits past the trailing bezel so only the smooth 15 pt curved lip shows.
            tab.trailingAnchor.constraint(equalTo: trailingAnchor, constant: Self.visibleDepth),
            tab.centerYAnchor.constraint(equalTo: centerYAnchor),
            tab.widthAnchor.constraint(equalToConstant: Self.tabWidth),
            tab.heightAnchor.constraint(equalToConstant: Self.tabHeight),

            glass.topAnchor.constraint(equalTo: tab.topAnchor),
            glass.bottomAnchor.constraint(equalTo: tab.bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: tab.leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: tab.trailingAnchor),

            solidBack.topAnchor.constraint(equalTo: tab.topAnchor),
            solidBack.bottomAnchor.constraint(equalTo: tab.bottomAnchor),
            solidBack.leadingAnchor.constraint(equalTo: tab.leadingAnchor),
            solidBack.trailingAnchor.constraint(equalTo: tab.trailingAnchor),

            statusDot.widthAnchor.constraint(equalToConstant: 5),
            statusDot.heightAnchor.constraint(equalToConstant: 5),

            // Centred cleanly in the visible 15 pt inner lip.
            contentStack.leadingAnchor.constraint(equalTo: tab.leadingAnchor, constant: 1),
            contentStack.widthAnchor.constraint(equalToConstant: Self.visibleDepth - 1),
            contentStack.centerYAnchor.constraint(equalTo: tab.centerYAnchor),

            // Subtle corner count badge nestled lightly on the upper-leading curve of the slim ear.
            unreadBadge.trailingAnchor.constraint(equalTo: tab.leadingAnchor, constant: 10),
            unreadBadge.bottomAnchor.constraint(equalTo: tab.topAnchor, constant: 11),
            unreadBadge.heightAnchor.constraint(equalToConstant: 16),
            unreadBadge.widthAnchor.constraint(greaterThanOrEqualToConstant: 16),

            unreadBadgeGlass.topAnchor.constraint(equalTo: unreadBadge.topAnchor),
            unreadBadgeGlass.bottomAnchor.constraint(equalTo: unreadBadge.bottomAnchor),
            unreadBadgeGlass.leadingAnchor.constraint(equalTo: unreadBadge.leadingAnchor),
            unreadBadgeGlass.trailingAnchor.constraint(equalTo: unreadBadge.trailingAnchor),

            unreadLabel.leadingAnchor.constraint(equalTo: unreadBadgeGlass.contentView.leadingAnchor, constant: 4),
            unreadLabel.trailingAnchor.constraint(equalTo: unreadBadgeGlass.contentView.trailingAnchor, constant: -4),
            unreadLabel.centerYAnchor.constraint(equalTo: unreadBadgeGlass.contentView.centerYAnchor),
        ])

        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "Chats"
        accessibilityHint = "Shows this bot's other chats."
        accessibilityIdentifier = "bot-chats-drawer.grabber"
        applyLook()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: DrawerEdgeGrabber, _) in
            view.applyLook()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var usesGlass: Bool {
        !Theme.isDesktop && !Theme.solidChrome && !HQAccessibility.reduceTransparency
    }

    func applyLook() {
        let dark = traitCollection.userInterfaceStyle == .dark
        if usesGlass {
            if !(glass.effect is UIGlassEffect) { glass.effect = UIGlassEffect(style: .regular) }
            glass.isHidden = false
            solidBack.isHidden = true
        } else {
            if glass.effect != nil { glass.effect = nil }
            glass.isHidden = true
            solidBack.isHidden = false
            solidBack.backgroundColor = HQPalette.barSurface.withAlphaComponent(dark ? 0.92 : 0.96)
            solidBack.layer.borderColor = HQPalette.stroke.resolvedColor(with: traitCollection).cgColor
        }
        applyChevronAndDotLook()
    }

    private func applyChevronAndDotLook() {
        let dark = traitCollection.userInterfaceStyle == .dark
        chevron.tintColor = armed
            ? HQPalette.tint
            : HQPalette.label2.withAlphaComponent(dark ? 0.85 : 0.78)
        if let badgeText = BotChatsDrawerRules.grabberBadgeText(unreadCount: unreadCount) {
            unreadLabel.text = badgeText
            unreadLabel.textColor = status == .needsInput
                ? HQPalette.orange
                : HQPalette.label.withAlphaComponent(dark ? 0.92 : 0.80)
            if usesGlass {
                if !(unreadBadgeGlass.effect is UIBlurEffect) {
                    unreadBadgeGlass.effect = UIBlurEffect(style: .systemChromeMaterial)
                }
                unreadBadgeGlass.contentView.backgroundColor = dark
                    ? UIColor.white.withAlphaComponent(0.08)
                    : UIColor.black.withAlphaComponent(0.04)
                unreadBadgeGlass.layer.borderColor = (dark
                    ? UIColor.white.withAlphaComponent(0.18)
                    : UIColor.black.withAlphaComponent(0.10)).cgColor
            } else {
                if unreadBadgeGlass.effect != nil { unreadBadgeGlass.effect = nil }
                unreadBadgeGlass.contentView.backgroundColor = HQPalette.barSurface.withAlphaComponent(dark ? 0.92 : 1)
                unreadBadgeGlass.layer.borderColor = HQPalette.stroke.resolvedColor(with: traitCollection).cgColor
            }
            unreadBadge.layer.shadowOpacity = dark ? 0.24 : 0.10
            unreadBadge.isHidden = false
            // Don't double up a dot and a badge on the same slim ear.
            statusDot.isHidden = true
        } else {
            unreadBadge.isHidden = true
            switch status {
            case .none:
                statusDot.isHidden = true
            case .needsInput:
                statusDot.isHidden = false
                statusDot.backgroundColor = HQPalette.orange
            case .working:
                statusDot.isHidden = false
                statusDot.backgroundColor = SessionStrip.workingColor
            case .unread:
                statusDot.isHidden = false
                statusDot.backgroundColor = SessionStrip.unreadColor
            }
        }
    }

    /// Updates the live status dot and subtle corner unread count for the bot's other chats.
    func setStatus(_ next: BotChatsDrawerRules.GrabberStatus, unreadCount nextUnread: Int = 0) {
        guard next != status || nextUnread != unreadCount else { return }
        status = next
        unreadCount = nextUnread
        accessibilityValue = nextUnread > 0 ? (nextUnread == 1 ? "1 unread chat" : "\(nextUnread) unread chats") : nil
        applyChevronAndDotLook()
    }

    /// Only the trailing strip registers a direct tap so touches further into the transcript stay untouched.
    func hitStripContains(_ point: CGPoint) -> Bool {
        guard bounds.contains(point) else { return false }
        if isRTL { return point.x <= Self.tapStripWidth }
        return point.x >= bounds.width - Self.tapStripWidth
    }

    /// Its VoiceOver name follows what the swipe opens.
    func configure(for mode: ChatSwipeLeft) {
        accessibilityLabel = mode.title
        accessibilityHint = mode.hint
    }

    /// Smoothly tucks the edge tab into the incoming glass card as a card swipe progresses (`0` at rest).
    func setCardProgress(_ value: CGFloat) {
        let clamped = min(1, max(0, value * 4))
        alpha = max(0, 1 - clamped)
        if !HQMotion.reduced {
            let inward = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
            tab.transform = value <= 0.001 ? .identity : CGAffineTransform(translationX: inward * 6 * clamped, y: 0)
        } else {
            tab.transform = .identity
        }
    }

    /// A Side Question or Browser swipe in progress: the glass ear stretches smoothly out of the bezel (0 at rest, 1 at commit).
    func setPull(_ fraction: CGFloat, armed: Bool = false) {
        let armedChanged = armed != self.armed
        self.armed = armed
        if armedChanged { applyChevronAndDotLook() }
        let inward = BotChatsDrawerRules.inwardSign(isRTL: isRTL)
        let clamped = max(0, fraction)
        let pulled = CGAffineTransform(translationX: inward * 12 * clamped, y: 0)
            .scaledBy(x: 1 + clamped * 0.14, y: 1 + clamped * 0.08)
        guard clamped == 0, !HQMotion.reduced else {
            tab.transform = clamped == 0 ? .identity : pulled
            return
        }
        // motion-ok: the Reduce Motion case snaps back above.
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.72, initialSpringVelocity: 0) {
            self.tab.transform = .identity
        }
    }

    /// Touches go straight through to the transcript underneath.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }

    override func accessibilityActivate() -> Bool {
        onActivate()
        return true
    }

    /// Steps aside (glides back into the bezel and leaves VoiceOver) while any reason holds: the keys are up,
    /// or the transcript scrolls.
    func setStepAside(_ aside: Bool, for reason: Aside) {
        let was = isShowing
        if aside { asides.insert(reason) } else { asides.remove(reason) }
        // Off (or nothing to open here): gone outright, not just faded.
        isHidden = asides.contains(.mode)
        guard was != isShowing else { return }
        isAccessibilityElement = isShowing
        let show = isShowing
        let outward = -BotChatsDrawerRules.inwardSign(isRTL: isRTL) * (Self.visibleDepth + 2)
        if HQMotion.reduced {
            tab.alpha = show ? 1 : 0
            tab.transform = .identity
            return
        }
        // motion-ok: Reduce Motion handled above.
        UIView.animate(withDuration: show ? 0.3 : HQMotion.fade, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0) {
            self.tab.alpha = show ? 1 : 0
            self.tab.transform = show ? .identity : CGAffineTransform(translationX: outward, y: 0)
        }
    }

    /// Slides the ear inward and back once, the first few times a bot's chat opens (once per launch at most).
    func nudgeIfNew() {
        guard !HQMotion.reduced, !Self.nudgedThisLaunch else { return }
        let defaults = UserDefaults.standard
        let left = defaults.object(forKey: Self.nudgesKey) as? Int ?? 3
        guard left > 0 else { return }
        Self.nudgedThisLaunch = true
        defaults.set(left - 1, forKey: Self.nudgesKey)
        let inward: CGFloat = BotChatsDrawerRules.inwardSign(isRTL: isRTL) * 6
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
            guard let self, self.window != nil, self.isShowing else { return }
            // motion-ok: skipped above under Reduce Motion (`HQMotion.reduced`).
            UIView.animate(withDuration: 0.32, delay: 0, usingSpringWithDamping: 0.65, initialSpringVelocity: 0.4) {
                self.tab.transform = CGAffineTransform(translationX: inward, y: 0).scaledBy(x: 1.08, y: 1.04)
            } completion: { _ in
                // motion-ok: the return leg of the same nudge.
                UIView.animate(withDuration: 0.45, delay: 0.05, usingSpringWithDamping: 0.78, initialSpringVelocity: 0) {
                    self.tab.transform = .identity
                }
            }
        }
    }
}
#endif
