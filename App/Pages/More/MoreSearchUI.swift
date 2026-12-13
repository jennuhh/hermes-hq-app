// The magnifier in More's navigation bar opens the same folding search as Bots and Sessions.
// Clearing search brings More back. Opening a result keeps the query so Back restores the results.
// Return opens the first result.

import UIKit

@MainActor
final class MoreSearchUI: NSObject, UISearchResultsUpdating, UICollectionViewDelegate {
    private weak var host: UIViewController?
    private let sections: () -> [MoreSection]
    private(set) var capsule: PageBarCapsule?
    private weak var menu: UICollectionView?
    private var list: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<String, String>!
    private var groups: [MoreSearch.Group] = []
    private var rows: [String: MoreRow] = [:]          // the More rows on show, by id
    private let worker = PaletteWorker()
    private var pending: Task<Void, Never>?
    private var flight = MoreSearch.Flight()
    private var revision: MoreSearchUI.Revision?
    private var allSessions = false
    private var query = ""
    private var queryTerms: [String] = []
    private static let showAll = "sessions/__show-all"

    init(host: UIViewController, menu: UICollectionView, sections: @escaping () -> [MoreSection]) {
        self.host = host
        self.sections = sections
        super.init()
        if MoreLauncher.phone { self.menu = menu }
        let capsule = PageBarCapsule.search(on: host, page: "more", placeholder: MoreSearch.fieldPlaceholder, updater: self)
        capsule.searchItem?.accessibilityLabel = MoreSearch.placeholder
        capsule.searchController?.searchBar.searchTextField.accessibilityLabel = MoreSearch.placeholder
        capsule.searchController?.searchBar.autocapitalizationType = .none
        capsule.searchController?.searchBar.autocorrectionType = .no
        capsule.searchController?.searchBar.returnKeyType = .go
        self.capsule = capsule
        host.navigationItem.rightBarButtonItems = [capsule.searchItem].compactMap { $0 } + (host.navigationItem.rightBarButtonItems ?? [])
        build(in: host.view)
    }

    /// The page shows again: a typed query unfolds the field with its results.
    func restore() { capsule?.restoreIfTyped() }

    func openSearch() { capsule?.openSearch() }

    func refreshIfNeeded() {
        guard MoreLauncher.phone, !query.isEmpty else { return }
        refresh()
    }

    static func emphasized(_ words: String, terms: [String], font: UIFont, weight: UIFont.Weight) -> NSAttributedString {
        let result = NSMutableAttributedString(string: words, attributes: [.font: font])
        let ns = words as NSString
        let emphasis = font.pagesWeight(weight)
        for term in terms {
            var start = 0
            while start < ns.length {
                let range = ns.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                     range: NSRange(location: start, length: ns.length - start))
                guard range.location != NSNotFound, range.length > 0 else { break }
                result.addAttribute(.font, value: emphasis, range: range)
                start = NSMaxRange(range)
            }
        }
        return result
    }

    // MARK: The results list

    private func build(in view: UIView) {
        var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        config.headerMode = .supplementary
        config.backgroundColor = HQPalette.groupedPage
        // [mac] Each group keeps the scroller's lane (`ScrollBarLane.keep`).
        let layout = UICollectionViewCompositionalLayout { _, environment in
            ScrollBarLane.keep(NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment))
        }
        list = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        list.translatesAutoresizingMaskIntoConstraints = false
        list.backgroundColor = HQPalette.groupedPage
        list.delegate = self
        list.keyboardDismissMode = .onDrag
        list.accessibilityIdentifier = "more.results"
        list.isHidden = true
        view.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: view.topAnchor), list.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: view.trailingAnchor), list.bottomAnchor.constraint(equalTo: view.bottomAnchor)])
        let cell = UICollectionView.CellRegistration<UICollectionViewListCell, String> { [weak self] cell, _, id in
            guard let self else { return }
            if id == Self.showAll {
                var content = UIListContentConfiguration.cell().hqScaled()
                content.text = self.groups.first { $0.kind == .sessions }?.showAll
                content.textProperties.color = HQPalette.tint
                content.textProperties.font = HQFont.preferred(.body)
                cell.contentConfiguration = content
                cell.accessories = []
                cell.accessibilityIdentifier = "more.results.show-all"
                return
            }
            guard let (kind, item) = self.item(id) else { return }
            let isAX = cell.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            // Go To mixes placed tabs (detail "Tab"/"Sidebar") with More pages (empty detail): use valueCell so every
            // Go To row shares one crisp 1-line height matching MoreViewController, stacking only at accessibility sizes.
            let oneLineValue = kind == .goTo && !isAX
            var content = oneLineValue
                ? UIListContentConfiguration.valueCell().hqScaled()
                : UIListContentConfiguration.subtitleCell().hqScaled()
            content.attributedText = Self.emphasized(item.title, terms: self.queryTerms, font: HQFont.preferred(.body), weight: .medium)
            content.textProperties.color = HQPalette.label
            content.textProperties.numberOfLines = isAX ? 0 : 1
            if !item.detail.isEmpty {
                let detailFont = oneLineValue ? HQFont.preferred(.body) : HQFont.preferred(.footnote)
                content.secondaryAttributedText = Self.emphasized(item.detail, terms: self.queryTerms, font: detailFont, weight: .medium)
            }
            content.secondaryTextProperties.color = HQPalette.label2
            content.secondaryTextProperties.numberOfLines = isAX ? 0 : 1
            if !oneLineValue { content.textToSecondaryTextVerticalPadding = 2 }
            content.image = self.tile(kind, item)
            content.imageProperties.maximumSize = CGSize(width: dp(29), height: dp(29))
            if Theme.inkIcons == .plain, kind == .goTo || kind == .settings || kind == .actions {
                // [paper-icons] As More's own rows in an ink skin: the glyph alone in the theme's text.
                content.image = MoreViewController.glyph(self.row(kind, item), configuration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(18), weight: .regular))
                content.imageProperties.reservedLayoutSize = CGSize(width: dp(29), height: dp(29))
                content.imageProperties.tintColor = HQPalette.label
            }
            content.imageToTextPadding = dp(14)
            let pad = oneLineValue ? MoreMetrics.rowPad : dp(12)
            content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: pad, leading: content.directionalLayoutMargins.leading,
                                                                       bottom: pad, trailing: content.directionalLayoutMargins.trailing)
            cell.contentConfiguration = content
            cell.accessories = kind == .actions ? [] : [.hqDisclosure()]   // [mac] Stress test 2026-10-28 #51 (round 6): the quiet Mac chevron
            cell.accessibilityIdentifier = "more.result.\(kind.rawValue).\(item.id)"
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader) { [weak self] header, _, path in
            header.contentConfiguration = HQSectionHeaderStyle.content(   // [design-study step 2] the one section header
                self.flatMap { path.section < $0.groups.count ? $0.groups[path.section].kind.title : nil })
            header.accessibilityIdentifier = self.flatMap { path.section < $0.groups.count ? "more.results.\($0.groups[path.section].kind.rawValue)" : nil }
        }
        dataSource = UICollectionViewDiffableDataSource<String, String>(collectionView: list) { cv, path, id in
            cv.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        dataSource.supplementaryViewProvider = { cv, _, path in cv.dequeueConfiguredReusableSupplementary(using: header, for: path) }
    }

    private func item(_ id: String) -> (MoreSearch.Kind, MoreSearch.Item)? {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let kind = MoreSearch.Kind(rawValue: parts[0]),
              let item = groups.first(where: { $0.kind == kind })?.rows.first(where: { $0.id == parts[1] }) else { return nil }
        return (kind, item)
    }

    func tile(_ kind: MoreSearch.Kind, _ item: MoreSearch.Item) -> UIImage {
        MoreViewController.tile(row(kind, item))
    }

    /// The result as a More row: a page's own row, else its kind's tile and symbol.
    private func row(_ kind: MoreSearch.Kind, _ item: MoreSearch.Item) -> MoreRow {
        if kind == .goTo, let row = rows[item.id] { return row }
        let colour: UIColor
        let symbol: String
        switch kind {
        case .goTo: colour = .systemBlue; symbol = item.symbol ?? "arrow.right"
        case .bots: colour = .systemIndigo; symbol = "person.crop.circle"
        case .sessions: colour = .systemTeal; symbol = "bubble.left.and.bubble.right"
        case .settings: colour = .systemGray; symbol = "gearshape"
        case .actions: colour = .systemOrange; symbol = item.symbol ?? "bolt"
        case .commands: colour = .systemGray; symbol = item.symbol ?? "command"   // [one-table]
        }
        return MoreRow(id: item.id, title: item.title, symbol: symbol, image: nil, tile: colour, make: { nil })
    }

    #if targetEnvironment(macCatalyst)
    /// [mac] Mac polish #63 (Oct 31 Low 26): Open Quickly's picture for a result. A chat wears its bot's face and a bot
    /// its own, in both looks (every chat had one teal tile, every bot one indigo tile); in the Desktop Look a page, tab,
    /// setting or action is the look's outline glyph, as More and the sidebar draw them (`macGlyph`), not a bright
    /// tile. `glyph`: a template for the cell to tint.
    func quickPicture(_ kind: MoreSearch.Kind, _ item: MoreSearch.Item, side: CGFloat, traits: UITraitCollection) -> (image: UIImage?, glyph: Bool) {
        switch kind {
        case .bots, .sessions:
            // A chat's id is "profile|session"; a cross-gateway bot carries `item.profile` + `item.accountId`.
            let profile: String
            if kind == .bots {
                profile = item.profile ?? ScopedBotKey(wireKey: item.id)?.profile ?? item.id
            } else {
                profile = String(item.id.prefix { $0 != "|" })
            }
            let id = profile.isEmpty ? "default" : profile
            let accountId = item.accountId
            let head: JSONValue?
            if let accountId, let appModel = MorePages.context?.services as? AppModel,
               accountId != appModel.account?.id,
               let ctx = appModel.gatewayPool.context(for: accountId) {
                head = ctx.bots.first { $0.id == id }?.head
            } else {
                head = MorePages.context?.bots.first { $0.id == id }?.head
            }
            return (BotFaces.shared.faceImage(profile: id, raw: head, side: side, scale: traits.displayScale,
                                              dark: traits.userInterfaceStyle == .dark, shape: .appIcon,
                                              accountId: accountId), false)
        case .goTo, .settings, .actions, .commands:
            guard Theme.isDesktop else { return (tile(kind, item), false) }
            return (MoreViewController.macGlyph(row(kind, item)), true)
        }
    }
    #endif

    // MARK: Searching

    func updateSearchResults(for searchController: UISearchController) {
        capsule?.updateSearchState()
        returnKey(searchController.searchBar)
        let text = searchController.searchBar.text ?? ""
        if text != query { allSessions = false }
        query = text
        refresh()
    }

    /// Return opens the first result. The capsule is the search bar's delegate; the field's own action is free.
    private var wiredReturn = false
    private func returnKey(_ bar: UISearchBar) {
        guard !wiredReturn else { return }
        wiredReturn = true
        bar.searchTextField.addAction(UIAction { [weak self] _ in self?.openFirst() }, for: .primaryActionTriggered)
    }

    private func openFirst() {
        if flight.pending { flight.requestReturn(); return }
        guard let first = MoreSearch.first(groups) else { return }
        open(first.kind, first.item)
    }

    private func refresh() {
        pending?.cancel()
        pending = nil
        flight = MoreSearch.Flight()
        revision = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, MorePages.context != nil else {
            groups = []
            list.isHidden = true
            menu?.isHidden = false
            list.backgroundView = nil
            return
        }
        let id = flight.begin()
        pending = results(for: trimmed, allSessions: allSessions) { [weak self] groups, terms, revision in
            guard let self, let submit = self.flight.finish(id, accepted: revision != nil) else { return }
            self.pending = nil
            self.revision = revision
            self.groups = groups
            self.queryTerms = terms
            self.showResults(trimmed)
            if submit { self.openFirst() }
        }
    }

    private func showResults(_ trimmed: String) {
        var snapshot = NSDiffableDataSourceSnapshot<String, String>()
        for group in groups {
            snapshot.appendSections([group.kind.rawValue])
            snapshot.appendItems(group.rows.map { group.kind.rawValue + "/" + $0.id }, toSection: group.kind.rawValue)
            if group.showAll != nil { snapshot.appendItems([Self.showAll], toSection: group.kind.rawValue) }
        }
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        list.isHidden = false
        menu?.isHidden = true
        if groups.isEmpty {
            let miss = UIContentUnavailableView(configuration: PageStates.searchMiss(trimmed))
            miss.accessibilityIdentifier = "more.results.miss"
            list.backgroundView = miss
        } else {
            list.backgroundView = nil
        }
    }

    /// Capture values, not live services: a permission change can occur on the same account.
    struct Access: Equatable {
        let account: String
        let services, client: ObjectIdentifier
        let capabilities: GatewayCapabilities
        let readOnly, allGateways: Bool
        let tabs: [String]
    }

    struct Revision: Equatable {
        let access: Access
        let bots, pages, actions: [MoreSearch.Item]
        let settings: [SettingsSearchEntry]
        let sessions: [SessionSummary]
        let recent: Bool
    }

    static func tabID(_ tab: UIViewController) -> String {
        tab.tabBarItem.accessibilityIdentifier ?? "tab-\(ObjectIdentifier(tab))"
    }

    static var access: Access? {
        guard let context = MorePages.context else { return nil }
        return Access(account: context.account.id, services: ObjectIdentifier(context.services), client: ObjectIdentifier(context.client),
                      capabilities: context.client.capabilities, readOnly: context.readOnly,
                      allGateways: (context.services as? AppModel)?.isAllGatewaysActive == true,
                      tabs: (MainTabController.current?.placedTabs ?? []).map { tabID($0) })
    }

    private func snapshot(recent: Bool) -> Revision? {
        guard let context = MorePages.context else { return nil }
        guard let access = Self.access else { return nil }
        let bots: [MoreSearch.Item]
        if !recent, access.allGateways, let appModel = context.services as? AppModel {
            // [all-gateways] Include bots across every saved gateway (pinned + gateway groups), qualified by gateway title
            // and searchable by gateway name or host.
            let unified = appModel.unifiedRoster()
            var items: [MoreSearch.Item] = []
            func appendBot(_ scoped: ScopedBotItem, meta: GatewaySectionMeta?) {
                let bot = scoped.bot
                guard !bot.hidden else { return }
                let gwTitle = meta?.title ?? scoped.gatewayTitle
                let gwHost = meta?.hostAndPort ?? ""
                let base = bot.id == "default" || bot.id == bot.name ? "Bot" : "Bot · \(bot.id)"
                let detail = gwTitle.isEmpty ? base : "\(base) · \(gwTitle)"
                items.append(MoreSearch.Item(
                    id: scoped.key.wireKey,
                    title: bot.name,
                    detail: detail,
                    keywords: [bot.id, bot.role ?? "", gwTitle, gwHost],
                    accountId: scoped.accountId,
                    profile: bot.id
                ))
            }
            for scoped in unified.pinnedBots {
                appendBot(scoped, meta: unified.metaByAccountId[scoped.accountId])
            }
            for group in unified.gateways {
                for scoped in group.bots {
                    appendBot(scoped, meta: group.meta)
                }
            }
            bots = items
        } else {
            bots = context.botChoices.map { bot in
                MoreSearch.Item(id: bot.id, title: bot.name, detail: bot.id == "default" || bot.id == bot.name ? "Bot" : "Bot · \(bot.id)",
                                keywords: [bot.id, bot.role ?? ""])
            }
        }
        let allowed: (pages: [MoreSearch.Item], settings: [SettingsSearchEntry], actions: [MoreSearch.Item]) =
            recent ? ([], [], []) : authorizedRows(context)
        return Revision(access: access, bots: bots, pages: allowed.pages, actions: allowed.actions, settings: allowed.settings,
                        sessions: context.services.sessions, recent: recent)
    }

    func isCurrent(_ revision: Revision) -> Bool { snapshot(recent: revision.recent) == revision }

    func results(for trimmed: String, allSessions: Bool, commands: [MoreSearch.Item] = [],
                 completion: @escaping @MainActor ([MoreSearch.Group], [String], Revision?) -> Void) -> Task<Void, Never> {
        let source = snapshot(recent: trimmed.isEmpty)
        let query = MoreSearch.Query(trimmed)
        return Task { [weak self, worker] in
            guard let source, !Task.isCancelled else { completion([], [], nil); return }
            let result = await worker.search(query, account: source.access.account, pages: source.pages, bots: source.bots,
                                             sessions: source.sessions, settings: source.settings, actions: source.actions,
                                             commands: commands, expand: allSessions)
            guard !Task.isCancelled, self?.isCurrent(source) == true else { completion([], [], nil); return }
            completion(result, query.terms, source)
        }
    }

    // Recent chats need neither the settings schema nor the visible page/menu factories.
    private func authorizedRows(_ context: MorePages.Context) -> (pages: [MoreSearch.Item], settings: [SettingsSearchEntry], actions: [MoreSearch.Item]) {
        let isOpenClaw = context.account.isOpenClaw
        func pageKeywords(_ id: String) -> [String] {
            MorePages.keywords(for: id) + (isOpenClaw ? SettingsSearch.openClawMoreKeywords[id] ?? [] : [])
        }
        let shown = sections().flatMap { $0.rows() }.filter { $0.card == nil }
        rows = Dictionary(shown.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tabs = MainTabController.current?.placedTabs ?? []   // [mac-sidebar] every sidebar place
        // [macpass r4 tools] A place that is a More page (on the Mac every Tool is one) keeps that page's glyph and search
        // words: Open Quickly showed Status, Usage, Star Map… with a plain arrow, and "memory" did not find Star Map.
        let pageRows = Dictionary((MainTabController.current?.pages?.moreSections() ?? []).flatMap { $0.rows() }.map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
        var placedPageIDs: Set<String> = []
        var pages: [MoreSearch.Item] = tabs.compactMap { tab in
            guard let title = tab.tabBarItem.title, title != "More" else { return nil }
            let tag = tab.tabBarItem.accessibilityIdentifier ?? ""
            let pageID = tag.hasPrefix("tab-page-") ? String(tag.dropFirst("tab-page-".count)) : nil
            if let pageID { placedPageIDs.insert(pageID) }
            let symbol = Self.tabSymbols[title] ?? pageID.flatMap { pageRows[$0]?.symbol }.map(PagesTabs.outlineSymbol)
            let keywords = pageID.map { pageKeywords($0) + (MoreSearch.pageKeywords[$0] ?? []) } ?? []
            // On the Mac a place is a sidebar row, not a tab (Mac polish: no iPhone words on the Mac).
            return MoreSearch.Item(id: Self.tabID(tab), title: title, detail: DeviceWord.isMac ? "Sidebar" : "Tab",
                                   keywords: keywords, symbol: symbol, tabPageID: pageID)
        }
        // Audit 863 (08d-4): each page's own search words ("telegram" finds Messaging, "memory" Star Map).
        pages += shown.filter { !placedPageIDs.contains($0.id) }.map {
            MoreSearch.Item(id: $0.id, title: $0.title, keywords: pageKeywords($0.id))
        }
        let hasKanban = Self.kanbanTab() != nil
        let facts = MoreSearch.ActionFacts(writable: !context.readOnly, kanban: !isOpenClaw && hasKanban,
                                           // [macpass r4 tools] On the Mac Status & Maintenance is a sidebar Tool, not a
                                           // More row: Restart Gateway and Update Hermes went missing from Open Quickly.
                                           commandCenter: rows["command-center"] != nil || placedPageIDs.contains("command-center"),
                                           version: (context.services as? SettingsServices)?.gatewayVersion,
                                           openClaw: isOpenClaw)
        return (pages, Self.settingsEntries(for: context), MoreSearch.actions(facts))
    }

    /// Resolve again on selection in case a feature or gateway changed while the results were up.
    /// File actions are only offered within Settings itself.
    static func settingsEntries(for context: MorePages.Context) -> [SettingsSearchEntry] {
        let kanban = !context.account.isOpenClaw && TabOrderPage.kanbanChoice(context.services.account) != nil
        return SettingsRootModel.searchEntries(services: context.services, kanbanTabShown: kanban).filter {
            if case .action = $0.target { return false }
            return true
        }
    }

    private static let tabSymbols = ["Bots": "person.2", "Sessions": "bubble.left.and.bubble.right", "Jobs": "calendar.badge.clock",
                                     "Kanban": "rectangle.split.3x1", "Artifacts": "photo.on.rectangle"]

    private static func kanbanTab() -> (index: Int, page: KanbanViewController)? {
        for (index, tab) in (MainTabController.current?.placedTabs ?? []).enumerated() {
            if let page = (tab as? UINavigationController)?.viewControllers.first as? KanbanViewController { return (index, page) }
        }
        return nil
    }

    // MARK: Opening

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard pending == nil, let id = dataSource.itemIdentifier(for: indexPath) else { return }
        if id == Self.showAll {
            allSessions = true
            refresh()
            return
        }
        guard let (kind, item) = item(id) else { return }
        open(kind, item)
    }

    private func open(_ kind: MoreSearch.Kind, _ item: MoreSearch.Item) {
        guard let revision else { refresh(); return }
        open(kind, item, revision: revision)
    }

    func open(_ kind: MoreSearch.Kind, _ item: MoreSearch.Item, revision: Revision) {
        guard isCurrent(revision) else { refresh(); return }
        guard let host, let navigation = host.navigationController, let context = MorePages.context,
              navigation.topViewController === host, navigation.transitionCoordinator == nil else { return }
        capsule?.searchController?.searchBar.resignFirstResponder()
        switch kind {
        case .goTo:
            if let root = MainTabController.current, let tab = root.placedTabs.first(where: { Self.tabID($0) == item.id }) {
                root.show(tab)
            } else if let page = rows[item.id]?.make() {
                navigation.pushViewController(page, animated: true)
            }
        case .bots:
            let profile = item.profile ?? ScopedBotKey(wireKey: item.id)?.profile ?? item.id
            if let accountId = item.accountId, let appModel = context.services as? AppModel, accountId != appModel.account?.id {
                appModel.focusGatewayForUnifiedOpen(accountId: accountId, from: host) {
                    guard let root = MainTabController.current else { return }
                    root.select(.bots)
                    root.botsViewController.open(profile)
                }
                return
            }
            guard let bot = context.bots.first(where: { $0.id == profile }) else { return }
            Haptics.play(.soft)
            let chat = context.makeChat(context.services.chat(for: bot))
            chat.hidesBottomBarWhenPushed = true
            chat.navigationItem.largeTitleDisplayMode = .never
            ChatViewController.push(chat, on: navigation) {}
        case .sessions:
            guard let session = context.services.sessions.first(where: { $0.profile + "|" + $0.id == item.id }) else { return }
            MorePages.openChat(session, on: navigation)
        case .settings:
            guard let entry = revision.settings.first(where: { $0.id == item.id }) else { return }
            openSettings(on: navigation, services: context.services, target: entry.target)
        case .actions:
            run(item.id, context: context, navigation: navigation)
        case .commands:
            break   // [one-table] Open Quickly's own (`MacOpenQuickly.runCommand`); More's search lists none
        }
    }

    private func selectTab(_ index: Int) {
        guard let root = MainTabController.current, root.placedTabs.indices.contains(index) else { return }
        root.show(root.placedTabs[index])
    }

    /// Settings' root goes on More's stack first, so Back from the setting reads "Settings" as it does from More.
    private func openSettings(on navigation: UINavigationController, services: any AppServices, target: SettingsSearchEntry.Target) {
        let root = SettingsRootController(services: services)
        root.router.navigation = navigation
        let before = navigation.viewControllers.count
        navigation.setViewControllers(navigation.viewControllers + [root], animated: false)
        root.open(target: target)
        if navigation.viewControllers.count == before + 1 {
            // The setting lives on Settings' own first page: nothing more to push.
            root.loadViewIfNeeded()
        }
    }

    private func run(_ action: String, context: MorePages.Context, navigation: UINavigationController) {
        guard let host else { return }
        switch action {
        case "new-chat":
            // [customtabs] With Sessions hidden the new chat opens on Bots (its push goes there).
            guard let root = MainTabController.current, let organizer = root.sessionsViewController.organizer,
                  let stack = root.listStack(.sessions) else { return }
            root.show(stack)
            stack.popToRootViewController(animated: false)
            organizer.newChat(profile: context.botChoices.first?.id ?? "default")
        case "new-bot":
            NewBotFlow.present(from: host, services: context.services)
        case "new-task":
            guard let kanban = Self.kanbanTab() else { return }
            selectTab(kanban.index)
            kanban.page.navigationController?.popToRootViewController(animated: false)
            DispatchQueue.main.async {
                guard let live = MorePages.context, live.services === context.services, !live.readOnly,
                      Self.kanbanTab()?.page === kanban.page else { return }
                kanban.page.newTask()
            }
        case "restart-gateway", "update-hermes":
            // A promoted Status & Maintenance page lives on its own stack and has no More row.
            if let root = MainTabController.current, let tab = root.placedTabs.first(where: {
                $0.tabBarItem.accessibilityIdentifier == "tab-page-command-center"
            }) {
                root.show(tab)
                (tab as? UINavigationController)?.popToRootViewController(animated: false)
            } else if let page = rows["command-center"]?.make() {
                navigation.pushViewController(page, animated: true)
            }
        case "perf-logs":
            openSettings(on: navigation, services: context.services, target: .root("about:perf-log"))
        default:
            break
        }
    }
}

/// One cache per palette, scoped to the current gateway. Only immutable, permission-filtered
/// values cross the actor boundary. Never carry an old row forward just because its ID matches.
private actor PaletteWorker {
    private struct Cached {
        let title: String
        let date: Date?
        let bot: String
        let item: MoreSearch.Item
    }
    private struct Source: Equatable {
        let pages, bots, actions: [MoreSearch.Item]
        let sessions: [SessionSummary]
    }
    private var source: Source?
    private var indexedSettings: (entries: [SettingsSearchEntry], index: MoreSearch.SettingsIndex)?
    private var previous: MoreSearch.Catalog?
    private var cache: [String: Cached] = [:]
    private var accountID: String?
    private var today: Date?
    private let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    func search(_ query: MoreSearch.Query, account: String, pages: [MoreSearch.Item], bots: [MoreSearch.Item],
                sessions: [SessionSummary], settings: [SettingsSearchEntry], actions: [MoreSearch.Item], commands: [MoreSearch.Item],
                expand: Bool) -> [MoreSearch.Group] {
        let now = Calendar.current.startOfDay(for: Date())
        if accountID != account || today != now {
            cache = [:]
            previous = nil
            source = nil
            indexedSettings = nil
            accountID = account
            today = now
        }
        let current = Source(pages: pages, bots: bots, actions: actions, sessions: sessions)
        let groups: [MoreSearch.Group]
        if query.name.isEmpty {
            let items = sessionItems(sessions, bots: bots)
            let latest = items.sorted { (cache[$0.id]?.date ?? .distantPast) > (cache[$1.id]?.date ?? .distantPast) }.prefix(8)
            groups = latest.isEmpty ? [] : [.init(kind: .sessions, rows: Array(latest), total: latest.count)]
            source = nil
        } else {
            // Array equality short-circuits for the same value buffer. No session mapping,
            // date formatting or index construction on an unchanged catalog.
            if source != current {
                let items = sessionItems(sessions, bots: bots)
                let catalog = MoreSearch.Catalog(pages: pages, bots: bots, sessions: items, actions: actions, previous: previous)
                guard !Task.isCancelled else { source = nil; return [] }
                previous = catalog
                source = current
            }
            if indexedSettings?.entries != settings { indexedSettings = (settings, MoreSearch.SettingsIndex(settings)) }
            guard let previous, let indexedSettings, !Task.isCancelled else { return [] }
            let matches = previous.results(query, settings: indexedSettings.index, allSessions: expand)
            groups = MoreSearch.addingCommands(commands, to: matches, query: query)
        }
        return withTimes(groups)
    }

    private func sessionItems(_ sessions: [SessionSummary], bots: [MoreSearch.Item]) -> [MoreSearch.Item] {
        // Sessions belong to the active account; other gateways can reuse its profile IDs.
        var names: [String: String] = [:]
        for bot in bots where bot.accountId == nil || bot.accountId == accountID {
            let profile = bot.profile ?? bot.id
            if names[profile] == nil { names[profile] = bot.title }
        }
        var next: [String: Cached] = [:], items: [MoreSearch.Item] = []
        for session in sessions {
            guard !Task.isCancelled else { return [] }
            guard session.title != RosterRules.botChatTitle, !session.title.hasPrefix("Group: ") else { continue }
            let id = session.profile + "|" + session.id
            guard next[id] == nil else { continue }
            let bot = session.profile.isEmpty ? "No One" : names[session.profile] ?? SessionsViewController.readableProfileName(session.profile)
            let row: Cached
            if let old = cache[id], old.title == session.title, old.date == session.lastActive,
               old.bot == bot, old.item.keywords.first == (session.preview ?? "") {
                row = old
            } else {
                let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = bot + (session.lastActive.map { " · " + day.string(from: $0) } ?? "")
                let item = MoreSearch.Item(id: id, title: title.isEmpty ? "Untitled Chat" : title,
                                           detail: detail, keywords: [session.preview ?? ""])
                row = Cached(title: session.title, date: session.lastActive, bot: bot, item: item)
            }
            next[id] = row
            items.append(row.item)
        }
        cache = next
        return items
    }

    private func withTimes(_ result: [MoreSearch.Group]) -> [MoreSearch.Group] {
        var groups = result
        // Add a clock only to overlapping subtitles, without walking the roster again.
        if let i = groups.firstIndex(where: { $0.kind == .sessions }) {
            let counts = Dictionary(grouping: groups[i].rows, by: \.detail)
            for j in groups[i].rows.indices {
                let item = groups[i].rows[j]
                if (counts[item.detail]?.count ?? 0) > 1, let date = cache[item.id]?.date {
                    groups[i].rows[j].detail += ", " + date.formatted(date: .omitted, time: .shortened)
                }
            }
        }
        return groups
    }
}
