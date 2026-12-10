// [quick-actions] The Favorites page (docs/spec/3x-morepages.md §25): personal command center with live native cards
// (Tasks, Goals, Needs You, Bots, Group Chats, Specific Chats, Jobs, Kanban, Gateway Status, Usage), live Dashboard
// tiles, deeper shortcuts, Routines, Quick Ask, collapsible Section Headers, multi-page spaces, responsive 2D Bento
// grid across iPhone/iPad/Mac, presets, search, keyboard triggers (⌘1–⌘9), and cross-device sync.

import SwiftUI
import UIKit
import WebKit

final class QuickActionsViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating {
    let inSheet: Bool
    private var list = QuickTileList()
    private var currentPageId: String = QuickTileStore.currentPage()
    private var query = ""
    private var searching = false
    private var collectionView: UICollectionView!
    private lazy var moveHold = UILongPressGestureRecognizer(target: self, action: #selector(moveHeld(_:)))
    private var dataSource: UICollectionViewDiffableDataSource<Int, String>!
    private lazy var notice = PageNoticeHost(in: view)
    private var seedWait: Task<Void, Never>?
    private var seeding = false
    static let addID = "quick-actions.add"

    // Live Dashboard tiles & native live cards data hub
    private var dashboard: FavoriteTiles?
    private var liveTiles: LiveTiles?
    private var tileWatch: Task<Void, Never>?
    private var tilesLeftApp = false
    private var tilesCaughtUp: Date?
    private static let tileStale: TimeInterval = 600
    private let liveModel = FavoritesLiveModel()

    // Pages pill band (visible whenever multiple pages exist)
    private let pagesModel = FavoritePagesModel()
    private var pagesHost: UIHostingController<HQScaledRoot<FavoritePagesBand>>?
    private var pagesHeight: NSLayoutConstraint?

    // Lightweight live TileMaker progress / starter explore strip (outside collectionView cells so grid IDs stay pure)
    private let bannerModel = FavoriteTopBannerModel()
    private var bannerHost: UIHostingController<HQScaledRoot<FavoriteTopBannerView>>?
    private var bannerHeight: NSLayoutConstraint?

    // Optional search controller
    private lazy var searchController: UISearchController = {
        let controller = UISearchController(searchResultsController: nil)
        controller.obscuresBackgroundDuringPresentation = false
        controller.hidesNavigationBarDuringPresentation = false
        controller.searchResultsUpdater = self
        controller.searchBar.placeholder = "Search Favorites"
        return controller
    }()

    /// Cached layout placements for the current snapshot so cell rendering & picture shapes match exact frames.
    private var lastLayout: QuickTileLayout.Result?
    private var moving = false
    private var drawnThemeKey = ""
    private var drawnScale: CGFloat = HQFont.scale
    private var prewarmTask: Task<Void, Never>?
    private(set) var observers: [NSObjectProtocol] = []

    isolated deinit {
        prewarmTask?.cancel()
        seedWait?.cancel()
        tileWatch?.cancel()
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    init(inSheet: Bool) {
        self.inSheet = inSheet
        super.init(nibName: nil, bundle: nil)
        title = IntentsText.quickActions
        navigationItem.largeTitleDisplayMode = .never
        if !inSheet { PageChrome.applyListHeader(to: self, title: IntentsText.quickActions) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private lazy var editItem: UIBarButtonItem = {
        let item = UIBarButtonItem(title: "Edit", primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            self.setEditing(!self.isEditing, animated: true)
        })
        item.accessibilityIdentifier = "quick-actions.edit"
        return item
    }()

    private lazy var addBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { [weak self] _ in
            self?.showGallery()
        })
        item.accessibilityLabel = "Add to Favorites"
        item.accessibilityIdentifier = "quick-actions.add"
        return item
    }()

    private lazy var moreBarItem: UIBarButtonItem = {
        let item = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: makePageMenu())
        item.accessibilityLabel = "Favorites Options"
        item.accessibilityIdentifier = "quick-actions.more"
        return item
    }()

    /// Single column from AX3 (accessibilityExtraLarge), as the Set Up preview (`typeSize >= .accessibility3`).
    private var stacked: Bool { traitCollection.preferredContentSizeCategory >= .accessibilityExtraLarge }
    private var gap: CGFloat { HQFont.scaled(12) }

    /// Restrict first-responder keyboard shortcuts to Mac and modal sheets so opening nav menus on iPhone never raises the software keyboard.
    override var canBecomeFirstResponder: Bool { DeviceWord.isMac || inSheet }

    override var keyCommands: [UIKeyCommand]? {
        var commands: [UIKeyCommand] = [
            UIKeyCommand(title: "Add to Favorites", action: #selector(keyAdd), input: "n", modifierFlags: [.command, .shift]),
            UIKeyCommand(title: "Refresh Favorites", action: #selector(keyRefresh), input: "r", modifierFlags: .command),
            UIKeyCommand(title: "Search Favorites", action: #selector(keySearch), input: "f", modifierFlags: [.command, .alternate]),
        ]
        // ⌥⌘1–⌥⌘9 trigger the first 9 non-section tiles on the current page without colliding with global ⌘1–⌘9 tab switching.
        let actionable = displayedTiles().filter { $0.known != .section }
        for idx in 0..<min(9, actionable.count) {
            let cmd = UIKeyCommand(title: actionable[idx].name, action: #selector(keyRunSlot(_:)),
                                   input: "\(idx + 1)", modifierFlags: [.command, .alternate], propertyList: idx)
            commands.append(cmd)
        }
        return (super.keyCommands ?? []) + commands
    }

    @objc private func keyAdd() { showGallery() }
    @objc private func keyRefresh() { Task { await liveModel.refreshAll(); reload() } }
    @objc private func keySearch() { toggleSearch(true) }
    @objc private func keyRunSlot(_ command: UIKeyCommand) {
        guard !isEditing, let index = command.propertyList as? Int else { return }
        let actionable = displayedTiles().filter { $0.known != .section }
        guard actionable.indices.contains(index) else { return }
        Haptics.play(.selection)
        QuickActionsRouter.run(actionable[index], from: self, live: liveModel) { [weak self] said in self?.say(said) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = inSheet ? HQPalette.sheetPage : HQPalette.paneGroupedPage
        view.accessibilityIdentifier = "quick-actions.page"
        definesPresentationContext = true

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: makeLayout())
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.delegate = self
        moveHold.minimumPressDuration = 0.35
        moveHold.isEnabled = false
        collectionView.addGestureRecognizer(moveHold)
        collectionView.accessibilityIdentifier = "quick-actions.grid"

        let refresh = UIRefreshControl()
        refresh.addAction(UIAction { [weak self, weak refresh] _ in
            Task { @MainActor in
                if let self {
                    let pins = self.displayedDashboardPins()
                    self.dashboard?.pictures.redraw(pins)
                    for pin in pins { self.liveTiles?.reload(pin.id) }
                    if self.viewIfLoaded?.window != nil { self.watchTiles(true) }
                }
                await self?.liveModel.refreshAll()
                self?.reload()
                refresh?.endRefreshing()
            }
        }, for: .valueChanged)
        collectionView.refreshControl = refresh

        view.addSubview(collectionView)
        installPagesBar()

        if !inSheet {
            ListBarAppearance.pinTitle(in: self, grouped: true, softEdgeAround: collectionView)
            let backdrop = PageBackdrop.install(in: self, clearing: [collectionView])
            backdrop.onCardsChange = { [weak self] in self?.reload() }
        }

        let tileCell = UICollectionView.CellRegistration<QuickTileCell, String> { [weak self] cell, _, id in
            guard let self, let tile = self.list.tiles.first(where: { $0.id == id }) else { return }
            self.configure(cell, tile)
        }
        let addCell = UICollectionView.CellRegistration<QuickTileCell, String> { [weak self] cell, _, _ in
            self?.configureAdd(cell)
        }
        dataSource = UICollectionViewDiffableDataSource<Int, String>(collectionView: collectionView) { cv, path, id in
            id == Self.addID ? cv.dequeueConfiguredReusableCell(using: addCell, for: path, item: id)
                : cv.dequeueConfiguredReusableCell(using: tileCell, for: path, item: id)
        }
        dataSource.reorderingHandlers.canReorderItem = { [weak self] id in self?.isEditing == true && id != Self.addID }
        dataSource.reorderingHandlers.didReorder = { [weak self] transaction in
            guard let self else { return }
            let order = transaction.finalSnapshot.itemIdentifiers.filter { $0 != Self.addID }
            PagesHaptics.selection()
            self.list.reorder(order, on: self.currentPageId)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                QuickTileStore.save(self.list)
                self.reload()
            }
            HQAnnounce.say("Moved")
        }
        liveModel.onChange = { [weak self] in
            guard let self, self.isViewLoaded, !self.moving else { return }
            self.reconfigureLiveCells()
        }

        let center = NotificationCenter.default
        for name in [QuickTileStore.didChange, ServerIssues.didChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reload() }
            })
        }
        observers.append(center.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.viewIfLoaded?.window != nil { self.liveTiles?.updateTheme(self.traitCollection) }
                if HTMLPageSheet.themeKey(self.traitCollection) != self.drawnThemeKey || HQFont.scale != self.drawnScale {
                    self.reload()
                }
            }
        })
        // [favorites-live-tiles] A pin renamed, redrawn, unpinned, removed in Artifacts, or Show Names turned; its
        // updates' mark or its bot working on it: the Dashboard tiles here follow.
        for name in [ArtifactPins.didChange, ArtifactHidden.didChange, ArtifactPins.viewChanged, TileUpdates.changed, TileMaker.changed] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == TileUpdates.changed, self.viewIfLoaded?.window != nil { self.watchTiles(true) }
                    self.dashboardChanged()
                    self.syncTopBanner()
                }
            })
        }
        #if targetEnvironment(macCatalyst)
        let leftApp = UIApplication.willResignActiveNotification
        #else
        let leftApp = UIApplication.didEnterBackgroundNotification
        #endif
        observers.append(center.addObserver(forName: leftApp, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tilesLeftApp = true }
        })
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tilesCameBack() }
        })
        observers.append(center.addObserver(forName: ArtifactsStore.gatewayDidReady, object: nil, queue: .main) { [weak self] note in
            let store = note.object as? ArtifactsStore
            MainActor.assumeIsolated {
                guard let self, self.viewIfLoaded?.window != nil,
                      store == nil || self.dashboard == nil || store === self.dashboard?.store,
                      self.tilesCaughtUp.map({ Date().timeIntervalSince($0) >= 60 }) ?? true else { return }
                self.catchUpTiles(reloadAlways: false)
            }
        })
        observers.append(center.addObserver(forName: TileMaker.tileChanged, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?["id"] as? String
            MainActor.assumeIsolated {
                guard let self, let id, let pin = self.dashboard?.pin(id) else { return }
                self.dashboard?.pictures.redraw([pin])
                self.liveTiles?.reload(id)
                self.redraw(pin: id)
            }
        })
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self,
                                ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (self: Self, previous) in
            let appearanceChanged = previous.userInterfaceStyle != self.traitCollection.userInterfaceStyle
                || previous[ThemeGenerationTrait.self] != self.traitCollection[ThemeGenerationTrait.self]
                || previous.accessibilityContrast != self.traitCollection.accessibilityContrast
            if appearanceChanged {
                self.liveTiles?.updateTheme(self.traitCollection)
                PageSnapshots.shared.cancelPrewarm()
                guard self.viewIfLoaded?.window != nil else { return }
                self.reload()
            } else {
                self.reload()
            }
        }
        loadList()
    }

    private func installPagesBar() {
        let actions = FavoritePageActions(
            select: { [weak self] id in self?.selectPage(id) },
            add: { [weak self] in self?.promptNewPage() },
            rename: { [weak self] page in self?.promptRenamePage(page) },
            setSymbol: { [weak self] page, symbol in
                self?.change { $0.setPageSymbol(page.id, symbol: symbol) }
            },
            move: { [weak self] page, delta in
                guard let self else { return }
                let all = self.list.allPages
                guard let idx = all.firstIndex(where: { $0.id == page.id }) else { return }
                let nextIdx = idx + delta
                guard nextIdx >= 1, nextIdx < all.count else { return }
                let targetId = all[nextIdx].id
                self.change { $0.reorderPage(page.id, before: targetId) }
            },
            reorder: { [weak self] src, dst in
                PagesHaptics.selection()
                self?.change { $0.reorderPage(src, before: dst) }
            },
            delete: { [weak self] page in self?.confirmDeletePage(page) }
        )
        let host = UIHostingController(rootView: HQScaledRoot(FavoritePagesBand(model: pagesModel, actions: actions)))
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        host.didMove(toParent: self)
        let heightConstraint = host.view.heightAnchor.constraint(equalToConstant: 0)

        let bannerView = FavoriteTopBannerView(
            model: bannerModel,
            onExplore: { [weak self] in self?.showGallery() },
            onDismissExplore: { [weak self] in
                UserDefaults.standard.set(true, forKey: QuickTileStore.dismissedExploreKey)
                self?.syncTopBanner()
            },
            onOpenMaker: { [weak self] profile in
                guard let self else { return }
                QuickActionsRouter.openBotChat(profile: profile, from: self)
            }
        )
        let bHost = UIHostingController(rootView: HQScaledRoot(bannerView))
        bHost.view.backgroundColor = .clear
        bHost.view.translatesAutoresizingMaskIntoConstraints = false
        bHost.view.isHidden = true
        addChild(bHost)
        view.addSubview(bHost.view)
        bHost.didMove(toParent: self)
        let bHeight = bHost.view.heightAnchor.constraint(equalToConstant: 0)

        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            heightConstraint,
            bHost.view.topAnchor.constraint(equalTo: host.view.bottomAnchor),
            bHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bHeight,
            collectionView.topAnchor.constraint(equalTo: bHost.view.bottomAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        pagesHost = host
        pagesHeight = heightConstraint
        bannerHost = bHost
        bannerHeight = bHeight
    }

    private func syncPagesBar() {
        let all = list.allPages
        if !all.contains(where: { $0.id == currentPageId }) {
            currentPageId = FavoritePage.mainId
            QuickTileStore.setCurrentPage(currentPageId)
        }
        pagesModel.pages = all
        pagesModel.current = currentPageId
        var counts: [String: Int] = [:]
        for page in all {
            counts[page.id] = list.tiles(on: page.id).count { $0.known != .section }
        }
        pagesModel.counts = counts
        let show = all.count > 1
        pagesHost?.view.isHidden = !show
        if show {
            let fitted = pagesHost?.sizeThatFits(in: CGSize(width: max(320, view.bounds.width), height: .greatestFiniteMagnitude)).height ?? 48
            pagesHeight?.constant = max(44, fitted)
        } else {
            pagesHeight?.constant = 0
        }
        syncTopBanner()
    }

    private func syncTopBanner() {
        let makers = liveModel.activeTileMakers()
        let dismissed = UserDefaults.standard.bool(forKey: QuickTileStore.dismissedExploreKey)
        let showExplore = makers.isEmpty
            && !inSheet
            && !isEditing
            && !seeding
            && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && QuickTileStore.isUneditedStarter(list)
            && !dismissed
        bannerModel.makers = makers
        bannerModel.showExplore = showExplore
        let visible = !makers.isEmpty || showExplore
        bannerHost?.view.isHidden = !visible
        if visible {
            let fitted = bannerHost?.sizeThatFits(in: CGSize(width: max(320, view.bounds.width), height: .greatestFiniteMagnitude)).height ?? 56
            bannerHeight?.constant = max(48, fitted)
        } else {
            bannerHeight?.constant = 0
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if list.hasMultiplePages { syncPagesBar() }
        else { syncTopBanner() }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        catchUpTiles(reloadAlways: true)
        liveModel.setVisible(true, tiles: displayedTiles())
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        prewarmTask?.cancel()
        prewarmTask = nil
        watchTiles(false)
        liveTiles?.watch(false)
        liveModel.setVisible(false, tiles: [])
        if isEditing, navigationController?.presentedViewController == nil, presentedViewController == nil {
            setEditing(false, animated: false)
        }
    }

    // MARK: The list & filtering

    private func loadList() {
        list = QuickTileStore.load()
        guard list.tiles.isEmpty, !list.seeded else { absorbFavorites(); return reload() }
        seeding = true
        reload()
        seedWait = Task { [weak self] in
            for _ in 0..<30 {
                guard let self else { return }
                if self.seedIfReady() { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            self?.seeding = false
            self?.absorbFavorites()
            self?.reload()
        }
    }

    private func absorbFavorites() {
        var next = QuickTileStore.load()
        let ids = FavoritePages.ids()
        let rows = pageChoices().flatMap { $0.rows() }
        guard next.seeded, !rows.isEmpty else { return }
        defer { FavoritePages.clear() }
        guard !ids.isEmpty || next.tiles.contains(where: { $0.page == FavoritePages.rowID }) else { return }
        var pages: [String: (title: String, symbol: String)] = [:]
        for row in rows where pages[row.id] == nil {
            pages[row.id] = (row.title, QuickTileLook.symbol(row.symbol ?? QuickTileKind.page.defaultLook.symbol))
        }
        guard next.absorbFavorites(ids, pages: pages) else { return }
        list = next
        QuickTileStore.save(list)
        AppLog.note("quick-actions", "took in \(ids.count) Favorites page(s)")
    }

    private func seedIfReady() -> Bool {
        let stored = QuickTileStore.load()
        guard stored.tiles.isEmpty, !stored.seeded else { list = stored; return true }
        guard let root = MainTabController.current, let bot = root.services.bots.first else { return false }
        let shown = QuickTileStore.listToShow(stored, firstBot: (profile: bot.id, name: bot.name))
        if shown.seeded {
            QuickTileStore.save(shown.list)
            AppLog.note("quick-actions", "seeded the starter set")
        }
        list = shown.list
        return true
    }

    private func change(_ edit: (inout QuickTileList) -> Void) {
        edit(&list)
        QuickTileStore.save(list)
        reload()
    }

    /// Tiles currently shown on screen, accounting for current page, collapsed sections, search query, and gateway filter.
    private func displayedTiles() -> [QuickTile] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var tiles: [QuickTile]
        if !trimmed.isEmpty {
            // Search across all pages and collapsed sections.
            tiles = list.tiles.filter { tile in
                guard tile.known != .section else { return false }
                let sub = tile.subtitle(botName: QuickActionsRouter.botName(tile.bot))
                return tile.name.localizedCaseInsensitiveContains(trimmed)
                    || sub.localizedCaseInsensitiveContains(trimmed)
                    || tile.kind.localizedCaseInsensitiveContains(trimmed)
            }
        } else {
            tiles = list.visibleTiles(on: currentPageId, includeCollapsed: isEditing)
        }
        if QuickTileStore.hidesOtherGateways() && !isEditing {
            let world = QuickActionsRouter.world()
            tiles = tiles.filter { !QuickTileRules.isOtherGateway($0, world: world) }
        }
        return QuickTileList.deduplicated(tiles).filter { $0.id != Self.addID }
    }

    func reload() {
        guard isViewLoaded else { return }
        let stored = QuickTileStore.load()
        if stored.seeded || !stored.tiles.isEmpty { list = stored }
        syncPagesBar()
        let shown = displayedTiles()
        if list.tiles.isEmpty, isEditing { return setEditing(false, animated: false) }

        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(shown.map(\.id), toSection: 0)
        if isEditing && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            snapshot.appendItems([Self.addID], toSection: 0)
        }
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        drawnThemeKey = HTMLPageSheet.themeKey(traitCollection)
        drawnScale = HQFont.scale
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.collectionViewLayout.invalidateLayout()
        updateBarItems()
        setNeedsUpdateContentUnavailableConfiguration()
        liveModel.updateTiles(shown)
        scheduleOppositeModePrewarm()
    }

    private func updateBarItems() {
        moreBarItem.menu = makePageMenu()
        if list.tiles.isEmpty {
            navigationItem.rightBarButtonItems = [moreBarItem, addBarItem]
        } else if isEditing {
            navigationItem.rightBarButtonItems = [editItem, addBarItem]
        } else {
            navigationItem.rightBarButtonItems = [editItem, moreBarItem, addBarItem]
        }
    }

    /// Tracks each live card's last `missing` state so `reconfigureLiveCells()` skips live cards whose SwiftUI bodies
    /// already update directly via `@Observable liveModel.tick` (avoids tearing down `UIHostingConfiguration` + Charts).
    private var liveCardMissing: [String: Bool] = [:]
    private var liveReconfigurePending = false

    /// Reconfigures only tiles whose visual state depends on `liveModel` (badgeable page tiles, avatars, running tiles,
    /// or live cards whose unavailable/dimmed state actually flipped). Live cards update in-place via `@Observable`.
    private func reconfigureLiveCells() {
        guard isViewLoaded, view.window != nil, !moving, !liveReconfigurePending else { return }
        liveReconfigurePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.liveReconfigurePending = false
            guard self.isViewLoaded, self.view.window != nil, !self.moving else { return }
            var snapshot = self.dataSource.snapshot()
            let world = QuickActionsRouter.world()
            let liveIDs = snapshot.itemIdentifiers.filter { id in
                guard let tile = self.list.tiles.first(where: { $0.id == id }) else { return false }
                if tile.known?.isLiveCard == true {
                    let isMissing = QuickTileRules.missing(tile, world: world) != nil
                    let prev = self.liveCardMissing[id]
                    self.liveCardMissing[id] = isMissing
                    return prev != nil && prev != isMissing
                }
                if tile.known == .page { return true }
                if tile.showAvatar == true { return true }
                if self.liveModel.runningTiles.contains(id) || self.liveModel.feedbackByTile[id] != nil { return true }
                return false
            }
            guard !liveIDs.isEmpty else { return }
            snapshot.reconfigureItems(liveIDs)
            self.dataSource.apply(snapshot, animatingDifferences: false)
        }
    }

    override func updateContentUnavailableConfiguration(using state: UIContentUnavailableConfigurationState) {
        let shown = displayedTiles()
        guard shown.isEmpty, !seeding, !isEditing else { contentUnavailableConfiguration = nil; return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            contentUnavailableConfiguration = PageStates.searchMiss(trimmed)
            return
        }
        let pageTitle = list.allPages.first(where: { $0.id == currentPageId })?.name ?? "Favorites"
        let titleText = list.hasMultiplePages ? "Nothing on \(pageTitle)" : "No Favorites"
        var empty = PageStates.empty(symbol: "star.circle", title: titleText,
                                     text: "Add actions, live widgets, Dashboard tiles, and pages.")
        if traitCollection.preferredContentSizeCategory.isAccessibilityCategory { empty.image = nil }
        var button = UIButton.Configuration.hqEmptyAction()
        button.title = "Add to Favorites"
        empty.button = button
        empty.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.showGallery() }
        contentUnavailableConfiguration = empty
    }

    // MARK: Page Options Menu, Pages, Search & Presets

    private func makePageMenu() -> UIMenu {
        let searchAction = UIAction(title: searching ? "Hide Search" : "Search Favorites",
                                    image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            guard let self else { return }
            self.toggleSearch(!self.searching)
        }
        let customTile = UIAction(title: "Build Custom Tile…", image: UIImage(systemName: "sparkles")) { [weak self] _ in
            self?.createCustomTile()
        }
        let addSection = UIAction(title: "Add Section Header", image: UIImage(systemName: "line.3.horizontal")) { [weak self] _ in
            self?.promptNewSection()
        }
        let newPage = UIAction(title: "New Page…", image: UIImage(systemName: "rectangle.stack.badge.plus")) { [weak self] _ in
            self?.promptNewPage()
        }
        let presets = UIAction(title: "Starter Layouts…", image: UIImage(systemName: "sparkles.rectangle.stack")) { [weak self] _ in
            self?.showPresets()
        }
        let hidesOther = QuickTileStore.hidesOtherGateways()
        let gwFilter = UIAction(title: "This Gateway Only",
                                image: UIImage(systemName: hidesOther ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"),
                                state: hidesOther ? .on : .off) { _ in
            PagesHaptics.selection()
            QuickTileStore.setHidesOtherGateways(!hidesOther)
        }
        let refresh = UIAction(title: "Refresh Live Cards", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            Task { await self?.liveModel.refreshAll(); self?.reload() }
        }
        return UIMenu(children: [
            UIMenu(options: .displayInline, children: [customTile, presets, newPage, addSection]),
            UIMenu(options: .displayInline, children: [searchAction, gwFilter, refresh]),
        ])
    }

    private func toggleSearch(_ on: Bool) {
        searching = on
        if on {
            navigationItem.searchController = searchController
            navigationItem.hidesSearchBarWhenScrolling = false
            searchController.isActive = true
            DispatchQueue.main.async { self.searchController.searchBar.becomeFirstResponder() }
        } else {
            query = ""
            searchController.searchBar.text = ""
            searchController.isActive = false
            navigationItem.searchController = nil
            reload()
        }
        updateBarItems()
    }

    func updateSearchResults(for searchController: UISearchController) {
        let next = searchController.searchBar.text ?? ""
        if next != query {
            query = next
            reload()
        }
    }

    private func selectPage(_ id: String) {
        guard id != currentPageId else { return }
        PagesHaptics.selection()
        currentPageId = id
        QuickTileStore.setCurrentPage(id)
        catchUpTiles(reloadAlways: true)
    }

    private func promptNewPage() {
        let alert = UIAlertController(title: "New Favorites Page", message: "Group actions and widgets into a separate space.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Work, Daily, Ops…"
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Create", style: .default) { [weak self] _ in
            guard let self, let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
            PagesHaptics.success()
            var createdId = FavoritePage.mainId
            self.change { createdId = $0.addPage(name: name).id }
            self.selectPage(createdId)
        })
        present(alert, animated: true)
    }

    private func promptRenamePage(_ page: FavoritePage) {
        let alert = UIAlertController(title: "Rename Page", message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = page.name
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Save", style: .default) { [weak self] _ in
            guard let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
            self?.change { $0.renamePage(page.id, name: name) }
        })
        present(alert, animated: true)
    }

    private func confirmDeletePage(_ page: FavoritePage) {
        let count = list.tiles(on: page.id).count
        let msg = count == 0 ? "This page has no tiles." : "Its \(count) \(count == 1 ? "tile" : "tiles") will move back to Home."
        let alert = UIAlertController(title: "Delete “\(page.name)”?", message: msg, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete Page", style: .destructive) { [weak self] _ in
            guard let self else { return }
            if self.currentPageId == page.id {
                self.currentPageId = FavoritePage.mainId
                QuickTileStore.setCurrentPage(FavoritePage.mainId)
            }
            self.change { $0.deletePage(page.id, deleteTiles: false) }
        })
        present(alert, animated: true)
    }

    private func promptNewSection() {
        let alert = UIAlertController(title: "New Section Header", message: "Drag tiles under a section to organize them.", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "Today, My Bots, Metrics…"
            field.autocapitalizationType = .words
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Add", style: .default) { [weak self] _ in
            guard let self, let name = alert.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
            var tile = QuickTile(kind: .section, name: name)
            if self.currentPageId != FavoritePage.mainId { tile.pageId = self.currentPageId }
            PagesHaptics.success()
            self.change { $0.add(tile) }
        })
        present(alert, animated: true)
    }

    private func showPresets() {
        let sheet = FavoritePresetsSheet.make(pageId: currentPageId) { [weak self] tiles, replace in
            guard let self else { return }
            PagesHaptics.success()
            self.change { list in
                if replace {
                    list.tiles.removeAll { $0.resolvedPageId == self.currentPageId }
                }
                for tile in tiles { list.add(tile) }
            }
            self.say(.done("Added preset"))
        }
        present(sheet, animated: true)
    }

    func toggleSection(_ id: String) {
        PagesHaptics.selection()
        change { $0.toggleSection(id) }
    }

    func presentQuickAsk(bot: String, botName: String, defaultOpen: Bool) {
        let sheet = FavoriteQuickAskSheet.make(bot: bot, botName: botName, defaultOpen: defaultOpen) { [weak self] words, openChat in
            guard let self else { return }
            if openChat {
                Task {
                    if self.inSheet { self.dismiss(animated: true) }
                    await NewChatRouter.send(words, inBotChatOf: bot)
                }
            } else {
                Task {
                    let sent = await Result.of { try await AskBotIntent.send(profile: bot, name: botName, message: words, wait: false) }
                    switch sent {
                    case .success(let answer): self.say(.done("Sent to \(answer.target.name)"))
                    case .failure(let error): self.say(.failed(QuickActionsRouter.words(error)))
                    }
                }
            }
        }
        present(sheet, animated: true)
    }

    // MARK: Editing

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        editItem.title = editing ? "Done" : "Edit"
        editItem.style = editing ? .done : .plain
        moveHold.isEnabled = editing
        reload()
        for cell in collectionView.visibleCells { (cell as? QuickTileCell)?.setWiggling(editing) }
        HQAnnounce.say(editing ? "Editing Favorites" : nil)
    }

    private func remove(_ id: String) {
        PagesHaptics.selection()
        let name = list.tiles.first { $0.id == id }?.name
        change { $0.remove(id) }
        HQAnnounce.say(name.map { "Removed \($0)" })
    }

    private func duplicate(_ id: String) {
        PagesHaptics.selection()
        change { _ = $0.duplicate(id) }
        HQAnnounce.say("Duplicated")
    }

    private func setWide(_ id: String, _ wide: Bool) {
        PagesHaptics.selection()
        change { $0.setWide(id, wide) }
    }

    private func setShort(_ id: String, _ short: Bool) {
        PagesHaptics.selection()
        change { $0.setShort(id, short) }
    }

    private func setSize(_ id: String, _ size: QuickTileSize) {
        PagesHaptics.selection()
        change { $0.setSize(id, size) }
    }

    private func isPicture(_ tile: QuickTile) -> Bool { tile.known?.isPicture == true }
    private func isWidget(_ tile: QuickTile) -> Bool { tile.known?.isWidget == true }

    private var resizeStart: (id: String, wide: Bool, short: Bool, size: QuickTileSize, bounds: CGSize)?

    /// Corner drag: right → Wide, left → Small (action tiles: up → Short, down → Tall; widgets: down → Vertical/Large, up → 1-row).
    private func resizeDrag(_ id: String, moved: CGPoint, state: UIGestureRecognizer.State, cell: UICollectionViewCell) {
        switch state {
        case .began:
            guard let tile = list.tiles.first(where: { $0.id == id }) else { return }
            resizeStart = (id, tile.wide, tile.short, tile.effectiveSize, cell.bounds.size)
        case .changed:
            guard let start = resizeStart, start.id == id, let tile = list.tiles.first(where: { $0.id == id }) else { return }
            let wide = start.wide ? moved.x > -start.bounds.width * 0.25 : moved.x > start.bounds.width * 0.3
            if isWidget(tile) {
                let wantTwoRows = start.size.rowSpan == 2 ? moved.y > -start.bounds.height * 0.25 : moved.y > start.bounds.height * 0.35
                let nextSize: QuickTileSize = wantTwoRows ? (wide ? .large : .tallCard) : (wide ? .wide : .small)
                guard nextSize != tile.effectiveSize else { return }
                PagesHaptics.selection()
                change { $0.setSize(id, nextSize) }
            } else {
                let short = start.short ? moved.y < start.bounds.height * 0.3 : moved.y < -start.bounds.height * 0.3
                guard wide != tile.wide || short != tile.short else { return }
                PagesHaptics.selection()
                change { list in
                    list.setWide(id, wide)
                    list.setShort(id, short)
                }
            }
        default:
            if resizeStart?.id == id {
                resizeStart = nil
                if let tile = list.tiles.first(where: { $0.id == id }) {
                    HQAnnounce.say(isWidget(tile) ? tile.effectiveSize.title : "\(tile.wide ? "Wide" : "Small"), \(tile.short ? "Short" : "Tall")")
                }
            }
        }
    }

    private func step(_ id: String, by delta: Int) -> Bool {
        var moved = false
        change { moved = $0.step(id, by: delta) }
        if moved { PagesHaptics.selection() }
        return moved
    }

    // MARK: Layout (Responsive 2D Bento Grid)

    private func makeLayout() -> UICollectionViewCompositionalLayout {
        UICollectionViewCompositionalLayout { [weak self] _, environment in
            self?.section(environment) ?? Self.emptySection()
        }
    }

    private static func emptySection() -> NSCollectionLayoutSection {
        let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(1)))
        return NSCollectionLayoutSection(group: .vertical(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                           heightDimension: .absolute(1)), subitems: [item]))
    }

    private func layoutMetrics(for pageWidth: CGFloat) -> QuickTileLayout.Metrics {
        let side = Self.side(pageWidth)
        let usable = max(0, pageWidth - 2 * side - ScrollBarLane.listTrailing)
        let headH = HQFont.preferred(.headline).lineHeight
        let subH = HQFont.preferred(.subheadline).lineHeight
        let capH = HQFont.preferred(.caption1).lineHeight
        let footH = HQFont.preferred(.footnote).lineHeight
        let actionTall = ceil(HQFont.scaled(34) + headH * 2 + subH + dp(38))
        let actionShort = ceil(max(HQFont.scaled(28), headH + subH + dp(2)) + dp(18))
        let mini = ceil(HQFont.scaled(32) + capH + dp(24))
        let sectionH = ceil(footH + dp(16))
        let dashName = ArtifactPins.showsNames ? PinTileView.nameHeight : 0
        return QuickTileLayout.Metrics(
            width: usable,
            gap: gap,
            stacked: stacked,
            scale: HQFont.scale,
            actionTallHeight: actionTall,
            actionShortHeight: actionShort,
            miniHeight: mini,
            sectionHeight: sectionH,
            dashboardNameHeight: dashName
        )
    }

    private func section(_ environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
        let ids = dataSource.snapshot().itemIdentifiers
        let count = collectionView.numberOfSections > 0 ? collectionView.numberOfItems(inSection: 0) : ids.count
        var cells = ids.map { id -> QuickTile in
            if id == Self.addID { return QuickTile(id: id, kind: .page) }
            return list.tiles.first { $0.id == id } ?? QuickTile(id: id, kind: .page)
        }
        while cells.count < count { cells.append(QuickTile(id: UUID().uuidString, kind: .page)) }
        cells = Array(cells.prefix(count))
        guard !cells.isEmpty else { return Self.emptySection() }

        let pageWidth = environment.container.effectiveContentSize.width
        let side = Self.side(pageWidth)
        let metrics = layoutMetrics(for: pageWidth)

        // Accessibility single-column mode uses intrinsic self-sizing rows so AX5 text never clips.
        if stacked {
            let rows = cells.map { tile -> NSCollectionLayoutGroup in
                let estimate = QuickTileLayout.naturalHeight(for: tile, metrics: metrics)
                let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(estimate)))
                return NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(estimate)), subitems: [item])
            }
            let group = NSCollectionLayoutGroup.vertical(layoutSize: .init(widthDimension: .fractionalWidth(1),
                                                                            heightDimension: .estimated(CGFloat(rows.count) * 120)),
                                                         subitems: rows)
            group.interItemSpacing = .fixed(gap)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = NSDirectionalEdgeInsets(top: dp(12), leading: side, bottom: dp(24), trailing: side)
            lastLayout = nil
            return ScrollBarLane.keep(section)
        }

        let result = QuickTileLayout.compute(cells, metrics: metrics, hasAddTile: false)
        lastLayout = result
        let totalHeight = max(1, result.totalHeight)
        let frames = result.placements.map(\.frame)
        let group = NSCollectionLayoutGroup.custom(
            layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(totalHeight))
        ) { _ in
            frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) }
        }
        let section = NSCollectionLayoutSection(group: group)
        section.contentInsets = NSDirectionalEdgeInsets(top: dp(12), leading: side, bottom: dp(36), trailing: side)
        return ScrollBarLane.keep(section)
    }

    private static func side(_ width: CGFloat) -> CGFloat { max(dp(16), width > dp(700) ? dp(24) : dp(16)) }

    private func pictureSize(_ tile: QuickTile, width: CGFloat? = nil) -> CGSize? {
        guard isPicture(tile) else { return nil }
        let width = width ?? (collectionView.bounds.width > 0 ? collectionView.bounds.width : view.bounds.width)
        return FavoriteTileSize.picture(width: width - ScrollBarLane.listTrailing, side: Self.side(width), gap: gap,
                                        size: tile.effectiveSize, stacked: stacked, scale: HQFont.scale)
    }

    private func tileHeight(_ tile: QuickTile, width: CGFloat? = nil) -> CGFloat? {
        pictureSize(tile, width: width).map {
            FavoriteTileSize.height(picture: $0, names: ArtifactPins.showsNames, nameHeight: PinTileView.nameHeight)
        }
    }

    private func fillsRow(_ id: String) -> Bool {
        guard !stacked, let layout = lastLayout, let index = dataSource.snapshot().itemIdentifiers.firstIndex(of: id),
              layout.placements.indices.contains(index) else { return false }
        return layout.placements[index].fillsRow
    }

    // MARK: Cells

    private func configure(_ cell: QuickTileCell, _ tile: QuickTile) {
        let world = QuickActionsRouter.world()
        let missing = QuickTileRules.missing(tile, world: world)
        let subtitle = tile.subtitle(botName: QuickActionsRouter.botName(tile.bot))
        var name = tile.name
        let kind = tile.known

        if kind == .section {
            let collapsed = tile.collapsed == true
            let itemCount = list.sectionItemCount(tile.id, on: currentPageId)
            cell.contentConfiguration = UIHostingConfiguration {
                FavoriteSectionHeaderView(title: tile.name, collapsed: collapsed, itemCount: itemCount, editing: isEditing)
            }.hqMargins()
            .margins(.all, 0)
            cell.style(inSheet: inSheet, dashed: false, dimmed: false, bare: true, radius: HQShape.radius(8, .control))
            cell.accessibilityIdentifier = "quick-tile-\(tile.id)"
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = "\(tile.name), section"
            cell.accessibilityValue = collapsed ? "Collapsed, \(itemCount) items" : "Expanded"
            cell.accessibilityTraits = .header
            cell.accessibilityCustomActions = accessibilityActions(tile)
            cell.onRemove = isEditing ? { [weak self] in self?.remove(tile.id) } : nil
            cell.badgeLabel = "Remove \(tile.name)"
            cell.onResize = nil
            cell.onResizeDrag = nil
            cell.setWiggling(false)
            return
        }

        if isPicture(tile) {
            name = configureDashboardTile(cell, tile, missing: missing != nil)
        } else if let kind, kind.isLiveCard {
            liveCardMissing[tile.id] = (missing != nil)
            configureLiveCard(cell, tile, kind: kind, missing: missing != nil)
        } else if tile.effectiveSize == .mini && !stacked {
            let botAvatar: (profile: String, head: JSONValue?)? = (tile.showAvatar == true && tile.bot != nil)
                ? (tile.bot!, liveModel.bot(tile.bot)?.head) : nil
            let badge = tile.known == .page ? liveModel.pageBadge(for: tile.page) : nil
            let running = liveModel.runningTiles.contains(tile.id)
            let feedback = liveModel.feedbackByTile[tile.id]
            cell.contentConfiguration = UIHostingConfiguration {
                QuickTileMiniFace(name: tile.name, symbol: tile.symbol, color: QuickTileLook.color(tile.tint),
                                  dimmed: missing != nil, botAvatar: botAvatar, badge: badge, running: running, feedback: feedback)
            }.hqMargins()
            .margins(.all, 0)
            cell.style(inSheet: inSheet, dashed: false, dimmed: missing != nil)
        } else {
            let fill = fillsRow(tile.id)
            let botAvatar: (profile: String, head: JSONValue?)? = (tile.showAvatar == true && tile.bot != nil)
                ? (tile.bot!, liveModel.bot(tile.bot)?.head) : nil
            let badge = tile.known == .page ? liveModel.pageBadge(for: tile.page) : nil
            let running = liveModel.runningTiles.contains(tile.id)
            let feedback = liveModel.feedbackByTile[tile.id]
            cell.contentConfiguration = UIHostingConfiguration {
                QuickTileFace(name: tile.name, subtitle: subtitle, symbol: tile.symbol, color: QuickTileLook.color(tile.tint),
                              stacked: stacked, dimmed: missing != nil, short: tile.short, fills: fill,
                              botAvatar: botAvatar, badge: badge, running: running, feedback: feedback)
            }.hqMargins()
            .margins(.all, 0)
            cell.style(inSheet: inSheet, dashed: false, dimmed: missing != nil)
        }

        cell.accessibilityIdentifier = "quick-tile-\(tile.id)"
        let hasInlineControls = kind == .tasks || kind == .goal || kind == .needsYou || kind == .botCard || kind == .jobCard
            || kind == .approvals || kind == .activeRuns || kind == .inlineAsk || kind == .livePeek || kind == .proactivity
        cell.isAccessibilityElement = !(kind?.isLiveCard == true && !isEditing && hasInlineControls)
        cell.accessibilityLabel = isPicture(tile) ? "\(name), Dashboard tile" : "\(tile.name), \(subtitle)"
        cell.accessibilityValue = missing == nil ? dashboardHealthWords(tile) : "Unavailable"
        cell.accessibilityTraits = .button
        cell.accessibilityCustomActions = liveButtonActions(tile) + accessibilityActions(tile)
        cell.onRemove = isEditing ? { [weak self] in self?.remove(tile.id) } : nil
        cell.badgeLabel = "Remove \(name)"
        cell.onResize = isEditing && !stacked ? { [weak self] in self?.cycleResize(tile.id) } : nil
        cell.onResizeDrag = isEditing && !stacked ? { [weak self, weak cell] moved, state in
            guard let self, let cell else { return }
            self.resizeDrag(tile.id, moved: moved, state: state, cell: cell)
        } : nil
        cell.setResize(wide: tile.wide, name: name)
        cell.setWiggling(isEditing)
    }

    private func cycleResize(_ id: String) {
        guard let tile = list.tiles.first(where: { $0.id == id }) else { return }
        if isWidget(tile) {
            let next: QuickTileSize = switch tile.effectiveSize {
            case .small: .wide
            case .wide: .large
            case .large: .small
            default: .small
            }
            setSize(id, next)
        } else {
            setWide(id, !tile.wide)
        }
    }

    private func configureLiveCard(_ cell: QuickTileCell, _ tile: QuickTile, kind: QuickTileKind, missing: Bool) {
        let size = tile.effectiveSize
        let model = liveModel
        let visibleTiles = displayedTiles()
        let hasTodayTasksCard = visibleTiles.contains { $0.known == .tasks && ($0.taskView ?? "today") == "today" }
        let siblingNeedsYouSize = visibleTiles.first { $0.known == .needsYou }?.effectiveSize
        cell.contentConfiguration = UIHostingConfiguration {
            switch kind {
            case .tasks:
                FavoriteTasksCard(tile: tile, model: model, size: size, dimmed: missing,
                                  siblingNeedsYouSize: siblingNeedsYouSize,
                                  onOpenTask: { [weak self] taskId in self?.openTaskFromCard(taskId) },
                                  onAddTask: { [weak self] in self?.openNewTaskFromCard() })
            case .goal:
                FavoriteGoalCard(tile: tile, model: model, size: size, dimmed: missing)
            case .needsYou:
                FavoriteNeedsYouCard(
                    tile: tile,
                    model: model,
                    size: size,
                    hasTodayTasksCard: hasTodayTasksCard,
                    onSelect: { [weak self] item in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.runAttention(item, from: self) { [weak self] said in self?.say(said) }
                    },
                    onRetryJob: { [weak self] key, name in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.runJobDirectly(key: key, name: name, tileId: tile.id, live: self.liveModel) { [weak self] said in
                            self?.say(said)
                        }
                    }
                )
            case .botCard:
                FavoriteBotCard(tile: tile, model: model, size: size, dimmed: missing,
                                onMemo: { [weak self] in self?.runBotQuick(tile.bot, kind: .memo) },
                                onTalk: { [weak self] in self?.runBotQuick(tile.bot, kind: .talk) },
                                onNewChat: { [weak self] in self?.runBotQuick(tile.bot, kind: .newChat) })
            case .groupChat:
                FavoriteGroupChatCard(tile: tile, model: model, size: size, dimmed: missing)
            case .chatSession:
                FavoriteChatSessionCard(tile: tile, model: model, size: size, dimmed: missing)
            case .jobCard:
                FavoriteJobCard(tile: tile, model: model, size: size, dimmed: missing) { [weak self] key, name in
                    guard let self, !self.isEditing else { return }
                    QuickActionsRouter.runJobDirectly(key: key, name: name, tileId: tile.id, live: self.liveModel) { [weak self] said in
                        self?.say(said)
                    }
                }
            case .kanban:
                FavoriteKanbanCard(tile: tile, model: model, size: size, dimmed: missing)
            case .gatewayStatus:
                FavoriteGatewayStatusCard(tile: tile, model: model, size: size)
            case .usage:
                FavoriteUsageCard(tile: tile, model: model, size: size)
            case .approvals:
                FavoriteApprovalsCard(tile: tile, model: model, size: size) { [weak self] profile in
                    guard let self, !self.isEditing else { return }
                    QuickActionsRouter.openBotChat(profile: profile, from: self)
                }
            case .activeRuns:
                FavoriteActiveRunsCard(tile: tile, model: model, size: size) { [weak self] profile in
                    guard let self, !self.isEditing else { return }
                    QuickActionsRouter.openBotChat(profile: profile, from: self)
                }
            case .inlineAsk:
                FavoriteInlineAskCard(tile: tile, model: model, size: size, dimmed: missing) { [weak self] profile in
                    guard let self, !self.isEditing else { return }
                    QuickActionsRouter.openBotChat(profile: profile, from: self)
                }
            case .livePeek:
                FavoriteLivePeekCard(
                    tile: tile,
                    model: model,
                    size: size,
                    onOpenBrowser: { [weak self] profile in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.openBrowser(profile: profile, from: self)
                    },
                    onOpenScreen: { [weak self] profile in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.openScreen(profile: profile, from: self)
                    }
                )
            case .proactivity:
                FavoriteProactivityCard(
                    tile: tile,
                    model: model,
                    size: size,
                    dimmed: missing,
                    editing: isEditing,
                    onOpenProactivity: { [weak self] profile in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.openProactivity(profile: profile, from: self, live: self.liveModel)
                    },
                    onOpenSettings: { [weak self] profile in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.openProactivitySettings(profile: profile, from: self)
                    },
                    onStartTask: { [weak self] profile, task in
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.startProactiveTask(task, profile: profile, from: self, live: self.liveModel)
                    },
                    onCheckIn: { [weak self] profile in
                        guard let self, !self.isEditing else { return }
                        self.checkInProactivity(profile: profile)
                    },
                    onTurnOn: { [weak self] profile in
                        guard let self, !self.isEditing else { return }
                        self.confirmTurnOnProactivity(profile: profile)
                    },
                    onOpenChat: { [weak self] profile in   // [proactivity-080] a row opens the chat at its newest deck
                        guard let self, !self.isEditing else { return }
                        QuickActionsRouter.openProactivityChat(profile: profile, from: self)
                    },
                    onNotice: { [weak self] said in   // [proactivity-080] "Hidden · Fewer like this", maybe with Undo
                        guard let self else { return }
                        if let action = said.action {
                            self.notice.show(said.words, seconds: ProactiveDeckCards.undoSeconds, action: (action.title, action.run))
                        } else {
                            self.notice.show(said.words)
                        }
                        HQAnnounce.say(said.words)
                    }
                )
            default:
                EmptyView()
            }
        }.hqMargins()
        .margins(.all, 0)
        cell.style(inSheet: inSheet, dashed: false, dimmed: missing)
    }

    private func openTaskFromCard(_ taskId: String) {
        guard !isEditing else { return }
        if inSheet { dismiss(animated: true) { _ = TasksHub.open(taskID: taskId) } }
        else { _ = TasksHub.open(taskID: taskId) }
    }

    private func openNewTaskFromCard() {
        guard !isEditing else { return }
        if inSheet { dismiss(animated: true) { TasksHub.newTask(bot: nil) } }
        else { TasksHub.newTask(bot: nil) }
    }

    private func runBotQuick(_ profile: String?, kind: QuickTileKind) {
        guard !isEditing, let profile, !profile.isEmpty else { return }
        var temp = QuickTile(kind: kind)
        temp.bot = profile
        temp.botName = QuickActionsRouter.botName(profile)
        if kind == .newChat { temp.flag = true }
        QuickActionsRouter.run(temp, from: self, live: liveModel) { [weak self] said in self?.say(said) }
    }

    // MARK: Dashboard tiles ([favorites-live-tiles])

    private func dashboardTiles() -> FavoriteTiles? {
        guard let store = FavoriteTiles.store() else { return nil }
        if dashboard?.store !== store {
            liveTiles?.watch(false)
            let made = FavoriteTiles(store: store)
            made.pictures.onUpdate = { [weak self, weak made] id in
                guard let self, let made else { return }
                if let pin = made.pin(id), pin.isPage, let path = pin.gatewayPath,
                   let head = PageSnapshots.shared.head(path: path, context: made.pictures.context(pin)) {
                    made.pins.notePage(id: id, head: head)
                }
                self.redraw(pin: id)
            }
            made.previews.onUpdate = { [weak self] id in
                if id.hasPrefix("pin:") { self?.redraw(pin: String(id.dropFirst(4))) }
            }
            dashboard = made
            liveTiles = makeLiveTiles(made)
            if viewIfLoaded?.window != nil { liveTiles?.watch(true); watchTiles(true) }
        }
        return dashboard
    }

    private func configureDashboardTile(_ cell: QuickTileCell, _ tile: QuickTile, missing: Bool) -> String {
        let source = dashboardTiles()
        let kept = missing ? nil : source?.pin(tile.pin)
        let name = tile.shownName(currentPinName: kept.map { source?.pins.name($0) ?? $0.name })
        let size = pictureSize(tile) ?? CGSize(width: dp(160), height: dp(160))
        let height = tileHeight(tile) ?? size.height
        let traits = traitCollection
        var pin = kept ?? ArtifactPin.standIn(id: tile.pin, name: name)
        pin.title = name
        var picture: UIImage?, busy = false, failed = missing, health = TileJobs.Health.none
        var working: String?, live: WKWebView?
        if let kept, let source {
            let shape = FavoriteTiles.shape(size)
            picture = source.pictures.picture(kept, traits: traits, pixels: max(size.width, size.height) * traitCollection.displayScale, shape: shape)
            busy = picture == nil && source.pictures.waiting(kept, traits: traits, shape: shape)
            failed = source.pictures.failed(kept)
            health = failed && kept.isPage ? .failed(TileHealthMark.goneWords) : TileUpdates.shared.health(kept.id)
            working = TileMaker.working(on: kept.id, accountId: source.accountId)?.tileWords
            live = isEditing ? nil : liveTiles?.view(for: kept, traits: traits)
        }
        let shown = pin
        cell.contentConfiguration = UIHostingConfiguration {
            FavoriteTileFace(pin: shown, picture: picture, busy: busy, health: isEditing ? .none : health, live: live,
                             hover: cell.pinHover, failed: failed, working: isEditing ? nil : working, height: height, dimmed: missing)
        }.hqMargins()
        .margins(.all, 0)
        cell.style(inSheet: inSheet, dashed: false, dimmed: false, bare: true, ownsHover: true)
        return name
    }

    private func dashboardHealthWords(_ tile: QuickTile) -> String? {
        guard isPicture(tile), let pin = dashboard?.pin(tile.pin) else { return nil }
        return TileHealthMark.words(TileUpdates.shared.health(pin.id))
    }

    private func dashboardChanged() {
        guard isViewLoaded, list.tiles.contains(where: isPicture) else { return }
        reload()
    }

    /// [favorites-live-tiles] Unique Dashboard pins currently shown on this Favorites page.
    private func displayedDashboardPins() -> [ArtifactPin] {
        let pictureTiles = displayedTiles().filter(isPicture)
        guard !pictureTiles.isEmpty, let source = dashboardTiles() else { return [] }
        var seen: Set<String> = []
        var pins: [ArtifactPin] = []
        for tile in pictureTiles {
            guard let pin = source.pin(tile.pin), seen.insert(pin.id).inserted else { continue }
            pins.append(pin)
        }
        return pins
    }

    private func tilesCameBack() {
        guard tilesLeftApp else { return }
        tilesLeftApp = false
        guard viewIfLoaded?.window != nil else { return }
        guard tilesCaughtUp.map({ Date().timeIntervalSince($0) >= 60 }) ?? true else { return }
        AppLog.trace("pages", "favorites tiles caught up after return")
        catchUpTiles(reloadAlways: false)
    }

    /// [favorites-live-tiles] Read Dashboard tiles that have sat longer than 10 minutes, and keep their job watch
    /// running while Favorites is on screen. A return redraws only when a picture was actually stale.
    private func catchUpTiles(reloadAlways: Bool) {
        tilesCaughtUp = Date()
        let shown = displayedDashboardPins()
        let cutoff = Date().addingTimeInterval(-Self.tileStale)
        let pictures = dashboard?.pictures.redraw(shown, drawnBefore: cutoff) ?? false
        _ = liveTiles?.catchUp(olderThan: Self.tileStale)
        watchTiles(true)
        if reloadAlways { liveTiles?.watch(true) }
        if reloadAlways || pictures { reload() }
    }

    /// [favorites-live-tiles] While Favorites shows Dashboard page tiles: read their jobs once a minute (every 15 s
    /// while one runs) so a tile redraws as soon as its job finishes and its health mark stays current.
    private func watchTiles(_ on: Bool) {
        tileWatch?.cancel()
        tileWatch = nil
        guard on, displayedDashboardPins().contains(where: \.isPage) else { return }
        tileWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let gap = await self?.readTileJobs() else { return }
                await PowerPolls.wait(gap, floor: .zero)
            }
        }
    }

    private func readTileJobs() async -> Duration {
        guard let source = dashboardTiles() else { return .seconds(60) }
        let pages = displayedDashboardPins().filter(\.isPage)
        guard !pages.isEmpty else { return .seconds(60) }
        let (marks, ran, _) = await TileUpdates.shared.refresh(pages, accountId: source.accountId,
                                                               client: MainTabController.current?.pages?.services?.gateway)
        if !ran.isEmpty { AppLog.trace("pages", "favorites: \(ran.count) tile(s) redrawn after their job ran") }
        for id in ran {
            if let pin = source.pin(id) { source.pictures.redraw([pin]) }
            liveTiles?.reload(id)
            redraw(pin: id)
        }
        for id in Set(marks).subtracting(ran) { redraw(pin: id) }
        return TileUpdates.shared.anyUpdating ? .seconds(15) : .seconds(60)
    }

    private func redraw(pin id: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isViewLoaded, !self.moving else { return }
            let ids = self.list.tiles.filter { self.isPicture($0) && $0.pin == id }.map(\.id)
            var snapshot = self.dataSource.snapshot()
            let shown = ids.filter { snapshot.indexOfItem($0) != nil }
            guard !shown.isEmpty else { return }
            snapshot.reconfigureItems(shown)
            self.dataSource.apply(snapshot, animatingDifferences: false)
            self.scheduleOppositeModePrewarm()
        }
    }

    private func scheduleOppositeModePrewarm() {
        prewarmTask?.cancel()
        guard viewIfLoaded?.window != nil, list.tiles.contains(where: isPicture) else { return }
        prewarmTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !Task.isCancelled, self.viewIfLoaded?.window != nil, !PageSnapshots.shared.isBusy,
                  let source = self.dashboardTiles() else { return }
            var shapes: [String: PageSnapshots.Shape] = [:]
            var pins: [ArtifactPin] = []
            for tile in self.list.tiles where self.isPicture(tile) {
                guard let pin = source.pin(tile.pin), shapes[pin.id] == nil else { continue }
                let size = self.pictureSize(tile) ?? CGSize(width: dp(160), height: dp(160))
                shapes[pin.id] = FavoriteTiles.shape(size)
                pins.append(pin)
            }
            guard !pins.isEmpty else { return }
            source.pictures.prewarmOppositeMode(pins, traits: self.traitCollection) {
                shapes[$0.id] ?? .box(aspect: 1)
            }
        }
    }

    private func makeLiveTiles(_ source: FavoriteTiles) -> LiveTiles {
        let live = LiveTiles(host: self)
        live.pin = { [weak source] id in source?.pin(id) }
        live.fileIsFresh = { [weak source] pin in source?.pictures.drawnRecently(pin, within: Self.tileStale) ?? false }
        live.context = { [weak source] pin in source?.pictures.context(pin) ?? MediaContext(accountId: "", profile: pin.profile) }
        live.onChange = { [weak self] id in self?.redraw(pin: id) }
        live.onScreen = { [weak self] in
            guard let self, let collectionView = self.collectionView else { return [] }
            return Set(collectionView.indexPathsForVisibleItems.compactMap { path -> String? in
                guard let id = self.dataSource.itemIdentifier(for: path) else { return nil }
                return self.list.tiles.first { $0.id == id && self.isPicture($0) }?.pin
            })
        }
        live.open = { [weak self] id in
            guard let self, !self.isEditing, self.presentedViewController == nil,
                  let tile = self.list.tiles.first(where: { self.isPicture($0) && $0.pin == id }) else { return }
            Haptics.play(.soft)
            QuickActionsRouter.run(tile, from: self, live: self.liveModel) { [weak self] said in self?.say(said) }
        }
        live.send = { [weak self, weak source] id, prompt in
            guard let self, let source else { return false }
            return ArtifactsViewController.sendFromTile(source.pin(id), prompt, services: MainTabController.current?.pages?.services,
                                                        accountId: source.accountId, page: self, from: self)
        }
        return live
    }

    private func liveButtonActions(_ tile: QuickTile) -> [UIAccessibilityCustomAction] {
        guard isPicture(tile), !isEditing, let id = tile.pin, let liveTiles, liveTiles.isRunning(id) else { return [] }
        return liveTiles.buttons(id).map { words in
            UIAccessibilityCustomAction(name: words) { [weak liveTiles] _ in
                liveTiles?.press(id, button: words)
                return true
            }
        }
    }

    private func configureAdd(_ cell: QuickTileCell) {
        cell.contentConfiguration = UIHostingConfiguration {
            VStack(spacing: dp(6)) {
                Image(systemName: "plus").font(Font.hq(.title3, weight: .semibold)).foregroundStyle(Color.hqTint)
                Text("Add Action").font(Font.hq(.headline)).foregroundStyle(Color.hqTintText)
            }
            .frame(maxWidth: .infinity, minHeight: HQFont.scaled(104))
        }.hqMargins()
        .margins(.all, 0)
        cell.style(inSheet: inSheet, dashed: true, dimmed: false)
        cell.accessibilityIdentifier = "quick-actions.add-tile"
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = "Add Action"
        cell.accessibilityValue = nil
        cell.accessibilityTraits = .button
        cell.accessibilityCustomActions = nil
        cell.onRemove = nil
        cell.onResize = nil
        cell.onResizeDrag = nil
        cell.setWiggling(false)
    }

    private func accessibilityActions(_ tile: QuickTile) -> [UIAccessibilityCustomAction] {
        let id = tile.id
        var actions = [
            UIAccessibilityCustomAction(name: "Edit") { [weak self] _ in self?.showSetup(editing: id); return true },
            UIAccessibilityCustomAction(name: "Duplicate") { [weak self] _ in self?.duplicate(id); return true },
            UIAccessibilityCustomAction(name: "Remove") { [weak self] _ in self?.remove(id); return true },
        ]
        let index = list.tiles.firstIndex { $0.id == id } ?? 0
        if index > 0 {
            actions.append(UIAccessibilityCustomAction(name: "Move Up") { [weak self] _ in
                guard self?.step(id, by: -1) == true else { return false }
                HQAnnounce.say("Moved up")
                return true
            })
        }
        if index < list.tiles.count - 1 {
            actions.append(UIAccessibilityCustomAction(name: "Move Down") { [weak self] _ in
                guard self?.step(id, by: 1) == true else { return false }
                HQAnnounce.say("Moved down")
                return true
            })
        }
        if tile.known != .section {
            actions.append(UIAccessibilityCustomAction(name: tile.wide ? "Make Small" : "Make Wide") { [weak self] _ in
                self?.setWide(id, !tile.wide)
                return true
            })
            if tile.known?.supportsShort == true {
                actions.append(UIAccessibilityCustomAction(name: tile.short ? "Make Tall" : "Make Short") { [weak self] _ in
                    self?.setShort(id, !tile.short)
                    return true
                })
            }
        }
        return actions
    }

    // MARK: Taps

    func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard !isEditing, !HQAccessibility.voiceOver, let id = dataSource.itemIdentifier(for: indexPath),
              let tile = list.tiles.first(where: { $0.id == id }), isPicture(tile), let pin = tile.pin else { return true }
        return liveTiles?.isRunning(pin) != true
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard let id = dataSource.itemIdentifier(for: indexPath) else { return }
        if id == Self.addID { return showAdd() }
        guard let tile = list.tiles.first(where: { $0.id == id }) else { return }
        if isEditing { return showSetup(editing: id) }
        Haptics.play(.selection)
        QuickActionsRouter.run(tile, from: self, live: liveModel) { [weak self] said in self?.say(said) }
    }

    // MARK: [proactivity-080] Proactivity from its Live Card

    /// Check In Now: "Check-in started" with Open Chat, so the answer is one tap away.
    private func checkInProactivity(profile: String) {
        liveModel.checkInProactivity(profile: profile) { [weak self] ok, words in
            guard let self else { return }
            guard ok else { return self.say(.failed(words)) }
            PagesHaptics.success()
            self.notice.show(words, action: (ProactivityBeta.openChatTitle, { [weak self] in
                guard let self else { return }
                QuickActionsRouter.openProactivityChat(profile: profile, from: self)
            }))
            HQAnnounce.say(words)
        }
    }

    /// Turn On from the card: first says what it is and what it reads (the same disclosure as Settings and the
    /// catalog), then "First check-in tomorrow at 8:00 AM." with Check In Now.
    private func confirmTurnOnProactivity(profile: String) {
        let name = liveModel.botName(profile)
        let alert = UIAlertController(title: "Turn On Proactivity for \(name)?",
                                      message: "\(ProactivityBeta.featureSentence)\n\n\(ProactivityBeta.disclosure)",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        let turnOn = UIAlertAction(title: "Turn On", style: .default) { [weak self] _ in
            self?.liveModel.enableProactivity(profile: profile) { [weak self] ok, words in
                guard let self else { return }
                guard ok else { return self.say(.failed(words)) }
                PagesHaptics.success()
                self.notice.show(words, seconds: 8, action: (ProactivityBeta.checkInNowTitle, { [weak self] in
                    self?.checkInProactivity(profile: profile)
                }))
                HQAnnounce.say(words)
            }
        }
        alert.addAction(turnOn)
        alert.preferredAction = turnOn
        present(alert, animated: true)
    }

    func say(_ said: QuickActionsRouter.Said) {
        switch said {
        case .done(let words):
            PagesHaptics.success()
            notice.show("✓ " + words)
            HQAnnounce.say(words)
        case .failed(let words):
            Haptics.play(.error)
            notice.show(words, seconds: 4)
            HQAnnounce.say(words, priority: .high)
        }
    }

    // MARK: Context menu (out of Edit)

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard !isEditing, indexPaths.count == 1, let id = dataSource.itemIdentifier(for: indexPaths[0]), id != Self.addID,
              let tile = list.tiles.first(where: { $0.id == id }) else { return nil }
        let wideScreen = (lastLayout?.columns ?? 2) >= 3
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self else { return nil }
            let edit = UIAction(title: "Edit…", image: UIImage(systemName: "slider.horizontal.3")) { _ in self.showSetup(editing: id) }
            let dup = UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { _ in self.duplicate(id) }
            let remove = UIAction(title: self.isPicture(tile) ? "Remove from Favorites" : "Remove",
                                  image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in self.remove(id) }

            if tile.known == .section {
                let collapsed = tile.collapsed == true
                let toggle = UIAction(title: collapsed ? "Expand Section" : "Collapse Section",
                                      image: UIImage(systemName: collapsed ? "chevron.down" : "chevron.up")) { _ in self.toggleSection(id) }
                return UIMenu(children: [toggle, UIMenu(options: .displayInline, children: [edit, remove])])
            }

            var moveMenu: [UIMenuElement] = []
            if self.list.hasMultiplePages {
                let pageActions = self.list.allPages.map { page in
                    UIAction(title: page.name, image: page.symbol.flatMap { UIImage(systemName: QuickTileLook.symbol($0)) },
                             state: tile.resolvedPageId == page.id ? .on : .off) { _ in
                        self.change { $0.moveTile(id, toPage: page.id) }
                    }
                }
                moveMenu = [UIMenu(title: "Move to Page", image: UIImage(systemName: "rectangle.stack"), children: pageActions)]
            }

            // Dashboard tiles & live widgets: Open, Size (Small / Wide / Vertical / Large … — never Tall/Short!), Edit…, Duplicate, Move, Remove
            if self.isWidget(tile) {
                let open = UIAction(title: "Open", image: UIImage(systemName: "arrow.up.forward.app")) { [weak self] _ in
                    guard let self else { return }
                    QuickActionsRouter.run(tile, from: self, live: self.liveModel) { [weak self] said in self?.say(said) }
                }
                let current = tile.effectiveSize
                let sizes = QuickTileSize.choices(for: tile.known ?? .dashboardTile, wideScreen: wideScreen).map { option in
                    UIAction(title: option.title, image: UIImage(systemName: option.symbol), state: current == option ? .on : .off) { _ in
                        if option == .small { self.setWide(id, false) }
                        else if option == .wide { self.setWide(id, true) }
                        else { self.setSize(id, option) }
                    }
                }
                return UIMenu(children: [
                    UIMenu(options: .displayInline, children: [open]),
                    UIMenu(options: .displayInline, children: sizes),
                    UIMenu(options: .displayInline, children: [edit, dup] + moveMenu + [remove]),
                ])
            }

            // Action & page tiles: Mini / Small / Wide (+ Banner on wide screens), Tall / Short, Edit…, Duplicate, Move, Remove
            let current = tile.effectiveSize
            var widthItems: [UIAction] = [
                UIAction(title: "Mini", image: UIImage(systemName: "square.grid.2x2"), state: current == .mini ? .on : .off) { _ in
                    self.setSize(id, .mini)
                },
                UIAction(title: "Small", image: UIImage(systemName: "square"), state: current == .small ? .on : .off) { _ in
                    self.setWide(id, false)
                },
                UIAction(title: "Wide", image: UIImage(systemName: "rectangle"), state: current == .wide ? .on : .off) { _ in
                    self.setWide(id, true)
                },
            ]
            if wideScreen {
                widthItems.append(UIAction(title: "Banner", image: UIImage(systemName: "rectangle.split.1x2"), state: current == .banner ? .on : .off) { _ in
                    self.setSize(id, .banner)
                })
            }
            let tall = UIAction(title: "Tall", image: UIImage(systemName: "rectangle.portrait"), state: tile.short ? .off : .on) { _ in
                self.setShort(id, false)
            }
            let short = UIAction(title: "Short", image: UIImage(systemName: "rectangle.compress.vertical"), state: tile.short ? .on : .off) { _ in
                self.setShort(id, true)
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: widthItems),
                UIMenu(options: .displayInline, children: [tall, short]),
                UIMenu(options: .displayInline, children: [edit, dup] + moveMenu + [remove]),
            ])
        }
    }

    // MARK: Reordering (hold and drag while editing)

    @objc private func moveHeld(_ hold: UILongPressGestureRecognizer) {
        let point = hold.location(in: collectionView)
        switch hold.state {
        case .began:
            guard let path = collectionView.indexPathForItem(at: point), dataSource.itemIdentifier(for: path) != Self.addID,
                  collectionView.beginInteractiveMovementForItem(at: path) else { return }
            moving = true
            PagesHaptics.selection()
        case .changed:
            collectionView.updateInteractiveMovementTargetPosition(point)
        case .ended:
            moving = false
            collectionView.endInteractiveMovement()
        default:
            moving = false
            collectionView.cancelInteractiveMovement()
        }
    }

    func collectionView(_ collectionView: UICollectionView, targetIndexPathForMoveOfItemFromOriginalIndexPath originalIndexPath: IndexPath,
                        atCurrentIndexPath currentIndexPath: IndexPath, toProposedIndexPath proposedIndexPath: IndexPath) -> IndexPath {
        let count = dataSource.snapshot().itemIdentifiers.filter { $0 != Self.addID }.count
        return IndexPath(item: min(proposedIndexPath.item, max(0, count - 1)), section: proposedIndexPath.section)
    }

    // MARK: Add, Gallery, Custom Tile, and Set Up

    func showGallery() {
        let source = FavoriteTiles.store().map(FavoriteTiles.init)
        let tiles = source.map { QuickActionChoice.dashboardTiles($0.shown, names: $0.names, on: list) } ?? []
        let targetPageId = currentPageId
        let gallery = FavoriteGallerySheet.make(
            liveModel: liveModel,
            pageId: targetPageId,
            choices: { [weak self] in self?.pageChoices() ?? [] },
            tiles: tiles,
            source: source,
            onAddTile: { [weak self] tile in
                var stamped = tile
                if targetPageId != FavoritePage.mainId { stamped.pageId = targetPageId }
                self?.change { $0.add(stamped) }
                HQAnnounce.say("Added \(stamped.name)")
            },
            onApplyPreset: { [weak self] presetTiles, replace in
                guard let self else { return }
                self.change { list in
                    if replace {
                        list.tiles.removeAll { $0.resolvedPageId == targetPageId }
                    }
                    for tile in presetTiles { list.add(tile) }
                }
                self.say(.done("Added layout"))
            },
            onCreateCustomTile: { [weak self] in
                self?.createCustomTile()
            }
        )
        present(gallery, animated: true)
    }

    func createCustomTile() {
        guard let services = MainTabController.current?.pages?.services,
              let store = FavoriteTiles.store() else {
            say(.failed("Sign in to build a custom tile."))
            return
        }
        PagesHaptics.selection()
        let pins = ArtifactPins.of(accountId: store.account.id)
        let targetPageId = currentPageId
        let sheet = NewTileSheet.make(
            services: services,
            bot: services.bots.first?.id,
            pages: pins.pages,
            currentPage: pins.currentPage
        ) { [weak self] req in
            guard let self else { return }
            let chat = services.tileChat(for: req.bot)
            let favSize: QuickTileSize = switch req.size {
            case .small: .small
            case .medium: .wide
            case .tall: .tallCard
            case .banner: .banner
            case .large: .large
            case .extraLarge: .extraLarge
            }
            TileMaker.start(
                bot: req.bot,
                what: req.what,
                size: req.size == .small ? nil : req.size,
                schedule: req.schedule,
                dashboardPage: req.pageId,
                accountId: store.account.id,
                chat: chat,
                from: self
            ) { [weak self] pinId, name in
                guard let self else { return }
                var tile = QuickTile(kind: .dashboardTile, name: name, size: favSize)
                tile.pin = pinId
                tile.pinName = name
                if targetPageId != FavoritePage.mainId { tile.pageId = targetPageId }
                self.change { list in
                    if !list.tiles.contains(where: { $0.known == .dashboardTile && $0.pin == pinId }) {
                        list.add(tile)
                    }
                }
                self.say(.done("Added “\(name)” to Favorites"))
            }
            self.syncTopBanner()
        }
        present(sheet, animated: true)
    }

    func showAdd() {
        let source = FavoriteTiles.store().map(FavoriteTiles.init)
        let tiles = source.map { QuickActionChoice.dashboardTiles($0.shown, names: $0.names, on: list) } ?? []
        let targetPageId = currentPageId
        let add = QuickActionAddSheet.make(choices: { [weak self] in self?.pageChoices() ?? [] }, tiles: tiles,
                                           source: source) { [weak self] tile in
            var tile = tile
            if targetPageId != FavoritePage.mainId { tile.pageId = targetPageId }
            self?.change { $0.add(tile) }
            HQAnnounce.say("Added \(tile.name)")
        }
        present(add, animated: true)
    }

    func showSetup(editing id: String) {
        guard let tile = list.tiles.first(where: { $0.id == id }) else { return }
        let pictures = isPicture(tile) ? FavoriteTiles.store().map { FavoriteTilePictures(FavoriteTiles(store: $0)) } : nil
        let setup = QuickActionSetup.sheet(editing: tile, pictures: pictures, liveModel: liveModel) { [weak self] saved in
            self?.change { $0.replace(saved) }
        }
        present(setup, animated: true)
    }

    private func pageChoices() -> [MoreSection] {
        MainTabController.current?.pages?.quickActionChoices() ?? []
    }
}

/// One tile: its face (a hosted SwiftUI view), its card, and Edit's − badge, resize handle and wiggle.
final class QuickTileCell: UICollectionViewCell {
    static var radius: CGFloat { EditorialCard.Tier.card.radius }
    var onRemove: (() -> Void)? { didSet { badge.isHidden = onRemove == nil } }
    var badgeLabel: String? { didSet { badge.accessibilityLabel = badgeLabel } }
    var onResize: (() -> Void)? { didSet { resize.isHidden = onResize == nil } }
    var onResizeDrag: ((CGPoint, UIGestureRecognizer.State) -> Void)?
    let pinHover = PinHover()
    private let badge = UIButton(type: .system).hqPad()
    private let resize = UIButton(type: .system).hqPad()
    private let dash = CAShapeLayer()
    private var cardStyle: (inSheet: Bool, dashed: Bool, dimmed: Bool, bare: Bool, radius: CGFloat)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = false
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: "minus.circle.fill",
                               withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(24), weight: .semibold))
        config.contentInsets = .zero
        badge.configuration = config
        badge.tintColor = HQPalette.red
        badge.backgroundColor = .white
        badge.layer.cornerRadius = dp(12)
        badge.isHidden = true
        badge.accessibilityIdentifier = "quick-tile.remove"
        badge.addAction(UIAction { [weak self] _ in self?.onRemove?() }, for: .primaryActionTriggered)
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)
        NSLayoutConstraint.activate([
            badge.centerXAnchor.constraint(equalTo: leadingAnchor, constant: dp(6)),
            badge.centerYAnchor.constraint(equalTo: topAnchor, constant: dp(6)),
            badge.widthAnchor.constraint(equalToConstant: dp(24)),
            badge.heightAnchor.constraint(equalToConstant: dp(24)),
        ])
        var sizeConfig = UIButton.Configuration.filled()
        sizeConfig.cornerStyle = .capsule
        sizeConfig.baseBackgroundColor = HQPalette.tintFill
        sizeConfig.baseForegroundColor = HQPalette.onTintFill
        sizeConfig.contentInsets = .zero
        resize.configuration = sizeConfig
        resize.isHidden = true
        resize.accessibilityIdentifier = "quick-tile.resize"
        resize.addAction(UIAction { [weak self] _ in self?.onResize?() }, for: .primaryActionTriggered)
        resize.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeDragged(_:))))
        resize.translatesAutoresizingMaskIntoConstraints = false
        addSubview(resize)
        NSLayoutConstraint.activate([
            resize.centerXAnchor.constraint(equalTo: trailingAnchor, constant: -dp(6)),
            resize.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -dp(6)),
            resize.widthAnchor.constraint(equalToConstant: dp(24)),
            resize.heightAnchor.constraint(equalToConstant: dp(24)),
        ])
        dash.fillColor = UIColor.clear.cgColor
        dash.lineWidth = 1.5
        dash.lineDashPattern = [6, 4]
        layer.addSublayer(dash)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func setResize(wide: Bool, name: String) {
        resize.configuration?.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right",
                                              withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(10), weight: .bold))
        resize.accessibilityLabel = wide ? "Make \(name) Small" : "Make \(name) Wide"
    }

    @objc private func resizeDragged(_ pan: UIPanGestureRecognizer) {
        onResizeDrag?(pan.translation(in: superview), pan.state)
    }

    func style(inSheet: Bool, dashed: Bool, dimmed: Bool, bare: Bool = false,
               radius: CGFloat = QuickTileCell.radius, ownsHover: Bool = false) {
        cardStyle = (inSheet, dashed, dimmed, bare, radius)
        applyCardSurface()
        contentView.clipsToBounds = !bare
        contentView.layer.cornerRadius = bare ? 0 : radius
        contentView.layer.cornerCurve = .continuous
        #if targetEnvironment(macCatalyst)
        if ownsHover {
            MacHover.ownsHover(self) { [weak self] on in self?.pinHover.set(on) }
        } else {
            pinHover.set(false)
            MacHover.clearOwnsHover(self)
        }
        #endif
        dash.isHidden = !dashed
        dash.strokeColor = HQPalette.tint.resolvedColor(with: traitCollection).cgColor
        bringSubviewToFront(badge)
        bringSubviewToFront(resize)
        setNeedsLayout()
    }

    private func applyCardSurface() {
        guard let cardStyle else { return }
        if cardStyle.dashed || cardStyle.bare {
            var background = UIBackgroundConfiguration.clear()
            background.cornerRadius = cardStyle.radius
            backgroundConfiguration = background
            layer.shadowOpacity = 0
            layer.shadowPath = nil
        } else {
            EditorialCard.styleCell(self, radius: cardStyle.radius, inSheet: cardStyle.inSheet,
                                    dimmed: cardStyle.dimmed, softOverBackdrop: true)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let r = cardStyle?.radius ?? Self.radius
        dash.frame = bounds
        dash.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.75, dy: 0.75), cornerRadius: r).cgPath
        if layer.shadowOpacity > 0, bounds.width > 0, bounds.height > 0 {
            layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: r).cgPath
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        dash.strokeColor = HQPalette.tint.resolvedColor(with: traitCollection).cgColor
        applyCardSurface()
    }

    func setWiggling(_ on: Bool) {
        layer.removeAnimation(forKey: "wiggle")
        guard on, !HQMotion.decorativeStill else { return }
        let wiggle = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        let angle = 1.2 * Double.pi / 180
        wiggle.values = [-angle, angle, -angle]
        wiggle.duration = 0.28 + Double.random(in: 0...0.06)
        wiggle.repeatCount = .infinity
        wiggle.isAdditive = true
        wiggle.timeOffset = Double.random(in: 0...0.2)
        wiggle.preferredFrameRateRange = HQMotion.pulseFrameRate
        layer.add(wiggle, forKey: "wiggle")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onRemove = nil
        onResize = nil
        onResizeDrag = nil
        layer.removeAnimation(forKey: "wiggle")
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if !badge.isHidden, badge.frame.insetBy(dx: -dp(8), dy: -dp(8)).contains(point) { return true }
        if !resize.isHidden, resize.frame.insetBy(dx: -dp(8), dy: -dp(8)).contains(point) { return true }
        return super.point(inside: point, with: event)
    }
}

@MainActor @Observable
private final class FavoriteTopBannerModel {
    var makers: [TileMaker] = []
    var showExplore = false
}

private struct FavoriteTopBannerView: View {
    var model: FavoriteTopBannerModel
    var onExplore: () -> Void
    var onDismissExplore: () -> Void
    var onOpenMaker: (String) -> Void

    var body: some View {
        let _ = Theme.touch()
        Group {
            if let maker = model.makers.first {
                Button { onOpenMaker(maker.bot.id) } label: {
                    HStack(spacing: dp(10)) {
                        ProgressView().controlSize(.small)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Building “\(maker.what)”")
                                .font(Font.hq(.footnote, weight: .semibold))
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(1)
                            Text("\(maker.bot.name) · \(maker.stepWords)")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqLabel3)
                    }
                    .padding(.horizontal, dp(12))
                    .padding(.vertical, dp(10))
                    .hqEditorialCard(.card, softOverBackdrop: true)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, dp(16))
                .padding(.top, dp(8))
                .padding(.bottom, dp(2))
                .accessibilityIdentifier("favorites.banner.tilemaker")
            } else if model.showExplore {
                HStack(spacing: dp(10)) {
                    Image(systemName: "sparkles")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqTint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Make Favorites yours")
                            .font(Font.hq(.footnote, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                        Text("Live cards, layouts & custom tiles")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button { onExplore() } label: {
                        Text("Explore")
                            .font(Font.hq(.caption, weight: .semibold))
                            .foregroundStyle(Color.hqOnTintFill)
                            .padding(.horizontal, dp(10))
                            .padding(.vertical, dp(6))
                            .background(Capsule().fill(Color.hqTintFill))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("favorites.banner.explore")
                    Button { onDismissExplore() } label: {
                        Image(systemName: "xmark")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqLabel3)
                            .padding(dp(6))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss Explore Banner")
                    .accessibilityIdentifier("favorites.banner.dismiss")
                }
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(10))
                .hqEditorialCard(.card, softOverBackdrop: true)
                .padding(.horizontal, dp(16))
                .padding(.top, dp(8))
                .padding(.bottom, dp(2))
            }
        }
    }
}
