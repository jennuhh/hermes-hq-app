import SwiftUI
import UIKit

// Store broadcasts are invalidations, not snapshots. A scroll may span many revisions.
nonisolated struct DrawerRefresh {
    private var revision = 0
    private var applied = 0
    private var scheduled = false

    mutating func invalidate() -> Bool {
        revision &+= 1
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    mutating func consume(busy: Bool) -> Bool {
        scheduled = false
        guard !busy, applied != revision else { return false }
        applied = revision
        return true
    }
}

/// Deletions use old coordinates, insertions new ones. UIKit owns rows in whole-section edits.
nonisolated struct DrawerListDiff {
    var removed = IndexSet(), added = IndexSet()
    var removals: [IndexPath] = [], insertions: [IndexPath] = []
    private let before: [[String]], after: [[String]]

    init(old: [String], new: [String], before: [[String]], after: [[String]]) {
        self.before = before
        self.after = after
        for change in new.difference(from: old) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let i, _, _): added.insert(i)
            }
        }
        for (i, name) in old.enumerated() where !removed.contains(i) {
            guard let j = new.firstIndex(of: name), !added.contains(j), before[i] != after[j] else { continue }
            for change in after[j].difference(from: before[i]) {
                switch change {
                case .remove(let row, _, _): removals.append(IndexPath(row: row, section: i))
                case .insert(let row, _, _): insertions.append(IndexPath(row: row, section: j))
                }
            }
        }
    }

    func destination(section: Int, row: Int) -> IndexPath? {
        let id = before[section][row]
        for (index, rows) in after.enumerated() {
            if let next = rows.firstIndex(of: id) { return IndexPath(row: next, section: index) }
        }
        return nil
    }
}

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
    static func subtitle(otherChatCount: Int, projectCount: Int = 0) -> String {
        if projectCount > 0 {
            let projects = projectCount == 1 ? "1 project" : "\(projectCount) projects"
            guard otherChatCount > 0 else { return projects }
            let chats = otherChatCount == 1 ? "1 chat" : "\(otherChatCount) chats"
            return "\(chats) · \(projects)"
        }
        return switch otherChatCount {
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

/// Right-edge interactive slide-over drawer showing the bot's chats and projects.
#if !targetEnvironment(macCatalyst)
@MainActor final class PhoneBotChatsDrawer: NSObject, UIGestureRecognizerDelegate {
    private weak var screen: ChatViewController?
    private weak var app: AppModel?
    private weak var launcher: DrawerLauncher?
    fileprivate var presenter: UIViewController? { launcher ?? screen }
    private var explicitChats = false
    private var startingProfile: String?
    private var edgePan: UIScreenEdgePanGestureRecognizer?
    private var grabber: DrawerEdgeGrabber?
    private var grabberTap: UITapGestureRecognizer?
    private var overlay: DrawerOverlayView?
    private weak var drawerStore: SessionStore?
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
    private var mode: ChatSwipeLeft { explicitChats ? .chats : ChatSwipeLeft.chosen }

    /// The card's modes slide a list over the chat; the others do one thing when the swipe commits.
    private static func slidesCard(_ mode: ChatSwipeLeft) -> Bool { mode == .chats || mode == .threads }

    /// Whether `mode` has anything to open on this chat.
    private func available(_ mode: ChatSwipeLeft) -> Bool {
        guard let screen else { return false }
        switch mode {
        case .chats:
            guard let live = screen.session as? LiveChatSession else { return false }
            return live.account.id == app?.account?.id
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
        if mode == .chats, app?.account?.isOpenClaw == true {
            grabber?.accessibilityHint = "Shows this bot’s other chats."
        }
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
        var status = BotChatsDrawerRules.grabberStatus(chats: chats, currentSessionId: currentId, bot: bot, onBotChat: onBotChat)
        // Keep the numeric badge local. An approval on another bot also lights the edge,
        // since the drawer has a direct path to everything waiting across bots.
        if status != .needsInput, app.account?.isOpenClaw == false {
            let waiting = app.bots.contains {
                !$0.hidden && $0.needsInput != nil && (!onBotChat || !SessionStripRules.sameBot($0.id, profile))
            }
            if waiting || (app.sessions.contains { $0.status == .needsInput } && BotsViewController.drawerChats(app).contains {
                $0.status == .needsInput && ($0.id != currentId || !SessionStripRules.sameBot($0.profile, profile))
            }) {
                status = .needsInput
            }
        }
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

    init(launcher: DrawerLauncher, app: AppModel) {
        self.launcher = launcher
        self.app = app
        super.init()
    }

    func showChats(profile: String?) {
        guard overlay == nil, launcher != nil || available(.chats) else { return }
        explicitChats = true
        startingProfile = profile
        open()
        if overlay == nil { explicitChats = false }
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
        drawerStore?.setBotChatsDrawer(self, shown: false)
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
            MainActor.assumeIsolated {
                // The open drawer owns these revisions; the covered grabber must not rebuild the same list.
                if self?.overlay == nil { self?.refreshGrabberStatus() }
            }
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
        (presenter?.view.effectiveUserInterfaceLayoutDirection ?? .leftToRight) == .rightToLeft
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
        guard presenter != nil, pendingAfterClose.isEmpty else { return }
        if overlay == nil {
            guard launcher != nil || (canOpenFromEdge && Self.slidesCard(mode)) else { return }
            putKeysDown()
        } else if progress >= 1 && !closing {
            return
        }
        closing = false
        _ = ensureOverlay()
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
                NotificationCenter.default.post(name: .hqOpenClawOpenSideChat, object: live.client,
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
        // Right-edge swipe takes precedence over transcript scroll, timestamp peek, and message swipe-to-reply,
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
        launcher?.view ?? screen?.navigationController?.view ?? screen?.view
    }

    private func ensureOverlay() -> DrawerOverlayView {
        if let overlay { return overlay }
        guard let presenter, let app, let host = hostView else {
            fatalError("PhoneBotChatsDrawer requires an attached ChatViewController")
        }
        if !explicitChats, let screen { startingProfile = screen.session.profile.isEmpty ? "default" : screen.session.profile }
        let view = DrawerOverlayView(frame: host.bounds, host: presenter, profile: startingProfile, app: app, drawer: self, isRTL: isRTL,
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
        if mode == .chats, let store = app.sessionStore, !store.account.isOpenClaw,
           store.account.id == app.account?.id {
            drawerStore = store
            store.loadProjects(also: startingProfile.map { [$0] } ?? app.bots.map(\.id))
        }
        return view
    }

    private func teardownOverlay() {
        let hadOverlay = overlay != nil
        stopObserving()
        overlay?.removeFromSuperview()
        overlay = nil
        explicitChats = false
        if hadOverlay { refreshGrabberStatus() }
        progress = 0
        closing = false
        grabber?.setCardProgress(0)
        haptics = BotChatsDrawerHaptics()
        holdSwipeBack(false)
        drawerStore?.setBotChatsDrawer(self, shown: false)
        drawerStore = nil
        app?.setChatList(self, shown: false)
        let after = pendingAfterClose
        pendingAfterClose = []
        pickCommitted = false
        let keysBack = keysWereUp && !navigatesAway
        let stayed = !navigatesAway
        keysWereUp = false
        if let launcher, hadOverlay {
            launcher.dismiss(animated: false) { after.forEach { $0() } }
            return
        }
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
                    // ThreadStore already forwards session changes in the same turn, along with live thread updates.
                    guard name != SessionStrip.listChanged || self?.mode != .threads else { return }
                    self?.overlay?.invalidateList(appearance: name != SessionStrip.listChanged)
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
        drawerStore?.setBotChatsDrawer(self, shown: true)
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

    fileprivate func openBotChat(_ profile: String) {
        guard let app, let bot = app.botStore?.bot(named: profile) else { return }
        if let screen, (screen.session as? LiveChatSession)?.isBotChat == true,
           SessionStripRules.sameBot(screen.session.profile, profile) {
            close()
            return
        }
        openModel(app.chat(for: bot), botProfile: profile)
    }

    fileprivate func openChat(_ chat: SessionSummary) {
        guard let app else { return }
        if let screen, let live = screen.session as? LiveChatSession, !live.isBotChat,
           chat.id == (live.storedSessionId ?? live.resolvedStoredId), SessionStripRules.sameBot(chat.profile, live.profile) {
            close()
            return
        }
        openModel(app.chat(for: chat))
    }

    fileprivate func openModel(_ model: any ChatSessionModel, botProfile: String? = nil) {
        guard !pickCommitted, let app, let account = app.account?.id, let origin = launcher?.origin ?? screen else { return }
        Haptics.play(.selection)
        commitPick()
        close(animated: true, haptic: false) { [weak origin, weak app] in
            guard let origin, let app, app.account?.id == account, let navigation = origin.navigationController,
                  navigation.topViewController === origin else { return }
            if let screen = origin as? ChatViewController {
                if let botProfile, let existing = navigation.viewControllers.dropLast().last(where: { vc in
                    guard let chat = vc as? ChatViewController, let live = chat.session as? LiveChatSession else { return false }
                    return live.account.id == account && live.isBotChat && SessionStripRules.sameBot(live.profile, botProfile)
                }) {
                    navigation.popToViewController(existing, animated: !HQMotion.reduced)
                    AppModel.markPane(navigation)
                } else {
                    SessionStrip.open(model, from: screen, app: app, isBotChat: botProfile != nil)
                }
            } else if let list = origin as? BotsViewController {
                list.push(model)
            } else {
                let chat = app.makeChatScreen(model)
                chat.hidesBottomBarWhenPushed = true
                ChatViewController.push(chat, on: navigation) {}
            }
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

    fileprivate func startNewChat(projectKey: String?) {
        guard let screen, let app else { return }
        Haptics.play(.selection)
        commitPick()
        close(animated: true, haptic: false) { [weak screen, weak app] in
            guard let screen, let app, (screen.session as? LiveChatSession)?.account.id == app.account?.id else { return }
            let keepBot = !DeviceWord.isMac && (screen.session as? LiveChatSession)?.isBotChat == true
            guard let navigation = screen.navigationController, navigation.topViewController === screen else { return }
            // placeNewChat arms focusesOnAppear on the exact destination before installing the stack.
            // Never re-focus whatever happens to be on top after a quick Back.
            _ = app.openNewChat(like: screen.session, draft: "", replacing: screen, keepBot: keepBot, projectKey: projectKey)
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
    private let projectIcon = UIImageView()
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
    private let accountID: String?
    private let enhanced: Bool
    private var profile: String?
    private let toolbar = DrawerToolbar()
    private let scopeButton = UIButton(type: .custom)
    private let chatList = DrawerChatList()
    private var actions: DrawerActions?
    private var filter: DrawerChatFilter?
    private var sort: SessionSortBy = .updated
    private var projectsExpanded = false
    private var selectedProject: SessionProjectEntry?
    private var savedFilter: DrawerChatFilter?
    private var savedQuery: String?
    private var activity = DrawerChatList.Result()
    private var refreshingPRs: Task<Void, Never>?
    enum Row {
        case bot, primary(Bot), project(BotChatProject), chat(SessionSummary), thread(ChatThread)
        case archive, expandProjects(Int), globalNeeds(Int), retry

        var id: String {
            switch self {
            case .bot: "bot"
            case .primary(let bot): "primary:" + bot.id
            case .archive: "archive"
            case .globalNeeds: "globalNeeds"
            case .expandProjects: "expandProjects"
            case .retry: "retry"
            case .project(let project): "project:" + project.entry.key
            case .chat(let chat): "chat:" + SessionListPipeline.key(chat)
            case .thread(let thread): "thread:" + thread.id
            }
        }
    }
    struct Section {
        var title: String?
        var rows: [Row]
        var id: String { title ?? "untitled:" + (rows.first?.id ?? "empty") }
    }
    private var sections: [Section] = []
    private var projectKey: String?
    private var botListOffset: CGFloat = 0
    private var emptyMessage: String?
    private var refresh = DrawerRefresh()
    private var appearanceDirty = false
    private var lastProgress: CGFloat = 0
    private var lastBoundsSize: CGSize = .zero

    var drawerWidth: CGFloat {
        BotChatsDrawerRules.drawerWidth(containerWidth: bounds.width)
    }

    init(frame: CGRect, host: UIViewController, profile: String?, app: AppModel, drawer: PhoneBotChatsDrawer, isRTL: Bool, content: Content) {
        self.screen = host as? ChatViewController
        self.profile = profile
        self.enhanced = content == .chats && app.account?.isOpenClaw == false
        self.accountID = app.account?.id
        self.app = app
        self.drawer = drawer
        self.isRTL = isRTL
        self.content = content
        super.init(frame: frame)
        accessibilityIdentifier = "bot-chats-drawer.overlay"
        accessibilityViewIsModal = true
        build()
        applyLook()
        if enhanced {
            actions = DrawerActions(app: app, host: host, surface: self) { [weak drawer] model in drawer?.openModel(model) }
            actions?.search = chatList
            chatList.onChange = { [weak self] in self?.invalidateList() }
        }
        if content == .threads, let screen {
            app.threadStore.observe(profile: screen.session.profile, owner: self) { [weak self] in self?.invalidateList() }
        }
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
        closeButton.addAction(UIAction { [weak self] _ in self?.backOrClose() }, for: .primaryActionTriggered)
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
        projectIcon.translatesAutoresizingMaskIntoConstraints = false
        projectIcon.contentMode = .center
        projectIcon.isAccessibilityElement = false
        titlePill.contentView.addSubview(projectIcon)
        titlePill.contentView.addSubview(textStack)

        newChatButton.accessibilityLabel = "New Chat"
        newChatButton.accessibilityIdentifier = "bot-chats-drawer.new"
        newChatButton.minimumContentSizeCategory = SheetCloseDisc.smallest
        newChatButton.maximumContentSizeCategory = SheetCloseDisc.largest
        newChatButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.compose()
        }, for: .primaryActionTriggered)
        newChatButton.translatesAutoresizingMaskIntoConstraints = false
        newChatButton.setContentCompressionResistancePriority(.required, for: .horizontal)

        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.separatorStyle = .none
        table.register(DrawerRowCell.self, forCellReuseIdentifier: DrawerRowCell.reuse)
        table.register(UITableViewCell.self, forCellReuseIdentifier: "DrawerProject")
        table.register(UITableViewCell.self, forCellReuseIdentifier: "DrawerCommand")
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
        if enhanced {
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(toolbar)
            toolbar.onBegin = { [weak self] in
                self?.closeButton.glyph = .back
                self?.closeButton.accessibilityIdentifier = "bot-chats-drawer.back"
            }
            toolbar.onPick = { [weak self] filter in self?.toggle(filter) }
            toolbar.onSearch = { [weak self] in self?.resetList() }
            toolbar.more.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.options() ?? [])
            }])
            scopeButton.accessibilityIdentifier = "bot-chats-drawer.scope"
            scopeButton.showsMenuAsPrimaryAction = true
            scopeButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.scopes() ?? [])
            }])
            titleLabel.isAccessibilityElement = false
            subtitleLabel.isAccessibilityElement = false
            let chevron = UIImageView(image: UIImage(systemName: "chevron.down", withConfiguration:
                UIImage.SymbolConfiguration(textStyle: .caption2, scale: .small)))
            chevron.tintColor = HQPalette.label2
            chevron.translatesAutoresizingMaskIntoConstraints = false
            titlePill.contentView.addSubview(chevron)
            scopeButton.translatesAutoresizingMaskIntoConstraints = false
            titlePill.contentView.addSubview(scopeButton)
            table.keyboardDismissMode = .interactive
            NSLayoutConstraint.activate([
                toolbar.topAnchor.constraint(equalTo: titlePill.bottomAnchor, constant: 7),
                toolbar.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                toolbar.trailingAnchor.constraint(equalTo: header.trailingAnchor),
                toolbar.bottomAnchor.constraint(equalTo: header.bottomAnchor),
                chevron.centerYAnchor.constraint(equalTo: titlePill.contentView.centerYAnchor),
                chevron.trailingAnchor.constraint(equalTo: titlePill.contentView.trailingAnchor, constant: -11),
                scopeButton.leadingAnchor.constraint(equalTo: titlePill.contentView.leadingAnchor),
                scopeButton.trailingAnchor.constraint(equalTo: titlePill.contentView.trailingAnchor),
                scopeButton.topAnchor.constraint(equalTo: titlePill.contentView.topAnchor),
                scopeButton.bottomAnchor.constraint(equalTo: titlePill.contentView.bottomAnchor),
            ])
        } else {
            titlePill.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -10).isActive = true
        }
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

            headView.leadingAnchor.constraint(equalTo: titlePill.contentView.leadingAnchor, constant: 10),
            headView.centerYAnchor.constraint(equalTo: titlePill.contentView.centerYAnchor),
            headView.widthAnchor.constraint(equalToConstant: 28),
            headView.heightAnchor.constraint(equalToConstant: 28),
            projectIcon.centerXAnchor.constraint(equalTo: headView.centerXAnchor),
            projectIcon.centerYAnchor.constraint(equalTo: headView.centerYAnchor),

            textStack.leadingAnchor.constraint(equalTo: headView.trailingAnchor, constant: 8),
            textStack.trailingAnchor.constraint(equalTo: titlePill.contentView.trailingAnchor, constant: enhanced ? -28 : -16),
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
            listClip.bottomAnchor.constraint(equalTo: enhanced ? keyboardLayoutGuide.topAnchor : panelView.bottomAnchor),
            table.topAnchor.constraint(equalTo: listClip.topAnchor),
            table.leadingAnchor.constraint(equalTo: listClip.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: listClip.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: listClip.bottomAnchor),
        ])

        keyboardLayoutGuide.usesBottomSafeArea = false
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
        backOrClose()
        return true
    }

    // A hardware keyboard's Esc closes it (iPad, or a phone with a keyboard).
    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let escape = UIKeyCommand(title: closeButton.glyph.label, action: #selector(backOrClose), input: UIKeyCommand.inputEscape)
        escape.wantsPriorityOverSystemBehavior = true
        guard enhanced else { return [escape] }
        let find = UIKeyCommand(title: "Search Chats", action: #selector(findChats), input: "f", modifierFlags: .command)
        return [escape, find]
    }

    @objc private func findChats() { toolbar.beginSearch() }

    @objc private func backOrClose() {
        if toolbar.searching { toolbar.endSearch() }
        else if filter != nil { filter = nil; resetList() }
        else if projectKey != nil { showProject(nil) }
        else { drawer?.close(animated: true) }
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

    func invalidateList(appearance: Bool = false) {
        appearanceDirty = appearanceDirty || appearance
        guard refresh.invalidate() else { return }
        DispatchQueue.main.async { [weak self] in self?.flushPendingReload() }
    }

    private func flushPendingReload() {
        let busy = table.isTracking || table.isDragging || table.isDecelerating || table.indexPathsForSelectedRows?.isEmpty == false
        guard refresh.consume(busy: busy) else { return }
        if appearanceDirty { applyLook() }
        reload(initial: false)
        appearanceDirty = false
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        DispatchQueue.main.async { [weak self] in self?.flushPendingReload() }
    }

    private func reload(initial: Bool = true) {
        if enhanced { reloadChats(initial: initial); return }
        guard let screen, let app else { return }
        let profile = screen.session.profile.isEmpty ? "default" : screen.session.profile
        headView.configure(raw: screen.session.head, profile: profile, follows: false)
        if content == .threads {
            // Newest first, by their last word.
            let threads = (screen.threadsHost?.threads() ?? []).sorted {
                ($0.messages.last?.timestamp ?? $0.startedAt) > ($1.messages.last?.timestamp ?? $1.startedAt)
            }
            titleLabel.text = "Threads"
            subtitleLabel.text = BotChatsDrawerRules.threadsSubtitle(count: threads.count)
            newChatButton.isHidden = true
            let message = threads.isEmpty ? "No threads in this chat yet.\nHold a message and choose Reply in Thread." : nil
            apply([Section(rows: threads.map(Row.thread))], empty: message, initial: initial)
            return
        }

        guard let live = screen.session as? LiveChatSession, live.account.id == app.account?.id else {
            drawer?.dismissImmediately()
            return
        }
        // OpenClaw has no Hermes projects or history actions.
        let chats = SessionStrip.phoneChats(app: app, model: screen.session)
        titleLabel.text = botName
        subtitleLabel.text = BotChatsDrawerRules.subtitle(otherChatCount: chats.count, projectCount: 0)
        newChatButton.isEnabled = app.newChatEnabled(for: screen.session) == true
        var next = [Section(rows: [.bot])]
        next += SessionStripRules.groups(chats).map { Section(title: $0.title, rows: $0.chats.map(Row.chat)) }
        let empty = chats.isEmpty ? "No other chats with \(botName) yet.\nStart one with the New Chat button." : nil
        apply(next, empty: empty, initial: initial)
    }

    private func showProject(_ key: String?) {
        guard drawer?.pickCommitted != true else { return }
        Haptics.play(.selection)
        if key != nil {
            botListOffset = table.contentOffset.y
            savedFilter = filter
            savedQuery = toolbar.searching ? toolbar.query : nil
            filter = nil
            toolbar.restoreSearch(nil)
        } else {
            filter = savedFilter
            toolbar.restoreSearch(savedQuery)
            savedFilter = nil
            savedQuery = nil
        }
        refreshingPRs?.cancel()
        if let key, let store = app?.sessionStore, store.isCodingProject(key) {
            refreshingPRs = Task { [weak store] in await store?.refreshCodingProjectPRs(projectKey: key) }
        }
        projectKey = key
        table.setContentOffset(table.contentOffset, animated: false)
        let change = {
            self.reload()
            self.table.contentOffset.y = self.projectKey == nil ? self.botListOffset : -self.table.contentInset.top
            self.table.layoutIfNeeded()
        }
        if HQMotion.reduced { change() }
        else { UIView.transition(with: table, duration: HQMotion.fade, options: .transitionCrossDissolve, animations: change) }
        UIAccessibility.post(notification: .screenChanged, argument: scopeButton)
    }

    private func apply(_ next: [Section], empty: String?, initial: Bool) {
        // A project change replaces the whole list. A changed empty message also replaces the footer.
        if initial || empty != emptyMessage {
            sections = next
            emptyMessage = empty
            table.reloadData()
            return
        }
        let previous = sections
        let diff = DrawerListDiff(old: previous.map(\.id), new: next.map(\.id),
                                  before: previous.map { $0.rows.map(\.id) }, after: next.map { $0.rows.map(\.id) })
        let structural = !diff.removed.isEmpty || !diff.added.isEmpty || !diff.removals.isEmpty || !diff.insertions.isEmpty
        func changed(_ path: IndexPath) -> Bool {
            guard !appearanceDirty, previous.indices.contains(path.section),
                  previous[path.section].rows.indices.contains(path.row) else { return true }
            switch (previous[path.section].rows[path.row], next[path.section].rows[path.row]) {
            case (.chat(let old), .chat(let new)): return old != new
            case (.thread(let old), .thread(let new)):
                if old.id != new.id || old.title != new.title || old.problem != new.problem || old.running != new.running { return true }
                let a = old.messages.last { $0.role != .system }, b = new.messages.last { $0.role != .system }
                return a?.id != b?.id || a?.revision != b?.revision || a?.timestamp != b?.timestamp || a?.plainText != b?.plainText
            default: return true // Bot status and project icons also depend on the current store.
            }
        }
        if !structural {
            sections = next
            let paths = (table.indexPathsForVisibleRows ?? []).filter(changed)
            if !paths.isEmpty { UIView.performWithoutAnimation { table.reconfigureRows(at: paths) } }
            return
        }
        // A late project load or incoming request belongs at the top when we just opened.
        // Once the user scrolls, keep the first surviving row in place across updates.
        let atTop = table.contentOffset.y <= -table.adjustedContentInset.top + 1
        var anchor: (IndexPath, CGFloat)?
        for path in (table.indexPathsForVisibleRows ?? []).sorted() {
            if let next = diff.destination(section: path.section, row: path.row) {
                anchor = (next, table.rectForRow(at: path).minY - table.contentOffset.y)
                break
            }
        }
        UIView.performWithoutAnimation {
            table.beginUpdates()
            sections = next
            table.deleteSections(diff.removed, with: .none)
            table.insertSections(diff.added, with: .none)
            table.deleteRows(at: diff.removals, with: .none)
            table.insertRows(at: diff.insertions, with: .none)
            table.endUpdates()
            table.layoutIfNeeded()
            // Retained IDs may have changed text, status or time. Offscreen rows configure on demand.
            table.reconfigureRows(at: (table.indexPathsForVisibleRows ?? []).filter(changed))
            table.layoutIfNeeded()
            if atTop {
                table.contentOffset.y = -table.adjustedContentInset.top
            } else if let (path, offset) = anchor {
                let y = table.rectForRow(at: path).minY - offset
                let bottom = table.contentSize.height - table.bounds.height + table.adjustedContentInset.bottom
                table.contentOffset.y = max(-table.adjustedContentInset.top, min(y, bottom))
            }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { flushPendingReload() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if enhanced, !toolbar.searching, scrollView.contentOffset.y < -scrollView.adjustedContentInset.top - 52 {
            toolbar.beginSearch()
        }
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
        guard let profile else { return "All Bots" }
        return currentBot?.name ?? SessionsViewController.readableProfileName(profile)
    }

    private var currentBot: Bot? {
        guard let profile else { return nil }
        return app?.botStore?.bot(named: profile) ?? app?.bots.first(where: { $0.id == profile })
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        sections.count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        sections[section].rows.count
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard let title = sections[section].title else { return nil }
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
        sections[section].title == nil ? .leastNormalMagnitude : UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard section == 0, let emptyMessage else { return nil }
        let container = UIView()
        let label = UILabel()
        label.text = emptyMessage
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
        section == 0 && emptyMessage != nil ? UITableView.automaticDimension : .leastNormalMagnitude
    }

    private func icon(for project: BotChatProject) -> UIImage? {
        let look = app?.sessionStore?.projectLook(project.entry.key) ?? ProjectLook()
        let mark = ProjectLookMenuIcon.menuAppearance(for: look)
        if let image = mark.customImage { return image }
        return UIImage(systemName: mark.image ?? "folder", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body))?
            .withTintColor(mark.color ?? HQPalette.tint, renderingMode: .alwaysOriginal)
    }

    private func projectCell(_ project: BotChatProject, at indexPath: IndexPath) -> UITableViewCell {
        let cell = table.dequeueReusableCell(withIdentifier: "DrawerProject", for: indexPath)
        cell.backgroundConfiguration = .clear()
        cell.accessoryType = .disclosureIndicator
        var content = UIListContentConfiguration.valueCell()
        content.directionalLayoutMargins.leading = DrawerRowCell.contentInset
        content.image = icon(for: project)
        content.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        content.text = project.entry.displayName
        if app?.sessionStore?.favoriteProjects.contains(project.entry.key) == true {
            content.text = (content.text ?? "") + "  ★"
        }
        content.textProperties.font = HQFont.preferred(.body)
        content.textProperties.color = HQPalette.label
        content.textProperties.numberOfLines = 2
        content.secondaryText = project.summary
        content.secondaryTextProperties.font = HQFont.preferred(.footnote)
        content.secondaryTextProperties.color = HQPalette.label2
        cell.contentConfiguration = content
        cell.accessibilityIdentifier = "bot-chats-drawer.project.\(project.entry.key)"
        cell.accessibilityLabel = project.entry.label
        cell.accessibilityValue = project.summary
        cell.accessibilityHint = "Shows chats in this project."
        cell.accessibilityTraits = .button
        return cell
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let row = sections[indexPath.section].rows[indexPath.row]
        switch row {
        case .project(let project): return projectCell(project, at: indexPath)
        case .archive, .expandProjects, .globalNeeds, .retry: return commandCell(row, at: indexPath)
        default: break
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: DrawerRowCell.reuse, for: indexPath) as! DrawerRowCell
        if case .thread(let thread) = row {
            let last = thread.messages.last { $0.role != .system }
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
        let primary: Bot? = if case .primary(let bot) = row { bot } else { nil }
        if row.id == "bot" || primary != nil {
            let bot = primary ?? currentBot
            let isCurrent = onBotChat && SessionStripRules.sameBot(bot?.id ?? "", screen?.session.profile ?? "")
            let working = bot?.isWorking == true
            let unread = bot?.unread == true && !isCurrent
            var look = DrawerRowLook(title: primary?.name ?? "Bot Chat", detail: nil, detailColor: HQPalette.label2)
            look.current = isCurrent
            if let needs = bot?.needsInput {
                look.detail = needs.statusText
                look.detailColor = HQPalette.orange
                look.mark = .dot(HQPalette.orange)
                look.accessibilityValue = needs.statusText
            } else if working {
                look.detail = bot?.step ?? "Working…"
                look.detailColor = SessionStrip.workingColor
                look.mark = .dot(SessionStrip.workingColor)
                look.accessibilityValue = "Working"
            } else if unread {
                look.detail = "New reply"
                look.mark = .dot(SessionStrip.unreadColor)
                look.emphasized = true
                look.accessibilityValue = "Unread"
            } else {
                look.detail = primary?.preview ?? "Main chat with \(botName)"
            }
            if isCurrent { look.accessibilityValue = [look.accessibilityValue, "Current"].compactMap { $0 }.joined(separator: ", ") }
            cell.configureBot(look)
            cell.accessibilityIdentifier = primary.map { "bot-chats-drawer.primary." + $0.id } ?? "bot-chats-drawer.bot"
        } else if case .chat(let chat) = row {
            let isCurrent = chat.id == currentSessionId && SessionStripRules.sameBot(chat.profile, screen?.session.profile ?? "")
            let needsInput = chat.status == .needsInput
            let working = !needsInput && (chat.isRunning || chat.status == .working)
            let unread = chat.unread && !isCurrent
            let time = ListTime.string(chat.lastActive)
            let preview = RosterPreview.cleanPreviewText(chat.preview)
            var look = DrawerRowLook(title: SessionRowView.title(chat),
                                     detail: preview.isEmpty ? nil : preview,
                                     detailColor: HQPalette.label2,
                                     time: time.isEmpty ? nil : time,
                                     pinned: chat.pinned || chat.projectPinned)
            look.current = isCurrent
            if needsInput {
                look.detail = chat.inputDetail.flatMap { $0.isEmpty ? nil : $0 } ?? "Needs Your Input"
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
            if let pending = chat.pending, !needsInput {
                look.detail = pending.prefix + " " + pending.text
                look.detailColor = pending.failed ? HQPalette.red : HQPalette.label2
            }
            if let snippet = chat.searchSnippet, !needsInput, !working, chat.pending == nil {
                let text = SessionSearch.plain(snippet).trimmingCharacters(in: .whitespacesAndNewlines)
                // Some gateways return the first message as both the title and the search excerpt.
                let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
                if !text.isEmpty, text.trimmingCharacters(in: trim).localizedCaseInsensitiveCompare(
                    look.title.trimmingCharacters(in: trim)) != .orderedSame {
                    look.detail = text
                }
            }
            if let color = chat.color, SessionColors.names.indices.contains(color), case .none = look.mark {
                look.mark = .dot(SessionsOrganizer.uiColor(color))
            }
            if sort == .tokens, let tokens = SessionRowWords.compactTokens(chat.tokens) { look.time = tokens + " tokens" }
            if sort == .cost, let cost = SessionRowWords.cost(chat.cost) { look.time = cost }
            if sort == .created, let created = chat.startedAt { look.time = ListTime.string(created) }
            if chat.archived, filter != .archived { look.detail = ["Archived", look.detail].compactMap { $0 }.joined(separator: " · ") }
            if filter == .otherApps || filter == .runs, let source = chat.source {
                look.detail = [source.capitalized, look.detail].compactMap { $0 }.joined(separator: " · ")
            }
            if let key = projectKey, app?.sessionStore?.isCodingProject(key) == true {
                let pr = app?.sessionStore?.pullRequest(profile: chat.profile, id: chat.id) ?? chat.pullRequest
                let branch = chat.branch ?? pr?.branch
                let number = pr?.number.map { "PR #\($0)" }
                if branch != nil || number != nil {
                    look.detail = [number, branch, look.detail].compactMap { $0 }.joined(separator: " · ")
                }
            }
            if (projectKey != nil || profile == nil), let owner = app?.sessionStore?.ownerName(for: chat) {
                look.detail = [owner, look.detail].compactMap { $0 }.joined(separator: " · ")
            }
            cell.configureChat(look)
            cell.accessibilityIdentifier = "bot-chats-drawer.chat.\(chat.id)"
        }
        return cell
    }

    // UIKit lifts a snapshot of the row over other conversations. Give the snapshot
    // an opaque backing until the menu returns it to the translucent list.
    private weak var liftedCell: UITableViewCell?

    func tableView(_ tableView: UITableView, willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
                   animator: (any UIContextMenuInteractionAnimating)?) {
        let restore: () -> Void = { [weak cell = liftedCell] in
            cell?.contentView.backgroundColor = .clear
        }
        liftedCell = nil
        if let animator { animator.addCompletion(restore) } else { restore() }
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt path: IndexPath,
                   point: CGPoint) -> UIContextMenuConfiguration? {
        guard enhanced, let actions, let cell = tableView.cellForRow(at: path) else { return nil }
        let row = sections[path.section].rows[path.row]
        switch row {
        case .chat, .project: break
        default: return nil
        }
        liftedCell = cell
        cell.contentView.backgroundColor = HQPalette.page.withAlphaComponent(1)
        return UIContextMenuConfiguration(identifier: row.id as NSString, previewProvider: nil) { [weak self, weak actions, weak cell] _ in
            guard let self, let actions, let cell, self.app?.account?.id == self.accountID else { return nil }
            switch row {
            case .project(let project):
                return actions.projectMenu(project.entry, preferredProfile: self.profile)
            case .chat(let chat):
                let base = actions.menu(for: chat, anchor: cell, projectKey: self.projectKey)
                var extra: [UIMenuElement] = []
                if let key = self.projectKey, let store = self.app?.sessionStore, store.isCodingProject(key) {
                    let status = store.pullRequest(profile: chat.profile, id: chat.id) ?? chat.pullRequest
                    if let status, PullRequestCard(status: status, chatTitle: chat.title, botName: self.botName) != nil {
                        extra.append(UIAction(title: "Review Pull Request", image: UIImage(systemName: "arrow.triangle.pull")) { [weak self] _ in
                            self?.review(chat, in: key)
                        })
                    }
                    if let branch = chat.branch ?? status?.branch, !branch.isEmpty {
                        extra.append(UIAction(title: "Copy Branch Name", image: UIImage(systemName: "doc.on.doc")) { _ in
                            UIPasteboard.general.string = branch
                        })
                    }
                }
                if self.sort == .manual, self.toolbar.query.isEmpty {
                    let keys = self.activity.rows.map(SessionListPipeline.key)
                    if let index = keys.firstIndex(of: SessionListPipeline.key(chat)) {
                        for step in [-1, 1] where keys.indices.contains(index + step) {
                            extra.append(UIAction(title: step < 0 ? "Move Up" : "Move Down", image: UIImage(systemName: step < 0 ? "arrow.up" : "arrow.down")) { [weak self] _ in
                                guard let self, self.accountID == self.app?.account?.id else { return }
                                let moved = SessionManualOrder.moved(keys, from: index, to: index + step)
                                self.app?.sessionStore?.reorderChats(moved, changeSort: false)
                            })
                        }
                    }
                }
                guard !extra.isEmpty else { return base }
                return base.replacingChildren([UIMenu(options: .displayInline, children: extra)] + base.children)
            default: return nil
            }
        }
    }

    private func review(_ session: SessionSummary, in project: String) {
        guard let app, app.account?.id == accountID, let store = app.sessionStore, let host = drawer?.presenter else { return }
        let sheet = ProjectSheets.review(session, store: store, owner: store.ownerName(for: session),
                                          projectKey: project, repository: { [weak host, weak store] key in
            guard let store else { return }
            let page = UIHostingController(rootView: ProjectRepositoryPage(project: key, store: store))
            host?.present(ChatSheet.wrap(page, title: "Repository", detents: [.large()]), animated: true)
        }, open: { [weak self] in
            guard let self, self.app?.account?.id == self.accountID else { return }
            self.drawer?.openChat(session)
        })
        if let sheet { host.present(sheet, animated: true) }
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard drawer?.pickCommitted != true, app?.account?.id == accountID else { return }
        switch sections[indexPath.section].rows[indexPath.row] {
        case .bot: if let profile { drawer?.openBotChat(profile) }
        case .primary(let bot): drawer?.openBotChat(bot.id)
        case .archive: toggle(.archived)
        case .globalNeeds: selectScope(nil, showing: .needsYou)
        case .expandProjects: projectsExpanded.toggle(); reload()
        case .retry: chatList.retry()
        case .project(let project): showProject(project.entry.key)
        case .chat(let chat):
            actions?.markOpened(chat)
            drawer?.openChat(chat)
        case .thread(let thread): drawer?.openThread(thread.id)
        }
    }
}

// MARK: - Hermes chat history

private extension DrawerOverlayView {
    func resetList() {
        reload()
        table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
    }

    func toggle(_ choice: DrawerChatFilter) {
        Haptics.play(.selection)
        filter = filter == choice ? nil : choice
        resetList()
    }

    func selectScope(_ choice: String?, showing nextFilter: DrawerChatFilter? = nil) {
        guard let app, app.account?.id == accountID else { return }
        Haptics.play(.selection)
        profile = choice
        projectKey = nil
        savedFilter = nil
        savedQuery = nil
        filter = nextFilter
        projectsExpanded = false
        app.sessionStore?.loadProjects(also: choice.map { [$0] } ?? app.bots.map(\.id))
        resetList()
    }

    func compose() {
        guard let app, app.account?.id == accountID, drawer?.pickCommitted != true else { return }
        guard enhanced else {
            drawer?.startNewChat(projectKey: projectKey)
            return
        }
        if let screen, let profile, SessionStripRules.sameBot(profile, screen.session.profile) {
            if let projectKey, let store = app.sessionStore,
               BotChatProject.startFolder(projectKey, profile: profile, store: store) == nil {
                actions?.compose(profile: profile, projectKey: projectKey)
                return
            }
            drawer?.startNewChat(projectKey: projectKey)
        } else {
            actions?.compose(profile: profile, projectKey: projectKey)
        }
    }

    var bots: [Bot] {
        app?.bots.filter { !$0.hidden || $0.id == "default" || $0.id == profile } ?? []
    }

    func scopes() -> [UIMenuElement] {
        if let selectedProject, let actions {
            return actions.projectMenu(selectedProject, preferredProfile: profile).children
        }
        var items: [UIMenuElement] = []
        let all = UIAction(title: "All Bots", image: UIImage(systemName: "person.2"), state: profile == nil ? .on : .off) { [weak self] _ in
            self?.selectScope(nil, showing: self?.filter)
        }
        all.accessibilityIdentifier = "bot-chats-drawer.all-bots"
        items.append(all)
        if activity.globalNeeds > 0 {
            items.append(UIAction(title: "Needs You Across All Bots (\(activity.globalNeeds))", image: UIImage(systemName: "hand.raised")) { [weak self] _ in
                self?.selectScope(nil, showing: .needsYou)
            })
        }
        let choices = bots.map { bot in
            let action = UIAction(title: bot.name, state: bot.id == profile ? .on : .off) { [weak self] _ in
                self?.selectScope(bot.id, showing: self?.filter)
            }
            action.accessibilityIdentifier = "bot-chats-drawer.scope." + bot.id
            return action
        }
        items.append(UIMenu(options: .displayInline, children: choices))
        return items
    }

    var archiveTitle: String { projectKey == nil ? "Archived" : "Done" }

    func options() -> [UIMenuElement] {
        guard let app, app.account?.id == accountID, let store = app.sessionStore, let actions else { return [] }
        let sorts = SessionSortBy.allCases.filter { $0 != .manual || activity.manualAvailable || activity.rows.count > 1 }
        let sortItems = sorts.map { order in
            UIAction(title: SessionFilterWords.name(order), state: order == sort ? .on : .off) { [weak self] _ in
                self?.sort = order
                self?.resetList()
            }
        }
        var list: [UIMenuElement] = [
            UIMenu(title: "Sort By", image: UIImage(systemName: "arrow.up.arrow.down"), options: .singleSelection, children: sortItems)
        ]
        let choices: [DrawerChatFilter] = projectKey == nil ? [.drafts, .archived, .otherApps, .runs] : [.drafts, .archived]
        for kind in choices {
            let action = UIAction(title: kind == .archived ? archiveTitle : kind.title,
                                  image: UIImage(systemName: kind.symbol), state: filter == kind ? .on : .off) { [weak self] _ in
                self?.toggle(kind)
            }
            action.accessibilityIdentifier = "bot-chats-drawer.menu." + kind.rawValue
            list.append(action)
        }
        if filter != nil {
            list.append(UIAction(title: "Clear Filter", image: UIImage(systemName: "xmark.circle")) { [weak self] _ in
                self?.filter = nil
                self?.resetList()
            })
        }
        var groups: [UIMenuElement] = []
        if let selectedProject {
            groups.append(actions.projectMenu(selectedProject, preferredProfile: profile))
        } else if !store.readOnlyGateway {
            groups.append(UIAction(title: "New Project…", image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
                self?.actions?.createProject(profile: self?.profile)
            })
        }
        groups.append(UIMenu(options: .displayInline, children: list))
        if projectKey == nil, filter == nil {
            let label = profile == nil ? "Mark All as Read" : "Mark All Chats with \(botName) as Read"
            let read = UIAction(title: label, image: UIImage(systemName: "envelope.open")) { [weak self] _ in
                self?.actions?.markAllRead(profile: self?.profile)
            }
            groups.append(UIMenu(options: .displayInline, children: [read]))
        }
        groups.append(UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self, weak store] _ in
            guard let self, let store, self.app?.sessionStore === store else { return }
            self.chatList.retry()
            let project = self.projectKey
            let archived = self.filter == .archived || project != nil
            store.loadProjects(force: true, also: self.bots.map(\.id))
            Task {
                await store.refresh()
                if archived { await store.loadArchived() }
                if let project, store.isCodingProject(project) { await store.refreshCodingProjectPRs(projectKey: project) }
            }
        })
        return groups
    }

    func reloadChats(initial: Bool) {
        guard let app, app.account?.id == accountID, let store = app.sessionStore, store.account.id == accountID else {
            drawer?.dismissImmediately()
            return
        }
        let query = toolbar.query
        let hidden = SessionStrip.phoneHiddenChats(app: app)
        let projects = BotChatProject.list(for: profile, store: store, sessions: app.sessions, hidden: hidden,
                                           order: app.bots.map(\.id), showArchived: true)
        let selected = projects.first { $0.entry.key == projectKey }
        if projectKey != nil && selected == nil {
            showProject(nil)
            return
        }
        selectedProject = selected?.entry
        activity = chatList.load(app: app, profile: profile, projectKey: projectKey, currentID: currentSessionId,
                                 currentProfile: screen?.session.profile, filter: filter, sort: sort, query: query, hidden: hidden)
        let archived = store.archivedProjects
        let projectRows = projects.filter { archived.contains($0.entry.key) == (filter == .archived) }
        let normal = filter == nil && query.isEmpty
        let name = selected?.entry.label ?? botName
        titleLabel.text = name
        headView.isHidden = selected != nil || profile == nil
        projectIcon.isHidden = !headView.isHidden
        if let selected {
            projectIcon.image = icon(for: selected)
            subtitleLabel.text = selected.summary
        } else {
            if let profile {
                headView.configure(raw: currentBot?.head, profile: profile, follows: false)
            } else {
                projectIcon.image = UIImage(systemName: "person.2.fill")
                projectIcon.tintColor = HQPalette.tint
            }
            subtitleLabel.text = BotChatsDrawerRules.subtitle(otherChatCount: activity.rows.count, projectCount: projectRows.count)
        }
        if !normal {
            let title = filter.map { $0 == .archived ? archiveTitle : $0.title } ?? "Matches"
            subtitleLabel.text = activity.searching ? "Searching…" : "\(title) · \(activity.rows.count)"
        }
        scopeButton.accessibilityLabel = name
        scopeButton.accessibilityValue = subtitleLabel.text
        scopeButton.accessibilityHint = selected == nil ? "Choose a bot or all bots" : "Project actions"
        let back = selected != nil || filter != nil || toolbar.searching
        closeButton.glyph = back ? .back : .close
        closeButton.accessibilityIdentifier = back ? "bot-chats-drawer.back" : "bot-chats-drawer.close"
        newChatButton.isHidden = projectKey.map(archived.contains) == true
        newChatButton.isEnabled = !store.readOnlyGateway && (profile == nil || currentBot != nil)
        newChatButton.accessibilityLabel = selected.map { profile == nil ? "New Chat in \($0.entry.label)" : "New Chat with \(botName) in \($0.entry.label)" } ?? "New Chat"
        var counts = activity.counts
        let mainBots = projectKey == nil ? bots.filter { profile == nil || $0.id == profile } : []
        let available = mainBots.filter { bot in
            let kind: DrawerChatFilter? = bot.needsInput != nil ? .needsYou : bot.isWorking ? .working : bot.unread ? .unread : nil
            if let kind { counts[kind, default: 0] += 1 }
            return (filter == nil || filter == kind) && (query.isEmpty ? kind != nil : bot.name.localizedStandardContains(query))
        }
        activity.globalNeeds += bots.filter { $0.needsInput != nil }.count
        toolbar.update(counts: counts, selected: filter, placeholder: profile == nil && selected == nil ? "Search all chats" : "Search \(name)")
        var next: [Section] = []
        if profile != nil, selected == nil, normal {
            next.append(Section(rows: [.bot]))
        } else if !available.isEmpty {
            next.append(Section(title: "Bot Chats", rows: available.map(Row.primary)))
        }
        if normal, (profile != nil || selected != nil), activity.globalNeeds > counts[.needsYou, default: 0] {
            next.append(Section(rows: [.globalNeeds(activity.globalNeeds)]))
        }
        if selected == nil && (filter == nil || filter == .archived) {
            let matched = projectRows.filter { query.isEmpty || $0.entry.matches(query) }
            if !matched.isEmpty {
                let limit = 3
                var rows = (projectsExpanded || !query.isEmpty ? matched : Array(matched.prefix(limit))).map(Row.project)
                if matched.count > limit && query.isEmpty { rows.append(.expandProjects(matched.count)) }
                next.append(Section(title: filter == .archived ? "Archived Projects" : "Projects", rows: rows))
            }
        }
        if normal && sort == .updated {
            let urgent = activity.rows.filter { $0.status == .needsInput }
            if !urgent.isEmpty { next.append(Section(title: "Needs You", rows: urgent.map(Row.chat))) }
            next += SessionStripRules.groups(activity.rows.filter { $0.status != .needsInput }).map {
                Section(title: $0.title, rows: $0.chats.map(Row.chat))
            }
        } else if !activity.rows.isEmpty {
            let title = !query.isEmpty ? "Matching Chats" : filter.map { $0 == .archived ? archiveTitle : $0.title } ?? "Chats"
            next.append(Section(title: title, rows: activity.rows.map(Row.chat)))
        }
        if activity.failed { next.append(Section(rows: [.retry])) }
        let empty = next.isEmpty || (normal && next.count == 1 && next.first?.rows.first?.id == "bot") ? activity.empty : nil
        if next.isEmpty { next.append(Section(rows: [])) }
        if normal { next.append(Section(title: "History", rows: [.archive])) }
        apply(next, empty: empty, initial: initial)
    }

    func commandCell(_ row: Row, at indexPath: IndexPath) -> UITableViewCell {
        let cell = table.dequeueReusableCell(withIdentifier: "DrawerCommand", for: indexPath)
        cell.backgroundConfiguration = .clear()
        var label = UIListContentConfiguration.cell()
        let id: String
        switch row {
        case .archive:
            label.text = archiveTitle
            label.image = UIImage(systemName: "archivebox")
            id = "archived"
        case .expandProjects(let count):
            label.text = projectsExpanded ? "Show Fewer Projects" : "All \(count) Projects"
            label.image = UIImage(systemName: projectsExpanded ? "chevron.up" : "chevron.down")
            id = "expand-projects"
        case .globalNeeds(let count):
            label.text = "Needs You Across All Bots (\(count))"
            label.image = UIImage(systemName: "hand.raised.fill")
            id = "global-needs"
        default:
            label.text = "Couldn’t load all chats. Try again"
            label.image = UIImage(systemName: "arrow.clockwise")
            id = "retry"
        }
        label.imageProperties.reservedLayoutSize = CGSize(width: 24, height: 24)
        label.imageProperties.tintColor = id == "global-needs" ? HQPalette.orange : HQPalette.tint
        label.textProperties.font = HQFont.preferred(.subheadline).pagesWeight(.medium)
        label.textProperties.color = HQPalette.label
        label.directionalLayoutMargins.leading = DrawerRowCell.contentInset
        cell.contentConfiguration = label
        cell.accessoryType = id == "archived" || id == "global-needs" ? .disclosureIndicator : .none
        cell.accessibilityTraits = .button
        cell.accessibilityIdentifier = "bot-chats-drawer." + id
        return cell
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
        accessibilityHint = ChatSwipeLeft.chats.hint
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
        let unread = nextUnread == 1 ? "1 unread chat" : "\(nextUnread) unread chats"
        accessibilityValue = next == .needsInput ? (nextUnread > 0 ? "Input needed, " + unread : "Input needed") :
            (nextUnread > 0 ? unread : nil)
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
