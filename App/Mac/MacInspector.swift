#if targetEnvironment(macCatalyst)
import SwiftUI
import UIKit

/// [mac-layout] Owner 2026-11-03 (the Mac layout study, "I'd like to see it all built"): the inspector, a panel at the
/// chat's trailing edge that ⌘I (Chat › Inspector) and the bar's ◨ button show and hide, as Linear's details, Slack's
/// thread pane and Keynote's inspector do. Its tabs show the chat on show beside it, live: Info (what the Chat Info
/// sheet showed), Steps (the latest turn's, as the thinking row's sheet), Files (the chat's folder, when it has one)
/// and Helpers (the turn's subagents, each with its page). [bot-chat-sessions] And Chats: every chat of the bot's
/// (`BotChatsPanel`).
/// Detail stays beside the chat instead of covering it; closed, the chat has the whole width.
final class MacInspector: UIViewController {
    enum Tab: Int, CaseIterable {
        case info, steps, files, helpers
        /// [bot-chat-sessions] Every chat of the bot's whose chat is beside the panel (last: the tab kept across
        /// launches is stored by number).
        case chats
        var title: String {
            switch self {
            case .info: "Info"
            case .steps: "Steps"
            case .files: "Files"
            case .helpers: "Helpers"
            case .chats: "Chats"
            }
        }
    }

    /// [mac-ui-issues] Owner 2026-11-09 ("awkwardly sized"): the panel was a fixed 340 pt (about 260 on screen, the app
    /// draws at 77 %), too tight for a folder's path or a file's name and kind. It opens at 380 now and its edge drags,
    /// as the list's does (`RootSplitController`'s grip): from 340 to 640, kept across launches. In a window too small
    /// for the width it was dragged to, it takes what fits (never under 340: then it waits, as before).
    /// [breathing-room] 400 (was 380): its five tabs ran edge to edge at 380, the Hermes Look's worst.
    static let defaultWidth: CGFloat = MacIdiom.pt(400)
    static let narrowest: CGFloat = MacIdiom.pt(360)
    static let widest: CGFloat = MacIdiom.pt(640)
    /// [preview-tab] The docked In-App Browser gets a wider default and drag range beside the chat.
    static let browserDefaultWidth: CGFloat = MacIdiom.pt(540)
    static let browserWidest: CGFloat = MacIdiom.pt(880)
    private static let widthKey = MacSavedWidth.key("HQMacInspectorWidth")
    private static let browserWidthKey = MacSavedWidth.key("HQMacBrowserPaneWidth")
    /// The width the person left it at.
    static var chosenWidth: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: widthKey)
            return stored > 0 ? min(max(CGFloat(stored), narrowest), widest) : defaultWidth
        }
        set { UserDefaults.standard.set(Double(min(max(newValue, narrowest), widest)), forKey: widthKey) }
    }
    /// The width the person left the docked In-App Browser at.
    static var browserChosenWidth: CGFloat {
        get {
            let stored = UserDefaults.standard.double(forKey: browserWidthKey)
            return stored > 0 ? min(max(CGFloat(stored), narrowest), browserWidest) : browserDefaultWidth
        }
        set { UserDefaults.standard.set(Double(min(max(newValue, narrowest), browserWidest)), forKey: browserWidthKey) }
    }
    /// Whether the user has explicitly dragged the docked In-App Browser to a custom width.
    static var hasCustomBrowserWidth: Bool {
        UserDefaults.standard.double(forKey: browserWidthKey) > 0
    }
    /// Whether the panel is currently showing the docked collaborative In-App Browser.
    var isShowingBrowser: Bool { browserView != nil && !Self.taskMode }
    /// The preferred width for whatever mode the panel is in now.
    var activeChosenWidth: CGFloat {
        if let dragWidthOverride { return dragWidthOverride }
        return isShowingBrowser ? Self.browserChosenWidth : Self.chosenWidth
    }
    /// The edge was dragged: the split lays the panes out again, at once.
    var onWidthChange: (() -> Void)?
    private let grip = UIView()
    private var dragStart: CGFloat = 0
    private var dragWidthOverride: CGFloat?
    private var dragging = false
    private var gripHovered = false

    private static let shownKey = "HQMacInspectorShown"
    private static let tabKey = "HQMacInspectorTab"
    /// Open or closed, kept across launches as the sidebar's fold is.
    static var isShown: Bool {
        get {
            // [tasks-first] Beside a task the pane is the bot's conversation: open unless it was closed there. Its
            // own switch, so closing the inspector beside a chat doesn't hide a task's teammate (and the other way).
            if taskMode { return UserDefaults.standard.object(forKey: paneKey) as? Bool ?? true }
            return UserDefaults.standard.bool(forKey: shownKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: taskMode ? paneKey : shownKey) }
    }

    private(set) var shownTab: Tab = Tab(rawValue: UserDefaults.standard.integer(forKey: tabKey)) ?? .info
    private weak var chat: ChatViewController?
    /// [tasks-first] Step 5 (owner 2026-11-12, mockup 6-mac: "The right pane is your teammate: the whole conversation
    /// … Today that pane shows No Helpers"): beside a task's page the pane holds the task's chat itself, under the
    /// bot's name, in place of the tabs.
    private var taskChat: ChatViewController?
    private static var taskMode = false
    static let taskShownKey = "HQMacTaskChatShown"
    /// [goals step 5] Beside a goal with a lead: its own open state, apart from a task's.
    static let goalShownKey = "HQMacGoalChatShown"
    private static var paneKey = taskShownKey
    private let taskTitle = UILabel()

    /// The task on show has a bot (or none, or no task is on show): its chat fills the pane. [goals step 5] A goal with
    /// a lead does the same, with `shownKey` its own.
    func followTask(_ next: ChatViewController?, name: String, shownKey: String = MacInspector.taskShownKey) {
        guard next !== taskChat else { return }
        let was = Self.isShown
        clear()
        taskChat = next
        Self.taskMode = next != nil
        if next != nil { Self.paneKey = shownKey }
        taskTitle.text = name
        if isViewLoaded {
            followLook()
            fill()
        }
        if was != Self.isShown || next != nil || was { onShownChange?() }
    }
    /// [threads] A thread of the chat beside the pane (docs/spec/3x-threads.md §6): its own chat fills the pane in place
    /// of the tabs, under its title, so the main chat stays in view; ✕ brings the tabs back.
    private var threadChat: ChatViewController?
    private let threadRow = UIStackView()
    private let threadTitle = UILabel()
    /// The thread's chat on show in the pane, if any.
    var shownThread: ChatViewController? { threadChat }
    /// The pane went back to its tabs (✕, or the chat beside it changed).
    var onThreadClosed: (() -> Void)?

    func showThread(_ next: ChatViewController, name: String, reopen: ((ChatViewController) -> Void)? = nil) {
        clear()
        threadChat = next
        threadTitle.text = name
        reopenShown = reopen
        if !Self.isShown {
            Self.isShown = true
            if takesRoom?() == false { _ = makeRoom?() }
            onShownChange?()
        } else if takesRoom?() == false, makeRoom?() == true {
            onShownChange?()
        }
        if isViewLoaded {
            followLook()
            fill()
        }
    }

    /// Its short title arrived.
    func renameThread(_ name: String) { if threadChat != nil { threadTitle.text = name } }

    @objc func closeThread() {
        guard threadChat != nil else { return }
        reopenShown = nil   // [tab-memory] closed on purpose: not brought back
        clear()
        threadChat = nil
        onThreadClosed?()
        if isViewLoaded {
            followLook()
            fill()
        }
    }

    /// [browser-dock] Unified Browser pane docked beside the chat in place of the Inspector tabs (hosts Watch Browser
    /// by default, or a bot-opened `desktop_preview`); Pop Out moves it into its own window, ✕ closes it back to chat
    /// (restoring whether the inspector was open before and bringing back any auto-collapsed list column).
    private var browserView: UIViewController?
    private var inspectorWasShownBeforeBrowser = false
    private let browserRow = UIStackView()
    private let browserTitle = UILabel()
    var shownBrowser: UIViewController? { browserView }
    var onBrowserClosed: (() -> Void)?
    var onPopOutBrowser: (() -> Void)?

    func showBrowser(_ next: UIViewController, title: String, popOut: (() -> Void)? = nil, onClosed: (() -> Void)? = nil,
                     reopen: ((ChatViewController) -> Void)? = nil) {
        let replacing = browserView != nil && browserView !== next
        let previousClosed = replacing ? onBrowserClosed : nil
        let alreadyBrowser = browserView != nil
        if !alreadyBrowser {
            inspectorWasShownBeforeBrowser = Self.isShown
        }
        clear()
        if threadChat != nil {
            threadChat = nil
            onThreadClosed?()
        }
        browserView = next
        onPopOutBrowser = popOut
        onBrowserClosed = onClosed
        reopenShown = reopen
        browserTitle.text = title
        if !Self.isShown {
            Self.isShown = true
            if takesRoom?() == false { _ = makeRoom?() }
            onShownChange?()
        } else {
            if takesRoom?() == false { _ = makeRoom?() }
            onShownChange?()
        }
        if isViewLoaded {
            followLook()
            fill()
        }
        previousClosed?()
    }

    func renameBrowser(_ title: String) {
        if browserView != nil { browserTitle.text = title }
    }

    @objc func popOutBrowser() {
        onPopOutBrowser?()
    }

    @objc func closeBrowser() {
        guard browserView != nil else { return }
        reopenShown = nil   // [tab-memory] closed, popped out or with no room: not brought back
        let closed = onBrowserClosed
        clear()
        browserView = nil
        onPopOutBrowser = nil
        onBrowserClosed = nil
        let restore = inspectorWasShownBeforeBrowser
        inspectorWasShownBeforeBrowser = false
        Self.isShown = restore
        onShownChange?()
        if isViewLoaded {
            followLook()
            if restore { fill() }
        }
        closed?()
    }

    private var content: UIViewController?
    private let tabs = NativeInspectorTabs(titles: Tab.allCases.map(\.title))
    private let tabUnderline = UIView()
    /// Mac polish #62: the Desktop Look's outlined strip in the segments' place, as Artifacts' filter and Bot Info's
    /// tabs are; `tabsRow` holds whichever the look shows.
    private let tabsRow = UIStackView()
    private var strip: UIHostingController<InspectorTabStrip>?
    private let stripChoice = InspectorTabChoice()
    private let holder = UIView()
    private let edge = UIView()
    /// [mac-ui-issues] Desktop Look: the chat bar's frosted band stopped at the panel's edge. The same band (the frost
    /// over the chat's page colour) runs across the panel's top, as tall as the chat's bar (`bandBottom`, from the split).
    private let band = UIView()
    private let bandFrost = DesktopFrostView()
    private lazy var bandHeight = band.heightAnchor.constraint(equalToConstant: 0)
    var bandBottom: CGFloat = 0 {
        didSet {
            guard isViewLoaded, bandBottom != oldValue else { return }
            bandHeight.constant = bandBottom + (bandBottom > 0 ? stripHeight : 0)
            placeRule()
            alignTabs()
        }
    }
    /// [Mac AAA 2026-11-16] The rule under the tabs ends the window's top row where the chat's bar does (the bar's
    /// own line in the iOS look light, the frosted band's edge in the Desktop Look): it stood 7 pt above them, so the
    /// top row had two lines at two heights. With no bar beside it, 10 pt under the tabs as before.
    private let rule = UIView()
    private lazy var ruleUnderTabs = rule.topAnchor.constraint(equalTo: tabsRow.bottomAnchor, constant: dp(10))
    private lazy var ruleOnBar = rule.topAnchor.constraint(equalTo: view.topAnchor, constant: 0)   // just under the bar, where its line is drawn
    /// [mac-ui-audit 2026-12-04] Owner picked "option 1": with the chat's row of chips showing under its bar, the rule
    /// runs on from the strip's own line under that row (`stripHeight` below the bar), so the window's top has one
    /// line, not two at two heights. The tabs' underline stays under the tabs (`placeTabUnderline`).
    var stripHeight: CGFloat = 0 {
        didSet {
            guard isViewLoaded, stripHeight != oldValue else { return }
            bandHeight.constant = bandBottom + (bandBottom > 0 ? stripHeight : 0)   // the Desktop Look's band runs on with the strip's frost
            placeRule()
            alignTabs()
            view.setNeedsLayout()
        }
    }
    private func placeRule() {
        let onBar = bandBottom > 0
        ruleOnBar.constant = bandBottom + (onBar ? stripHeight : 0)
        if !onBar { ruleOnBar.isActive = false }
        ruleUnderTabs.isActive = !onBar
        ruleOnBar.isActive = onBar
    }
    /// [mac-ten] Owner 2026-11-11 ("weird UI issues"): the tabs stood 4 pt lower than the buttons of the chat's bar
    /// beside them (12 pt under the window's toolbar height, whatever the bar's own middle was), so the window's top
    /// row had two baselines. They are centred on the middle of the bar's row of buttons (from the split, in the
    /// panel's own points); with no bar on show they keep the 12 pt.
    var barMiddle: CGFloat = 0 { didSet { if isViewLoaded, barMiddle != oldValue { alignTabs() } } }
    private lazy var tabsOnBar = tabsRow.centerYAnchor.constraint(equalTo: view.topAnchor, constant: 0)
    private lazy var tabsAboveRule = tabsRow.bottomAnchor.constraint(equalTo: rule.topAnchor, constant: -dp(4))
    private lazy var tabsUnderToolbar = tabsRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: dp(12))
    private func alignTabs() {
        let showsTabStrip = !Self.taskMode && threadChat == nil && browserView == nil
        let dockOnRule = showsTabStrip && bandBottom > 0 && stripHeight > 0
        let onBar = !dockOnRule && barMiddle > 0
        tabsAboveRule.constant = Theme.isDesktop ? -dp(7) : -dp(3)
        tabsOnBar.constant = barMiddle
        if !dockOnRule { tabsAboveRule.isActive = false }
        if !onBar { tabsOnBar.isActive = false }
        tabsUnderToolbar.isActive = !dockOnRule && !onBar
        tabsOnBar.isActive = onBar
        tabsAboveRule.isActive = dockOnRule
    }
    private let empty = InspectorEmptyView(symbol: "info.circle", title: "", hint: "")
    private(set) var themeObserver: NSObjectProtocol?

    isolated deinit {
        if let themeObserver { NotificationCenter.default.removeObserver(themeObserver) }
    }

    /// The inspector beside `screen`, when the window has room for one (two panes, the chat in the right one).
    static func beside(_ screen: UIViewController) -> MacInspector? {
        var at: UIViewController? = screen
        while let next = at, !(next is RootSplitController) { at = next.parent }
        guard let split = at as? RootSplitController, split.canShowInspector, split.detail.viewControllers.contains(screen) else { return nil }
        return split.inspector
    }

    /// The split lays the panes out again (shown, hidden).
    var onShownChange: (() -> Void)?

    /// [Mac AAA 2026-11-16] The edge's grip straddles the line, as the list's divider does (4 pt each side): it only
    /// reached inside the panel, so the arrows and the drag began only right of the line, never on the chat's side.
    override func loadView() { view = InspectorRootView(grip: grip) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.paneGroupedPage
        view.accessibilityIdentifier = "mac.inspector"
        edge.backgroundColor = HQPalette.paneLine
        edge.isUserInteractionEnabled = false
        tabs.selectedIndex = shownTab.rawValue
        tabs.onSelect = { [weak self] index in
            guard let self, let picked = Tab(rawValue: index) else { return }
            self.show(picked)
        }
        tabs.accessibilityIdentifier = "mac.inspector.tabs"
        MacTitleBarClick.markInteractive(tabs)
        tabsRow.axis = .vertical
        tabsRow.addArrangedSubview(tabs)
        tabUnderline.backgroundColor = HQPalette.tint
        tabUnderline.layer.cornerRadius = dp(1.5)
        tabUnderline.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        tabUnderline.isUserInteractionEnabled = false
        taskTitle.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)   // [Mac AAA 2026-11-16] the theme's face, not the system's
        taskTitle.textColor = HQPalette.label
        taskTitle.textAlignment = .center
        taskTitle.isHidden = true
        taskTitle.accessibilityIdentifier = "mac.inspector.task-title"
        tabsRow.addArrangedSubview(taskTitle)
        // [threads] The thread's mark and title, and ✕ at the trailing end.
        let subFont = HQFont.preferred(.subheadline)
        let mark = UIImageView(image: UIImage(systemName: "bubble.left.and.bubble.right",
                                              withConfiguration: UIImage.SymbolConfiguration(font: subFont, scale: .medium)))
        mark.tintColor = HQPalette.label2
        mark.setContentHuggingPriority(.required, for: .horizontal)
        threadTitle.font = subFont.pagesWeight(.semibold)
        threadTitle.textColor = HQPalette.label
        threadTitle.lineBreakMode = .byTruncatingTail
        threadTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        threadTitle.accessibilityIdentifier = "mac.inspector.thread-title"
        var closeLook = UIButton.Configuration.plain()
        closeLook.image = UIImage(systemName: "xmark", withConfiguration: MacGlyph.bar(weight: .medium))
        closeLook.baseForegroundColor = HQPalette.label2
        closeLook.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(6), bottom: dp(6), trailing: dp(6))
        let close = UIButton(configuration: closeLook, primaryAction: UIAction { [weak self] _ in self?.closeThread() }).hqPad()
        close.accessibilityLabel = "Close Thread"
        close.accessibilityIdentifier = "mac.inspector.thread-close"
        close.setContentHuggingPriority(.required, for: .horizontal)
        close.widthAnchor.constraint(greaterThanOrEqualToConstant: MacCanvas.accessoryTargetSize).isActive = true
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: MacCanvas.accessoryTargetSize).isActive = true
        let chromeOutline: (UIButton) -> Void = { button in
            PointerEffects.outline(button) { [weak button] in
                guard let button else { return nil }
                let box = button.bounds
                guard box.width > 0, box.height > 0 else { return nil }
                return PointerEffects.Outline(rect: box, radius: HQShape.radius(MacRadius.control, .control))
            }
        }
        chromeOutline(close)
        threadRow.axis = .horizontal
        threadRow.alignment = .center
        threadRow.spacing = MacSpacing.sm
        threadRow.isHidden = true
        for part in [mark, threadTitle, close] { threadRow.addArrangedSubview(part) }
        tabsRow.addArrangedSubview(threadRow)
        // [preview-tab] Collaborative In-App Browser header: globe, title, Pop Out, and ✕.
        let globe = UIImageView(image: UIImage(systemName: "globe",
                                               withConfiguration: UIImage.SymbolConfiguration(font: subFont, scale: .medium)))
        globe.tintColor = HQPalette.label2
        globe.setContentHuggingPriority(.required, for: .horizontal)
        browserTitle.font = subFont.pagesWeight(.semibold)
        browserTitle.textColor = HQPalette.label
        browserTitle.lineBreakMode = .byTruncatingTail
        browserTitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        browserTitle.accessibilityIdentifier = "mac.inspector.browser-title"
        var popLook = UIButton.Configuration.plain()
        popLook.image = UIImage(systemName: "arrow.up.right.square", withConfiguration: MacGlyph.bar(weight: .medium))
        popLook.baseForegroundColor = HQPalette.label2
        popLook.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(6), bottom: dp(6), trailing: dp(6))
        let popOut = UIButton(configuration: popLook, primaryAction: UIAction { [weak self] _ in self?.popOutBrowser() }).hqPad()
        popOut.accessibilityLabel = "Open Browser in Separate Window"
        popOut.accessibilityIdentifier = "mac.inspector.browser-popout"
        popOut.toolTip = "Open in Separate Window"
        popOut.setContentHuggingPriority(.required, for: .horizontal)
        popOut.widthAnchor.constraint(greaterThanOrEqualToConstant: MacCanvas.accessoryTargetSize).isActive = true
        popOut.heightAnchor.constraint(greaterThanOrEqualToConstant: MacCanvas.accessoryTargetSize).isActive = true
        let closeBrowserBtn = UIButton(configuration: closeLook, primaryAction: UIAction { [weak self] _ in self?.closeBrowser() }).hqPad()
        closeBrowserBtn.accessibilityLabel = "Close In-App Browser"
        closeBrowserBtn.accessibilityIdentifier = "mac.inspector.browser-close"
        closeBrowserBtn.toolTip = "Close Browser"
        closeBrowserBtn.setContentHuggingPriority(.required, for: .horizontal)
        closeBrowserBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: MacCanvas.accessoryTargetSize).isActive = true
        closeBrowserBtn.heightAnchor.constraint(greaterThanOrEqualToConstant: MacCanvas.accessoryTargetSize).isActive = true
        chromeOutline(popOut)
        chromeOutline(closeBrowserBtn)
        browserRow.axis = .horizontal
        browserRow.alignment = .center
        browserRow.spacing = MacSpacing.xs
        browserRow.isHidden = true
        for part in [globe, browserTitle, popOut, closeBrowserBtn] { browserRow.addArrangedSubview(part) }
        tabsRow.addArrangedSubview(browserRow)
        empty.isHidden = true
        grip.addGestureRecognizer(MacGripPan(target: self, action: #selector(dragged(_:))))
        let gripReset = UITapGestureRecognizer(target: self, action: #selector(resetWidth))
        gripReset.numberOfTapsRequired = 2
        grip.addGestureRecognizer(gripReset)
        grip.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        grip.accessibilityIdentifier = "mac.inspector.grip"
        band.isUserInteractionEnabled = false
        band.accessibilityIdentifier = "mac.inspector.band"
        bandFrost.frame = band.bounds
        bandFrost.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        band.addSubview(bandFrost)
        bandHeight.constant = bandBottom + (bandBottom > 0 ? stripHeight : 0)
        // [inspector] Owner 2026-11-09: a rule under the tabs, so the tab's rows start under a line, not under air.
        rule.backgroundColor = HQPalette.paneLine
        rule.isUserInteractionEnabled = false
        for sub in [band, holder, tabsRow, rule, edge, empty, grip] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        view.addSubview(tabUnderline)
        let pixel = HQShape.pixel(traitCollection.displayScale)
        // The Desktop Look's segments otherwise drew 10 pt tall, their titles cut (sweep 2026-11-03). Just under
        // required: hidden in the stack while the strip shows, they give way.
        let segments = segmentsHeight
        segments.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            band.topAnchor.constraint(equalTo: view.topAnchor),
            band.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bandHeight,
            edge.topAnchor.constraint(equalTo: view.topAnchor),
            edge.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            edge.widthAnchor.constraint(equalToConstant: pixel),
            // Under the window's toolbar height, where the chat's bar sits beside it (`alignTabs`: on the bar's middle).
            tabsRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: InspectorLook.margin),
            tabsRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -InspectorLook.margin),
            segments,
            rule.leadingAnchor.constraint(equalTo: edge.trailingAnchor),
            rule.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            rule.heightAnchor.constraint(equalToConstant: pixel),
            holderTop,
            holder.leadingAnchor.constraint(equalTo: edge.trailingAnchor),
            holder.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            holder.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            empty.titleCentre.constraint(equalTo: holder.centerYAnchor, constant: -MacInset.emptyLift),   // [Mac AAA 2026-11-16]
            empty.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
            empty.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: dp(24)),
            empty.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -dp(24)),
            // The edge's grip: 9 pt over the line, the panel's whole height.
            grip.topAnchor.constraint(equalTo: view.topAnchor),
            grip.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            grip.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -InspectorRootView.gripOutside),
            grip.widthAnchor.constraint(equalToConstant: dp(9)),
        ])
        alignTabs()
        placeRule()
        followLook()
        themeObserver = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.followLook() }
        }
        fill()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        placeTabUnderline(animated: false)
    }

    private func placeTabUnderline(animated: Bool) {
        guard isViewLoaded else { return }
        tabUnderline.isHidden = tabs.isHidden
        guard !tabs.isHidden, let target = tabs.underlineFrame(in: view) else { return }
        let height: CGFloat = dp(2)
        let foot = rule.frame.minY
        let frame = CGRect(x: target.minX, y: foot - height, width: target.width, height: height)
        guard frame.width > 0, rule.frame.minY > 0 else { return }
        if animated && tabUnderline.frame.width > 0 && !HQMotion.reduced {
            UIView.animate(withDuration: HQMotion.quick, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.tabUnderline.frame = frame
            }
        } else {
            tabUnderline.frame = frame
        }
    }

    private lazy var holderTop = holder.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: dp(8))
    private lazy var segmentsHeight = tabs.heightAnchor.constraint(equalToConstant: dp(32))
    /// Keep inspector tab titles above the Mac text floor (`16.5 app pt → 12.7 screen pt`) and row at `32 pt`.
    private func sizeTabs() {
        let chrome = min(ChatTitleView.macChrome, 1.15)
        tabs.applyStyle(fontSize: max(HQFont.macSmallest, (16.5 * chrome).rounded()))
        segmentsHeight.constant = (32 * max(MacIdiom.design, chrome)).rounded()
    }

    /// The segments in the iOS look, the outlined strip in the Desktop Look (made the first time it's wanted).
    private func followLook() {
        sizeTabs()
        taskTitle.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)
        threadTitle.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)
        empty.refreshFonts()
        let desktop = Theme.isDesktop
        if desktop, strip == nil {
            stripChoice.index = shownTab.rawValue
            let host = UIHostingController(rootView: InspectorTabStrip(choice: stripChoice) { [weak self] index in
                guard let self, let picked = Tab(rawValue: index) else { return }
                self.show(picked)
            })
            host.view.backgroundColor = .clear
            host.sizingOptions = .intrinsicContentSize
            host.view.accessibilityIdentifier = "mac.inspector.tabs"
            MacTitleBarClick.markInteractive(host.view)
            addChild(host)
            tabsRow.addArrangedSubview(host.view)
            host.didMove(toParent: self)
            strip = host
        }
        let browser = browserView != nil && !Self.taskMode   // [preview-tab]
        let thread = threadChat != nil && !Self.taskMode && !browser   // [threads]
        browserTitle.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)
        tabs.isHidden = desktop || Self.taskMode || thread || browser
        tabUnderline.backgroundColor = HQPalette.tint
        tabUnderline.isHidden = tabs.isHidden
        threadRow.isHidden = !thread
        browserRow.isHidden = !browser
        taskTitle.isHidden = !Self.taskMode
        holderTop.constant = browser ? 0 : dp(8)
        // Under transparent Mac glass, keep the Inspector header seamless with the canvas/pane surface so it doesn't
        // paint a mismatched opaque band above `paneGroupedPage` in Hermes Look.
        band.isHidden = !desktop || MacGlassShell.isTransparencyEnabled
        band.backgroundColor = .clear
        bandFrost.color = MacGlassShell.canvasBaseColor
        strip?.view.isHidden = !desktop || Self.taskMode || thread || browser
        alignTabs()
        placeTabUnderline(animated: false)
    }

    // MARK: Its width

    @objc private func dragged(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            dragStart = view.bounds.width
            dragging = true
        case .changed:
            let moved = (pan as? MacGripPan)?.travel(in: view.superview).x ?? pan.translation(in: view.superview).x   // [rest-hands 2026-11-17]
            let wider = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? moved : -moved
            let cap = isShowingBrowser ? Self.browserWidest : Self.widest
            dragWidthOverride = min(max(dragStart + wider, Self.narrowest), cap)
            MacWindow.cursor("resizeLeftRightCursor")
            onWidthChange?()
        default:
            let moved = (pan as? MacGripPan)?.travel(in: view.superview).x ?? pan.translation(in: view.superview).x
            let wider = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? moved : -moved
            let asked = dragStart + wider
            dragWidthOverride = nil
            dragging = false
            MacWindow.cursor("arrowCursor")
            if pan.state == .ended, asked <= Self.narrowest - MacPaneDivider.collapseOvershoot {
                if isShowingBrowser {
                    closeBrowser()
                } else {
                    Self.isShown = false
                    onShownChange?()
                }
                return
            }
            // What the window had room for, not a wider ask it never showed.
            if view.bounds.width >= Self.narrowest {
                if isShowingBrowser { Self.browserChosenWidth = view.bounds.width } else { Self.chosenWidth = view.bounds.width }
            }
        }
    }

    @objc private func resetWidth() {
        if isShowingBrowser { Self.browserChosenWidth = Self.browserDefaultWidth } else { Self.chosenWidth = Self.defaultWidth }
        onWidthChange?()
    }

    /// The Mac's left-right arrows over the edge, so it reads as something to drag.
    @objc private func hovered(_ hover: UIHoverGestureRecognizer) {
        let over = hover.state == .began || hover.state == .changed
        guard over != gripHovered else { return }
        gripHovered = over
        MacWindow.cursor(over || dragging ? "resizeLeftRightCursor" : "arrowCursor")
    }

    // MARK: What it shows

    /// The chat on show changed (or none is on show now): its tabs follow it.
    func follow(_ next: ChatViewController?) {
        guard next !== chat else { return }
        let had = chat != nil
        // [tab-memory] What the pane holds for the chat it leaves (a thread, the browser), brought back with that chat.
        if let leaving = chat?.paneMemoryKey {
            kept[leaving] = threadChat != nil || browserView != nil ? reopenShown : nil
        }
        reopenShown = nil
        chat = next
        // [threads] The thread belonged to the chat that was beside the pane.
        if threadChat != nil {
            clear()
            threadChat = nil
            onThreadClosed?()
            if isViewLoaded { followLook() }
        }
        // [preview-tab] The docked In-App Browser belonged to the previous chat; restore inspector's prior open state.
        if browserView != nil {
            let closed = onBrowserClosed
            clear()
            browserView = nil
            onPopOutBrowser = nil
            onBrowserClosed = nil
            let restore = inspectorWasShownBeforeBrowser
            inspectorWasShownBeforeBrowser = false
            Self.isShown = restore
            if isViewLoaded { followLook() }
            onShownChange?()
            closed?()
        }
        // [bot-chat-sessions] The Chats tab stays as it is while one of its rows opens (its place in the list, no
        // flash): it takes the chat now beside it and marks that row.
        if isViewLoaded, Self.isShown, shownTab == .chats, taskChat == nil, let next,
           let panel = (content as? UINavigationController)?.viewControllers.first as? BotChatsPanel, next.makeChatsPanel != nil {
            panel.follow(next)
        } else if isViewLoaded, Self.isShown {
            fill()
        }
        // Beside a page that isn't a chat (Sessions' list, Jobs, a tool) the panel makes way, and comes back with a chat.
        if Self.isShown, had != (next != nil) { onShownChange?() }
        // [tab-memory] Back to a chat that had a thread or the browser open here: it opens again, once the switch is
        // over (the chat is in the window then).
        if let next, let key = next.paneMemoryKey, let again = kept.removeValue(forKey: key) {
            DispatchQueue.main.async { [weak self, weak next] in
                guard let self, let next, self.chat === next, next.viewIfLoaded?.window != nil else { return }
                AppLog.note("mac", "tab memory: the pane's thread or browser opened again with its chat")
                again(next)
            }
        }
    }

    /// [tab-memory] Owner 2026-11-28 ("Yeah do it", to tabs that remember what you left in them): how to open again
    /// what the pane shows now (set by whoever put the thread or browser there), and what each chat left here.
    private var reopenShown: ((ChatViewController) -> Void)?
    private var kept: [String: (ChatViewController) -> Void] = [:]

    /// A chat is on show beside it (the split gives the panel room only then).
    var hasChat: Bool { chat != nil || taskChat != nil }

    /// Whether the split gives the panel its room now: none in a window too narrow for it beside the panes (Mac polish
    /// #1), open or not.
    var takesRoom: (() -> Bool)?
    /// The panel was asked for where it has no room: the split folds the list away for it when the chat and the panel
    /// fit, and says whether it did. The next layout places it.
    var makeRoom: (() -> Bool)?
    /// Open and drawn beside the chat: what ⌘I hides, and what the menu's Hide Inspector names.
    var isVisible: Bool { Self.isShown && (takesRoom?() ?? true) }

    /// Shows the panel on `tab` (the title, ⋯ › Info, the thinking row).
    func show(_ tab: Tab) {
        let leavingBrowser = browserView != nil
        if leavingBrowser {
            reopenShown = nil
            let closed = onBrowserClosed
            clear()
            browserView = nil
            onPopOutBrowser = nil
            onBrowserClosed = nil
            inspectorWasShownBeforeBrowser = false
            if isViewLoaded { followLook() }
            closed?()
        }
        let changed = tab != self.shownTab || content == nil || leavingBrowser
        self.shownTab = tab
        UserDefaults.standard.set(tab.rawValue, forKey: Self.tabKey)
        if isViewLoaded {
            if tabs.selectedIndex != tab.rawValue { tabs.selectedIndex = tab.rawValue }
            placeTabUnderline(animated: true)
        }
        if stripChoice.index != tab.rawValue { stripChoice.index = tab.rawValue }
        if !Self.isShown {
            Self.isShown = true
            if takesRoom?() == false { _ = makeRoom?() }
            onShownChange?()
            fill()
        } else {
            // Kept open from before but with no room (a laptop-size window beside Sessions): asked for again, it makes
            // some, instead of the click doing nothing.
            if takesRoom?() == false, makeRoom?() == true { onShownChange?() }
            else if leavingBrowser { onShownChange?() }
            if changed { fill() }
        }
    }

    /// ⌘I and the bar's ◨: open on the last tab, or close. Open but with no room counts as closed, so the key shows it.
    func toggle() {
        if isVisible {
            if browserView != nil {
                let closed = onBrowserClosed
                clear()
                browserView = nil
                onPopOutBrowser = nil
                onBrowserClosed = nil
                inspectorWasShownBeforeBrowser = false
                if isViewLoaded { followLook() }
                closed?()
            }
            Self.isShown = false
            onShownChange?()
            if !slidingOut { clear() }   // [mac-feel] sliding out keeps its content until it is off the window
        } else {
            show(shownTab)
        }
    }

    /// [mac-feel] The split is sliding the panel off the window: it stays drawn, with its content, until the slide ends
    /// (`RootSplitController.slideInspector`), then `clearIfHidden` empties it.
    var slidingOut = false
    func clearIfHidden() { if !Self.isShown { clear() } }

    private func clear() {
        guard let content else { return }
        // The task's chat, thread, and in-app browser outlive the pane's stack.
        if let stack = content as? UINavigationController, let taskChat, stack.viewControllers.contains(taskChat) { stack.viewControllers = [] }
        if let stack = content as? UINavigationController, let threadChat, stack.viewControllers.contains(threadChat) { stack.viewControllers = [] }   // [threads]
        if let stack = content as? UINavigationController, let browserView, stack.viewControllers.contains(browserView) { stack.viewControllers = [] }   // [preview-tab]
        content.willMove(toParent: nil)
        content.view.removeFromSuperview()
        content.removeFromParent()
        self.content = nil
    }

    private func fill() {
        guard isViewLoaded else { return }
        clear()
        guard Self.isShown else { return }
        var (made, note) = make(shownTab)
        if let taskChat { made = taskChat } else if let browserView { made = browserView } else if let threadChat { made = threadChat }   // [preview-tab] [threads]
        empty.set(symbol: note.symbol, title: note.title, hint: note.hint)
        empty.isHidden = made != nil
        guard let made else { return }
        // A stack of its own: Info's rows and a step's page push inside the panel.
        let stack = UINavigationController(rootViewController: made)
        rootHidesBar = (made.navigationItem.title == nil && made.title == nil) || made === taskChat || made === threadChat || made === browserView
        stack.setNavigationBarHidden(rootHidesBar, animated: false)
        stack.delegate = self
        fitPage(made, root: true)
        stack.navigationBar.prefersLargeTitles = false
        addChild(stack)
        // Pinned to the holder's edges (hunt 2026-11-09): a frame that followed by autoresizing could be left a few
        // points wide after the window was dragged narrow, the page's words one letter to a line.
        stack.view.translatesAutoresizingMaskIntoConstraints = false
        holder.addSubview(stack.view)
        NSLayoutConstraint.activate([
            stack.view.topAnchor.constraint(equalTo: holder.topAnchor),
            stack.view.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            stack.view.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
            stack.view.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
        ])
        stack.didMove(toParent: self)
        content = stack
    }

    /// The tab's own page has no title (Steps, Helpers), so its bar is hidden; a page pushed from it keeps one.
    private var rootHidesBar = false
    /// The tab's pages, for ⌘[ and Escape (`KeyCommands.backStack`).
    var pageStack: UINavigationController? { content as? UINavigationController }

    /// A page in the panel: no large title, and none of a sheet's Close or Done (the panel stays open). The root has
    /// no leading items either; a pushed page keeps its Back.
    private func fitPage(_ page: UIViewController, root: Bool) {
        page.navigationItem.largeTitleDisplayMode = .never
        if root { page.navigationItem.leftBarButtonItems = nil }
        page.navigationItem.leftBarButtonItems = page.navigationItem.leftBarButtonItems?.filter { $0.accessibilityIdentifier != "sheet.close" }
        page.navigationItem.rightBarButtonItems = page.navigationItem.rightBarButtonItems?.filter { $0.accessibilityIdentifier != "sheet.close" }
    }

    private typealias Note = (symbol: String, title: String, hint: String)

    private func make(_ tab: Tab) -> (UIViewController?, Note) {
        guard let chat else { return (nil, ("bubble.left", "No Chat Open", "Open a chat to see its \(tab.title.lowercased()) here.")) }
        switch tab {
        case .info:
            return (chat.makeInfoContent?(), ("info.circle", "No Info", "This chat has nothing to show yet."))
        case .steps:
            let list = chat.activity.makeStepsList()
            list.title = nil
            list.compact = true
            return (list, ("checklist", "", ""))
        case .files:
            return (chat.menus?.makeFilesPage(), ("folder", "No Folder", "This chat isn’t working in a folder, so there are no files to show."))
        case .helpers:
            return (chat.activity.makeHelpersPanel(), ("person.2", "", ""))
        case .chats:
            return (chat.makeChatsPanel?(), ("bubble.left.and.bubble.right", "No Chats", "A bot’s chats are listed here, beside any chat with it."))
        }
    }
}

/// Tester 2026-11-07: a step opened from Steps had no way back but another tab and Steps again. The tab's
/// untitled page hides the panel's bar, and a pushed page got none either, so no Back; now only that page hides it.
extension MacInspector: UINavigationControllerDelegate {
    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        let root = viewController === navigationController.viewControllers.first
        if !root { fitPage(viewController, root: false) }
        navigationController.setNavigationBarHidden(root && rootHidesBar, animated: animated)
    }
}

/// [Mac AAA 2026-11-16] The panel's own view: the few points of its grip that stand over the chat, left of the line,
/// are the panel's too.
private final class InspectorRootView: UIView {
    static let gripOutside: CGFloat = MacIdiom.half(4)
    private weak var grip: UIView?

    init(grip: UIView) {
        self.grip = grip
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        return !isHidden && outside(point)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if !isHidden, alpha > 0.01, outside(point), let grip, !grip.isHidden { return grip }
        return super.hitTest(point, with: event)
    }

    /// Left of the line (right of it in a right-to-left layout), within the grip's reach.
    private func outside(_ point: CGPoint) -> Bool {
        guard point.y >= 0, point.y <= bounds.height else { return false }
        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        return rightToLeft ? (point.x > bounds.width && point.x <= bounds.width + Self.gripOutside)
                           : (point.x < 0 && point.x >= -Self.gripOutside)
    }
}

/// Borderless underline tab row for the Mac inspector in native mode: clean text labels directly on the header
/// surface, with the active tab anchored to the panel's bottom hairline by a 2 pt accent bar.
private final class NativeInspectorTabs: UIView {
    private let stack = UIStackView()
    private var buttons: [UIButton] = []
    private var hoveredIndex: Int?
    private var fontSize: CGFloat = 16.5

    var onSelect: ((Int) -> Void)?
    var selectedIndex: Int = 0 {
        didSet {
            guard selectedIndex != oldValue else { return }
            refreshButtons()
        }
    }

    init(titles: [String]) {
        super.init(frame: .zero)
        stack.axis = .horizontal
        // [mac-crisp] Equal gaps between the words, first and last on the panel's margins: equal-width cells left
        // wide gaps around "Info" and "Steps" and almost none around "Helpers" and "Chats".
        stack.distribution = .equalSpacing
        stack.alignment = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        for (index, title) in titles.enumerated() {
            let button = UIButton(type: .custom).hqPad()
            button.tag = index
            button.setTitle(title, for: .normal)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.85
            button.contentHorizontalAlignment = .center
            button.contentEdgeInsets = UIEdgeInsets(top: 0, left: dp(6), bottom: 0, right: dp(6))
            button.accessibilityLabel = title
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.selectedIndex = index
                self.onSelect?(index)
            }, for: .touchUpInside)
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:)))
            button.addGestureRecognizer(hover)
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        refreshButtons()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func applyStyle(fontSize: CGFloat) {
        self.fontSize = fontSize
        refreshButtons()
    }

    func underlineFrame(in target: UIView) -> CGRect? {
        guard buttons.indices.contains(selectedIndex) else { return nil }
        let button = buttons[selectedIndex]
        guard button.bounds.width > 0 else { return nil }
        let rect = button.convert(button.bounds, to: target)
        let titleWidth = button.titleLabel?.intrinsicContentSize.width ?? rect.width
        let width = min(rect.width, max(titleWidth + dp(12), dp(32)))
        return CGRect(x: rect.midX - width / 2, y: 0, width: width, height: dp(2))
    }

    @objc private func hovered(_ gesture: UIHoverGestureRecognizer) {
        guard let button = gesture.view as? UIButton else { return }
        switch gesture.state {
        case .began, .changed:
            if hoveredIndex != button.tag {
                hoveredIndex = button.tag
                refreshButtons()
            }
        default:
            if hoveredIndex == button.tag {
                hoveredIndex = nil
                refreshButtons()
            }
        }
    }

    private func refreshButtons() {
        let activeFont = HQFont.face(ofSize: fontSize, weight: .semibold)
        let inactiveFont = HQFont.face(ofSize: fontSize, weight: .medium)
        for (index, button) in buttons.enumerated() {
            let active = index == selectedIndex
            let hovered = index == hoveredIndex
            button.titleLabel?.font = active ? activeFont : inactiveFont
            button.setTitleColor(active || hovered ? HQPalette.label : HQPalette.label2, for: .normal)
            button.accessibilityTraits = active ? [.button, .selected] : [.button]
        }
    }
}

@Observable private final class InspectorTabChoice { var index = 0 }

/// [mac-layout] Mac polish #62: the inspector's Info / Steps / Files / Helpers in the Desktop Look's outlined strip.
private struct InspectorTabStrip: View {
    @Bindable var choice: InspectorTabChoice
    let picked: (Int) -> Void

    var body: some View {
        DesktopSegmentStrip(options: MacInspector.Tab.allCases.map { ($0.title, $0.rawValue) },
                            selection: Binding(get: { choice.index }, set: { choice.index = $0; picked($0) }),
                            // [mac-crisp] Whole labels with room each side: shared equal cells squeezed "Helpers"
                            // against its borders (and could shrink it below the others' size).
                            wholeLabels: true,
                            // Concentric continuous corners inside the rounded Mac floating canvas card.
                            cornerRadius: max(DesktopRows.radius, dp(8)))
            .accessibilityElement(children: .contain)
    }
}
#endif
