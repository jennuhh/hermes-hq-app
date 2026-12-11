#if targetEnvironment(macCatalyst)
import UIKit

/// Unified top navigation and workspace tab bar sitting across the translucent glass window shell
/// directly above the floating rounded content canvas card, aligned horizontally with the traffic lights.
@MainActor
final class MacWorkspaceBar: UIView {
    static let height: CGFloat = MacGlassShell.topBarHeight

    enum Destination: Hashable {
        case place(tag: Int)
        case bot(id: String, accountId: String? = nil)
        case session(profile: String, id: String, accountId: String? = nil)
    }

    struct TabItem: Equatable {
        var id: String
        var title: String
        var gatewayTag: String? = nil
        var iconName: String?
        var customIcon: UIImage?
        var destination: Destination
        var isWorking: Bool = false
        var isUnread: Bool = false
        var closable: Bool = true
        var isActive: Bool = false

        var toolTipText: String {
            guard let gatewayTag, !gatewayTag.isEmpty, !title.contains(gatewayTag) else { return title }
            return "\(title) · \(gatewayTag)"
        }
    }

    private weak var split: RootSplitController?
    private weak var tabs: MainTabController?

    // Left controls: Back, Forward, and optional collapsible list toggle (only shown when a list column can fold).
    private let backButton = BarIconButton(symbol: "chevron.left", weight: .semibold, label: "Back", tip: KeyCommands.tooltip("Back", for: KeyCommands.back))
    private let forwardButton = BarIconButton(symbol: "chevron.right", weight: .semibold, label: "Forward", tip: "Forward")
    private let listToggleButton = BarIconButton(
        symbol: UIImage(systemName: "rectangle.leadingthird.inset.filled") != nil ? "rectangle.leadingthird.inset.filled" : "sidebar.leading",
        weight: .medium, label: "Hide List", tip: KeyCommands.tooltip("Hide List", for: KeyCommands.toggleList)
    )

    /// [rail-top-bar] Owner 2026-11-28: "we also can probably not have the search and new message next to each other
    /// like this bc now we have more room on the top". While the sidebar is folded to its rail, Search is here, first
    /// in the bar (New Chat is the bar's own + at its far end); open, the sidebar's header has both.
    private let searchButton = BarIconButton(symbol: "magnifyingglass", weight: .medium, label: "Search", tip: KeyCommands.tooltip("Search or jump to…", for: KeyCommands.openQuickly))

    // Center scrollable workspace tab strip
    private let scroll = UIScrollView()
    /// Holds `scroll` and carries the edge fade: a mask on the scroll view itself would move with its content.
    private let scrollHost = UIView()
    private let scrollFade = CAGradientLayer()
    private var lastScrollFadeState: (bounds: CGRect, right: Bool)?
    private var lastActiveTabId: String?
    private let strip = UIStackView()
    private var tabViews: [WorkspaceTabButton] = []
    /// The row's tabs as drawn, left to right (the place's own tab first while it shows): what the keys walk.
    private var shownItems: [TabItem] = []

    // Trailing + button
    private let addButton = BarIconButton(symbol: "plus", weight: .medium, label: "New Chat", tip: KeyCommands.tooltip("New Chat", for: KeyCommands.newChat))

    // History state
    private var history: [Destination] = []
    private var historyIndex: Int = -1
    private var navigatingHistory = false

    // Persistent workspace tabs (browser-style: stay until explicitly closed, appended on the right, saved per gateway)
    private var tabList = WorkspaceTabList()
    private var loadedGatewayId: String?
    private var seededForDemo = false
    /// Prevents a tab currently being closed from getting re-recorded while the detail pane transitions.
    private var closingTabId: String?

    private var themeToken: NSObjectProtocol?
    private var allGatewaysToken: NSObjectProtocol?
    private var poolToken: UUID?

    // Drag-to-reorder state
    private struct DragState {
        let draggedId: String
        let originalOrder: [String]
        var order: [String]
        let widths: [String: CGFloat]
        let initialMinX: [String: CGFloat]
        let totalWidth: CGFloat
        let grabOffsetX: CGFloat
        let rightToLeft: Bool
        var lastScrollTimestamp: CFTimeInterval = 0
    }

    private let windowDragGesture = UIPanGestureRecognizer()
    private lazy var tabDragGesture = MacGripPan(target: self, action: #selector(handleTabDrag(_:)))
    private weak var pendingDragTab: WorkspaceTabButton?
    private var dragState: DragState?
    private var settlingDrag = false
    private var needsRebuildAfterDrag = false
    private var dragGeneration = 0
    private var autoScrollLink: CADisplayLink?

    init(split: RootSplitController, tabs: MainTabController) {
        self.split = split
        self.tabs = tabs
        super.init(frame: .zero)
        accessibilityIdentifier = "mac-workspace-bar"
        backgroundColor = .clear
        isOpaque = false

        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        scroll.alwaysBounceVertical = false
        scroll.backgroundColor = .clear
        scroll.delaysContentTouches = false
        scroll.delegate = self
        // [mac-crisp] The strip reaches into the titlebar band now that it sits on the window buttons' middle: the
        // system then frosted it as a scroll view under a bar, blurring every tab. It is a bar, not content.
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.topEdgeEffect.isHidden = true
        scroll.bottomEdgeEffect.isHidden = true
        scroll.leftEdgeEffect.isHidden = true
        scroll.rightEdgeEffect.isHidden = true
        scrollHost.backgroundColor = .clear
        scrollHost.addSubview(scroll)
        scrollFade.startPoint = CGPoint(x: 0, y: 0.5)
        scrollFade.endPoint = CGPoint(x: 1, y: 0.5)

        strip.axis = .horizontal
        strip.alignment = .center
        // [mac-polish-1209] dp(24), was dp(4): the chips' pads are equal now (12 each side, was 12 / 30 with room kept
        // for a hidden ✕), so the gap between chips takes the room the trailing pad gave up. From one name's end to the
        // next tab's mark is 48 design points (46 in 1547, the next step on the scale): the quiet chips' room to breathe.
        strip.spacing = dp(24)
        strip.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(strip)

        NSLayoutConstraint.activate([
            strip.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            strip.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            strip.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            strip.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])

        for view in [searchButton, backButton, forwardButton, listToggleButton, scrollHost, addButton] as [UIView] {
            addSubview(view)
        }
        searchButton.accessibilityIdentifier = "mac-sidebar.search"   // the same button, wherever it stands
        searchButton.addAction(UIAction { _ in
            UIApplication.shared.sendAction(KeyCommands.openQuickly, to: UIApplication.shared.delegate, from: nil, for: nil)
        }, for: .touchUpInside)

        backButton.addAction(UIAction { [weak self] _ in self?.goBack() }, for: .touchUpInside)
        forwardButton.addAction(UIAction { [weak self] _ in self?.goForward() }, for: .touchUpInside)
        listToggleButton.addAction(UIAction { [weak self] _ in self?.listToggleTapped() }, for: .touchUpInside)
        addButton.addAction(UIAction { _ in
            UIApplication.shared.sendAction(KeyCommands.newChat, to: UIApplication.shared.delegate, from: nil, for: nil)
        }, for: .touchUpInside)

        // Window drag on empty background space of the bar.
        windowDragGesture.addTarget(self, action: #selector(handleWindowDrag(_:)))
        windowDragGesture.delegate = self
        windowDragGesture.minimumNumberOfTouches = 1
        addGestureRecognizer(windowDragGesture)

        // Direct horizontal drag on tabs to reorder sessions and bot chats in place.
        tabDragGesture.delegate = self
        tabDragGesture.minimumNumberOfTouches = 1
        tabDragGesture.maximumNumberOfTouches = 1
        tabDragGesture.allowedScrollTypesMask = []
        tabDragGesture.cancelsTouchesInView = true
        strip.addGestureRecognizer(tabDragGesture)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (bar: MacWorkspaceBar, _) in
            bar.recolor()
        }
        themeToken = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.recolor() }
        }
        allGatewaysToken = NotificationCenter.default.addObserver(forName: AllGatewaysMode.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadForModeChange() }
        }
        if let appModel = tabs.services as? AppModel {
            poolToken = appModel.gatewayPool.observe { [weak self] in
                self?.sync()
            }
        }

        // [mac-crisp] Buttons and tabs follow the window buttons' middle once the NSWindow is found.
        NotificationCenter.default.addObserver(self, selector: #selector(chromeWindowAttached), name: MacGlassShell.didAttachWindow, object: nil)

        updateHistoryButtons()
        recolor()
    }

    @objc private func chromeWindowAttached() { setNeedsLayout() }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
        if let themeToken { NotificationCenter.default.removeObserver(themeToken) }
        if let allGatewaysToken { NotificationCenter.default.removeObserver(allGatewaysToken) }
        if let poolToken, let appModel = tabs?.services as? AppModel {
            appModel.gatewayPool.stopObserving(poolToken)
        }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { cancelDragIfNeeded() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        sync()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let chrome = MacSidebar.chrome
        let btnSize = min(h - dp(8), (34 * chrome).rounded())
        let midY = MacGlassShell.chromeMidY(in: self, height: h)

        var x: CGFloat = MacSpacing.md
        // [rail-top-bar] Search leads the bar while the sidebar is its rail (the open sidebar's header holds it).
        // [mac-settings-in-window] Settings has its own Search Settings field in the expanded sidebar.
        searchButton.isHidden = !MacSidebar.isCollapsed || (split?.isShowingMacSettings == true)
        if searchButton.isHidden {
            searchButton.frame = .zero
        } else {
            searchButton.frame = CGRect(x: x, y: (midY - btnSize / 2).rounded(), width: btnSize, height: btnSize)
            x += btnSize + MacSpacing.md
        }
        backButton.frame = CGRect(x: x, y: (midY - btnSize / 2).rounded(), width: btnSize, height: btnSize)
        x += btnSize + MacSpacing.xs2
        forwardButton.frame = CGRect(x: x, y: (midY - btnSize / 2).rounded(), width: btnSize, height: btnSize)
        x += btnSize + MacSpacing.md

        if !listToggleButton.isHidden {
            listToggleButton.frame = CGRect(x: x, y: (midY - btnSize / 2).rounded(), width: btnSize, height: btnSize)
            x += btnSize + MacSpacing.md
        } else {
            listToggleButton.frame = .zero
        }

        let trailingPad: CGFloat = MacSpacing.md
        let addFrame = CGRect(x: bounds.width - trailingPad - btnSize, y: (midY - btnSize / 2).rounded(), width: btnSize, height: btnSize)
        addButton.frame = addFrame

        var stripHeight = min(h - dp(4), max(dp(36), (34 * chrome).rounded() + dp(4)))
        // [mac-polish-1209] The strip shares the buttons' middle exactly: its height differs from theirs by an even
        // number of screen pixels (29 against 26 left the tabs' glyphs half a pixel to two pixels under the arrows' at 1x),
        // and it stands centred on the buttons' own rounded box rather than rounding its own.
        // [mac-polish-1209] The screen's pixels (`MacIdiom.backing`), not UIKit's displayScale, which says 2 at 1x too.
        let pixelPair = 2 / MacIdiom.backing   // two screen pixels: half of it is one pixel
        stripHeight = btnSize + ((stripHeight - btnSize) / pixelPair).rounded(.down) * pixelPair
        let buttonTop = (midY - btnSize / 2).rounded()
        let scrollWidth = max(0, addFrame.minX - MacSpacing.md - x)
        scrollHost.frame = CGRect(x: x, y: buttonTop + (btnSize - stripHeight) / 2, width: scrollWidth, height: stripHeight)
        scroll.frame = scrollHost.bounds
        scroll.layoutIfNeeded()   // the strip's width (the content size) before the fade reads it
        updateTabStopInset()
        // [mac-polish-1209] The first layout (and a rebuilt strip) rests on a whole tab too, unless a scroll is
        // under way: it is snapped when it ends.
        if snapWork == nil, !isSnapScrolling, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating {
            snapToWholeTab(animated: false)
        }
        updateScrollFade()
    }

    // MARK: [mac-polish-1209] Whole tabs at the strip's leading edge

    // The strip's leading fade went on 2026-12-08, but its offset was never snapped, so a tab scrolled half out of
    // view stood cut mid-word beside the forward arrow ("eek"), in every window. The strip now always rests with a
    // whole tab at its leading edge: after a scroll the app makes, when a drag or a fling ends, after a mouse wheel
    // stops, and at layout. Its trailing end may run under the fade, as before.

    /// A scroll the strip started itself (`setContentOffset(_:animated: true)`); nothing snaps until it lands.
    private var isSnapScrolling = false
    /// A snap waiting for a mouse wheel's (or another non-drag) scroll to stop.
    private var snapWork: DispatchWorkItem?

    private func onPixel(_ value: CGFloat) -> CGFloat {
        let scale = MacIdiom.backing   // [mac-polish-1209] the screen's pixels, not UIKit's displayScale (2 at 1x too)
        return (value * scale).rounded() / scale
    }

    /// Where a tab starts, in the strip's content: the offsets the strip may rest on, first to last.
    private func tabStarts() -> [CGFloat] {
        var starts: [CGFloat] = [0]
        for view in tabViews where view.superview === strip && !view.isHidden {
            let start = onPixel(strip.frame.minX + view.center.x - view.bounds.width / 2)
            if start > 0.5 { starts.append(start) }
        }
        return starts.sorted()
    }

    /// [mac-polish-1209] A tab's frame in the strip's content.
    private func contentFrame(of tab: UIView) -> CGRect {
        tab.convert(tab.bounds, to: strip).offsetBy(dx: strip.frame.minX, dy: 0)
    }

    private var activeTab: WorkspaceTabButton? {
        tabViews.first(where: { $0.item.isActive && $0.superview === strip && !$0.isHidden })
    }

    /// [mac-polish-1209] The whole-tab offset that shows `tab` whole and the most of the strip with it: the smallest
    /// tab start at which it fits (0 when everything up to it fits), so the strip never hides a tab on the left that
    /// it has room for. A tab wider than the strip starts at the leading edge.
    private func bestStop(for tab: UIView, _ starts: [CGFloat]) -> CGFloat {
        let frame = contentFrame(of: tab)
        let needed = frame.maxX - scroll.bounds.width
        if let fit = starts.first(where: { $0 >= needed - 0.5 && $0 <= frame.minX + 0.5 }) { return fit }
        return starts.last(where: { $0 <= frame.minX + 0.5 }) ?? 0
    }

    /// The farthest the strip scrolls. [mac-polish-1209] The last tab start at or before the plain end, so no empty
    /// room shows after the last tab while one is hidden on the left (it used to run on to the first start past the
    /// end, leaving up to a tab's width blank). Only when the chosen tab can stand whole no other way (it is the last
    /// one) does it reach the first start past the end, with that little room after it, as a browser's tab row has.
    private func lastTabStop(_ starts: [CGFloat]) -> CGFloat {
        let plainMax = max(0, scroll.contentSize.width - scroll.bounds.width)
        guard plainMax > 0.5 else { return 0 }
        let within = starts.last(where: { $0 <= plainMax + 0.5 }) ?? 0
        if let active = activeTab { return max(within, bestStop(for: active, starts)) }
        return within
    }

    /// The room after the content that lets the strip reach `lastTabStop`.
    private func updateTabStopInset() {
        let plainMax = max(0, scroll.contentSize.width - scroll.bounds.width)
        let extra = max(0, lastTabStop(tabStarts()) - plainMax)
        if abs(scroll.contentInset.right - extra) > 0.25 {
            scroll.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: extra)
        }
    }

    /// The whole-tab offset nearest `x`.
    private func nearestTabStop(to x: CGFloat) -> CGFloat {
        let starts = tabStarts()
        let last = lastTabStop(starts)
        let stops = starts.filter { $0 <= last + 0.5 }
        return stops.min(by: { abs($0 - x) < abs($1 - x) }) ?? 0
    }

    private func moveStrip(to x: CGFloat, animated: Bool) {
        guard abs(scroll.contentOffset.x - x) > 0.25 else { return }
        let animate = animated && !HQMotion.reduced && window != nil
        if animate { isSnapScrolling = true }
        scroll.setContentOffset(CGPoint(x: x, y: scroll.contentOffset.y), animated: animate)
        if !animate {
            isSnapScrolling = false   // a jump ends any slide still under way
            updateScrollFade()
        }
    }

    /// Rests the strip on the whole tab nearest where it stands now.
    private func snapToWholeTab(animated: Bool) {
        snapWork?.cancel()
        snapWork = nil
        guard dragState == nil, !settlingDrag, scroll.bounds.width > 0 else { return }
        var target = nearestTabStop(to: scroll.contentOffset.x)
        // [mac-polish-1209] A stop that leaves room after the last tab (the strip grew, or a tab closed) gives way to
        // the chosen tab's best stop: the most shown, nothing hidden on the left that fits.
        let plainMax = max(0, scroll.contentSize.width - scroll.bounds.width)
        if target > plainMax + 0.5 || plainMax <= 0.5 {
            let starts = tabStarts()
            target = activeTab.map { bestStop(for: $0, starts) } ?? 0
            if plainMax <= 0.5 { target = 0 }
        }
        moveStrip(to: target, animated: animated)
    }

    /// Shows `tab` whole, with a whole tab at the leading edge. Was `scrollRectToVisible`, which stopped wherever the
    /// tab's edge (plus a 12 pt margin) fell, often mid-way through its neighbour.
    private func revealTab(_ tab: UIView, animated: Bool) {
        guard scroll.bounds.width > 0 else { return }
        updateTabStopInset()
        let frame = contentFrame(of: tab)
        let offset = scroll.contentOffset.x
        let width = scroll.bounds.width
        var target = nearestTabStop(to: offset)
        // [mac-polish-1209] Out of view either way: the stop that shows it whole and the most with it (`bestStop`).
        if frame.minX < offset + 0.5 || frame.maxX > offset + width - 0.5 {
            target = bestStop(for: tab, tabStarts())
        }
        moveStrip(to: target, animated: animated)
    }

    /// A scroll that isn't a drag (a mouse wheel's steps) is snapped once it has been still a moment.
    private func scheduleWholeTabSnap() {
        snapWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.snapWork = nil
            guard !self.scroll.isTracking, !self.scroll.isDragging, !self.scroll.isDecelerating else { return }
            self.snapToWholeTab(animated: true)
        }
        snapWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    /// Tabs that run past the trailing edge fade out there instead of being cut mid-word by the + button.
    /// [refine 2026-12-08] Only there. The leading edge faded too, so a tab scrolled half out left two ghost letters
    /// ("ct") beside the forward arrow; the strip ends cleanly at that edge now, as a tab row does.
    private func updateScrollFade() {
        let bounds = scrollHost.bounds
        let width = bounds.width
        guard width > 0 else { return }
        let hiddenRight = scroll.contentSize.width - scroll.contentOffset.x - width > 0.5
        if let last = lastScrollFadeState, last.bounds == bounds, last.right == hiddenRight {
            return
        }
        lastScrollFadeState = (bounds, hiddenRight)
        guard hiddenRight else {
            if scrollHost.layer.mask != nil { scrollHost.layer.mask = nil }
            return
        }
        let fade = min(dp(28), width / 3) / width
        let clear = UIColor.clear.cgColor, solid = UIColor.black.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        scrollFade.frame = bounds
        scrollFade.colors = [solid, solid, solid, clear]
        scrollFade.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
        if scrollHost.layer.mask !== scrollFade { scrollHost.layer.mask = scrollFade }
        CATransaction.commit()
    }

    // MARK: - Syncing State

    private var isDemoMode: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-HQDemoLists")
        #else
        false
        #endif
    }

    private var currentGatewayId: String? { tabs?.services.account?.id }
    private var appModel: AppModel? { tabs?.services as? AppModel }
    private var isUnifiedWorkspaceTabs: Bool { appModel?.isAllGatewaysActive == true }

    private func gatewayTitle(for accountId: String?) -> String? {
        guard let accountId, !accountId.isEmpty, let appModel else { return nil }
        if let row = appModel.settingsHub.accounts.first(where: { $0.id == accountId }) {
            return row.title
        }
        if let acc = appModel.signIn.store.accounts.first(where: { $0.id == accountId }) {
            return GatewayNaming.title(url: acc.baseURL, label: acc.label)
        }
        return nil
    }

    /// Called when the user toggles All Gateways Together on or off.
    private func reloadForModeChange() {
        cancelDragIfNeeded()
        loadedGatewayId = nil
        closingTabId = nil
        tabList = WorkspaceTabList()
        sync()
    }

    /// Called when the user switches gateways (`RootSplitController.tabsRebuilt()`).
    func reloadForGateway() {
        cancelDragIfNeeded()
        closingTabId = nil
        if isUnifiedWorkspaceTabs {
            // [all-gateways] Keep the shared cross-gateway tab strip & back/forward history intact.
            sync()
            return
        }
        history.removeAll()
        historyIndex = -1
        loadedGatewayId = nil
        seededForDemo = false
        tabList = WorkspaceTabList()
        sync()
    }

    func sync() {
        guard split != nil, let tabs else { return }
        loadPersistedTabsIfNeeded()
        syncListToggle()
        seedDemoTabsIfNeeded()
        let lookup = buildTabLookup(tabs: tabs)
        recordCurrentDestinationIfNeeded(lookup: lookup)
        let rebuilt = rebuildTabStrip(lookup: lookup)
        let activeId = shownItems.first(where: \.isActive)?.id
        if activeId != lastActiveTabId {
            lastActiveTabId = activeId
            scrollActiveTabIntoView()
        }
        updateHistoryButtons()
        if rebuilt { recolor() }
    }

    private struct TabLookup {
        let sessionsById: [String: SessionSummary]
        let botsById: [String: Bot]
        let botsByScopedKey: [ScopedBotKey: Bot]
        let hasBotTabs: Bool
    }

    private func buildTabLookup(tabs: MainTabController) -> TabLookup {
        let openTabs = tabList.tabs
        guard !openTabs.isEmpty else {
            return TabLookup(sessionsById: [:], botsById: [:], botsByScopedKey: [:], hasBotTabs: false)
        }
        var needSessionIds: Set<String> = []
        var needBotIds: Set<String> = []
        var needSecondaryAccountIds: Set<String> = []
        for t in openTabs {
            switch t.kind {
            case .session: needSessionIds.insert(t.id)
            case .bot:
                needBotIds.insert(t.id)
                if let accountId = t.accountId, accountId != currentGatewayId {
                    needSecondaryAccountIds.insert(accountId)
                }
            }
        }
        var sessionsById: [String: SessionSummary] = [:]
        if !needSessionIds.isEmpty {
            sessionsById.reserveCapacity(needSessionIds.count)
            for s in tabs.services.sessions where needSessionIds.contains(s.id) && sessionsById[s.id] == nil {
                sessionsById[s.id] = s
                if sessionsById.count == needSessionIds.count { break }
            }
        }
        var botsById: [String: Bot] = [:]
        var botsByScopedKey: [ScopedBotKey: Bot] = [:]
        if !needBotIds.isEmpty {
            botsById.reserveCapacity(needBotIds.count)
            let primaryId = currentGatewayId
            for b in tabs.services.bots where needBotIds.contains(b.id) {
                if botsById[b.id] == nil { botsById[b.id] = b }
                if let primaryId {
                    botsByScopedKey[ScopedBotKey(accountId: primaryId, profile: b.id)] = b
                }
            }
            if let appModel, !needSecondaryAccountIds.isEmpty {
                for accountId in needSecondaryAccountIds {
                    guard let ctx = appModel.gatewayPool.context(for: accountId) else { continue }
                    for b in ctx.bots where needBotIds.contains(b.id) {
                        botsByScopedKey[ScopedBotKey(accountId: accountId, profile: b.id)] = b
                    }
                }
            }
        }
        return TabLookup(sessionsById: sessionsById, botsById: botsById, botsByScopedKey: botsByScopedKey, hasBotTabs: !needBotIds.isEmpty)
    }

    private func loadPersistedTabsIfNeeded() {
        let unified = isUnifiedWorkspaceTabs
        let key = unified ? WorkspaceTabList.unifiedStorageKey : WorkspaceTabList.storageKey(for: currentGatewayId)
        guard loadedGatewayId != key else { return }
        loadedGatewayId = key
        if isDemoMode {
            tabList = WorkspaceTabList()
        } else if unified {
            var loaded = WorkspaceTabList.loadUnified()
            if let appModel {
                let validIds = Set(appModel.signIn.store.accounts.map(\.id))
                if loaded.prune(keepingAccounts: validIds) { loaded.saveUnified() }
            }
            tabList = loaded
        } else {
            tabList = WorkspaceTabList.load(gatewayId: currentGatewayId)
        }
    }

    private func persistTabs() {
        guard !isDemoMode else { return }
        if isUnifiedWorkspaceTabs {
            tabList.saveUnified()
        } else {
            tabList.save(gatewayId: currentGatewayId)
        }
    }

    private func syncListToggle() {
        guard let split else { return }
        let show = !split.isShowingMacSettings && split.canToggleList
        let changed = listToggleButton.isHidden == show
        listToggleButton.isHidden = !show
        if show {
            let hidden = split.isListCollapsedForUser
            listToggleButton.accessibilityLabel = hidden ? "Show List" : "Hide List"
            listToggleButton.toolTip = KeyCommands.tooltip(hidden ? "Show List" : "Hide List", for: KeyCommands.toggleList)
            listToggleButton.isSelectedState = hidden
        }
        if changed { setNeedsLayout() }
    }

    /// Demo-only tab seeding (`-HQDemoLists`) so demo/screenshot builds show populated tabs immediately.
    /// Live runs never auto-seed: only sessions & bots explicitly opened by the user appear on the bar.
    private func seedDemoTabsIfNeeded() {
        guard isDemoMode, !seededForDemo, let tabs else { return }
        let sessions = tabs.services.sessions.filter {
            !$0.archived && $0.source != "cron" && $0.source != "tool" && SessionList.isVisible($0)
        }
        guard !sessions.isEmpty else { return }
        seededForDemo = true
        let sorted = sessions.sorted { a, b in
            let ar = a.isRunning ? 0 : (a.unread ? 1 : 2)
            let br = b.isRunning ? 0 : (b.unread ? 1 : 2)
            if ar != br { return ar < br }
            return (a.lastActive ?? .distantPast) > (b.lastActive ?? .distantPast)
        }
        for session in sorted.prefix(4) {
            tabList.open(WorkspaceTabRecord(kind: .session, profile: session.profile, id: session.id, title: SessionRowView.title(session)))
        }
    }

    private func destination(for record: WorkspaceTabRecord) -> Destination {
        switch record.kind {
        case .session: .session(profile: record.profile, id: record.id, accountId: record.accountId)
        case .bot: .bot(id: record.id, accountId: record.accountId)
        }
    }

    private func tabId(for dest: Destination) -> String? {
        switch dest {
        case .session(let profile, let id, let accountId):
            WorkspaceTabRecord(kind: .session, profile: profile, id: id, title: "", accountId: accountId).tabId
        case .bot(let id, let accountId):
            WorkspaceTabRecord(kind: .bot, profile: id, id: id, title: "", accountId: accountId).tabId
        case .place: nil
        }
    }

    private func currentDestination() -> Destination? {
        guard let split, let tabs else { return nil }
        let scopedAccountId = isUnifiedWorkspaceTabs ? currentGatewayId : nil
        if !split.detailIsEmpty, let first = split.detail.viewControllers.first {
            if let chat = first as? ChatViewController {
                if chat.isUntouchedStartPage { return nil }   // [start-page] no tab until it is a chat (its first message)
                if let live = chat.session as? LiveChatSession {
                    if live.menus.isBotChat { return .bot(id: live.profile, accountId: scopedAccountId) }
                    if let sid = live.storedSessionId ?? live.resolvedStoredId, !sid.isEmpty {
                        return .session(profile: live.profile, id: sid, accountId: scopedAccountId)
                    }
                    return .bot(id: live.profile, accountId: scopedAccountId)
                }
                let title = chat.session.title
                if let s = tabs.services.sessions.first(where: { SessionRowView.title($0) == title || $0.title == title }) {
                    return .session(profile: s.profile, id: s.id, accountId: scopedAccountId)
                }
                if let b = tabs.services.bots.first(where: { $0.name == title }) {
                    return .bot(id: b.id, accountId: scopedAccountId)
                }
            }
            if let title = first.title, !title.isEmpty {
                if let s = tabs.services.sessions.first(where: { SessionRowView.title($0) == title || $0.title == title }) {
                    return .session(profile: s.profile, id: s.id, accountId: scopedAccountId)
                }
                if let b = tabs.services.bots.first(where: { $0.name == title }) {
                    return .bot(id: b.id, accountId: scopedAccountId)
                }
            }
        }
        if let tag = tabs.selectedViewController?.tabBarItem.tag {
            return .place(tag: tag)
        }
        return nil
    }

    private func recordCurrentDestinationIfNeeded(lookup: TabLookup? = nil) {
        guard let dest = currentDestination(), let tabs else { return }
        let lookup = lookup ?? buildTabLookup(tabs: tabs)
        var changed = false

        // Ensure an opened bot/session stays in the strip (appended on the right, no eviction cap).
        let currentTabId = tabId(for: dest)
        if currentTabId != closingTabId {
            closingTabId = nil
            switch dest {
            case .session(let profile, let id, let accountId):
                let summary = tabs.services.sessions.first { $0.id == id }
                let chatTitle = (split?.detail.viewControllers.first as? ChatViewController)?.navigationItem.title
                let title = summary.map(SessionRowView.title) ?? chatTitle ?? "Chat"
                let record = WorkspaceTabRecord(kind: .session, profile: profile, id: id, title: title, accountId: accountId)
                if tabList.open(record) { changed = true }
            case .bot(let id, let accountId):
                if let bot = tabs.services.bots.first(where: { $0.id == id }) {
                    let record = WorkspaceTabRecord(kind: .bot, profile: id, id: id, title: bot.name, accountId: accountId)
                    if tabList.open(record) { changed = true }
                }
            case .place:
                break
            }
        }

        // Refresh titles for already-open tabs when live session/bot names arrive or are renamed.
        let openTabs = tabList.tabs
        if !openTabs.isEmpty {
            for record in openTabs {
                let isPrimaryRecord = record.accountId == nil || record.accountId == currentGatewayId
                switch record.kind {
                case .session:
                    if isPrimaryRecord, let s = lookup.sessionsById[record.id],
                       tabList.updateTitle(tabId: record.tabId, title: SessionRowView.title(s)) { changed = true }
                case .bot:
                    let resolvedBot: Bot? = if let accountId = record.accountId {
                        lookup.botsByScopedKey[ScopedBotKey(accountId: accountId, profile: record.id)]
                    } else {
                        lookup.botsById[record.id]
                    }
                    if let b = resolvedBot,
                       tabList.updateTitle(tabId: record.tabId, title: b.name) { changed = true }
                }
            }
        }

        if changed { persistTabs() }

        guard !navigatingHistory else { return }
        if historyIndex >= 0, historyIndex < history.count, history[historyIndex] == dest { return }
        if historyIndex + 1 < history.count {
            history.removeSubrange((historyIndex + 1)...)
        }
        history.append(dest)
        if history.count > 40 { history.removeFirst() }
        historyIndex = history.count - 1
    }

    @discardableResult
    private func rebuildTabStrip(lookup: TabLookup? = nil) -> Bool {
        guard let tabs else { return false }
        if dragState != nil || settlingDrag {
            needsRebuildAfterDrag = true
            return false
        }
        let lookup = lookup ?? buildTabLookup(tabs: tabs)
        let inSettings = split?.isShowingMacSettings == true
        let current = inSettings ? nil : currentDestination()

        // Only open chats and sessions appear as tabs on the top bar; the sidebar owns switching sections.
        let openTabs = tabList.tabs
        let sessionsById = lookup.sessionsById
        let botsById = lookup.botsById
        let botsByScopedKey = lookup.botsByScopedKey
        let unified = isUnifiedWorkspaceTabs
        var displayItems: [TabItem] = []
        displayItems.reserveCapacity(openTabs.count)
        let botIcon: UIImage? = lookup.hasBotTabs ? TabIcons.bot(pointSize: (13.5 * MacSidebar.chrome).rounded(), line: 0.08) : nil

        // Resolve base titles first so we only append a gateway tag when two tabs from different gateways collide.
        struct ResolvedTab {
            let record: WorkspaceTabRecord
            let dest: Destination
            let baseTitle: String
            let gatewayTitle: String?
            let iconName: String?
            let customIcon: UIImage?
            let working: Bool
            let unread: Bool
        }
        var resolved: [ResolvedTab] = []
        resolved.reserveCapacity(openTabs.count)

        for record in openTabs {
            let dest = destination(for: record)
            let isPrimaryRecord = record.accountId == nil || record.accountId == currentGatewayId
            var title = record.title
            var working = false
            var unread = false
            var iconName: String? = "bubble.left"
            var customIcon: UIImage?
            switch record.kind {
            case .session:
                if isPrimaryRecord, let s = sessionsById[record.id] ?? tabs.services.sessions.first(where: { $0.id == record.id }) {
                    title = SessionRowView.title(s)
                    working = s.isRunning || s.status == .working
                    unread = s.unread
                }
                iconName = working ? nil : "bubble.left"
            case .bot:
                let bot: Bot? = if let accountId = record.accountId {
                    botsByScopedKey[ScopedBotKey(accountId: accountId, profile: record.id)]
                } else {
                    botsById[record.id] ?? tabs.services.bots.first(where: { $0.id == record.id })
                }
                if let b = bot {
                    title = b.name
                    working = b.isWorking
                    unread = b.unread
                }
                iconName = nil
                customIcon = botIcon
            }
            resolved.append(ResolvedTab(
                record: record,
                dest: dest,
                baseTitle: title,
                gatewayTitle: unified ? gatewayTitle(for: record.accountId) : nil,
                iconName: iconName,
                customIcon: customIcon,
                working: working,
                unread: unread
            ))
        }

        var collidingTitles: Set<String> = []
        if unified {
            var gatewaysByTitle: [String: Set<String>] = [:]
            for r in resolved {
                let key = r.baseTitle.lowercased()
                if let accountId = r.record.accountId {
                    gatewaysByTitle[key, default: []].insert(accountId)
                }
            }
            collidingTitles = Set(gatewaysByTitle.compactMap { $0.value.count > 1 ? $0.key : nil })
        }

        for r in resolved {
            let displayTitle: String
            if collidingTitles.contains(r.baseTitle.lowercased()), let gw = r.gatewayTitle, !gw.isEmpty {
                displayTitle = "\(r.baseTitle) · \(gw)"
            } else {
                displayTitle = r.baseTitle
            }
            displayItems.append(TabItem(
                id: r.record.tabId,
                title: displayTitle,
                gatewayTag: r.gatewayTitle,
                iconName: r.iconName,
                customIcon: r.customIcon,
                destination: r.dest,
                isWorking: r.working,
                isUnread: r.unread,
                closable: true,
                isActive: current == r.dest
            ))
        }

        if displayItems == shownItems { return false }

        // Fast path: same tab IDs in the same order — update changed buttons in place without tearing down the strip.
        if displayItems.count == tabViews.count,
           zip(displayItems, tabViews).allSatisfy({ $0.id == $1.item.id }) {
            shownItems = displayItems
            for (btn, item) in zip(tabViews, displayItems) where btn.item != item {
                btn.update(item)
            }
            return false
        }

        shownItems = displayItems

        // Rebuild arranged subviews cleanly.
        strip.arrangedSubviews.forEach { $0.removeFromSuperview() }
        tabViews.removeAll(keepingCapacity: true)

        let count = displayItems.count
        for (idx, item) in displayItems.enumerated() {
            let btn = WorkspaceTabButton(item: item)
            btn.onSelect = { [weak self] in self?.activate(item.destination) }
            btn.onClose = item.closable ? { [weak self] in self?.closeTab(id: item.id) } : nil
            btn.onMoveLeft = item.closable ? { [weak self] in self?.moveTab(id: item.id, by: -1) } : nil
            btn.onMoveRight = item.closable ? { [weak self] in self?.moveTab(id: item.id, by: 1) } : nil
            btn.updateReorderActions(canMoveLeft: item.closable && idx > 0, canMoveRight: item.closable && idx + 1 < count)
            btn.contextMenuProvider = item.closable ? { [weak self] in self?.contextMenu(forTabId: item.id) } : nil
            tabViews.append(btn)
            strip.addArrangedSubview(btn)
        }
        setNeedsLayout()
        return true
    }

    private func scrollActiveTabIntoView() {
        guard dragState == nil, !settlingDrag, let active = tabViews.first(where: { $0.item.isActive }) else { return }
        DispatchQueue.main.async { [weak self, weak active] in
            guard let self, self.dragState == nil, !self.settlingDrag, let active, active.superview != nil else { return }
            self.scroll.layoutIfNeeded()
            self.revealTab(active, animated: true)   // [mac-polish-1209] a whole tab at the leading edge
        }
    }

    private func contextMenu(forTabId id: String) -> UIMenu? {
        guard let idx = tabList.tabs.firstIndex(where: { $0.tabId == id }) else { return nil }
        let hasOthers = tabList.tabs.count > 1
        let hasLeft = idx > 0
        let hasRight = idx + 1 < tabList.tabs.count
        var items: [UIMenuElement] = [
            UIAction(title: "Close Tab", image: UIImage(systemName: "xmark")) { [weak self] _ in
                self?.closeTab(id: id)
            }
        ]
        if hasOthers {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Move Tab Left", image: UIImage(systemName: "arrow.left"), attributes: hasLeft ? [] : .disabled) { [weak self] _ in
                    self?.moveTab(id: id, by: -1)
                },
                UIAction(title: "Move Tab Right", image: UIImage(systemName: "arrow.right"), attributes: hasRight ? [] : .disabled) { [weak self] _ in
                    self?.moveTab(id: id, by: 1)
                },
            ]))
        }
        var groupActions: [UIAction] = []
        if hasOthers {
            groupActions.append(UIAction(title: "Close Other Tabs") { [weak self] _ in
                self?.closeOtherTabs(keeping: id)
            })
        }
        if hasRight {
            groupActions.append(UIAction(title: "Close Tabs to the Right") { [weak self] _ in
                self?.closeTabsToRight(of: id)
            })
        }
        if !groupActions.isEmpty {
            items.append(UIMenu(options: .displayInline, children: groupActions))
        }
        if hasOthers {
            items.append(UIMenu(options: .displayInline, children: [
                UIAction(title: "Close All Tabs", attributes: .destructive) { [weak self] _ in
                    self?.closeAllTabs()
                }
            ]))
        }
        return UIMenu(children: items)
    }

    private func activate(_ destination: Destination) {
        guard let split else { return }
        if split.isShowingMacSettings { split.closeMacSettings(animated: false) }
        let targetAccountId: String? = switch destination {
        case .place: nil
        case .bot(_, let accountId), .session(_, _, let accountId): accountId
        }
        if let targetAccountId, !targetAccountId.isEmpty, targetAccountId != currentGatewayId, let appModel {
            appModel.focusGatewayForUnifiedOpen(accountId: targetAccountId, from: split) { [weak self] in
                self?.activateFocused(destination)
            }
            return
        }
        activateFocused(destination)
    }

    private func activateFocused(_ destination: Destination) {
        guard let split, let tabs else { return }
        switch destination {
        case .place(let tag):
            if let controller = tabs.placedTab(tagged: tag) {
                split.switchPlace(to: controller) { tabs.pick(controller) }
                if !split.detailIsEmpty { split.closeDetail(animated: true) }
            }
        case .bot(let id, _):
            // [tab-steady] The bot's own chat opens in the right pane beside whatever the left shows, as a chat's
            // tab does: the Bots list's open put Bots on show behind the sidebar's back (the Sessions list went, and
            // Sessions stayed marked beside the bot).
            // Sessions' open takes any chat's model, and in two panes its push lands in the right pane.
            if split.isDouble, let bot = tabs.services.bots.first(where: { $0.id == id }) {
                tabs.sessionsViewController.openChat(model: tabs.services.chat(for: bot))
            } else {
                tabs.botsViewController.open(id)
            }
        case .session(let profile, let id, let accountId):
            let recordId = WorkspaceTabRecord(kind: .session, profile: profile, id: id, title: "", accountId: accountId).tabId
            let session = tabs.services.sessions.first(where: { $0.id == id }) ?? {
                let savedTitle = tabList.tabs.first(where: { $0.tabId == recordId })?.title ?? "Chat"
                return SessionSummary(id: id, profile: profile, title: savedTitle, preview: nil, lastActive: nil,
                                      source: "desktop", unread: false, isRunning: false)
            }()
            // [tab-steady] Owner 2026-11-28 ("different stuff popping up when moving between sessions"): a chat's tab
            // went to the Sessions page first, so its list slid in, the sidebar's mark moved to Sessions, and the
            // bot's tab took them away again. A tab only changes the chat now: it opens in the right pane beside
            // whatever the left shows (as a list's row and the chat strip already do), and nothing else moves.
            if !split.isDouble, let sessionsTab = tabs.controller(for: .sessions), tabs.selectedViewController !== sessionsTab {
                split.switchPlace(to: sessionsTab) { tabs.pick(sessionsTab) }
            }
            tabs.sessionsViewController.openChat(session)
        }
        sync()
    }

    /// [mac-session-tabs] Owner 2026-11-27 ("is this tabbing between the tabs at the very top or the chats in the bot
    /// chat header? … that doesn't make any sense"): Window › Show Next Tab and Show Previous Tab (⇧⌘] ⇧⌘[, and ⌃Tab
    /// ⌃⇧Tab as in Safari) walk this row, the window's tabs, not the bot's chats under a chat's bar. On while there is
    /// another tab to go to.
    var canCycleTabs: Bool { cycleTarget(step: 1) != nil }

    private func cycleTarget(step: Int) -> TabItem? {
        WorkspaceTabList.cycledIndex(count: shownItems.count, active: shownItems.firstIndex(where: \.isActive), step: step)
            .map { shownItems[$0] }
    }

    /// The next (`step` 1) or previous (-1) tab of the row, wrapping round at either end. False when it has no other.
    @discardableResult
    func cycleTabs(step: Int) -> Bool {
        guard let target = cycleTarget(step: step) else { return false }
        activate(target.destination)
        return true
    }

    /// Closes the currently active workspace tab (wired to ⌘W). Returns true if a workspace tab was closed.
    @discardableResult
    func closeActiveTab() -> Bool {
        guard let dest = currentDestination(), let id = tabId(for: dest),
              tabList.tabs.contains(where: { $0.tabId == id }) else {
            return false
        }
        closeTab(id: id)
        return true
    }

    /// Returns the tab id that must be suppressed in `recordCurrentDestinationIfNeeded()` during an async detail-pane
    /// transition after closing tab(s): only set when `activeId` itself was removed (never when closing an inactive tab).
    nonisolated static func closingGuardId(removedIds: Set<String>, activeId: String?) -> String? {
        guard let activeId, removedIds.contains(activeId) else { return nil }
        return activeId
    }

    private func closeTab(id: String) {
        cancelDragIfNeeded()
        let activeId = currentDestination().flatMap(tabId(for:))
        let result = tabList.close(tabId: id, activeTabId: activeId)
        guard result.removed else { return }
        persistTabs()
        if let guardId = Self.closingGuardId(removedIds: [id], activeId: activeId) {
            closingTabId = guardId
            if let next = result.nextActive {
                activate(destination(for: next))
                return
            }
            split?.closeDetail(animated: true)
        }
        rebuildTabStrip()
        recolor()
    }

    private func closeOtherTabs(keeping id: String) {
        cancelDragIfNeeded()
        let activeId = currentDestination().flatMap(tabId(for:))
        let beforeIds = Set(tabList.tabs.map(\.tabId))
        guard tabList.closeOthers(keeping: id) else { return }
        persistTabs()
        let removedIds = beforeIds.subtracting(tabList.tabs.map(\.tabId))
        if let guardId = Self.closingGuardId(removedIds: removedIds, activeId: activeId) {
            closingTabId = guardId
        }
        if activeId != id, let kept = tabList.tabs.first(where: { $0.tabId == id }) {
            activate(destination(for: kept))
            return
        }
        rebuildTabStrip()
        recolor()
    }

    private func closeTabsToRight(of id: String) {
        cancelDragIfNeeded()
        let activeId = currentDestination().flatMap(tabId(for:))
        let beforeIds = Set(tabList.tabs.map(\.tabId))
        guard tabList.closeToRight(of: id) else { return }
        persistTabs()
        let removedIds = beforeIds.subtracting(tabList.tabs.map(\.tabId))
        if let guardId = Self.closingGuardId(removedIds: removedIds, activeId: activeId) {
            closingTabId = guardId
            if let anchor = tabList.tabs.first(where: { $0.tabId == id }) {
                activate(destination(for: anchor))
                return
            }
        }
        rebuildTabStrip()
        recolor()
    }

    private func closeAllTabs() {
        cancelDragIfNeeded()
        let activeId = currentDestination().flatMap(tabId(for:))
        let beforeIds = Set(tabList.tabs.map(\.tabId))
        guard tabList.closeAll() else { return }
        persistTabs()
        if let guardId = Self.closingGuardId(removedIds: beforeIds, activeId: activeId) {
            closingTabId = guardId
            split?.closeDetail(animated: true)
        }
        rebuildTabStrip()
        recolor()
    }

    // MARK: - Actions

    var canGoBack: Bool { (split?.isShowingMacSettings == true) || historyIndex > 0 }
    var canGoForward: Bool { split?.isShowingMacSettings != true && historyIndex >= 0 && historyIndex + 1 < history.count }

    func goBack() {
        if let settings = split?.macSettings {
            settings.backOrClose()
            updateHistoryButtons()
            return
        }
        guard historyIndex > 0 else { return }
        historyIndex -= 1
        navigatingHistory = true
        activate(history[historyIndex])
        navigatingHistory = false
        updateHistoryButtons()
    }

    func goForward() {
        guard canGoForward else { return }
        historyIndex += 1
        navigatingHistory = true
        activate(history[historyIndex])
        navigatingHistory = false
        updateHistoryButtons()
    }

    private func updateHistoryButtons() {
        backButton.isEnabled = canGoBack
        forwardButton.isEnabled = canGoForward
        backButton.alpha = canGoBack ? 1 : 0.34
        forwardButton.alpha = canGoForward ? 1 : 0.34
    }

    private func listToggleTapped() {
        guard let split, split.canToggleList else { return }
        split.toggleList()
        syncListToggle()
    }

    @objc private func handleWindowDrag(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began {
            MacGlassShell.beginWindowDrag(for: window)
        }
    }

    // MARK: - Drag-to-Reorder

    private func tabView(for id: String) -> WorkspaceTabButton? {
        tabViews.first { $0.item.id == id }
    }

    private func tabButton(containing view: UIView?) -> WorkspaceTabButton? {
        var current = view
        while let v = current, v !== strip {
            if let tab = v as? WorkspaceTabButton { return tab }
            current = v.superview
        }
        return nil
    }

    @objc private func handleTabDrag(_ pan: MacGripPan) {
        switch pan.state {
        case .began:
            beginTabDrag(pan)
        case .changed:
            updateDrag(pointerXInStrip: pan.location(in: strip).x)
        case .ended:
            finishDrag(commit: true)
        case .cancelled, .failed:
            finishDrag(commit: false)
        default:
            break
        }
    }

    private func beginTabDrag(_ pan: MacGripPan) {
        guard dragState == nil, !settlingDrag, tabViews.count > 1,
              let tab = pendingDragTab ?? tabButton(containing: strip.hitTest(pan.location(in: strip), with: nil)),
              tab.superview === strip, tab.item.closable else {
            pendingDragTab = nil
            return
        }
        pendingDragTab = nil
        strip.layoutIfNeeded()

        let order = tabViews.map(\.item.id)
        var widths: [String: CGFloat] = [:]
        var initialMinX: [String: CGFloat] = [:]
        widths.reserveCapacity(tabViews.count)
        initialMinX.reserveCapacity(tabViews.count)
        for view in tabViews {
            widths[view.item.id] = view.frame.width
            initialMinX[view.item.id] = view.frame.minX
        }
        let draggedId = tab.item.id
        let isRTL = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let totalWidth = WorkspaceTabList.totalWidth(for: order, widths: widths, spacing: strip.spacing)
        let nowInStrip = pan.location(in: strip)
        let travel = pan.travel(in: strip)
        let downX = nowInStrip.x - travel.x
        let tabMinX = initialMinX[draggedId] ?? tab.frame.minX
        let tabWidth = widths[draggedId] ?? tab.frame.width
        let grabOffsetX = min(max(0, downX - tabMinX), tabWidth)

        dragState = DragState(
            draggedId: draggedId,
            originalOrder: order,
            order: order,
            widths: widths,
            initialMinX: initialMinX,
            totalWidth: totalWidth,
            grabOffsetX: grabOffsetX,
            rightToLeft: isRTL
        )
        tab.isDragging = true
        strip.bringSubviewToFront(tab)
        startDragAutoScroll()
        updateDrag(pointerXInStrip: nowInStrip.x)
    }

    private func updateDrag(pointerXInStrip: CGFloat) {
        guard var state = dragState, let draggedView = tabView(for: state.draggedId) else { return }
        let draggedWidth = state.widths[state.draggedId] ?? draggedView.frame.width
        let draggedMinX = WorkspaceTabList.clampedDragMinX(
            pointerXInStrip - state.grabOffsetX,
            draggedWidth: draggedWidth,
            totalWidth: state.totalWidth
        )
        let initialX = state.initialMinX[state.draggedId] ?? 0
        draggedView.transform = CGAffineTransform(translationX: draggedMinX - initialX, y: 0)

        let nextOrder = WorkspaceTabList.reorderedDuringDrag(
            order: state.order,
            draggedId: state.draggedId,
            draggedMinX: draggedMinX,
            widths: state.widths,
            spacing: strip.spacing,
            rightToLeft: state.rightToLeft
        )
        if nextOrder != state.order {
            state.order = nextOrder
            dragState = state
            animateSiblingTabs(for: state)
        } else {
            dragState = state
        }
    }

    private func animateSiblingTabs(for state: DragState) {
        let starts = WorkspaceTabList.slotStarts(
            for: state.order,
            widths: state.widths,
            spacing: strip.spacing,
            rightToLeft: state.rightToLeft
        )
        let apply = {
            for view in self.tabViews where view.item.id != state.draggedId {
                let targetX = starts[view.item.id] ?? state.initialMinX[view.item.id] ?? 0
                let originX = state.initialMinX[view.item.id] ?? 0
                view.transform = CGAffineTransform(translationX: targetX - originX, y: 0)
            }
        }
        if HQMotion.reduced {
            apply()
        } else {
            UIView.animate(
                withDuration: 0.22,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0,
                options: [.beginFromCurrentState, .allowUserInteraction],
                animations: apply
            )
        }
        Haptics.play(.selection)
    }

    private func finishDrag(commit: Bool) {
        guard let state = dragState else { return }
        stopDragAutoScroll()
        dragState = nil

        let didChange = commit && state.order != state.originalOrder
        let finalOrder = didChange ? state.order : state.originalOrder
        if didChange {
            if tabList.reorder(tabIds: finalOrder) {
                persistTabs()
            }
            AppLog.note("mac", "workspace bar: reordered tab \(state.draggedId)")
            if let title = tabView(for: state.draggedId)?.item.title {
                HQAnnounce.say("\(title), moved")
            }
        }

        let finalStarts = WorkspaceTabList.slotStarts(
            for: finalOrder,
            widths: state.widths,
            spacing: strip.spacing,
            rightToLeft: state.rightToLeft
        )
        dragGeneration += 1
        let gen = dragGeneration
        settlingDrag = true

        let settle = {
            for view in self.tabViews {
                let targetX = finalStarts[view.item.id] ?? state.initialMinX[view.item.id] ?? 0
                let originX = state.initialMinX[view.item.id] ?? 0
                view.transform = CGAffineTransform(translationX: targetX - originX, y: 0)
                view.isDragging = false
            }
        }
        let complete = {
            guard self.dragGeneration == gen else { return }
            self.settlingDrag = false
            let shouldRebuild = self.needsRebuildAfterDrag
            self.needsRebuildAfterDrag = false
            UIView.performWithoutAnimation {
                for view in self.tabViews {
                    view.transform = .identity
                    view.isDragging = false
                }
                if shouldRebuild {
                    let savedOffset = self.scroll.contentOffset
                    self.rebuildTabStrip()
                    self.recolor()
                    self.scroll.layoutIfNeeded()
                    let maxOffset = max(0, self.scroll.contentSize.width - self.scroll.bounds.width)
                    self.scroll.contentOffset.x = min(max(0, savedOffset.x), maxOffset)
                    self.updateScrollFade()
                } else if didChange {
                    self.applyCommittedTabOrderInPlace(finalOrder)
                    self.strip.layoutIfNeeded()
                    self.updateScrollFade()
                }
            }
            // [mac-polish-1209] A drag's edge scroll stops anywhere: the next layout rests the strip on a whole tab.
            self.setNeedsLayout()
        }

        if HQMotion.reduced || window == nil {
            settle()
            complete()
        } else {
            UIView.animate(
                withDuration: 0.18,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                animations: settle
            ) { _ in
                complete()
            }
        }
    }

    private func cancelDragIfNeeded() {
        stopDragAutoScroll()
        pendingDragTab = nil
        let hadActive = dragState != nil || settlingDrag
        dragState = nil
        settlingDrag = false
        needsRebuildAfterDrag = false
        dragGeneration += 1
        guard hadActive else { return }
        UIView.performWithoutAnimation {
            for view in tabViews {
                view.transform = .identity
                view.isDragging = false
            }
        }
    }

    private func applyCommittedTabOrderInPlace(_ order: [String]) {
        let byId = Dictionary(uniqueKeysWithValues: tabViews.map { ($0.item.id, $0) })
        let itemsById = Dictionary(uniqueKeysWithValues: shownItems.map { ($0.id, $0) })
        var nextViews: [WorkspaceTabButton] = []
        var nextItems: [TabItem] = []
        var seen = Set<String>()
        for id in order where seen.insert(id).inserted {
            if let v = byId[id] { nextViews.append(v) }
            if let item = itemsById[id] { nextItems.append(item) }
        }
        for v in tabViews where !seen.contains(v.item.id) { nextViews.append(v) }
        for item in shownItems where !seen.contains(item.id) { nextItems.append(item) }
        tabViews = nextViews
        shownItems = nextItems
        let count = tabViews.count
        for (idx, view) in tabViews.enumerated() {
            strip.removeArrangedSubview(view)
            strip.insertArrangedSubview(view, at: idx)
            view.updateReorderActions(canMoveLeft: view.item.closable && idx > 0, canMoveRight: view.item.closable && idx + 1 < count)
        }
    }

    private func moveTab(id: String, by offset: Int) {
        cancelDragIfNeeded()
        guard tabList.move(tabId: id, by: offset) else { return }
        persistTabs()
        let newOrder = tabList.tabs.map(\.tabId)
        let movedTitle = tabList.tabs.first(where: { $0.tabId == id })?.title
        if tabViews.count == newOrder.count, Set(tabViews.map(\.item.id)) == Set(newOrder) {
            let apply = {
                self.applyCommittedTabOrderInPlace(newOrder)
                self.strip.layoutIfNeeded()
                self.updateScrollFade()
            }
            if HQMotion.reduced || window == nil {
                apply()
            } else {
                UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: apply)
            }
        } else {
            rebuildTabStrip()
            recolor()
            scroll.layoutIfNeeded()
        }
        if let movedView = tabView(for: id) {
            revealTab(movedView, animated: true)   // [mac-polish-1209] a whole tab at the leading edge
        }
        if let movedTitle { HQAnnounce.say("\(movedTitle), moved") }
        AppLog.note("mac", "workspace bar: moved tab \(id) by \(offset)")
    }

    private func startDragAutoScroll() {
        stopDragAutoScroll()
        let proxy = HQDisplayLinkProxy(owner: self) { bar, link in
            bar.stepDragAutoScroll(link)
        }
        // motion-ok: edge auto-scroll tracks the pointer while dragging a tab past the visible edge.
        let link = CADisplayLink(target: proxy, selector: #selector(HQDisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = HQMotion.interactiveFrameRate
        link.add(to: .main, forMode: .common)
        autoScrollLink = link
    }

    private func stopDragAutoScroll() {
        autoScrollLink?.invalidate()
        autoScrollLink = nil
    }

    private func stepDragAutoScroll(_ link: CADisplayLink) {
        guard var state = dragState else {
            stopDragAutoScroll()
            return
        }
        let now = link.timestamp
        let dt = state.lastScrollTimestamp > 0 ? min(0.05, max(0, now - state.lastScrollTimestamp)) : 0
        state.lastScrollTimestamp = now
        dragState = state
        guard dt > 0 else { return }

        let visibleWidth = scrollHost.bounds.width
        let maxOffset = max(0, scroll.contentSize.width - visibleWidth)
        guard maxOffset > 0.5 else { return }

        let pointerXInHost = tabDragGesture.location(in: scrollHost).x
        let edgeZone: CGFloat = dp(40)
        let maxSpeed: CGFloat = 420
        var velocity: CGFloat = 0
        if pointerXInHost < edgeZone, scroll.contentOffset.x > 0 {
            let factor = min(1, max(0, (edgeZone - pointerXInHost) / edgeZone))
            velocity = -maxSpeed * factor
        } else if pointerXInHost > visibleWidth - edgeZone, scroll.contentOffset.x < maxOffset {
            let factor = min(1, max(0, (pointerXInHost - (visibleWidth - edgeZone)) / edgeZone))
            velocity = maxSpeed * factor
        }
        guard velocity != 0 else { return }

        let nextOffset = min(maxOffset, max(0, scroll.contentOffset.x + velocity * CGFloat(dt)))
        guard abs(nextOffset - scroll.contentOffset.x) > 0.05 else { return }
        scroll.contentOffset.x = nextOffset
        updateScrollFade()
        updateDrag(pointerXInStrip: tabDragGesture.location(in: strip).x)
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === tabDragGesture {
            guard let tab = pendingDragTab, tab.superview === strip, tabViews.count > 1,
                  dragState == nil, !settlingDrag else {
                return false
            }
            let delta = tabDragGesture.travel(in: strip)
            return abs(delta.x) > 0 && abs(delta.x) >= abs(delta.y) * 0.5
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func recolor() {
        searchButton.recolor()
        backButton.recolor()
        forwardButton.recolor()
        listToggleButton.recolor()
        addButton.recolor()
        tabViews.forEach { $0.recolor() }
        setNeedsLayout()
    }
}

extension MacWorkspaceBar: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateScrollFade()
        // [mac-polish-1209] A scroll with no drag to end it (a mouse wheel's steps) snaps once it is still.
        if !isSnapScrolling, dragState == nil, !settlingDrag,
           !scrollView.isTracking, !scrollView.isDragging, !scrollView.isDecelerating {
            scheduleWholeTabSnap()
        }
    }

    // [mac-polish-1209] A drag or a trackpad fling comes to rest on a whole tab at the leading edge.
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard dragState == nil, !settlingDrag else { return }
        targetContentOffset.pointee.x = nearestTabStop(to: targetContentOffset.pointee.x)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // A drag takes over from a snap still sliding (its end callback may never come).
        isSnapScrolling = false
        snapWork?.cancel()
        snapWork = nil
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { snapToWholeTab(animated: true) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        snapToWholeTab(animated: true)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isSnapScrolling = false
        updateScrollFade()
    }
}

extension MacWorkspaceBar: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        let secondaryButton: UIEvent.ButtonMask = .secondary
        if gestureRecognizer === tabDragGesture, event.buttonMask.contains(secondaryButton) {
            return false
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === tabDragGesture {
            guard dragState == nil, !settlingDrag, tabViews.count > 1,
                  let tab = tabButton(containing: touch.view),
                  tab.item.closable,
                  !tab.isCloseControl(touch.view) else {
                pendingDragTab = nil
                return false
            }
            pendingDragTab = tab
            return true
        }
        var v = touch.view
        while let current = v, current !== self {
            if current is UIControl { return false }
            v = current.superview
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        gestureRecognizer === tabDragGesture && otherGestureRecognizer === scroll.panGestureRecognizer
    }
}

@MainActor
private final class DisplayLinkProxy: NSObject {
    private let handler: (CADisplayLink) -> Void
    init(_ handler: @escaping (CADisplayLink) -> Void) { self.handler = handler }
    @objc func tick(_ link: CADisplayLink) { handler(link) }
}

// MARK: - Sub-controls

@MainActor
private final class BarIconButton: UIControl {
    private let iconView = UIImageView()
    private let pill = UIView()
    private var hovered = false
    private var symbolName: String
    private var weight: UIImage.SymbolWeight
    var isSelectedState = false { didSet { if isSelectedState != oldValue { recolor() } } }

    init(symbol: String, weight: UIImage.SymbolWeight, label: String, tip: String) {
        self.symbolName = symbol
        self.weight = weight
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
        toolTip = tip
        MacTitleBarClick.markInteractive(self)
        MacHover.drawsOwnHover(self)

        pill.isUserInteractionEnabled = false
        pill.layer.cornerRadius = MacRadius.control
        pill.layer.cornerCurve = .continuous
        addSubview(pill)

        iconView.isUserInteractionEnabled = false
        iconView.contentMode = .center
        addSubview(iconView)

        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        applySymbol()
        recolor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setSymbol(_ name: String, weight: UIImage.SymbolWeight) {
        guard name != symbolName || weight != self.weight else { return }
        symbolName = name
        self.weight = weight
        applySymbol()
    }

    private func applySymbol() {
        iconView.image = UIImage(systemName: symbolName, withConfiguration: MacGlyph.bar(weight: weight))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        pill.frame = bounds
        iconView.frame = bounds
    }

    override var isHighlighted: Bool { didSet { recolor() } }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        let next = g.state == .began || g.state == .changed
        guard next != hovered else { return }
        hovered = next
        recolor(refreshSymbol: false)
    }

    func recolor(refreshSymbol: Bool = true) {
        if refreshSymbol { applySymbol() }
        pill.layer.cornerRadius = HQShape.radius(MacRadius.control, .control)
        let dark = traitCollection.userInterfaceStyle == .dark
        let set = ThemeTable.set(generation: traitCollection[ThemeGenerationTrait.self])
        if set.isPortalDesktop {
            // [portal] The desktop app's rail button, under Nous and Hermes Portal alike: no fill at rest and a share
            // of the ink under the pointer, selected and held; the glyph in the secondary ink under the pointer and
            // the full ink selected or held (`PortalChrome`).
            iconView.tintColor = HQPalette.label.withAlphaComponent(
                PortalChrome.railGlyph(hovered: hovered, selected: isSelectedState, pressed: isHighlighted, dark: dark))
            let share: CGFloat = isHighlighted ? PortalChrome.pressed(dark: dark)
                : isSelectedState ? PortalChrome.railSelected : hovered ? PortalChrome.railHover : 0
            pill.backgroundColor = share == 0 ? .clear : HQPalette.label.withAlphaComponent(share)
            return
        }
        let customSkin = !set.usesDefaultNeutrals
        iconView.tintColor = (hovered || isSelectedState) ? HQPalette.label : HQPalette.label.withAlphaComponent(dark ? 0.68 : 0.58)
        if isHighlighted {
            pill.backgroundColor = customSkin
                ? HQPalette.label.withAlphaComponent(dark ? 0.14 : 0.09)
                : (dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 0, alpha: 0.08))
        } else if isSelectedState {
            pill.backgroundColor = customSkin
                ? HQPalette.card.withAlphaComponent(dark ? 0.85 : 0.80)
                : (dark ? UIColor(white: 1, alpha: 0.12) : UIColor(white: 1, alpha: 0.68))
        } else if hovered {
            pill.backgroundColor = customSkin
                ? HQPalette.label.withAlphaComponent(dark ? 0.08 : 0.055)
                : (dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.06))
        } else {
            pill.backgroundColor = .clear
        }
    }
}

@MainActor
private final class WorkspaceTabButton: UIControl {
    private(set) var item: MacWorkspaceBar.TabItem
    var onSelect: (() -> Void)?
    var onClose: (() -> Void)?
    var onMoveLeft: (() -> Void)?
    var onMoveRight: (() -> Void)?
    var contextMenuProvider: (() -> UIMenu?)?
    var isDragging = false {
        didSet {
            guard isDragging != oldValue else { return }
            layer.zPosition = isDragging ? 10 : 0
            toolTip = isDragging ? nil : item.toolTipText
            recolor()
        }
    }

    private let bg = UIView()
    private let stack = UIStackView()
    private let dot = UIView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let iconView = TabIconView()
    private let titleLabel = UILabel()
    private let closeButton = UIButton(type: .system).hqPad()
    private var hovered = false
    /// [mac-polish-1209] The room after the name, the same as before the icon. On hover the ✕ shows over the end of
    /// the chip; the name keeps its width and its last letters fade out under the ✕ (`titleFade`) rather than
    /// re-truncating to "…" each time the pointer passes, so nothing in the chip or beside it moves.
    private let restPad: CGFloat = dp(12)
    private let titleFade = CAGradientLayer()

    init(item: MacWorkspaceBar.TabItem) {
        self.item = item
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = item.isActive ? [.button, .selected] : .button
        accessibilityLabel = item.toolTipText
        toolTip = item.toolTipText
        MacTitleBarClick.markInteractive(self)
        MacHover.drawsOwnHover(self)

        bg.isUserInteractionEnabled = false
        bg.layer.cornerRadius = dp(10)
        bg.layer.cornerCurve = .continuous
        bg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bg)

        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = dp(6)
        stack.isUserInteractionEnabled = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.layer.cornerRadius = dp(4)
        dot.widthAnchor.constraint(equalToConstant: dp(5.5)).isActive = true
        dot.heightAnchor.constraint(equalToConstant: dp(5.5)).isActive = true

        spinner.transform = CGAffineTransform(scaleX: 0.56, y: 0.56)
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.widthAnchor.constraint(equalToConstant: dp(14)).isActive = true
        spinner.heightAnchor.constraint(equalToConstant: dp(14)).isActive = true

        let chrome = MacSidebar.chrome
        // [mac-polish-1209] An even box (16 at 100 %, was 15): its middle, and the glyph centred in it, land on a whole
        // pixel at 1x, level with the bar buttons' glyphs.
        let iconSide = ((20 * chrome) / 2).rounded() * 2
        iconView.contentMode = .center
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: (16 * chrome).rounded(), weight: .regular)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: iconSide).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: iconSide).isActive = true

        titleLabel.text = item.title
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let showDot = item.isWorking || (item.isUnread && !item.isActive)
        if showDot {
            stack.addArrangedSubview(dot)
        }
        if item.isWorking {
            spinner.startAnimating()
            stack.addArrangedSubview(spinner)
        } else if let custom = item.customIcon {
            iconView.icon = custom
            stack.addArrangedSubview(iconView)
        } else if let name = item.iconName, let img = UIImage(systemName: name) {
            iconView.icon = img
            stack.addArrangedSubview(iconView)
        }
        stack.addArrangedSubview(titleLabel)

        var closeConfig = UIButton.Configuration.plain()
        closeConfig.image = UIImage(systemName: "xmark", withConfiguration: MacGlyph.close())
        closeConfig.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(4), bottom: dp(4), trailing: dp(4))
        closeButton.configuration = closeConfig
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.alpha = 0
        closeButton.isHidden = !item.closable
        closeButton.accessibilityLabel = "Close \(item.title)"
        closeButton.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        MacTitleBarClick.markInteractive(closeButton)
        addSubview(closeButton)

        // [mac-polish-1209] The same pad after the name as before the icon (was dp(30) for a closable tab, kept for its
        // hidden ✕: 10 px before the icon, 24 after the name). The ✕ shows over the end on hover (`updateCloseRoom`).
        let trailing = stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -restPad)
        titleFade.startPoint = CGPoint(x: 0, y: 0.5)
        titleFade.endPoint = CGPoint(x: 1, y: 0.5)
        titleFade.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor]
        // [breathing-room] 264 (was 224): a chat's name was cut short ("Fix the login redir…") beside free room.
        let maxW: CGFloat = ((item.closable ? 264 : 164) * chrome).rounded()
        let minW: CGFloat = (96 * chrome).rounded()
        let tabH: CGFloat = min(MacGlassShell.topBarHeight - dp(8), (34 * chrome).rounded())
        let closeSide = min(MacCanvas.accessoryTargetSize, tabH)
        PointerEffects.outline(closeButton) { [weak closeButton] in
            guard let closeButton else { return nil }
            let box = closeButton.bounds
            guard box.width > 0, box.height > 0 else { return nil }
            let side = min(max(dp(18), min(box.width, box.height) - dp(10)), (22 * MacSidebar.chrome).rounded())
            let rect = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
            return PointerEffects.Outline(rect: rect, radius: HQShape.radius(side / 2, .control))
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: tabH),
            widthAnchor.constraint(lessThanOrEqualToConstant: maxW),
            widthAnchor.constraint(greaterThanOrEqualToConstant: minW),
            bg.topAnchor.constraint(equalTo: topAnchor),
            bg.bottomAnchor.constraint(equalTo: bottomAnchor),
            bg.leadingAnchor.constraint(equalTo: leadingAnchor),
            bg.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(12)),
            trailing,
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(2)),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: closeSide),
            closeButton.heightAnchor.constraint(equalToConstant: closeSide),
        ])

        addAction(UIAction { [weak self] _ in self?.onSelect?() }, for: .touchUpInside)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        isContextMenuInteractionEnabled = item.closable
        recolor()
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let provider = contextMenuProvider else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in provider() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// [mac-polish-1209] While the ✕ shows, the name's letters that would run under it fade out just before it (no
    /// layout change, no "…"). A name that ends short of the ✕ is left whole. At rest there is no fade.
    private func updateCloseRoom() {
        let showsClose = item.closable && hovered && !isDragging
        guard showsClose, titleLabel.bounds.width > 0 else {
            if titleLabel.layer.mask != nil { titleLabel.layer.mask = nil }
            return
        }
        stack.layoutIfNeeded()   // the name's frame inside the chip as this layout leaves it
        let glyphWidth = closeButton.configuration?.image?.size.width ?? dp(10)
        let glyphStart = closeButton.frame.midX - glyphWidth / 2
        let label = titleLabel.convert(titleLabel.bounds, to: self)
        let textEnd = label.minX + min(label.width, titleLabel.intrinsicContentSize.width)
        let clearAt = glyphStart - dp(3)
        guard textEnd > clearAt else {
            if titleLabel.layer.mask != nil { titleLabel.layer.mask = nil }
            return
        }
        let width = titleLabel.bounds.width
        let end = max(0, min(1, (clearAt - label.minX) / width))
        let start = max(0, end - dp(16) / width)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        titleFade.frame = titleLabel.bounds
        titleFade.locations = [0, NSNumber(value: Double(start)), NSNumber(value: Double(end)), 1]
        if titleLabel.layer.mask !== titleFade { titleLabel.layer.mask = titleFade }
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCloseRoom()
        if isDragging, !bg.bounds.isEmpty {
            bg.layer.shadowPath = UIBezierPath(roundedRect: bg.bounds, cornerRadius: dp(10)).cgPath
        }
    }

    override var isHighlighted: Bool { didSet { recolor() } }

    func isCloseControl(_ view: UIView?) -> Bool {
        var current = view
        while let v = current, v !== self {
            if v === closeButton { return true }
            current = v.superview
        }
        return false
    }

    func updateReorderActions(canMoveLeft: Bool, canMoveRight: Bool) {
        var actions: [UIAccessibilityCustomAction] = []
        if canMoveLeft {
            actions.append(UIAccessibilityCustomAction(name: "Move Left") { [weak self] _ in
                self?.onMoveLeft?()
                return true
            })
        }
        if canMoveRight {
            actions.append(UIAccessibilityCustomAction(name: "Move Right") { [weak self] _ in
                self?.onMoveRight?()
                return true
            })
        }
        accessibilityCustomActions = actions.isEmpty ? nil : actions
    }

    func update(_ next: MacWorkspaceBar.TabItem) {
        let old = item
        item = next
        if old.title != next.title || old.gatewayTag != next.gatewayTag {
            titleLabel.text = next.title
            accessibilityLabel = next.toolTipText
            if !isDragging { toolTip = next.toolTipText }
            closeButton.accessibilityLabel = "Close \(next.title)"
        }
        if old.isActive != next.isActive {
            accessibilityTraits = next.isActive ? [.button, .selected] : .button
        }
        let oldDot = old.isWorking || (old.isUnread && !old.isActive)
        let newDot = next.isWorking || (next.isUnread && !next.isActive)
        let leadingChanged = oldDot != newDot || old.isWorking != next.isWorking
            || old.iconName != next.iconName || old.customIcon !== next.customIcon
        if leadingChanged {
            for view in stack.arrangedSubviews where view !== titleLabel {
                stack.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
            if !next.isWorking { spinner.stopAnimating() }
            var insertAt = 0
            if newDot {
                stack.insertArrangedSubview(dot, at: insertAt)
                insertAt += 1
            }
            if next.isWorking {
                spinner.startAnimating()
                stack.insertArrangedSubview(spinner, at: insertAt)
            } else if let custom = next.customIcon {
                iconView.icon = custom
                stack.insertArrangedSubview(iconView, at: insertAt)
            } else if let name = next.iconName, let img = UIImage(systemName: name) {
                iconView.icon = img
                stack.insertArrangedSubview(iconView, at: insertAt)
            }
        }
        recolor()
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        let next = g.state == .began || g.state == .changed
        guard next != hovered else { return }
        hovered = next
        recolor()
    }

    func recolor() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let active = item.isActive
        let elevated = active || isDragging
        titleLabel.font = MacSidebar.font(17, weight: elevated ? .medium : .regular)
        closeButton.configuration?.image = UIImage(systemName: "xmark", withConfiguration: MacGlyph.close())
        titleLabel.textColor = elevated ? HQPalette.label : HQPalette.label.withAlphaComponent(dark ? 0.68 : 0.62)
        iconView.tintColor = elevated ? HQPalette.label : HQPalette.label.withAlphaComponent(dark ? 0.60 : 0.52)
        spinner.color = elevated ? HQPalette.tint : HQPalette.label2
        dot.backgroundColor = item.isWorking ? HQPalette.tint : (item.isUnread ? HQPalette.tint : .clear)
        closeButton.tintColor = HQPalette.label2
        closeButton.alpha = (item.closable && hovered && !isDragging) ? 0.85 : 0
        updateCloseRoom()

        let set = ThemeTable.set(generation: traitCollection[ThemeGenerationTrait.self])
        if set.isPortalDesktop {
            // [portal] The desktop app's pane tab, under Nous and Hermes Portal alike: words and icon in one ink,
            // stronger when open or under the pointer, on a flat share of the ink with no line (`PortalChrome`).
            let ink = HQPalette.label.withAlphaComponent(elevated || hovered ? PortalChrome.tabInkActive : PortalChrome.tabInk)
            titleLabel.textColor = ink
            iconView.tintColor = ink
            if !isDragging {
                let share: CGFloat = active ? PortalChrome.tabSelected
                    : isHighlighted ? PortalChrome.pressed(dark: dark) : hovered ? PortalChrome.tabHover : 0
                bg.backgroundColor = share == 0 ? .clear : HQPalette.label.withAlphaComponent(share)
                bg.layer.borderWidth = 0
                bg.layer.shadowOpacity = 0
                bg.layer.shadowPath = nil
                return
            }
            // A tab being dragged is the app's own state: the card a skin draws for it, below.
        }
        let customSkin = !set.usesDefaultNeutrals
        if isDragging {
            bg.backgroundColor = customSkin
                ? HQPalette.card.withAlphaComponent(dark ? 0.94 : 0.96)
                : (dark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 1, alpha: 0.92))
            bg.layer.borderWidth = HQShape.pixel(traitCollection.displayScale)
            bg.layer.borderColor = (customSkin
                ? HQPalette.stroke.resolvedColor(with: traitCollection)
                : (dark ? UIColor(white: 1, alpha: 0.18) : UIColor(white: 0, alpha: 0.08))).cgColor
            bg.layer.shadowColor = UIColor.black.cgColor
            bg.layer.shadowOpacity = dark ? 0.26 : 0.12
            bg.layer.shadowRadius = dp(5)
            bg.layer.shadowOffset = CGSize(width: 0, height: dp(1.5))
            bg.layer.shadowPath = bg.bounds.isEmpty ? nil : UIBezierPath(roundedRect: bg.bounds, cornerRadius: dp(10)).cgPath
        } else if active {
            bg.backgroundColor = customSkin
                ? HQPalette.card.withAlphaComponent(dark ? 0.82 : 0.88)
                : (dark ? UIColor(white: 245 / 255, alpha: 0.08) : UIColor(white: 1, alpha: 0.92))
            bg.layer.borderWidth = HQShape.pixel(traitCollection.displayScale)
            bg.layer.borderColor = (customSkin
                ? HQPalette.stroke.resolvedColor(with: traitCollection)
                : (dark ? UIColor(white: 245 / 255, alpha: 0.08) : UIColor(white: 28 / 255, alpha: 0.08))).cgColor
            bg.layer.shadowOpacity = 0
            bg.layer.shadowPath = nil
        } else if isHighlighted {
            bg.backgroundColor = customSkin
                ? HQPalette.label.withAlphaComponent(dark ? 0.11 : 0.07)
                : (dark ? UIColor(white: 245 / 255, alpha: 0.10) : UIColor(white: 28 / 255, alpha: 0.08))
            bg.layer.borderWidth = 0
            bg.layer.shadowOpacity = 0
            bg.layer.shadowPath = nil
        } else if hovered {
            bg.backgroundColor = customSkin
                ? HQPalette.label.withAlphaComponent(dark ? 0.07 : 0.045)
                : (dark ? UIColor(white: 245 / 255, alpha: 0.06) : UIColor(white: 28 / 255, alpha: 0.06))
            bg.layer.borderWidth = 0
            bg.layer.shadowOpacity = 0
            bg.layer.shadowPath = nil
        } else {
            bg.backgroundColor = .clear
            bg.layer.borderWidth = 0
            bg.layer.shadowOpacity = 0
            bg.layer.shadowPath = nil
        }
    }
}
#endif
