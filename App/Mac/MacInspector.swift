#if targetEnvironment(macCatalyst)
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
        case terminal, review  // append only, persisted by raw value
        var title: String {
            switch self {
            case .info: "Info"
            case .steps: "Steps"
            case .files: "Files"
            case .helpers: "Helpers"
            case .chats: "Chats"
            case .terminal: "Terminal"
            case .review: "Review"
            }
        }
        var symbolName: String {
            switch self {
            case .info: "info.circle"
            case .steps: "list.bullet.rectangle"
            case .files: "folder"
            case .helpers: "person.2"
            case .chats: "bubble.left.and.bubble.right"
            case .terminal: "apple.terminal"
            case .review: "plus.forwardslash.minus"
            }
        }
    }

    enum DynamicTabID: Hashable {
        case pane(Tab)
        case browser
        case webPage(UUID)
        case thread
    }

    struct DynamicTabDescriptor: Equatable {
        var id: DynamicTabID
        var title: String
        var symbolName: String
        var closable: Bool
        var isActive: Bool
        var isBrowser: Bool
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
    var isShowingBrowser: Bool {
        browserView != nil && !Self.taskMode && activeDynamicTab == .browser
    }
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
    private static let openPanesKey = "HQMacInspectorOpenPanes"

    /// Ordered open inspector panes (OpenBot side-panel model: start calm, add more with `+`).
    private(set) var openPanes: [Tab] = {
        if let raw = UserDefaults.standard.array(forKey: openPanesKey) as? [Int] {
            let decoded = raw.compactMap(Tab.init(rawValue:))
            if !decoded.isEmpty { return decoded }
        }
        return [.steps, .files, .info]
    }()

    private(set) var activeDynamicTab: DynamicTabID = .pane(Tab(rawValue: UserDefaults.standard.integer(forKey: tabKey)) ?? .info)

    private func persistOpenPanes() {
        UserDefaults.standard.set(openPanes.map(\.rawValue), forKey: Self.openPanesKey)
    }

    var dynamicTabDescriptors: [DynamicTabDescriptor] {
        guard !Self.taskMode else { return [] }
        var out: [DynamicTabDescriptor] = []
        for pane in openPanes where available(pane) {
            out.append(DynamicTabDescriptor(
                id: .pane(pane),
                title: pane.title,
                symbolName: pane.symbolName,
                closable: openPanes.count > 1 || browserView != nil || threadChat != nil,
                isActive: activeDynamicTab == .pane(pane),
                isBrowser: false
            ))
        }
        if let preview = browserView as? PreviewTabController {
            for tab in preview.workspaceTabs {
                out.append(DynamicTabDescriptor(id: .webPage(tab.id), title: tab.title, symbolName: tab.pinned ? "pin.fill" : "globe",
                                                closable: true, isActive: activeDynamicTab == .browser && tab.selected, isBrowser: true))
            }
        } else if browserView != nil {
            let label = browserTitleText.isEmpty ? "Watch Browser" : browserTitleText
            out.append(DynamicTabDescriptor(
                id: .browser,
                title: label,
                symbolName: "globe",
                closable: true,
                isActive: activeDynamicTab == .browser,
                isBrowser: true
            ))
        }
        if threadChat != nil {
            let label = threadTitleText.isEmpty ? "Thread" : threadTitleText
            out.append(DynamicTabDescriptor(
                id: .thread,
                title: label,
                symbolName: "bubble.left.and.bubble.right",
                closable: true,
                isActive: activeDynamicTab == .thread,
                isBrowser: false
            ))
        }
        return out
    }

    // Keep the terminal in its stack across panel switches. Popping it ends the connection.
    private var terminalStack: UINavigationController?

    private func available(_ tab: Tab) -> Bool {
        switch tab {
        case .terminal: return chat?.onNewBrowserTab != nil && TerminalHooks.canOpen
        case .review: return chat?.onNewBrowserTab != nil && chat?.session is ChatSessionMoreActions
        default: return true
        }
    }

    func addPaneMenu() -> UIMenu {
        var children: [UIMenuElement] = []
        if let newTab = chat?.onNewBrowserTab {
            let item = UIAction(title: "Browser", image: UIImage(systemName: "globe")) { _ in newTab() }
            item.accessibilityIdentifier = "mac.inspector.new-browser"
            children.append(item)
        }
        func action(_ tab: Tab) -> UIAction {
            UIAction(title: tab.title, image: UIImage(systemName: tab.symbolName),
                     state: activeDynamicTab == .pane(tab) ? .on : .off) { [weak self] _ in
                self?.openAndSelectPane(tab)
            }
        }
        let tools: [Tab] = [.files, .terminal, .review]
        children += tools.filter(available).map(action)
        if let watch = chat?.onWatchAgentBrowser {
            let item = UIAction(title: "Watch Browser", image: UIImage(systemName: "safari"),
                                attributes: chat?.menus?.offline == true ? .disabled : []) { _ in watch() }
            item.accessibilityIdentifier = "mac.inspector.watch-browser"
            children.append(item)
        }
        children.append(UIMenu(title: "", options: .displayInline,
                               children: Tab.allCases.filter { !tools.contains($0) }.map(action)))
        if browserView != nil {
            children.append(UIMenu(title: "", options: .displayInline, children: [
                UIAction(title: "Pop Out Browser", image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
                    self?.popOutBrowser()
                }
            ]))
        }
        return UIMenu(children: children)
    }

    func openAndSelectPane(_ tab: Tab) {
        if !openPanes.contains(tab) {
            openPanes.append(tab)
            persistOpenPanes()
        }
        selectDynamicTab(.pane(tab))
    }

    func selectDynamicTab(_ id: DynamicTabID) {
        switch id {
        case .pane(let tab):
            if !openPanes.contains(tab) {
                openPanes.append(tab)
                persistOpenPanes()
            }
            let wasBrowser = activeDynamicTab == .browser
            activeDynamicTab = .pane(tab)
            shownTab = tab
            UserDefaults.standard.set(tab.rawValue, forKey: Self.tabKey)
            if isViewLoaded {
                followLook()
                fill()
            }
            if wasBrowser { onShownChange?() }
        case .webPage(let id):
            guard let browser = browserView as? PreviewTabController else { return }
            if activeDynamicTab != .browser { selectDynamicTab(.browser) }
            browser.selectWorkspaceTab(id)
        case .browser:
            guard browserView != nil else { return }
            let changed = activeDynamicTab != .browser
            activeDynamicTab = .browser
            if isViewLoaded {
                followLook()
                fill()
            }
            if changed { onShownChange?() }
        case .thread:
            guard threadChat != nil else { return }
            let wasBrowser = activeDynamicTab == .browser
            activeDynamicTab = .thread
            if isViewLoaded {
                followLook()
                fill()
            }
            if wasBrowser { onShownChange?() }
        }
    }

    func closeDynamicTab(_ id: DynamicTabID) {
        switch id {
        case .webPage(let id):
            (browserView as? PreviewTabController)?.closeWorkspaceTab(id)
        case .browser:
            closeBrowser()
        case .thread:
            closeThread()
        case .pane(let tab):
            guard let idx = openPanes.firstIndex(of: tab) else { return }
            if tab == .terminal { terminalStack = nil }
            openPanes.remove(at: idx)
            persistOpenPanes()
            if !openPanes.contains(where: available) && browserView == nil && threadChat == nil {
                openPanes = [tab]
                persistOpenPanes()
                toggle()
                return
            }
            if activeDynamicTab == .pane(tab) {
                let visible = openPanes.filter(available)
                if !visible.isEmpty {
                    let next = visible[min(idx, visible.count - 1)]
                    selectDynamicTab(.pane(next))
                } else if browserView != nil {
                    selectDynamicTab(.browser)
                } else if threadChat != nil {
                    selectDynamicTab(.thread)
                }
            } else {
                refreshDynamicTabsUI()
            }
        }
    }

    func refreshDynamicTabsUI() {
        dynamicTabs.update(descriptors: dynamicTabDescriptors, addMenu: addPaneMenu(), showPopOut: browserView != nil && activeDynamicTab == .browser)
    }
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
    /// [threads] A thread of the chat beside the pane (docs/spec/3x-threads.md §6): lives as a closable tab in the
    /// unified Inspector tab strip so the main chat and other Inspector tabs stay accessible.
    private var threadChat: ChatViewController?
    private var threadTitleText: String = "Thread"
    /// The thread's chat on show in the pane, if any.
    var shownThread: ChatViewController? { threadChat }
    /// The pane closed the thread tab (✕, or the chat beside it changed).
    var onThreadClosed: (() -> Void)?

    func showThread(_ next: ChatViewController, name: String, reopen: ((ChatViewController) -> Void)? = nil) {
        clear()
        threadChat = next
        threadTitleText = name
        reopenShown = reopen
        activeDynamicTab = .thread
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
    func renameThread(_ name: String) {
        if threadChat != nil {
            threadTitleText = name
            refreshDynamicTabsUI()
        }
    }

    @objc func closeThread() {
        guard threadChat != nil else { return }
        reopenShown = nil   // [tab-memory] closed on purpose: not brought back
        clear()
        threadChat = nil
        if activeDynamicTab == .thread {
            if let first = openPanes.first { activeDynamicTab = .pane(first); shownTab = first }
            else if browserView != nil { activeDynamicTab = .browser }
        }
        onThreadClosed?()
        if isViewLoaded {
            followLook()
            fill()
        }
    }

    /// [browser-dock] Unified Browser pane docked beside the chat as a closable tab inside the Inspector strip;
    /// Pop Out moves it into its own window, ✕ closes it while keeping other Inspector panes open.
    private var browserView: UIViewController?
    private var inspectorWasShownBeforeBrowser = false
    private var browserTitleText: String = "Browser"
    var shownBrowser: UIViewController? { browserView }
    var onBrowserClosed: (() -> Void)?
    var onPopOutBrowser: (() -> Void)?

    func showBrowser(_ next: UIViewController, title: String, popOut: (() -> Void)? = nil, onClosed: (() -> Void)? = nil,
                     reopen: ((ChatViewController) -> Void)? = nil) {
        let replacing = browserView != nil && browserView !== next
        let previousClosed = replacing ? onBrowserClosed : nil
        if !replacing, browserView === next, isShowingBrowser, isVisible { return }
        let alreadyBrowser = browserView != nil
        if !alreadyBrowser {
            inspectorWasShownBeforeBrowser = Self.isShown
        }
        clear()
        browserView = next
        onPopOutBrowser = popOut
        onBrowserClosed = onClosed
        reopenShown = reopen
        browserTitleText = title
        activeDynamicTab = .browser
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
        if browserView != nil {
            browserTitleText = title
            refreshDynamicTabsUI()
        }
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
        if activeDynamicTab == .browser {
            if threadChat != nil { activeDynamicTab = .thread }
            else if let first = openPanes.first(where: available) { activeDynamicTab = .pane(first); shownTab = first }
        }
        let restore = inspectorWasShownBeforeBrowser || !openPanes.isEmpty || threadChat != nil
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
    private let dynamicTabs = DynamicInspectorTabsView()
    private let tabsRow = UIStackView()
    private let holder = UIView()
    private let edge = UIView()
    /// Where the chat's bar ends beside the panel, in the panel's own points (from the split): the rule under the
    /// tabs sits there (`placeRule`).
    /// [refine 2026-12-08] The band that ran across the panel's top in the Desktop Look (a blur and the card's colour
    /// at 55 %, as tall as the chat's bar) is deleted. Nothing scrolls under the tabs, so it blurred nothing: the
    /// tabs stand on the panel's own page, over the rule.
    var bandBottom: CGFloat = 0 {
        didSet {
            guard isViewLoaded, bandBottom != oldValue else { return }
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
        let showsTabStrip = !Self.taskMode
        let dockOnRule = showsTabStrip && bandBottom > 0 && stripHeight > 0
        let onBar = !dockOnRule && barMiddle > 0
        tabsAboveRule.constant = Theme.isDesktop ? -dp(8) : -dp(4)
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
        view.backgroundColor = HQPalette.panePage
        view.accessibilityIdentifier = "mac.inspector"
        PortalGrainView.install(.panel, in: view)   // [portal] the desktop's file and review panes carry its panel grain
        edge.backgroundColor = HQPalette.paneLine
        edge.isUserInteractionEnabled = false
        if !openPanes.contains(shownTab) {
            openPanes.insert(shownTab, at: 0)
            persistOpenPanes()
        }
        tabsRow.axis = .vertical
        dynamicTabs.onSelect = { [weak self] id in self?.selectDynamicTab(id) }
        dynamicTabs.onClose = { [weak self] id in self?.closeDynamicTab(id) }
        dynamicTabs.onPopOutBrowser = { [weak self] in self?.popOutBrowser() }
        dynamicTabs.accessibilityIdentifier = "mac.inspector.tabs"
        MacTitleBarClick.markInteractive(dynamicTabs)
        tabsRow.addArrangedSubview(dynamicTabs)
        taskTitle.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)   // [Mac AAA 2026-11-16] the theme's face, not the system's
        taskTitle.textColor = HQPalette.label
        taskTitle.textAlignment = .center
        taskTitle.isHidden = true
        taskTitle.accessibilityIdentifier = "mac.inspector.task-title"
        tabsRow.addArrangedSubview(taskTitle)
        empty.isHidden = true
        grip.addGestureRecognizer(MacGripPan(target: self, action: #selector(dragged(_:))))
        let gripReset = UITapGestureRecognizer(target: self, action: #selector(resetWidth))
        gripReset.numberOfTapsRequired = 2
        grip.addGestureRecognizer(gripReset)
        grip.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        grip.accessibilityIdentifier = "mac.inspector.grip"
        // [inspector] Owner 2026-11-09: a rule under the tabs, so the tab's rows start under a line, not under air.
        rule.backgroundColor = HQPalette.paneLine
        rule.isUserInteractionEnabled = false
        for sub in [holder, tabsRow, rule, edge, empty, grip] {
            sub.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(sub)
        }
        let pixel = HQShape.pixel(traitCollection.displayScale)
        let tabBarHeight = dynamicTabs.heightAnchor.constraint(equalToConstant: dp(32))
        tabBarHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            edge.topAnchor.constraint(equalTo: view.topAnchor),
            edge.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            edge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            edge.widthAnchor.constraint(equalToConstant: pixel),
            // Under the window's toolbar height, where the chat's bar sits beside it (`alignTabs`: on the bar's middle).
            tabsRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: InspectorLook.margin),
            tabsRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -InspectorLook.margin),
            tabBarHeight,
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

    private lazy var holderTop = holder.topAnchor.constraint(equalTo: rule.bottomAnchor, constant: dp(8))

    private func followLook() {
        taskTitle.font = HQFont.preferred(.subheadline).pagesWeight(.semibold)
        empty.refreshFonts()
        rule.isHidden = false
        holderTop.isActive = true

        if Self.taskMode {
            dynamicTabs.isHidden = true
            taskTitle.isHidden = false
            holderTop.constant = dp(8)
        } else {
            taskTitle.isHidden = true
            dynamicTabs.isHidden = false
            refreshDynamicTabsUI()
            holderTop.constant = isShowingBrowser ? 0 : dp(8)
        }
        alignTabs()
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
        terminalStack = nil
        chat = next
        // A shell must only be started by an explicit user action, never on restoring another chat.
        if shownTab == .terminal || !available(shownTab) {
            shownTab = .info
            activeDynamicTab = .pane(.info)
            if !openPanes.contains(.info) { openPanes.insert(.info, at: 0) }
        }
        if isViewLoaded { refreshDynamicTabsUI() }
        // [threads] The thread belonged to the chat that was beside the pane.
        if threadChat != nil {
            clear()
            threadChat = nil
            if activeDynamicTab == .thread { activeDynamicTab = .pane(shownTab) }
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
            if activeDynamicTab == .browser { activeDynamicTab = .pane(shownTab) }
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
        if !openPanes.contains(tab) {
            openPanes.append(tab)
            persistOpenPanes()
        }
        let wasBrowser = activeDynamicTab == .browser
        let changed = activeDynamicTab != .pane(tab) || content == nil
        activeDynamicTab = .pane(tab)
        self.shownTab = tab
        UserDefaults.standard.set(tab.rawValue, forKey: Self.tabKey)
        if isViewLoaded {
            followLook()
        }
        if !Self.isShown {
            Self.isShown = true
            if takesRoom?() == false { _ = makeRoom?() }
            onShownChange?()
            fill()
        } else {
            // Kept open from before but with no room (a laptop-size window beside Sessions): asked for again, it makes
            // some, instead of the click doing nothing.
            if takesRoom?() == false, makeRoom?() == true { onShownChange?() }
            else if wasBrowser { onShownChange?() }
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
        var made: UIViewController?
        var note: Note = ("info.circle", "", "")
        if let taskChat {
            made = taskChat
        } else {
            switch activeDynamicTab {
            case .browser, .webPage:
                made = browserView
            case .thread:
                if let threadChat { made = threadChat }
            case .pane(let tab):
                (made, note) = make(tab)
            }
        }
        empty.set(symbol: note.symbol, title: note.title, hint: note.hint)
        empty.isHidden = made != nil
        guard let made else { return }
        // A stack of its own: Info's rows and a step's page push inside the panel.
        let stack: UINavigationController
        if let terminalStack, terminalStack.viewControllers.first === made {
            stack = terminalStack
        } else {
            stack = UINavigationController(rootViewController: made)
        }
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
        case .terminal:
            if terminalStack == nil, available(.terminal), let page = TerminalHooks.page(presented: false) {
                terminalStack = UINavigationController(rootViewController: page)
            }
            return (terminalStack?.viewControllers.first, ("apple.terminal", "Terminal Unavailable", "Connect to a Hermes gateway to use Terminal."))
        case .review:
            return (chat.menus?.makeReviewPage(), ("plus.forwardslash.minus", "No Changes", "Open a project chat to review changes."))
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

/// OpenBot-style dynamic Inspector tab strip: closable companion tabs with vertical hairlines between inactive tabs,
/// leading icon→✕ hover swap (zero text reflow), `+` menu to open closed panes, and optional Pop Out for Browser.
@MainActor
private final class DynamicInspectorTabsView: UIView {
    var onSelect: ((MacInspector.DynamicTabID) -> Void)?
    var onClose: ((MacInspector.DynamicTabID) -> Void)?
    var onPopOutBrowser: (() -> Void)?

    private let scroll = UIScrollView()
    private let stack = UIStackView()
    private let addButton = UIButton(type: .system).hqPad()
    private let popOutButton = UIButton(type: .system).hqPad()
    private lazy var scrollToAdd = scroll.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -dp(2))
    private lazy var scrollToPopOut = scroll.trailingAnchor.constraint(equalTo: popOutButton.leadingAnchor, constant: -dp(2))
    private var tabButtons: [DynamicInspectorTabButton] = []
    private var separators: [UIView] = []
    private var descriptors: [MacInspector.DynamicTabDescriptor] = []

    init() {
        super.init(frame: .zero)
        backgroundColor = .clear
        clipsToBounds = false

        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.bounces = false
        scroll.bouncesVertically = false
        scroll.bouncesHorizontally = false
        scroll.alwaysBounceVertical = false
        scroll.alwaysBounceHorizontal = false
        scroll.isDirectionalLockEnabled = true
        scroll.isScrollEnabled = false
        scroll.delegate = self
        scroll.backgroundColor = .clear
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.topEdgeEffect.isHidden = true
        scroll.bottomEdgeEffect.isHidden = true
        scroll.leftEdgeEffect.isHidden = true
        scroll.rightEdgeEffect.isHidden = true
        scroll.clipsToBounds = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = dp(2)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)

        var addCfg = UIButton.Configuration.plain()
        addCfg.image = UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(pointSize: dp(13), weight: .medium))
        addCfg.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(6), bottom: dp(4), trailing: dp(6))
        addButton.configuration = addCfg
        addButton.showsMenuAsPrimaryAction = true
        addButton.toolTip = "Open Inspector Panel"
        addButton.accessibilityLabel = "Open Inspector Panel"
        addButton.translatesAutoresizingMaskIntoConstraints = false
        MacTitleBarClick.markInteractive(addButton)
        addSubview(addButton)

        var popCfg = UIButton.Configuration.plain()
        popCfg.image = UIImage(systemName: "arrow.up.right.square", withConfiguration: UIImage.SymbolConfiguration(pointSize: dp(13), weight: .medium))
        popCfg.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(6), bottom: dp(4), trailing: dp(6))
        popOutButton.configuration = popCfg
        popOutButton.toolTip = "Open Browser in Separate Window"
        popOutButton.accessibilityLabel = "Open Browser in Separate Window"
        popOutButton.isHidden = true
        popOutButton.translatesAutoresizingMaskIntoConstraints = false
        popOutButton.addAction(UIAction { [weak self] _ in self?.onPopOutBrowser?() }, for: .touchUpInside)
        MacTitleBarClick.markInteractive(popOutButton)
        addSubview(popOutButton)

        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollToAdd,

            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),

            popOutButton.trailingAnchor.constraint(equalTo: addButton.leadingAnchor, constant: -dp(2)),
            popOutButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            popOutButton.widthAnchor.constraint(equalToConstant: dp(26)),
            popOutButton.heightAnchor.constraint(equalToConstant: dp(26)),

            addButton.trailingAnchor.constraint(equalTo: trailingAnchor),
            addButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: dp(26)),
            addButton.heightAnchor.constraint(equalToConstant: dp(26)),
        ])

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: DynamicInspectorTabsView, _) in
            view.recolor()
        }
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncScrollability()
    }

    func update(descriptors: [MacInspector.DynamicTabDescriptor], addMenu: UIMenu, showPopOut: Bool) {
        addButton.menu = addMenu
        popOutButton.isHidden = !showPopOut
        if showPopOut {
            scrollToAdd.isActive = false
            scrollToPopOut.isActive = true
        } else {
            scrollToPopOut.isActive = false
            scrollToAdd.isActive = true
        }
        guard self.descriptors != descriptors else { recolor(); return }
        self.descriptors = descriptors

        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        tabButtons.removeAll(keepingCapacity: true)
        separators.removeAll(keepingCapacity: true)

        for (index, desc) in descriptors.enumerated() {
            if index > 0 {
                let sep = UIView()
                sep.translatesAutoresizingMaskIntoConstraints = false
                sep.isUserInteractionEnabled = false
                sep.widthAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale)).isActive = true
                sep.heightAnchor.constraint(equalToConstant: dp(14)).isActive = true
                separators.append(sep)
                stack.addArrangedSubview(sep)
            }
            let btn = DynamicInspectorTabButton(descriptor: desc)
            btn.onSelect = { [weak self] in self?.onSelect?(desc.id) }
            btn.onClose = desc.closable ? { [weak self] in self?.onClose?(desc.id) } : nil
            btn.onHoverChanged = { [weak self] in self?.updateSeparatorVisibility() }
            tabButtons.append(btn)
            stack.addArrangedSubview(btn)
        }
        recolor()
        updateSeparatorVisibility()
        setNeedsLayout()
        DispatchQueue.main.async { [weak self] in
            self?.syncScrollability()
            self?.revealActiveTab()
        }
    }

    private func syncScrollability() {
        scroll.layoutIfNeeded()
        let maxX = max(0, scroll.contentSize.width - scroll.bounds.width)
        scroll.isScrollEnabled = maxX > 1
        let clampedX = min(max(0, scroll.contentOffset.x), maxX)
        if abs(scroll.contentOffset.x - clampedX) > 0.5 || scroll.contentOffset.y != 0 {
            scroll.contentOffset = CGPoint(x: clampedX, y: 0)
        }
    }

    private func revealActiveTab() {
        guard scroll.isScrollEnabled, let active = tabButtons.first(where: { $0.descriptor.isActive }) else { return }
        scroll.layoutIfNeeded()
        let frame = active.convert(active.bounds, to: scroll)
        let maxX = max(0, scroll.contentSize.width - scroll.bounds.width)
        var targetX = scroll.contentOffset.x
        if frame.minX < targetX {
            targetX = frame.minX
        } else if frame.maxX > targetX + scroll.bounds.width {
            targetX = frame.maxX - scroll.bounds.width
        }
        targetX = min(max(0, targetX), maxX)
        if abs(targetX - scroll.contentOffset.x) > 0.5 {
            scroll.setContentOffset(CGPoint(x: targetX, y: 0), animated: false)
        }
    }

    func recolor() {
        addButton.tintColor = HQPalette.label2
        popOutButton.tintColor = HQPalette.label2
        let sepColor = HQPalette.label.withAlphaComponent(traitCollection.userInterfaceStyle == .dark ? 0.16 : 0.14)
        for sep in separators { sep.backgroundColor = sepColor }
        for btn in tabButtons { btn.recolor() }
    }

    private func updateSeparatorVisibility() {
        for (idx, sep) in separators.enumerated() {
            let left = idx < tabButtons.count ? tabButtons[idx] : nil
            let right = (idx + 1) < tabButtons.count ? tabButtons[idx + 1] : nil
            let hide = (left?.isSelectedOrHovered == true) || (right?.isSelectedOrHovered == true)
            sep.alpha = hide ? 0 : 1
        }
    }
}

extension DynamicInspectorTabsView: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
        let clampedX = min(max(0, scrollView.contentOffset.x), maxX)
        if scrollView.contentOffset.y != 0 || scrollView.contentOffset.x < 0 || scrollView.contentOffset.x > maxX {
            scrollView.contentOffset = CGPoint(x: clampedX, y: 0)
        }
    }
}

@MainActor
private final class DynamicInspectorTabButton: UIControl {
    let descriptor: MacInspector.DynamicTabDescriptor
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onHoverChanged: (() -> Void)?

    var isSelectedOrHovered: Bool { descriptor.isActive || hovered }

    private let pillBg = UIView()
    private let leadBox = UIView()
    private let iconView = UIImageView()
    private let closeButton = UIButton(type: .system).hqPad()
    private let titleLabel = UILabel()
    private var hovered = false

    init(descriptor: MacInspector.DynamicTabDescriptor) {
        self.descriptor = descriptor
        super.init(frame: .zero)
        clipsToBounds = false
        MacTitleBarClick.markInteractive(self)
        MacHover.drawsOwnHover(self)
        toolTip = descriptor.title
        accessibilityLabel = descriptor.title
        accessibilityTraits = descriptor.isActive ? [.button, .selected] : .button

        pillBg.isUserInteractionEnabled = false
        pillBg.layer.cornerRadius = dp(8)
        pillBg.layer.cornerCurve = .continuous
        pillBg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pillBg)

        leadBox.translatesAutoresizingMaskIntoConstraints = false
        addSubview(leadBox)

        let symCfg = UIImage.SymbolConfiguration(pointSize: dp(13), weight: .regular)
        iconView.image = UIImage(systemName: descriptor.symbolName, withConfiguration: symCfg)
        iconView.contentMode = .center
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        leadBox.addSubview(iconView)

        var xCfg = UIButton.Configuration.plain()
        xCfg.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: dp(10.5), weight: .semibold))
        xCfg.contentInsets = .zero
        closeButton.configuration = xCfg
        closeButton.alpha = 0
        closeButton.isHidden = !descriptor.closable
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.accessibilityLabel = "Close \(descriptor.title)"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        MacTitleBarClick.markInteractive(closeButton)
        leadBox.addSubview(closeButton)

        titleLabel.text = descriptor.title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.isUserInteractionEnabled = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(titleLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: dp(28)),
            widthAnchor.constraint(lessThanOrEqualToConstant: dp(138)),
            pillBg.leadingAnchor.constraint(equalTo: leadingAnchor),
            pillBg.trailingAnchor.constraint(equalTo: trailingAnchor),
            pillBg.topAnchor.constraint(equalTo: topAnchor),
            pillBg.bottomAnchor.constraint(equalTo: bottomAnchor),

            leadBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(8)),
            leadBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            leadBox.widthAnchor.constraint(equalToConstant: dp(18)),
            leadBox.heightAnchor.constraint(equalToConstant: dp(18)),

            iconView.centerXAnchor.constraint(equalTo: leadBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: leadBox.centerYAnchor),
            closeButton.leadingAnchor.constraint(equalTo: leadBox.leadingAnchor),
            closeButton.trailingAnchor.constraint(equalTo: leadBox.trailingAnchor),
            closeButton.topAnchor.constraint(equalTo: leadBox.topAnchor),
            closeButton.bottomAnchor.constraint(equalTo: leadBox.bottomAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: leadBox.trailingAnchor, constant: dp(6)),
            titleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(8)),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        addAction(UIAction { [weak self] _ in self?.onSelect?() }, for: .touchUpInside)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (btn: DynamicInspectorTabButton, _) in
            btn.recolor()
        }
        recolor()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { recolor() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        let next = g.state == .began || g.state == .changed
        guard next != hovered else { return }
        hovered = next
        recolor()
        onHoverChanged?()
    }

    func recolor() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let active = descriptor.isActive
        let chrome = min(ChatTitleView.macChrome, 1.12)
        titleLabel.font = HQFont.face(ofSize: max(HQFont.macSmallest, (15.5 * chrome).rounded()), weight: active ? .semibold : .medium)
        titleLabel.textColor = (active || hovered) ? HQPalette.label : HQPalette.label2
        iconView.tintColor = (active || hovered) ? HQPalette.label : HQPalette.label2
        closeButton.tintColor = HQPalette.label

        // Leading icon <-> ✕ hover swap (OpenBot zero-reflow pattern).
        let swapToClose = descriptor.closable && hovered
        iconView.alpha = swapToClose ? 0 : 1
        closeButton.alpha = swapToClose ? 1 : 0

        if active {
            pillBg.backgroundColor = dark ? UIColor(white: 1, alpha: 0.10) : UIColor(white: 0, alpha: 0.06)
            pillBg.layer.borderWidth = HQShape.pixel(traitCollection.displayScale)
            pillBg.layer.borderColor = (dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.08)).cgColor
        } else if hovered {
            pillBg.backgroundColor = HQPalette.label.withAlphaComponent(dark ? 0.07 : 0.05)
            pillBg.layer.borderWidth = 0
        } else {
            pillBg.backgroundColor = .clear
            pillBg.layer.borderWidth = 0
        }
    }
}
#endif
