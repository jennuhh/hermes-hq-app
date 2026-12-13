// The More tab's root (docs/spec/1x-pages.md §1.2). Rows and iPhone tiles share one snapshot and
// push their pages on More's own stack (the tab bar stays). Only rows that work are listed; other
// streams add theirs with `PagesTabs.registerMoreSection`.

import UIKit

final class MoreViewController: UIViewController, UICollectionViewDelegate {
    private let sections: () -> [MoreSection]
    private var current: [(section: MoreSection, rows: [MoreRow])] = []
    private var collectionView: UICollectionView!
    private var presentations: [MoreLauncher.Section] = []
    private var details: [String: String] = [:]
    private var layoutButton: UIBarButtonItem?
    private var dataSource: UICollectionViewDiffableDataSource<String, String>!
    private var searchUI: MoreSearchUI?
    private var notificationTokens: [NSObjectProtocol] = []

    isolated deinit {
        notificationTokens.forEach(NotificationCenter.default.removeObserver)
    }
    /// ⌘F on More, and ⌘K (Open Quickly) from anywhere: the bar's search opened with the caret in it.
    func openSearchFromKeyboard() { searchUI?.openSearch() }
    /// [mac] Open Quickly's finder and opener (`MacOpenQuickly`): More's own search, so a result opens as it does here.
    var quickSearch: MoreSearchUI? { searchUI }

    init(sections: @escaping () -> [MoreSection]) {
        self.sections = sections
        super.init(nibName: nil, bundle: nil)
        PageChrome.applyListHeader(to: self, title: "More")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// [soft-cards] Over the first group's rows on Soft Cards.
    private static let firstTop: CGFloat = MacIdiom.pt(22)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HQPalette.paneGroupedPage
        var config = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
        config.headerMode = .supplementary
        // [backdrop-cards] Clear: the page under it is the grouped colour (it follows the skin). The list's own colour
        // was put back on every layout pass, over the clear `PageBackdrop` sets, so App Background never showed on More.
        config.backgroundColor = .clear
        // [compact] iOS's own list, with the section gaps closer (as the SwiftUI pages' compact section spacing).
        let layout = UICollectionViewCompositionalLayout { [weak self] index, environment in
            if let self, self.presentations.indices.contains(index),
               let section = MoreLauncher.layout(self.presentations[index], width: environment.container.effectiveContentSize.width) {
                self.addLinksIfLast(to: section, index: index)
                return ScrollBarLane.keep(section)
            }
            // [soft-cards] Owner 2026-11-13: "Stuff is just not consistent." On Soft Cards the groups stood 22, 5 and 5 pt
            // apart: a group's name is set over its top inset, so a named group's card began right under the one
            // above, and an unnamed group kept an empty header's room. On cards every group is one `sectionSpacing`
            // under the last, a name stands straight over its rows, and a group with no name has no header at all.
            let onCards = BackdropCards.on(self)
            @MainActor func named(_ at: Int) -> Bool {
                guard let self, current.indices.contains(at) else { return false }
                return current[at].section.header != nil
            }
            var config = config
            if onCards, !named(index) { config.headerMode = .none }
            let section = NSCollectionLayoutSection.list(using: config, layoutEnvironment: environment)
            if onCards {
                let space = BackdropPlates.sectionSpacing
                // The first card starts where Bots' first does under the title.
                if named(index) { section.contentInsets.top = 0 } else { section.contentInsets.top = index > 0 ? space / 2 : Self.firstTop }
                section.contentInsets.bottom = named(index + 1) ? space : space / 2
            } else if !Theme.isDesktop {
                let gap = MoreMetrics.sectionGap
                section.contentInsets.top = min(section.contentInsets.top, gap / 2)
                section.contentInsets.bottom = min(section.contentInsets.bottom, gap / 2)
            }
            if MacIdiom.on {
                // [mac-idiom] The grouped cards' side margin as the iPad idiom drew it: 16 pt, 12.3 on the screen (exact,
                // as half a point more wrapped the gateway card's facts). The Mac idiom's own stood each card 4 pt in.
                section.contentInsetsReference = .none
                section.contentInsets.leading = environment.container.effectiveContentInsets.leading + 16 * MacIdiom.design
                section.contentInsets.trailing = environment.container.effectiveContentInsets.trailing + 16 * MacIdiom.design
            }
            // Owner 2026-11-09: the website and GitHub buttons under the last group.
            self?.addLinksIfLast(to: section, index: index)
            return ScrollBarLane.keep(section)
        }
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.delegate = self
        collectionView.accessibilityIdentifier = "more.list"
        collectionView.backgroundColor = HQPalette.paneGroupedPage   // [desktoplook] the page follows the skin
        view.addSubview(collectionView)
        ListBarAppearance.pinTitle(in: self, grouped: true, softEdgeAround: collectionView)   // owner 2026-11-01: every tab's top
        PageBackdrop.install(in: self, clearing: [collectionView])   // [backdrop] Theme › App Background
        BackdropPlates.attach(to: collectionView, loose: [MoreLinksFooter.kind], ink: { [weak self] in PageBackdrop.inkStyle(on: self) }) { [weak self] in   // [backdrop-cards]
            PageBackdrop.showsPicture(on: self)
        }
        #if targetEnvironment(macCatalyst)
        typealias RowCell = MacCardCell   // [mac] Stress test 2026-10-28 round 8: keeps the Desktop Look's card corners
        #else
        typealias RowCell = UICollectionViewListCell
        #endif
        let cell = UICollectionView.CellRegistration<RowCell, String> { [weak self] cell, _, id in
            guard let self, let row = self.row(id) else { return }
            cell.accessibilityCustomActions = self.pinActions(row)
            cell.accessibilityLabel = nil
            cell.accessibilityValue = nil
            // [desktoplook2] filled panes inside an outlined box, the press as the desktop's inset box
            if Theme.isDesktop {
                cell.configurationUpdateHandler = { cell, state in cell.backgroundConfiguration = DesktopLayout.rowBackground(state, filled: true) }
            } else if cell.configurationUpdateHandler != nil {
                cell.configurationUpdateHandler = nil
                cell.backgroundConfiguration = cell.defaultBackgroundConfiguration()
            }
            #if targetEnvironment(macCatalyst)
            // [mac] Stress test 2026-10-28 #54: the window's one source-list mark, a box inside the row in both looks.
            cell.configurationUpdateHandler = { cell, state in
                cell.backgroundConfiguration = MacSelection.groupedRow(cell, state)   // [mac] #54 (round 6): to the card's shape in both looks
            }
            #endif
            if let card = row.card {
                cell.contentConfiguration = card()
                cell.accessories = []
                cell.accessibilityIdentifier = "more-row-\(row.id)"
                return
            }
            let status = self.status(row)
            cell.contentConfiguration = Self.rowContent(row, status: status)
            // [mac] Stress test 2026-10-28 #51: More is a source list on the Mac, its rows have no › chevron.
            cell.accessories = DeviceWord.isMac ? [] : [.disclosureIndicator()]
            let badge = row.badge?().flatMap { $0.count > 0 ? $0 : nil }
            if let badge {   // [addon-reminder] the red count, before the chevron
                cell.accessories.insert(.customView(configuration: .init(customView: CountBadge.view(badge.count), placement: .trailing(),
                                                                         reservedLayoutWidth: .actual)), at: 0)
            }
            cell.accessibilityIdentifier = "more-row-\(row.id)"
            cell.accessibilityLabel = status.map { "\(row.title), \($0.spoken)" } ?? badge.map { "\(row.title), \($0.spoken)" }
            cell.accessibilityValue = status?.text
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader) { [weak self] header, _, path in
            header.contentConfiguration = Self.headerContent(self.flatMap { path.section < $0.current.count ? $0.current[path.section].section.header : nil })
        }
        let tool = UICollectionView.CellRegistration<MoreToolCell, String> { [weak self] cell, path, id in
            guard let self, let row = self.row(id), self.presentations.indices.contains(path.section) else { return }
            let wide = self.presentations[path.section].wideRow(path.item)
            cell.configure(row, wide: wide, status: self.status(row), menu: MorePinning.menu(for: row, in: self))
            cell.accessibilityCustomActions = self.pinActions(row)
        }
        let account = UICollectionView.CellRegistration<MoreAccountCell, String> { [weak self] cell, _, id in
            guard let self, let row = self.row(id), let services = (self.tabBarController as? MainTabController)?.services else { return }
            cell.configure(row, services: services)
            cell.accessibilityCustomActions = self.pinActions(row)
        }
        let toolsHeader = UICollectionView.SupplementaryRegistration<MoreToolsHeader>(elementKind: MoreToolsHeader.kind) {
            [weak self] header, _, path in
            guard let self, self.current.indices.contains(path.section) else { return }
            let group = self.current[path.section]
            let pinHint = group.section.id == "workspace" && InAppTips.isOn &&
                group.rows.contains { MorePinning.canPin($0, in: self) }
            header.configure(group.section.header, pinHint: pinHint)
        }
        dataSource = UICollectionViewDiffableDataSource<String, String>(collectionView: collectionView) { [weak self] cv, path, id in
            if let self, self.presentations.indices.contains(path.section) {
                switch self.presentations[path.section] {
                case .tools: return cv.dequeueConfiguredReusableCell(using: tool, for: path, item: id)
                case .account: return cv.dequeueConfiguredReusableCell(using: account, for: path, item: id)
                case .list: break
                }
            }
            return cv.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        let links = UICollectionView.SupplementaryRegistration<MoreLinksFooter>(elementKind: MoreLinksFooter.kind) { footer, _, _ in
            footer.update()
        }
        dataSource.supplementaryViewProvider = { cv, kind, path in
            if kind == MoreToolsHeader.kind { return cv.dequeueConfiguredReusableSupplementary(using: toolsHeader, for: path) }
            return kind == MoreLinksFooter.kind ? cv.dequeueConfiguredReusableSupplementary(using: links, for: path)
                : cv.dequeueConfiguredReusableSupplementary(using: header, for: path)
        }
        installObservers()
    }

    private func addLinksIfLast(to section: NSCollectionLayoutSection, index: Int) {
        guard index == current.count - 1 else { return }
        let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(60))
        section.boundarySupplementaryItems.append(NSCollectionLayoutBoundarySupplementaryItem(
            layoutSize: size, elementKind: MoreLinksFooter.kind, alignment: .bottom))
    }

    private func status(_ row: MoreRow) -> MoreRowStatus? {
        if let status = row.status?() { return status }
        guard row.badge == nil, let text = details[row.id] else { return nil }
        return MoreRowStatus(text: text, isIssue: false, spoken: text)
    }

    private func pinActions(_ row: MoreRow) -> [UIAccessibilityCustomAction]? {
        guard MorePinning.canPin(row, in: self) else { return nil }
        return [UIAccessibilityCustomAction(name: "Pin to Tab Bar") { [weak self] _ in
            guard let self else { return false }
            MorePinning.pin(row, in: self)
            return true
        }]
    }

    /// A group's name as More draws it.
    static func headerContent(_ text: String?) -> UIContentConfiguration {
        HQSectionHeaderStyle.content(text)   // [design-study step 2] the one section header
    }

    /// A row's tile (or glyph), title and status as More draws them in the current skin.
    static func rowContent(_ row: MoreRow, status: MoreRowStatus?) -> UIListContentConfiguration {
        // [capabilities] a row with a status is a value cell: the value sits before the chevron, red for an issue,
        // and wraps under the title at accessibility sizes (the system's own stacked layout).
        var content = status == nil ? UIListContentConfiguration.cell().hqScaled() : UIListContentConfiguration.valueCell().hqScaled()
        let isAX = UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
        content.text = row.title
        content.textProperties.numberOfLines = isAX ? 0 : 1
        // [ui-sizing 2026-11-09] × UI Scale on the iPhone too, as the Mac's: the rows grew and the tiles stayed 29 pt.
        let side = HQFont.scaled(29)
        content.image = Self.tile(row, side: side)
        content.imageProperties.maximumSize = CGSize(width: side, height: side)
        content.imageToTextPadding = dp(14)
        content.directionalLayoutMargins.top = MoreMetrics.rowPad      // [compact] as tall as a Settings row
        content.directionalLayoutMargins.bottom = MoreMetrics.rowPad
        if Theme.inkIcons == .plain {   // [paper-icons] the glyph alone in the theme's text, in the tile's column
            content.image = Self.glyph(row, configuration: UIImage.SymbolConfiguration(pointSize: 18 * side / 29, weight: .regular))
            content.imageProperties.reservedLayoutSize = CGSize(width: side, height: side)
            content.imageProperties.tintColor = HQPalette.label
        }
        if Theme.isDesktop {   // [desktoplook2] the desktop's small monochrome glyph, no coloured tile (css:157-162)
            content.image = Self.glyph(row)
            content.imageProperties.maximumSize = CGSize(width: dp(20), height: dp(20))
            content.imageProperties.reservedLayoutSize = CGSize(width: dp(20), height: dp(20))
            content.imageProperties.tintColor = HQPalette.label2
            content.imageToTextPadding = dp(12)
            content.textProperties.font = HQFont.preferred(.callout)
        }
        if DeviceWord.isMac {
            // [mac] Stress test 2026-10-28 #58: one glyph size and weight (`MacIcon.row`, the row text's size) in a
            // fixed column, so Changes and Spawn Tree aren't shrunk thin and Kanban and Bot Profiles aren't bigger;
            // the iOS look's tiles grow with the text as the rows do (except Paper & Ink `.plain`, which keeps its glyph).
            let column = Theme.isDesktop ? MacIcon.rowColumn : HQFont.scaled(29)
            if Theme.isDesktop { content.image = Self.macGlyph(row) }
            else if Theme.inkIcons != .plain { content.image = Self.tile(row, side: column) }
            content.imageProperties.maximumSize = CGSize(width: column, height: column)
            content.imageProperties.reservedLayoutSize = CGSize(width: column, height: column)
        }
        if let status {
            content.secondaryText = status.text
            content.secondaryTextProperties.color = status.isIssue ? .systemRed : HQPalette.label2
            content.secondaryTextProperties.numberOfLines = isAX ? 0 : 1
            // [mac-audit] Owner 2026-11-02 (#21): the value at the row's own size; in the Desktop Look the rows are
            // callout and "Update Hermes" stood larger than the name beside it.
            if Theme.isDesktop { content.secondaryTextProperties.font = content.textProperties.font }
        }
        if row.dimmed {
            // [mac-audit] Owner 2026-11-02 (#21): a page this Hermes doesn't have reads as greyed out, its
            // "Update Hermes" as quiet as its title; the row still opens the page, which says why.
            content.textProperties.color = Self.dimmedInk
            content.secondaryTextProperties.color = Self.dimmedInk
            content.imageProperties.tintColor = HQPalette.label3   // the glyph (and the faded tile) say it's unavailable
            if let image = content.image, image.renderingMode != .alwaysTemplate, !image.isSymbolImage {
                let alpha: CGFloat = Theme.isDesktop ? 0.4 : 0.55
                content.image = UIGraphicsImageRenderer(size: image.size).image { _ in
                    image.draw(at: .zero, blendMode: .normal, alpha: alpha)
                }
            }
        }
        return content
    }

    /// The rest of `viewDidLoad`: what reloads the list, the search, and [mac] the bar's hairline.
    private func installObservers() {
        // [capabilities] issue counts change while More is on screen: reconfigure in place (no scroll jump).
        notificationTokens.append(NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {                       // [desktoplook2] rows, glyphs and the outline follow the look
                guard let self else { return }
                self.reload()
                DesktopListOutliner.attach(to: self.collectionView)
                #if targetEnvironment(macCatalyst)
                self.updateEdgeLine()   // [mac] Stress test 2026-10-28 round 6
                #endif
            }
        })
        notificationTokens.append(NotificationCenter.default.addObserver(forName: ServerIssues.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        notificationTokens.append(NotificationCenter.default.addObserver(forName: AddOnReminder.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }   // [addon-reminder] Settings' badge
        })
        searchUI = MoreSearchUI(host: self, menu: collectionView, sections: sections)   // [morepages] §18
        #if !targetEnvironment(macCatalyst)
        // Open the same editor as Settings › Appearance › Tabs, with Back leading directly to More.
        let editTabs = UIBarButtonItem(title: "Edit Tabs", primaryAction: UIAction { [weak self] _ in
            guard let self, let services = (self.tabBarController as? MainTabController)?.services ?? MorePages.context?.services else { return }
            SettingsNavigator.openRoot("tab-order", router: SettingsRouter(services: services, navigation: self.navigationController))
        })
        editTabs.accessibilityIdentifier = "more.edit-tabs"
        if MoreLauncher.phone {
            let picker = UIBarButtonItem(image: nil, primaryAction: UIAction { [weak self] _ in
                UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: MoreLauncher.listKey), forKey: MoreLauncher.listKey)
                Haptics.play(.selection)
                self?.reload()
            })
            picker.accessibilityIdentifier = "more.layout"
            layoutButton = picker
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (host: MoreViewController, _) in
                host.reload()
            }
            for name in MoreTileDetails.changeNotifications + [Backdrop.didChange, TabOrder.didChange] {
                notificationTokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    // Let the tab controller finish rebuilding before reading the displayed tabs for search.
                    DispatchQueue.main.async {
                        guard let self, self.viewIfLoaded?.window != nil else { return }
                        self.reload()
                    }
                })
            }
        }
        // UIKit places the first item at the trailing edge. Keep the magnifier in its usual spot.
        navigationItem.rightBarButtonItems = (navigationItem.rightBarButtonItems ?? []) + [layoutButton, editTabs].compactMap { $0 }
        #endif
        reload()
        #if targetEnvironment(macCatalyst)
        // [mac] Stress test 2026-10-28 round 6: in the iOS look the list's bar is opaque with no hairline in any state
        // (#57), so at laptop width the gateway card slid under it and looked cut off. A hairline shows under the bar
        // while rows are under it; the Desktop Look's frost bar shows them through and keeps none.
        edgeLine.backgroundColor = HQPalette.separator
        edgeLine.isUserInteractionEnabled = false
        edgeLine.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(edgeLine)
        NSLayoutConstraint.activate([
            edgeLine.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            edgeLine.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            edgeLine.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            edgeLine.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale)),
        ])
        updateEdgeLine()
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// [mac] Stress test 2026-10-28 round 6: the iOS look's scroll-edge hairline under More's bar (see viewDidLoad).
    private let edgeLine = UIView()

    private func updateEdgeLine() {
        guard collectionView != nil else { return }
        let under = collectionView.contentOffset.y + collectionView.adjustedContentInset.top > 0.5
        edgeLine.isHidden = Theme.isDesktop || !under
        edgeLine.backgroundColor = HQPalette.separator
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { updateEdgeLine() }
    #endif

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        searchUI?.restore()   // [morepages] a typed query comes back with its results
        reload()
        DesktopListOutliner.attach(to: collectionView)      // [desktoplook2] only while the look is on
        #if targetEnvironment(macCatalyst)
        MacCardRounder.attach(to: collectionView)           // [mac-ui-issues] the iOS look's cards as Mac group boxes
        #endif
        if !paneKeepsSelection, let selected = collectionView.indexPathsForSelectedItems?.first {
            transitionCoordinator?.animate(alongsideTransition: { _ in self.collectionView.deselectItem(at: selected, animated: true) })
            if transitionCoordinator == nil { collectionView.deselectItem(at: selected, animated: animated) }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        installBarItemTips()   // [Mac UI check 2026-11-13] the bar's icon buttons name themselves under the pointer
        #if DEBUG
        guard UserDefaults.standard.bool(forKey: "HQDebugScrollMoreEnd") else { return }
        for delay in [1.0, 1.5, 2.0] {   // again once the footer has sized itself
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let cv = self?.collectionView else { return }
                cv.layoutIfNeeded()
                let bottom = cv.contentSize.height - cv.bounds.height + cv.adjustedContentInset.bottom
                cv.setContentOffset(CGPoint(x: 0, y: max(-cv.adjustedContentInset.top, bottom)), animated: false)
            }
        }
        #endif
    }

    func reload() {
        guard isViewLoaded else { return }
        current = sections().map { ($0, $0.rows()) }.filter { !$0.rows.isEmpty }
        #if targetEnvironment(macCatalyst)
        // [mac-ui-issues] Owner 2026-11-09 ("really refine the app"): no Settings row on the Mac. It only opened the
        // Settings window, which the sidebar's gear, the app menu and ⌘, already do; the gear carries the row's red dot
        // (`MacSidebar.showSettingsDot`). Search and ⌘K still find Settings: they read the sections, not this list.
        current = current.map { ($0.section, $0.rows.filter { $0.id != PagesTabs.settingsRowID }) }.filter { !$0.rows.isEmpty }
        #endif
        let main = tabBarController as? MainTabController
        let phone = MoreLauncher.phone
        details = phone ? MoreTileDetails.snapshot(pages: main?.pages) : [:]
        let canUseTiles = phone && !Theme.isDesktop && !BackdropCards.on(self) &&
            !traitCollection.preferredContentSizeCategory.isAccessibilityCategory && MoreLauncher.titleFont.pointSize <= 20
        let grid = canUseTiles && !UserDefaults.standard.bool(forKey: MoreLauncher.listKey)
        layoutButton?.isHidden = !canUseTiles
        layoutButton?.image = UIImage(systemName: grid ? "list.bullet" : "square.grid.2x2")
        layoutButton?.accessibilityLabel = grid ? "Show List" : "Show Grid"
        let compactAccount = canUseTiles && main != nil && MoreLauncher.titleFont.pointSize <= 18 && view.bounds.width >= 370
        let next = current.map { MoreLauncher.presentation(id: $0.section.id, rows: $0.rows, grid: grid, compactAccount: compactAccount) }
        let layoutChanged = phone && next != presentations
        presentations = next
        var snapshot = NSDiffableDataSourceSnapshot<String, String>()
        for (section, rows) in current {
            snapshot.appendSections([section.id])
            snapshot.appendItems(rows.map { section.id + "/" + $0.id }, toSection: section.id)
        }
        if layoutChanged {
            // Reconfigure cannot change a cell's class. A size change or a newly pinned tool can
            // also change which item spans the last line, even when its identifier stays the same.
            dataSource.applySnapshotUsingReloadData(snapshot)
            collectionView.collectionViewLayout.invalidateLayout()
        } else {
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        searchUI?.refreshIfNeeded()
        if paneKeepsSelection { markOnShow(onShow, keepsSelection: true) }   // [m9/ipad]
    }

    private func row(_ id: String) -> MoreRow? {
        let parts = id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return current.first { $0.section.id == parts[0] }?.rows.first { $0.id == parts[1] }
    }

    /// [Mac UI check 2026-11-13] A page this Hermes doesn't have: its name and "Update Hermes" in the secondary label,
    /// grey beside the other rows' full ink but comfortably readable (about 6:1 on the light card; the third label was
    /// about 2.2:1 there, and the label at 55 % still only about 3.7:1). Its faded tile or glyph says it's unavailable.
    static var dimmedInk: UIColor { HQPalette.label2 }

    /// A 29 pt rounded square in the row's colour with its white glyph.
    static func tile(_ row: MoreRow, side: CGFloat = 29) -> UIImage {
        let glyphSide = 19 * side / 29
        // [paper-icons] A skin with ink icons: its own tile and its text for the glyph, for the current appearance.
        let ink = Theme.inkIcons != nil
        let traits = UITraitCollection.current
        let fill = ink ? HQPalette.iconTile.resolvedColor(with: traits) : row.tile
        let glyphColour = ink ? HQPalette.label.resolvedColor(with: traits) : UIColor.white
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            fill.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: 7 * side / 29).fill()
            let glyph = row.image ?? row.symbol.flatMap {
                UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15 * side / 29, weight: .semibold))
            }
            guard let glyph else { return }
            let tinted = glyph.withTintColor(glyphColour, renderingMode: .alwaysOriginal)
            let fit = min(glyphSide / max(tinted.size.width, 1), glyphSide / max(tinted.size.height, 1), 1)
            let size = CGSize(width: tinted.size.width * fit, height: tinted.size.height * fit)
            tinted.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
    }

    /// [mac] Stress test 2026-10-28 #58 (round 2): at one size and weight, Changes' branch and Spawn Tree's dotted nodes
    /// are hairline drawings next to the other glyphs' solid shapes. Those two are drawn heavier (Spawn Tree with its
    /// nodes filled) so the column reads as one weight.
    /// [mac] Stress test 2026-10-28 round 6: every glyph an outline. Bot Profiles' person.crop.circle (a solid figure in
    /// a ring), Spawn Tree's filled nodes and Star Map's solid sparkles read as filled beside the others; they take
    /// outline symbols (person, the open nodes drawn heavier, star).
    static func macGlyph(_ row: MoreRow) -> UIImage? {
        func outline(_ name: String, weight: UIImage.SymbolWeight? = nil) -> UIImage? {
            let config = weight.map { MacIcon.row.applying(UIImage.SymbolConfiguration(weight: $0)) } ?? MacIcon.row
            return UIImage(systemName: name, withConfiguration: config)?.withRenderingMode(.alwaysTemplate)
                ?? glyph(row, configuration: MacIcon.row)
        }
        // [mac] Stress test 2026-10-28 round 7: Kanban's drawn board is a 28 pt picture with a 1.9/24 stroke, scaled into
        // the column: about 0.115 of the text size against an SF outline's ~0.075, so it read heavier than its
        // neighbours in the Desktop Look. Drawn at the column's size with the symbols' stroke.
        if row.id == "kanban" { return kanbanGlyph() }
        switch row.symbol {
        case "person.crop.circle":
            return outline("person")
        case "sparkles":
            return outline("star")
        case "point.3.connected.trianglepath.dotted":
            return outline("point.3.connected.trianglepath.dotted", weight: .semibold)
        case "arrow.triangle.branch":
            return glyph(row, configuration: MacIcon.row.applying(UIImage.SymbolConfiguration(weight: .semibold)))
        default:
            return glyph(row, configuration: MacIcon.row)
        }
    }

    /// [mac] Round 7: lucide `square-kanban` at the size it drew at, stroked as an SF outline at the row's size is.
    private static func kanbanGlyph() -> UIImage {
        let side = min(28, MacIcon.rowColumn)   // the size it drew at before, only the stroke changes
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            let ctx = context.cgContext
            let unit = side / 24
            ctx.scaleBy(x: unit, y: unit)
            ctx.addPath(CGPath(roundedRect: CGRect(x: 3, y: 3, width: 18, height: 18), cornerWidth: 2, cornerHeight: 2, transform: nil))
            for d in ["M8 7v7", "M12 7v4", "M16 7v9"] { ctx.addPath(SVGPathData.path(d)) }
            ctx.setLineWidth(MacIcon.rowSize * 0.075 / unit)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.strokePath()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    /// [desktoplook2] The row's glyph alone, as a template the cell tints. A symbol filled for its white-on-tile look
    /// takes its outline form when there is one, so every glyph has the sidebar's one weight (UX study #197).
    static func glyph(_ row: MoreRow, configuration: UIImage.SymbolConfiguration? = nil) -> UIImage? {
        // [more-bots] The Bots tab's drawn head is solid for the system bar and the tile: here its outline, as its own bars draw it.
        if let image = row.image { return (TabIcons.redrawn(image, pointSize: 15) ?? image).withRenderingMode(.alwaysTemplate) }
        let config = configuration ?? UIImage.SymbolConfiguration(pointSize: MacIdiom.half(15), weight: .regular)
        return row.symbol.flatMap { symbol in
            if symbol.hasSuffix(".fill"), let outline = UIImage(systemName: String(symbol.dropLast(".fill".count)), withConfiguration: config) {
                return outline
            }
            return UIImage(systemName: symbol, withConfiguration: config)
        }
    }

    /// Opens a row by its id (launch hooks, tests). Returns the page it opened (nil: no such row yet).
    @discardableResult func open(rowId: String) -> UIViewController? {
        guard let section = current.first(where: { $0.rows.contains { $0.id == rowId } }),
              let page = section.rows.first(where: { $0.id == rowId })?.make() else { return nil }
        opened = (section.section.id + "/" + rowId, Weak(page: page))
        navigationController?.pushViewController(page, animated: true)
        return page
    }

    #if targetEnvironment(macCatalyst)
    /// [mac-sidebar] A row's Control-click: Add to Sidebar, for a page the Mac's sidebar can list (owner 2026-10-31).
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let id = dataSource.itemIdentifier(for: indexPaths[0]), let row = row(id), row.card == nil,
              let menu = SidebarEditing.moreRowMenu(rowID: row.id) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }

    #else
    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let id = dataSource.itemIdentifier(for: indexPaths[0]), let row = row(id),
              let menu = MorePinning.menu(for: row, in: self) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
    #endif

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let id = dataSource.itemIdentifier(for: indexPath), let row = row(id), let page = row.make() else {
            collectionView.deselectItem(at: indexPath, animated: true)
            return
        }
        opened = (id, Weak(page: page))
        navigationController?.pushViewController(page, animated: true)
    }

    // MARK: [m9/ipad] Two panes (App/Root/PaneRouter.swift)

    /// Two panes: the row of the page on show stays marked while the list shows, as on Bots and Sessions.
    private var paneKeepsSelection = false
    /// The page the right pane shows, when More opened it (kept so the mark comes back after the list reloads).
    private weak var onShow: UIViewController?
    /// The last page a row opened, with that row's item.
    private var opened: (item: String, page: Weak)?
    private struct Weak { weak var page: UIViewController? }
    /// [goals step 4] The page a row opened, while it is still on screen. With two panes (an iPad) More stays the left
    /// pane's top and its page shows in the right one, so an alert's open path finds Tasks here (`TasksHub.showPage`).
    var openedPageOnScreen: UIViewController? {
        guard let page = opened?.page.page, page.viewIfLoaded?.window != nil else { return nil }
        return page
    }

    /// Marks the row whose page is `page` (the right pane's root); nil, or a page More did not open, clears it.
    func markOnShow(_ page: UIViewController?, keepsSelection: Bool) {
        paneKeepsSelection = keepsSelection
        onShow = keepsSelection ? page : nil
        guard isViewLoaded, dataSource != nil else { return }
        let item = opened.flatMap { opened in page != nil && opened.page.page === page ? opened.item : nil }
        let path = item.flatMap { dataSource.indexPath(for: $0) }
        for selected in collectionView.indexPathsForSelectedItems ?? [] where selected != path {
            collectionView.deselectItem(at: selected, animated: false)
        }
        if let path { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
        if DeviceWord.isMac, let path { revealOnMac(path) }
        if DeviceWord.isMac, path == nil { unrevealOnMac() }
    }

    /// [mac] Stress test 2026-10-28 round 7: where the list was before `revealOnMac` scrolled it, and where that left it.
    /// Opening a row near the foot (Webhooks, Import Sessions) scrolled the list to show it, and closing that page left
    /// it scrolled: the list came back later (at laptop width) with the server card half under the bar.
    private var beforeReveal: CGPoint?
    private var afterReveal: CGPoint?

    /// [mac] Round 7: with no page of More's on show, a list only the reveal scrolled goes back where it was. A list the
    /// person scrolled since keeps their place.
    private func unrevealOnMac() {
        defer { beforeReveal = nil; afterReveal = nil }
        guard let before = beforeReveal, let after = afterReveal, abs(collectionView.contentOffset.y - after.y) < 0.5 else { return }
        collectionView.setContentOffset(before, animated: false)
    }

    /// [mac] Stress test 2026-10-28 #68: in a short window the list runs past the window's foot, and a page opened from
    /// a row down there (Import Sessions) left its marked row cut in half. The list scrolls just enough to show it.
    private func revealOnMac(_ path: IndexPath) {
        collectionView.layoutIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
        let insets = collectionView.adjustedContentInset
        let visible = collectionView.bounds.inset(by: UIEdgeInsets(top: insets.top, left: 0, bottom: insets.bottom, right: 0))
        guard !visible.contains(frame) else { return }
        // [mac] Round 7: kept, so closing the page puts the list back (`unrevealOnMac`).
        let start = collectionView.contentOffset
        if afterReveal.map({ abs($0.y - start.y) >= 0.5 }) ?? true { beforeReveal = start }
        collectionView.scrollRectToVisible(frame.insetBy(dx: 0, dy: -dp(12)), animated: false)
        afterReveal = collectionView.contentOffset
    }
}

/// Owner 2026-11-09: two small buttons at the foot of More, to the website and the open-source repo on GitHub. A
/// footer, not rows: they open Safari, so they aren't pages for search, the tab bar or the Mac's sidebar.
final class MoreLinksFooter: UICollectionReusableView {
    static let kind = "more.links"
    static let website = URL(string: "https://gethermeshq.com")!
    static let github = URL(string: "https://github.com/mrcharlesiv/hermes-hq-app")!

    /// A pill's words, its glyph (an SF Symbol, or the app's own Discord mark) and where it goes.
    private struct Link {
        var title: String
        var symbol: String?
        var asset: String?
        var url: URL
        var id: String
    }
    /// Owner 2026-11-23: Discord beside Website and GitHub, where the Discord card at More's top says it stays.
    private static let links = [
        Link(title: "Website", symbol: "globe", url: website, id: "more.link.website"),
        Link(title: "GitHub", symbol: "chevron.left.forwardslash.chevron.right", url: github, id: "more.link.github"),
        Link(title: "Discord", asset: "Platforms/discord", url: HQCommunity.discordInvite, id: "more.link.discord"),
    ]

    private let stack = UIStackView()
    private let buttons = links.map { _ in UIButton(type: .system).hqPad() }
    /// [backdrop-ink] Owner 2026-11-15 (More on a night sky, Soft Cards): "Look at … link pills at bottom." The two
    /// buttons stand on the page itself, not on a card: iOS's grey capsule with label 2 on it was dark on the dark
    /// picture. While the page's picture shows with Soft Cards on, each stands on a soft capsule of the cards' own
    /// material instead (as a loose line does, `hqPictureBacking`). With Soft Cards off the list is drawn in the mode
    /// that reads on the picture, and iOS's grey capsule follows it.
    private let cards = links.map { _ in SoftCardSurface() }
    private var watches: [NSObjectProtocol] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .horizontal
        stack.spacing = dp(10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: dp(20)),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(40)),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: layoutMarginsGuide.leadingAnchor),
        ])
        for (link, button) in zip(Self.links, buttons) {
            button.accessibilityIdentifier = link.id
            button.accessibilityLabel = link.title
            button.accessibilityHint = link.asset == nil ? "Opens \(link.url.host() ?? "") in your browser" : "Opens the HQ server in Discord"
            button.addAction(UIAction(title: link.title) { _ in
                if link.url == HQCommunity.discordInvite { HQCommunity.openInvite(from: "more footer") } else { UIApplication.shared.open(link.url) }
            }, for: .primaryActionTriggered)
            stack.addArrangedSubview(button)
        }
        for (card, button) in zip(cards, buttons) {
            card.shape = .capsule
            card.isHidden = true
            card.translatesAutoresizingMaskIntoConstraints = false
            insertSubview(card, belowSubview: stack)
            NSLayoutConstraint.activate([
                card.topAnchor.constraint(equalTo: button.topAnchor), card.bottomAnchor.constraint(equalTo: button.bottomAnchor),
                card.leadingAnchor.constraint(equalTo: button.leadingAnchor), card.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            ])
            PointerEffects.outline(button) { [weak button, weak card] in
                guard let button, button.bounds.width > 0, button.bounds.height > 0 else { return nil }
                let radius: CGFloat = if let card, !card.isHidden {
                    HQShape.radius(button.bounds.height / 2, .capsule)
                } else if Theme.isDesktop && DeviceWord.isMac {
                    DesktopRows.radius
                } else {
                    button.bounds.height / 2
                }
                return PointerEffects.Outline(rect: button.bounds, radius: radius, strong: true)
            }
        }
        for name in [Backdrop.didChange, Backdrop.pictureReady, Theme.didChange] {
            watches.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.update() }
            })
        }
        update()
    }

    isolated deinit { watches.forEach(NotificationCenter.default.removeObserver) }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        update()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Owner 2026-11-23: three pills don't fit one line at the larger text sizes (the words broke mid-word, "We/bsit/e"):
    /// they stand one under another then. Decided at the width the list offers, before the footer sizes itself.
    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        let room = attributes.size.width - layoutMargins.left - layoutMargins.right
        let need = buttons.reduce(0) { $0 + $1.intrinsicContentSize.width } + stack.spacing * CGFloat(buttons.count - 1)
        let axis: NSLayoutConstraint.Axis = room > 0 && need > room ? .vertical : .horizontal
        if stack.axis != axis {
            stack.axis = axis
            stack.alignment = axis == .vertical ? .center : .fill
        }
        return super.preferredLayoutAttributesFitting(attributes)
    }

    /// Styled for the look on show (re-run when the list reloads after a theme change).
    func update() {
        // On soft cards just now (asked of the list: its picture shows and Soft Cards is on).
        let soft = (superview as? UIScrollView).map(BackdropPlates.wanted(for:)) ?? false
        cards.forEach { $0.isHidden = !soft }
        for (link, button) in zip(Self.links, buttons) {
            let title = link.title
            var config = soft ? UIButton.Configuration.plain() : UIButton.Configuration.gray()
            config.cornerStyle = .capsule
            config.imagePadding = 6
            config.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(12), bottom: dp(6), trailing: dp(12))
            let font = HQFont.preferred(.footnote)
            // [Mac AAA 2026-11-16] The glyph from the words' own font: the system's footnote style is the iPhone's size,
            // so on the Mac (text a step larger) the globe and </> came out about two-thirds of the words' height.
            if let symbol = link.symbol {
                config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
            } else if let asset = link.asset, let mark = UIImage(named: asset) {
                // The Discord mark is an asset, not a symbol: drawn at the size the small symbols come out at.
                let height = (font.capHeight * 1.3).rounded()
                let size = CGSize(width: (height * mark.size.width / max(mark.size.height, 1)).rounded(), height: height)
                config.image = UIGraphicsImageRenderer(size: size).image { _ in
                    mark.draw(in: CGRect(origin: .zero, size: size))
                }.withRenderingMode(.alwaysTemplate)
            }
            var text = AttributedString(title)
            // [Mac AAA 2026-11-17] Q23, owner: in the Desktop Look the words were scaled twice (`preferred` already
            // carries UI Scale, `system` multiplied it again: about 20 pt on screen, "Website" cut at laptop size). There
            // they take the footnote size once, as the look's other small outlined buttons; the iOS look is unchanged.
            text.font = DeviceWord.isMac ? HQFont.face(ofSize: font.pointSize, weight: .medium)
                                         : HQFont.system(ofSize: font.pointSize, weight: .medium)
            config.attributedTitle = text
            config.baseForegroundColor = HQPalette.label2
            if Theme.isDesktop, DeviceWord.isMac, !soft {
                // [Mac AAA 2026-11-16] The Desktop Look's own outlined button (4 pt corners, 1 pt line), not iOS's grey
                // capsule, as its New Job… and every other button in the look.
                config.background.backgroundColor = .clear
                config.background.strokeColor = ChatPalette.strokeSecondary
                config.background.strokeWidth = 1
                config.cornerStyle = .fixed
                config.background.cornerRadius = DesktopRows.radius
            }
            button.configuration = config
            PointerEffects.outlineDidLayout(button)
        }
    }
}

/// [compact] The More list's spacing in the iOS look (owner 2026-10-17: things too tall).
enum MoreMetrics {
    static let sectionGap: CGFloat = MacIdiom.pt(20)
    static let rowPad: CGFloat = MacIdiom.pt(8)
}
