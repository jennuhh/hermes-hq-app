// [toast] Owner 2026-12-05 (Grok Bot design study, step 2): the app's one toast. Before it there were five: the Undo pill,
// the Menus HUD (top of the screen, 1.5 s), the Pages HUD (over the tab bar, 1.5 s), the pages' notice (under the bar,
// 3 s), and three kinds of "Copied" (a HUD, a button's title turning into "Copied", a pill without Undo). Now one:
//   - what it says, an optional symbol before it, an optional line under it, an optional action (Undo, Show, Cancel);
//   - one look: the interactive glass capsule (a rounded card at two lines), the subheadline words, the tint action;
//   - one place: bottom centre, 8 pt above whatever is at the foot — the tab bar (or the Desktop Look's docked bar), a
//     chat's message box, the keys, else the safe area — and `lift` above a sheet's own button row;
//   - one clock (`HQToast.seconds`): 2 s for a short word, 3 s for a sentence, 5 s for a long one, 4 s with an action,
//     at least 8 s at accessibility text sizes; held while touched, pointed at or VoiceOver-focused.
// `MenusHUD`, `PagesHUD` and `PageNoticeHost` are thin forwarders to it. A short notice goes above any recovery
// action in its window. The chat's own notice (`ChatNoticeToast`) wears the same look and clock. Connection banners and
// notices inside a card are not toasts and stay where they are.
//
// The Undo pill (spec 1x-settings §5.3, `S/ui-kit/undo-pill.tsx`) is this toast with Undo: "Hidden · Undo" for 4 s
// ("Deleted “Work”" 8 s). It shows with the change itself (not after the gateway answered); a write that fails takes it
// away as its alert shows. Not the tab bar's bottom accessory (the owner rejected that slot). A change that waits for
// the toast to end before it reaches the gateway (Delete Chat) runs on `onExpire`.

import UIKit

/// The pill's clock, kept apart from the view so its rules are unit-tested (`S/ui-kit/undo-pill.tsx`, parity §3 L237):
/// it runs only while nothing holds it — a finger on the pill, VoiceOver focus inside it, or the Talk "away" pill
/// covering its place — and a hold keeps what was left, so the pill resumes instead of starting over.
nonisolated struct UndoPillClock: Equatable, Sendable {
    enum Hold: Hashable, Sendable { case finger, voiceOver, away, pointer }

    /// Seconds still to show once nothing holds it.
    private(set) var remaining: TimeInterval
    private(set) var holds: Set<Hold> = []
    private var runningSince: Date?

    /// 4 s as asked, at least 8 s at accessibility text sizes (chosen when the pill is made).
    init(duration: TimeInterval, accessibilitySize: Bool) {
        remaining = accessibilitySize ? max(8, duration) : duration
    }

    var isRunning: Bool { runningSince != nil }

    /// Starts (or resumes) the clock when nothing holds it: the seconds until the pill goes, or nil while held.
    mutating func resume(now: Date) -> TimeInterval? {
        guard holds.isEmpty else { return nil }
        if runningSince == nil { runningSince = now }
        return left(now: now)
    }

    /// A hold begins: the clock stops and keeps what is left.
    mutating func hold(_ hold: Hold, now: Date) {
        if let since = runningSince {
            remaining = max(0, remaining - now.timeIntervalSince(since))
            runningSince = nil
        }
        holds.insert(hold)
    }

    /// A hold ends: the seconds until the pill goes if the clock runs again, nil while another hold stands.
    mutating func release(_ hold: Hold, now: Date) -> TimeInterval? {
        holds.remove(hold)
        return resume(now: now)
    }

    func left(now: Date) -> TimeInterval {
        guard let since = runningSince else { return remaining }
        return max(0, remaining - now.timeIntervalSince(since))
    }
}

/// The Undo pill is the toast with Undo (call sites and tests keep its name).
typealias UndoPill = HQToast

/// The toast's look, worn also by the chat's notice under its title (`ChatNoticeToast`).
enum HQToastLook {
    /// The words.
    static var font: UIFont { HQFont.preferred(.subheadline) }
    /// The action's word (Undo, Show), in the tint.
    static var actionFont: UIFont { HQFont.preferred(.subheadline).withWeight(.semibold) }
    /// Above and below the words.
    static var vertical: CGFloat { dp(10) }
    /// Before the words and after the last thing in the row.
    static var side: CGFloat { dp(20) }
}

final class HQToast: UIView {
    /// How long a toast stays: by its words (`seconds(for:)`), a given time, or until it is taken down.
    enum Duration: Equatable {
        case auto
        case seconds(TimeInterval)
        case untilDismissed
    }

    /// The one clock: 2 s for a word or two ("Copied"), 3 s for a sentence, 5 s for a long one; 4 s with an action
    /// (Undo). At accessibility text sizes the toast's clock makes any of these at least 8 s (`UndoPillClock`).
    nonisolated static func seconds(for text: String, detail: String? = nil, action: Bool) -> TimeInterval {
        let length = text.count + (detail?.count ?? 0)
        let reading: TimeInterval = length > 80 ? 5 : length > 24 ? 3 : 2
        return action ? max(4, reading) : reading
    }

    /// Whether the Talk "away" pill is up over the tab bar (it takes the place; the Undo pill waits). Tests replace it.
    static var awayPillShowing: () -> Bool = { TalkAwayPill.isShowing }
    /// The clock's "now" (tests replace it).
    static var now: () -> Date = { Date() }
    // Hosts own their toasts. Keep only weak references here so closing a window releases its pending work.
    private struct Reference { weak var toast: HQToast? }
    private static var active: [Reference] = []
    private static var presentations: [HQToast] {
        active.removeAll { $0.toast == nil }
        return active.compactMap(\.toast)
    }

    /// The last window's recovery action takes precedence over a short acknowledgement beside it.
    static var current: HQToast? {
        guard let last = presentations.last, let view = last.superview else { return nil }
        return recovery(in: view) ?? last
    }

    private static func local(to view: UIView) -> [HQToast] {
        presentations.filter { toast in
            if let window = view.window { return toast.window === window }
            return toast.superview === view
        }
    }

    static func recovery(in view: UIView) -> HQToast? {
        local(to: view).last { $0.undoable }
    }

    private static func isKey(_ window: UIWindow) -> Bool {
        #if targetEnvironment(macCatalyst)
        return window.hqIsAppKitKey
        #else
        return window.isKeyWindow
        #endif
    }

    /// The callbacks own this batch. Other Undo actions stay independent even in the same window.
    weak var chatDeletes: DeferredDelete.Batch?

    private let glass: UIVisualEffectView = {
        let effect = UIGlassEffect(style: .regular)
        effect.isInteractive = true
        let view = UIVisualEffectView(effect: effect)
        view.cornerConfiguration = .capsule()
        return view
    }()
    /// The glass is a 22 pt card (two lines), not a capsule: the Mac's backing follows its shape.
    private var roundedCard = false
    private let label = UILabel()
    private let button = UIButton(type: .system).hqPad()
    private let dot = UILabel()
    /// The symbol before the words ("checkmark" on "Copied").
    private var symbolView: UIImageView?
    /// The smaller lines under the words (the way back, the detail).
    private var lines: [UILabel] = []
    private let wayBack: String?
    private var onUndo: (() -> Void)?
    /// Runs once on dismissal without using the action. Acknowledgements never dismiss recovery.
    private var onExpire: (() -> Void)?
    private var finished = false
    /// Stays until `dismiss` (a "Preparing…" toast that the answer takes down).
    private var sticky = false
    private var timer: Timer?
    private let originalDuration: TimeInterval
    private(set) var clock = UndoPillClock(duration: 4, accessibilitySize: false)
    /// The page the change was made on: a pill that waited out the away pill is dropped if that page has gone.
    private weak var origin: UIViewController?
    private var awayObserver: NSObjectProtocol?
    private var announced = false
    /// What VoiceOver hears when the pill shows: the words, the way back and the detail line.
    private var announcement = ""
    /// On screen (not waiting behind the away pill).
    var isOnShow: Bool { !isHidden && superview != nil }

    /// Shows a toast over `host` (its tab controller's view, or the host's own view: a sheet, a pane). `action`: a
    /// button after the words ("Undo", "Show"). A new notice replaces other notices in this window only.
    @discardableResult
    static func show(_ text: String, symbol: String? = nil, detail: String? = nil,
                     action: (title: String, run: () -> Void)? = nil, duration: Duration = .auto,
                     in host: UIViewController?, lift: CGFloat = 0, identifier: String? = nil,
                     onExpire: (() -> Void)? = nil) -> HQToast? {
        present(text, symbol: symbol, wayBack: nil, showsWayBack: false, detail: detail, actionTitle: action?.title,
                duration: duration, in: host, lift: lift, identifier: identifier, onAction: action?.run, onExpire: onExpire)
    }

    /// Shows a toast over the screen `view` belongs to (the chat, the sheet it was asked from, a window's top screen).
    @discardableResult
    static func show(_ text: String, symbol: String? = nil, detail: String? = nil,
                     action: (title: String, run: () -> Void)? = nil, duration: Duration = .auto,
                     over view: UIView?, lift: CGFloat = 0, identifier: String? = nil) -> HQToast? {
        show(text, symbol: symbol, detail: detail, action: action, duration: duration, in: controller(for: view), lift: lift,
             identifier: identifier)
    }

    /// Shared Copy acknowledgement for controls without their own feedback. No host uses the key window.
    @discardableResult
    static func copied(_ text: String = "Copied", in host: UIViewController? = nil, lift: CGFloat = 0) -> HQToast? {
        show(text, symbol: "checkmark", in: host ?? frontController(), lift: lift, identifier: "toast.copied")
    }

    /// `copied` over the screen `view` belongs to.
    @discardableResult
    static func copied(_ text: String = "Copied", over view: UIView?) -> HQToast? {
        copied(text, in: controller(for: view) ?? frontController())
    }

    /// The screen a view belongs to: its nearest controller, or for a window the top screen presented in it.
    static func controller(for view: UIView?) -> UIViewController? {
        guard let view else { return nil }
        if let window = view as? UIWindow { return MenusSheet.top(window.rootViewController) }
        var responder: UIResponder? = view
        while let next = responder {
            if let controller = next as? UIViewController { return controller }
            responder = next.next
        }
        return nil
    }

    /// The key window's top screen (a toast asked for from SwiftUI with nothing to hang it on).
    static func frontController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { isKey($0) } ?? scenes.first?.windows.first
        return MenusSheet.top(window?.rootViewController)
    }

    /// Shows a pill over `host` (a tab controller's view, or any view with a tab bar above its bottom) for `duration`
    /// seconds (at least 8 at accessibility text sizes). UX study #152: every "did X · Undo" notice is this pill —
    /// `detail` is a line under the words (Kanban's "Archived tasks are on the desktop board."), `actionTitle` the
    /// button's word when it is not Undo (Artifacts' "Downloading … · Cancel"). `showsWayBack`: the way back is also
    /// drawn, a smaller line under the words (else only VoiceOver reads it).
    @discardableResult
    static func show(label: String, wayBack: String? = nil, showsWayBack: Bool = false, detail: String? = nil,
                     actionTitle: String = "Undo", duration: TimeInterval = 4, in host: UIViewController?,
                     showsUndo: Bool = true,   // [groups] false: a plain notice ("“Launch Room” was deleted.")
                     onExpire: (() -> Void)? = nil,
                     onUndo: @escaping () -> Void) -> HQToast? {
        present(label, symbol: nil, wayBack: wayBack, showsWayBack: showsWayBack, detail: detail,
                actionTitle: showsUndo ? actionTitle : nil, duration: .seconds(duration), in: host, lift: 0, identifier: nil,
                onAction: onUndo, onExpire: onExpire)
    }

    private static func present(_ text: String, symbol: String?, wayBack: String?, showsWayBack: Bool, detail: String?,
                                actionTitle: String?, duration asked: Duration, in host: UIViewController?, lift: CGFloat,
                                identifier: String?, onAction: (() -> Void)?, onExpire: (() -> Void)?) -> HQToast? {
        let origin = host
        guard let (host, view, paneBar) = target(in: host) else { onExpire?(); return nil }
        // [Mac AAA rest 2026-11-17] Asked to show over a chat itself (or its pane's stack, or the tab whose chat is in
        // front), it stands above that chat's message box: at the foot it lay across the box.
        let messageBar = paneBar ?? chatOnShow(origin: origin, host: host)?.composer
        let existing = local(to: view)
        // Keep each recovery action on its own clock. Copy can still show a checkmark and announce its result.
        for notice in existing where notice.button.isHidden { notice.dismiss(animated: false) }
        var duration: TimeInterval
        switch asked {
        case .auto: duration = seconds(for: text, detail: detail, action: actionTitle != nil)
        case .seconds(let given): duration = given
        case .untilDismissed: duration = 0
        }
        #if DEBUG
        // [sessions-m9] UI tests (`-HQDebugUndoSeconds 30`): a busy simulator can take longer than the pill lasts to
        // answer the queries a test makes before it presses Undo. `-HQDebugHUDSeconds` / `-HQPagesHUDSeconds`: the
        // same for a toast without an action (the old HUDs' keys).
        let defaults = UserDefaults.standard
        duration = max(duration, defaults.double(forKey: actionTitle != nil ? "HQDebugUndoSeconds" : "HQDebugHUDSeconds"))
        if actionTitle == nil { duration = max(duration, defaults.double(forKey: "HQPagesHUDSeconds")) }
        #endif
        let pill = HQToast(label: text, symbol: symbol, wayBack: wayBack, showsWayBack: showsWayBack, detail: detail,
                           actionTitle: actionTitle ?? "Undo", duration: duration, showsUndo: actionTitle != nil,
                           onUndo: onAction ?? {})
        pill.sticky = asked == .untilDismissed
        pill.onExpire = onExpire
        if let identifier { pill.accessibilityIdentifier = identifier }
        if actionTitle == nil {
            // No action: the toast is one element, its words its label (as the HUDs it replaced read in VoiceOver and tests).
            pill.isAccessibilityElement = true
            pill.accessibilityLabel = pill.label.accessibilityLabel
        }
        position(pill, in: host, view: view, messageBar: messageBar, lift: lift, above: existing)
        active.append(Reference(toast: pill))
        pill.origin = origin
        pill.begin()
        // [mac] Stress test 2026-10-28 #34: Edit › Undo (⌘Z) is the pill's Undo while it shows. [keys] 2026-11-14: through
        // the app's own Undo (`AppDelegate.undo`, `menuUndo`), which names it ("Undo Archive"); the window's undo manager
        // it used went unasked whenever nothing in the window had the keyboard, and the item stayed dimmed.
        return pill
    }

    /// A full-screen drawer can leave while its Undo is still counting down. Move just its active
    /// recovery actions to the uncovered page, preserving each clock, including accessibility pauses.
    static func moveRecovery(from source: UIViewController, to destination: UIViewController) {
        guard let old = source.viewIfLoaded, let window = old.window, destination.viewIfLoaded?.window === window,
              let (host, view, paneBar) = target(in: destination), view !== old, view.window === window, !view.isHidden else { return }
        let bar = paneBar ?? chatOnShow(origin: destination, host: host)?.composer
        let pills = local(to: view)
        for pill in pills where pill.undoable && pill.superview === old {
            pill.movingWithinWindow = true
            position(pill, in: host, view: view, messageBar: bar, lift: 0, above: pills.filter { $0 !== pill })
            pill.movingWithinWindow = false
            pill.origin = destination
        }
    }

    private static func position(_ pill: HQToast, in host: UIViewController, view: UIView, messageBar: UIView?,
                                 lift: CGFloat, above existing: [HQToast]) {
        pill.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pill)
        for recovery in existing where !recovery.button.isHidden && recovery.superview === view {
            // If an older action goes first, UIKit drops that constraint and the newer one settles into its place.
            pill.bottomAnchor.constraint(lessThanOrEqualTo: recovery.topAnchor, constant: -dp(8)).isActive = true
        }
        // [desktoplook] The bar the pill sits over must share the host's view tree (as `PagesHUD`): with Desktop Look
        // on, the system tab bar is hidden and not under `view`, and the docked bar stands in for it.
        let docked = view.subviews.last { $0 is DesktopTabBar && !$0.isHidden }
        // A floating system bar can sit outside the content view's hierarchy. UIKit's content guide
        // follows its occupied space, including when the bar moves to the top on iPad.
        let lowerEdge: NSLayoutYAxisAnchor
        if let docked {
            lowerEdge = docked.topAnchor
        } else if let tabs = host as? UITabBarController, !tabs.isTabBarHidden {
            lowerEdge = tabs.contentLayoutGuide.bottomAnchor
            // A compact floating bar can overlap that guide. The front page also reserves its actual
            // bottom inset. When a tab changes UIKit releases the constraint to the outgoing page.
            let selected = tabs.selectedViewController
            let front = (selected as? UINavigationController)?.topViewController ?? selected
            if let page = front?.viewIfLoaded, page.isDescendant(of: view) {
                pill.bottomAnchor.constraint(lessThanOrEqualTo: page.safeAreaLayoutGuide.bottomAnchor,
                                             constant: -dp(8) - lift).isActive = true
            }
        } else {
            lowerEdge = view.safeAreaLayoutGuide.bottomAnchor
        }
        let bottom = pill.bottomAnchor.constraint(equalTo: lowerEdge, constant: -dp(8) - lift)
        bottom.priority = .defaultHigh
        if let messageBar, messageBar.isDescendant(of: view) {
            // Over the message bar while the chat is there; at the foot should the chat go first.
            bottom.priority = .defaultLow
            pill.bottomAnchor.constraint(lessThanOrEqualTo: messageBar.topAnchor, constant: -dp(8)).isActive = true
        }
        NSLayoutConstraint.activate([
            bottom,
            // Both notices prefer the same bottom edge. A required ceiling prevents Copy's preferred
            // position from pushing Undo below that edge, including during a tab transition.
            pill.bottomAnchor.constraint(lessThanOrEqualTo: lowerEdge, constant: -dp(8) - lift),
            // Never under the keys.
            pill.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -dp(8)),
            pill.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            pill.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: dp(16)),
            pill.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -dp(16)),
        ])
        pill.wrapLines(within: view.bounds.width - dp(32))
    }

    /// Deferred actions must check the same surface that will actually host their Undo.
    static func target(in origin: UIViewController?) -> (controller: UIViewController, view: UIView, messageBar: UIView?)? {
        guard let host = origin?.tabBarController ?? origin, let view = host.view else { return nil }
        #if targetEnvironment(macCatalyst)
        // A list folded out of sight puts its pill above the visible pane's composer.
        if view.isHidden, let split = (host as? MainTabController)?.split, let pane = split.detail.viewIfLoaded, !pane.isHidden {
            return (split.detail, pane, (split.detail.topViewController as? ChatViewController)?.composer)
        }
        #endif
        return (host, view, nil)
    }

    /// The chat the toast was asked from, or the one in front on the host's stack (or its selected tab's).
    private static func chatOnShow(origin: UIViewController?, host: UIViewController) -> ChatViewController? {
        func front(_ controller: UIViewController?) -> ChatViewController? {
            if let chat = controller as? ChatViewController { return chat }
            if let navigation = controller as? UINavigationController { return navigation.topViewController as? ChatViewController }
            if let tabs = controller as? UITabBarController { return front(tabs.selectedViewController) }
            return nil
        }
        return front(origin) ?? front(origin?.navigationController) ?? front(host)
    }

    private init(label text: String, symbol: String? = nil, wayBack: String?, showsWayBack: Bool = false, detail: String?,
                 actionTitle: String, duration: TimeInterval, showsUndo: Bool = true, onUndo: @escaping () -> Void) {
        self.wayBack = wayBack
        self.onUndo = onUndo
        self.originalDuration = duration
        super.init(frame: .zero)
        accessibilityIdentifier = "undo-pill"
        #if targetEnvironment(macCatalyst)
        // [Mac AAA 2026-11-17] The page's colour under the glass, as the Find bar's: over a dark message the glass alone
        // took its colour and let its words read through. The glass keeps its rim and sheen on top.
        backgroundColor = HQPalette.page
        layer.cornerCurve = .continuous
        #endif
        addSubview(glass)
        glass.translatesAutoresizingMaskIntoConstraints = false
        label.text = text
        label.font = HQToastLook.font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HQPalette.label
        label.numberOfLines = 2
        label.isAccessibilityElement = true
        // [keys] 2026-11-14: a full stop between the parts only where one doesn't end its own sentence (the way back
        // ends in "." and VoiceOver read "Archived.. Undo").
        label.accessibilityLabel = BotList.spoken([text, wayBack].compactMap { $0 })
        announcement = BotList.spoken([text, wayBack, detail].compactMap { $0 })
        var config = UIButton.Configuration.plain()
        config.title = actionTitle
        config.baseForegroundColor = HQPalette.tint
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var next = attributes
            next.font = HQToastLook.actionFont
            return next
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: dp(10), leading: dp(8), bottom: dp(10), trailing: dp(14))
        button.configuration = config
        button.accessibilityIdentifier = "undo-pill.undo"
        PointerEffects.outline(button) { [weak button] in
            guard let button else { return nil }
            let box = button.bounds
            guard box.width > 12, box.height > 12 else { return nil }
            let rtl = button.effectiveUserInterfaceLayoutDirection == .rightToLeft
            let rect = box.inset(by: UIEdgeInsets(top: dp(6), left: rtl ? 8 : 2, bottom: dp(6), right: rtl ? 2 : 8))
            guard rect.width > 0, rect.height > 0 else { return nil }
            return PointerEffects.Outline(rect: rect, radius: HQShape.radius(rect.height / 2, .capsule))
        }
        // A long name wraps the words; "Undo" keeps its width.
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        // Over the row's rule for wrapping text (priority 950, which folded "Deleted “Plain words”" onto two short
        // lines in a 620 pt sheet on the Mac); it wraps at the width `wrapLines` gives it, and still yields to Undo.
        label.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
        button.addAction(UIAction { [weak self] _ in self?.undo() }, for: .primaryActionTriggered)
        dot.text = "·"
        dot.textColor = HQPalette.label3
        dot.font = HQFont.preferred(.subheadline)
        dot.isAccessibilityElement = false
        dot.setContentCompressionResistancePriority(.required, for: .horizontal)
        dot.setContentHuggingPriority(.required, for: .horizontal)
        // Smaller lines under the words: [sessions] the way back drawn (the words' own element already reads it to
        // VoiceOver), and the detail line.
        let lines: [(text: String, spoken: Bool)] = [showsWayBack ? wayBack.map { ($0, false) } : nil,
                                                     detail.map { ($0, true) }].compactMap { $0 }
        var words: UIView = label
        if !lines.isEmpty {
            // Two lines make the capsule a rounded card (as the HUD's was).
            let under = lines.map { line -> UILabel in
                let lineLabel = UILabel()
                lineLabel.text = line.text
                lineLabel.font = HQFont.preferred(.footnote)
                lineLabel.adjustsFontForContentSizeCategory = true
                lineLabel.textColor = HQPalette.label2
                lineLabel.numberOfLines = 0
                // Over the row's own rule for wrapping text (the words at most half its width, priority 950); it
                // wraps at the width `wrapLines` gives it instead.
                lineLabel.setContentCompressionResistancePriority(.required - 1, for: .horizontal)
                lineLabel.isAccessibilityElement = line.spoken
                return lineLabel
            }
            self.lines = under
            let stack = UIStackView(arrangedSubviews: [label] + under)
            stack.axis = .vertical
            stack.spacing = 1
            stack.alignment = .leading
            stack.isLayoutMarginsRelativeArrangement = showsUndo   // without Undo the row has these margins
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: dp(10), leading: 0, bottom: dp(10), trailing: 0)
            words = stack
            glass.cornerConfiguration = .uniformCorners(radius: .fixed(dp(22)))
            roundedCard = true
        }
        var leading: [UIView] = []
        if let symbol {
            let image = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .medium)))
            image.tintColor = HQPalette.label
            image.contentMode = .center
            image.isAccessibilityElement = false
            image.setContentHuggingPriority(.required, for: .horizontal)
            image.setContentCompressionResistancePriority(.required, for: .horizontal)
            symbolView = image
            leading.append(image)
        }
        let row = UIStackView(arrangedSubviews: leading + [words, dot, button])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = dp(6)
        if showsUndo && !DeviceWord.isMac {
            NSLayoutConstraint.activate([
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: HQButtonMetrics.touchHeight),
                button.heightAnchor.constraint(greaterThanOrEqualToConstant: HQButtonMetrics.touchHeight),
            ])
        }
        if let symbolView { row.setCustomSpacing(dp(8), after: symbolView) }
        if !showsUndo {   // [groups] nothing to undo: the words alone, with the pill's own side padding
            dot.isHidden = true
            button.isHidden = true
            row.isLayoutMarginsRelativeArrangement = true
            row.directionalLayoutMargins = NSDirectionalEdgeInsets(top: dp(10), leading: 0, bottom: dp(10), trailing: dp(20))
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(row)
        NSLayoutConstraint.activate([
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            row.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            row.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor, constant: dp(20)),
            row.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            heightAnchor.constraint(greaterThanOrEqualToConstant: dp(44)),
        ])
        // A resting finger holds it.
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(holding(_:)))
        hold.minimumPressDuration = 0
        hold.cancelsTouchesInView = false
        hold.delegate = self
        addGestureRecognizer(hold)
        // [mac] Stress test 2026-10-28 #34: the pointer resting on it holds it, as a finger does.
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovering(_:)))
        addGestureRecognizer(hover)
        clock = UndoPillClock(duration: duration,
                              accessibilitySize: UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory
                                || UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory)
        // The Undo button says what it undoes (`undo-pill.tsx`: "<label>. <way back> Undo").
        button.accessibilityLabel = BotList.spoken([text, wayBack, detail].compactMap { $0 } + [actionTitle])
        undoable = showsUndo && actionTitle == "Undo"
        undoName = Self.actionName(for: text)
        // [botslist] The away pill showing or going (`TalkAwayPill.changed`): this pill gives it the place and comes back after.
        awayObserver = NotificationCenter.default.addObserver(forName: TalkAwayPill.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.awayChanged() }
        }
        // A block observer on the main queue (a main-actor selector observer traps if a post ever comes off main).
        focusObserver = NotificationCenter.default.addObserver(forName: UIAccessibility.elementFocusedNotification, object: nil,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.focusChanged(UIAccessibility.focusedElement(using: .notificationVoiceOver) as AnyObject?)
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    #if targetEnvironment(macCatalyst)
    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = roundedCard ? 22 : bounds.height / 2   // [Mac AAA 2026-11-17] the backing in the glass's shape
    }
    #endif

    private var focusObserver: NSObjectProtocol?
    /// The pill takes Undo back (not a plain notice, not Cancel).
    private var undoable = false
    /// What Edit › Undo names: "Archive" for "Archived “Plans”" (`actionName`).
    private(set) var undoName: String?

    /// [keys] 2026-11-14 (Mac full pass, round 3): the pill on show whose Undo Edit › Undo (⌘Z) runs. Edit › Undo was
    /// dimmed after Archive in Sessions: nothing had the keyboard, so the menu asked only the app, which had no undo.
    static var menuUndo: HQToast? {
        presentations.last { pill in
            guard pill.isOnShow, pill.undoable, pill.onUndo != nil, let window = pill.window else { return false }
            return isKey(window)
        }
    }

    /// Grow the existing action in place, keeping focus and all active pauses while giving the whole batch a fresh clock.
    func updateChatDeletes(count: Int) {
        guard !finished, count > 1, let view = superview else { return }
        let text = "\(count) Chats Deleted"
        label.text = text
        label.accessibilityLabel = text
        button.configuration?.title = "Undo All"
        announcement = BotList.spoken([text, "Undo All"])
        button.accessibilityLabel = announcement
        undoName = "Delete Chats"
        wrapLines(within: view.bounds.width - dp(32))
        if announced { HQAnnounce.say(announcement) }
        let holds = clock.holds
        clock = UndoPillClock(duration: originalDuration, accessibilitySize: traitCollection.preferredContentSizeCategory.isAccessibilityCategory)
        for hold in holds { clock.hold(hold, now: Self.now()) }
        resumeClock()
    }

    private var movingWithinWindow = false

    /// Losing the presenting surface cannot serve as permission to commit a destructive change.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, !movingWithinWindow, !finished, let chatDeletes {
            onExpire = nil
            finish()
            isHidden = true
            chatDeletes.undo()
            // UIKit can still be detaching this view's ancestors. Remove the spent pill after that move.
            if superview != nil { DispatchQueue.main.async { [weak self] in self?.removeFromSuperview() } }
        }
    }

    /// Edit › Undo: the pill's Undo button.
    func undoFromMenu() { undo() }

    /// The verb a pill's words begin with, as Edit › Undo names it ("Undo Archive"): nil when the words don't start
    /// with one the app uses.
    nonisolated static func actionName(for label: String) -> String? {
        let verbs: [(String, String)] = [("Chat Deleted", "Delete Chat"), ("Archived", "Archive"), ("Unarchived", "Unarchive"), ("Hidden", "Hide"),
                                         ("Deleted", "Delete"), ("Unpinned", "Unpin"), ("Pinned", "Pin"),
                                         ("Dismissed", "Dismiss"), ("Marked Done", "Mark Done"), ("Head Reset", "Reset Head"),
                                         ("Moved", "Move"), ("Renamed", "Rename"), ("Removed", "Remove")]
        return verbs.first { label == $0.0 || label.hasPrefix($0.0 + " ") }?.1
    }

    isolated deinit {
        timer?.invalidate()
        if let focusObserver { NotificationCenter.default.removeObserver(focusObserver) }
        if let awayObserver { NotificationCenter.default.removeObserver(awayObserver) }
    }

    /// The lines under the words wrap at the width the pill can have. Left to the row, "Archived tasks are on the
    /// desktop board." folded into four short lines whatever the room (seen on the Mac, 2026-10-23).
    private func wrapLines(within width: CGFloat) {
        let symbol = symbolView.map { $0.intrinsicContentSize.width + dp(8) } ?? 0
        let beside = (button.isHidden ? 18 : dot.intrinsicContentSize.width + button.intrinsicContentSize.width + dp(12)) + symbol
        for line in lines { line.preferredMaxLayoutWidth = max(120, width - 18 - beside) }
        label.preferredMaxLayoutWidth = max(120, width - dp(18) - beside)
    }

    /// Shows now, or waits (not drawn, clock not started) while the away pill has the place.
    private func begin() {
        if Self.awayPillShowing() {
            isHidden = true
            clock.hold(.away, now: Self.now())
        } else {
            appear()
        }
    }

    /// The away pill temporarily occupies the same space. Undo can return in its window after switching tabs.
    func awayChanged() {
        guard !finished else { return }
        let away = Self.awayPillShowing()
        if away, !clock.holds.contains(.away) {
            clock.hold(.away, now: Self.now())
            timer?.invalidate(); timer = nil
            guard !HQMotion.reduced else { isHidden = true; return }
            UIView.animate(withDuration: HQMotion.fade, animations: { self.alpha = 0 }, completion: { _ in   // motion-ok: a fade
                if self.clock.holds.contains(.away) { self.isHidden = true }
            })
        } else if !away, clock.holds.contains(.away) {
            if !undoable, let origin, origin.viewIfLoaded?.window == nil { dismiss(animated: false); return }
            isHidden = false
            _ = clock.release(.away, now: Self.now())
            appear()
        }
    }

    private func appear() {
        alpha = 0
        transform = CGAffineTransform(translationX: 0, y: 12)
        UIView.animate(withDuration: HQMotion.reduced ? 0.01 : 0.28, delay: 0, options: [.curveEaseOut]) {
            self.alpha = 1
            self.transform = .identity
        }
        if !announced { announced = true; HQAnnounce.say(announcement) }   // once, not again after a wait
        resumeClock()
    }

    /// Runs the clock for what is left of it (a hold keeps the remainder: it resumes, it does not start over).
    private func resumeClock() {
        timer?.invalidate(); timer = nil
        guard !sticky, let left = clock.resume(now: Self.now()) else { return }
        arm(left)
    }

    private func arm(_ seconds: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: max(0.01, seconds), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss(animated: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func setHold(_ hold: UndoPillClock.Hold, _ on: Bool) {
        guard !finished else { return }
        if on {
            guard !clock.holds.contains(hold) else { return }
            clock.hold(hold, now: Self.now())
            timer?.invalidate(); timer = nil
        } else {
            guard clock.holds.contains(hold) else { return }
            if let left = clock.release(hold, now: Self.now()), !sticky { arm(left) }
        }
    }

    @objc private func holding(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began: setHold(.finger, true)          // on touch-down (the recogniser's press time is zero)
        case .ended, .cancelled, .failed: setHold(.finger, false)
        default: break
        }
    }

    @objc private func hovering(_ gesture: UIHoverGestureRecognizer) {
        switch gesture.state {
        case .began, .changed: setHold(.pointer, true)
        default: setHold(.pointer, false)
        }
    }

    private func focusChanged(_ focused: AnyObject?) {
        let inside = (focused as? UIView).map { $0.isDescendant(of: self) } ?? false
        setHold(.voiceOver, inside)
    }

    private func undo() {
        let action = onUndo
        onUndo = nil
        onExpire = nil   // the action was used: nothing expires
        // A light tap that the change was taken back (the pill going is the rest of the answer). Only when there was
        // something to undo: a second press while the pill fades plays nothing.
        if action != nil { Haptics.play(.light) }
        dismiss(animated: true)
        action?()
    }

    private func finish() {
        finished = true
        Self.active.removeAll { $0.toast == nil || $0.toast === self }
        onUndo = nil
        isUserInteractionEnabled = false
        timer?.invalidate()
        timer = nil
    }

    func dismiss(animated: Bool) {
        guard !finished else { return }
        finish()
        // Gone without its action used: a change that waited for this runs now (once).
        if let expire = onExpire { onExpire = nil; expire() }
        guard animated, !HQMotion.reduced, !isHidden else { removeFromSuperview(); return }
        UIView.animate(withDuration: HQMotion.fade, animations: { self.alpha = 0 }, completion: { _ in self.removeFromSuperview() })
    }
}

extension HQToast: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        if let made = HQFont.portalWeighted(self, weight) { return made }   // [portal] Mona Sans, by its axis
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
