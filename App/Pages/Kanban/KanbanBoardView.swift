// [mac-tools] Owner 2026-11-09 ("look at the design for every tool. They need a lot of work"; "Yes go ahead with what
// you sketched"): on the Mac, Kanban is a real board. One column per status across the window, each task a card, a card
// dragged onto another column moves the task there. The iPhone and iPad keep the status chips and one list
// (`KanbanViewController`'s collection view); this view stands over it on the Mac only.
//
// A column scrolls its own cards; the board scrolls sideways only when the window is too narrow for every column at
// its narrowest. The statuses the board sets itself (Scheduled, Running, Review: `KanbanModel.lockedColumns`) take no
// drop and say why in their header's tooltip. The gateway has no order inside a status, so a card can't be dropped
// back into its own column.

import SwiftUI
import UIKit

struct KanbanBoardColumn: Equatable {
    var status: String
    var ids: [String]
}

@MainActor final class KanbanBoardView: UIView {
    /// What a card draws.
    var row: (String) -> KanbanRowModel? = { _ in nil }
    var onOpen: (String) -> Void = { _ in }
    /// A card dropped on another column: the task's id and that column's status.
    var onMove: (String, String) -> Void = { _, _ in }
    var menu: (String, UIView?) -> UIMenu? = { _, _ in nil }
    /// The status a task is in now (a drop on its own column is refused).
    var statusOf: (String) -> String? = { _ in nil }

    /// The card of the task the panel beside the board shows.
    var selected: String? {
        didSet {
            guard selected != oldValue else { return }
            for column in columns { column.reconfigure([oldValue, selected].compactMap { $0 }) }
        }
    }

    private let scroll = UIScrollView()
    private var columns: [KanbanBoardColumnView] = []

    static let gap: CGFloat = MacSpacing.lg
    static let topGap: CGFloat = MacIdiom.pt(8)
    /// [Mac AAA 2026-11-16] The page's one side inset (`MacInset.side`): the columns stood 4 pt left of "Kanban" over
    /// them, where every other Tool's cards (Status, Usage, Spawn Tree) start on the title's edge.
    static let margin: CGFloat = MacInset.side
    /// The narrowest a column gets before the board scrolls sideways instead.
    static var narrowest: CGFloat { HQFont.scaled(224) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.alwaysBounceHorizontal = false
        scroll.alwaysBounceVertical = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.horizontalScrollIndicatorInsets = UIEdgeInsets(top: 0, left: Self.margin, bottom: 0, right: Self.margin)
        scroll.accessibilityIdentifier = "kanban.board.columns"
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `changed`: cards to draw again (their words changed).
    func apply(_ next: [KanbanBoardColumn], changed: Set<String>, animated: Bool) {
        if columns.map(\.status) != next.map(\.status) {
            columns.forEach { $0.removeFromSuperview() }
            columns = next.map { KanbanBoardColumnView(status: $0.status, board: self) }
            columns.forEach(scroll.addSubview)
            setNeedsLayout()
        }
        for (view, column) in zip(columns, next) { view.apply(column.ids, changed: changed, animated: animated) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        guard !columns.isEmpty else { return }
        let count = CGFloat(columns.count)
        let room = bounds.width - Self.margin * 2 - Self.gap * (count - 1)
        let width = max(Self.narrowest, (room / count).rounded(.down))
        let height = max(0, bounds.height - Self.topGap - Self.margin)
        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        let total = Self.margin * 2 + width * count + Self.gap * (count - 1)
        for (index, column) in columns.enumerated() {
            let x = Self.margin + CGFloat(index) * (width + Self.gap)
            column.frame = CGRect(x: rightToLeft ? total - x - width : x, y: Self.topGap, width: width, height: height)
        }
        let size = CGSize(width: max(total, bounds.width), height: bounds.height)
        if scroll.contentSize != size { scroll.contentSize = size }
    }

    /// The card of `id`, when it is on screen (a menu's or an alert's anchor).
    func card(_ id: String) -> UIView? {
        for column in columns { if let cell = column.cell(id) { return cell } }
        return nil
    }
}

/// One status: its header (dot, name, count badge), a crisp divider, and its cards in a list of their own.
@MainActor final class KanbanBoardColumnView: UIView, UICollectionViewDelegate, UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    let status: String
    private weak var board: KanbanBoardView?
    private let panel = UIView()
    private let dot = UIView()
    private let name = UILabel()
    private let countPill = PillView()
    private let count = UILabel()
    private let lock = UIImageView()
    private let headerDivider = UIView()
    private let empty = UILabel()
    private var list: UICollectionView!
    private var data: UICollectionViewDiffableDataSource<Int, String>!
    private var ids: [String] = []
    private var headerDividerHeight: NSLayoutConstraint?
    private var dropping = false {
        didSet {
            guard dropping != oldValue else { return }
            // A tick as the column lights for a card held over it, as a list's drop target does (Sessions' projects).
            if dropping { Haptics.play(.selection) }
            if HQMotion.reduced || window == nil {
                paint()
            } else {
                UIView.animate(withDuration: HQMotion.quick, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {   // motion-ok: guarded by HQMotion.reduced
                    self.paint()
                }
            }
        }
    }

    init(status: String, board: KanbanBoardView) {
        self.status = status
        self.board = board
        super.init(frame: .zero)
        accessibilityIdentifier = "kanban.column.\(status)"
        panel.layer.cornerCurve = .continuous
        addSubview(panel)

        dot.layer.cornerRadius = dp(4)
        name.text = KanbanModel.label(status)
        name.adjustsFontForContentSizeCategory = true
        name.accessibilityTraits = .header
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        countPill.layer.cornerCurve = .continuous
        countPill.translatesAutoresizingMaskIntoConstraints = false
        count.adjustsFontForContentSizeCategory = true
        count.textAlignment = .center
        count.translatesAutoresizingMaskIntoConstraints = false
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        countPill.addSubview(count)
        NSLayoutConstraint.activate([
            count.topAnchor.constraint(equalTo: countPill.topAnchor, constant: dp(2)),
            count.bottomAnchor.constraint(equalTo: countPill.bottomAnchor, constant: -dp(2)),
            count.leadingAnchor.constraint(equalTo: countPill.leadingAnchor, constant: dp(7)),
            count.trailingAnchor.constraint(equalTo: countPill.trailingAnchor, constant: -dp(7)),
            countPill.widthAnchor.constraint(greaterThanOrEqualToConstant: dp(22)),
        ])

        lock.isHidden = !KanbanModel.isLocked(status)
        lock.accessibilityLabel = KanbanModel.lockedReason(status)
        lock.isAccessibilityElement = !lock.isHidden
        lock.setContentHuggingPriority(.required, for: .horizontal)
        lock.setContentCompressionResistancePriority(.required, for: .horizontal)

        let header = UIStackView(arrangedSubviews: [dot, name, lock, UIView(), countPill])
        header.spacing = dp(7)
        header.alignment = .center
        header.setCustomSpacing(dp(5), after: name)
        header.translatesAutoresizingMaskIntoConstraints = false
        if KanbanModel.isLocked(status) {
            header.addInteraction(UIToolTipInteraction(defaultToolTip: KanbanModel.lockedReason(status)))
        }
        addSubview(header)

        headerDivider.isUserInteractionEnabled = false
        headerDivider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(headerDivider)

        let layout = UICollectionViewCompositionalLayout { _, _ in
            let size = NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(76))
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size, subitems: [NSCollectionLayoutItem(layoutSize: size)])
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 8
            section.contentInsets = NSDirectionalEdgeInsets(top: dp(8), leading: dp(10), bottom: dp(12), trailing: dp(10))
            return ScrollBarLane.keep(section)
        }
        list = UICollectionView(frame: .zero, collectionViewLayout: layout)
        list.backgroundColor = .clear
        list.delegate = self
        list.dragDelegate = self
        list.dropDelegate = self
        list.dragInteractionEnabled = true
        list.alwaysBounceVertical = false
        list.contentInsetAdjustmentBehavior = .never
        list.translatesAutoresizingMaskIntoConstraints = false
        list.accessibilityIdentifier = "kanban.column.\(status).cards"
        #if targetEnvironment(macCatalyst)
        MacHover.drawsOwnHover(list)   // KanbanCardView paints its own shape-fitted hover via hqPointerFill
        #endif
        addSubview(list)

        empty.text = "No tasks"
        empty.adjustsFontForContentSizeCategory = true
        empty.textAlignment = .center
        empty.translatesAutoresizingMaskIntoConstraints = false
        addSubview(empty)

        let dividerHeight = headerDivider.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale))
        headerDividerHeight = dividerHeight

        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: dp(8)),
            dot.heightAnchor.constraint(equalToConstant: dp(8)),
            header.topAnchor.constraint(equalTo: topAnchor, constant: dp(11)),
            header.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(12)),
            header.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(10 + ScrollBarLane.listTrailing)),
            headerDivider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: dp(9)),
            headerDivider.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(10)),
            headerDivider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(10)),
            dividerHeight,
            list.topAnchor.constraint(equalTo: headerDivider.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: leadingAnchor),
            list.trailingAnchor.constraint(equalTo: trailingAnchor),
            list.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.topAnchor.constraint(equalTo: headerDivider.bottomAnchor, constant: dp(24)),
            empty.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(12)),
            empty.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(12)),
        ])

        let cell = UICollectionView.CellRegistration<UICollectionViewCell, String> { [weak self] cell, _, id in
            guard let self, let row = self.board?.row(id) else { return }
            let chosen = self.board?.selected == id
            cell.contentConfiguration = UIHostingConfiguration { KanbanCardView(row: row, selected: chosen) }.hqMargins().margins(.all, 0)
            cell.backgroundConfiguration = .clear()
            cell.accessibilityIdentifier = "kanban-task-\(id)"
        }
        data = UICollectionViewDiffableDataSource<Int, String>(collectionView: list) { list, path, id in
            list.dequeueConfiguredReusableCell(using: cell, for: path, item: id)
        }
        registerForTraitChanges([
            UITraitUserInterfaceStyle.self,
            ThemeGenerationTrait.self,
            UITraitPreferredContentSizeCategory.self,
            UITraitAccessibilityContrast.self,
        ]) { (view: KanbanBoardColumnView, _) in view.paint() }
        paint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// A quiet recessed lane: cards sit crisply on it in both light and dark, across Native and themed skins.
    private static let panelFill = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.042) : UIColor(white: 0, alpha: 0.032)
    }

    private static let panelBorder = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.075) : UIColor(white: 0, alpha: 0.065)
    }

    private static let countPillFill = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.085) : UIColor(white: 0, alpha: 0.065)
    }

    private static let dividerTone = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.06)
    }

    /// Multiplies a dynamic colour's resolved alpha rather than replacing it (so translucent tokens like `label3` stay muted).
    private static func scaledAlpha(_ color: UIColor, by factor: CGFloat) -> UIColor {
        UIColor { @Sendable traits in
            let resolved = color.resolvedColor(with: traits)
            return resolved.withAlphaComponent(resolved.cgColor.alpha * factor)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        panel.frame = bounds
    }

    private final class PillView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            layer.cornerRadius = Theme.isDesktop
                ? HQShape.desktopRadius(.inline)
                : min(bounds.height / 2, 11)
        }
    }

    /// The column's own lane, header ink, count badge, and active drop highlight.
    private func paint() {
        let desktop = Theme.isDesktop
        let isEmpty = ids.isEmpty
        let isBlockedActive = status == "blocked" && !isEmpty
        let isRunningActive = status == "running" && !isEmpty

        panel.layer.cornerRadius = desktop ? HQShape.desktopRadius(.card) : MacRadius.card
        if dropping {
            panel.backgroundColor = HQPalette.tint.withAlphaComponent(0.085)
            panel.layer.borderWidth = HQShape.line(2)
            panel.layer.borderColor = HQPalette.tint.resolvedColor(with: traitCollection).cgColor
        } else {
            panel.backgroundColor = desktop ? .clear : Self.panelFill
            panel.layer.borderWidth = HQShape.hairline
            panel.layer.borderColor = (desktop ? UIColor(Color.hqStroke) : Self.panelBorder)
                .resolvedColor(with: traitCollection).cgColor
        }

        let statusTone = UIColor(KanbanTone.color(status))
        dot.backgroundColor = isEmpty ? Self.scaledAlpha(statusTone, by: 0.45) : statusTone

        name.font = MacType.sectionHeader
        name.textColor = isEmpty ? HQPalette.label2 : HQPalette.label

        let lockConfig: UIImage.SymbolConfiguration = DeviceWord.isMac
            ? UIImage.SymbolConfiguration(pointSize: (11.5 * MacGlyph.chromeScale).rounded(), weight: .medium)
            : UIImage.SymbolConfiguration(textStyle: .caption2)
        lock.image = UIImage(systemName: "lock.fill", withConfiguration: lockConfig)
        lock.tintColor = HQPalette.label3

        count.font = HQFont.digits(13, weight: isBlockedActive || isRunningActive ? .semibold : .medium, like: .footnote)
        if isBlockedActive {
            countPill.backgroundColor = HQPalette.red.withAlphaComponent(0.14)
            count.textColor = HQPalette.red
        } else if isRunningActive {
            let green = UIColor(Color.hqGreen)
            countPill.backgroundColor = green.withAlphaComponent(0.14)
            count.textColor = green
        } else if isEmpty {
            countPill.backgroundColor = .clear
            count.textColor = HQPalette.label3
        } else {
            countPill.backgroundColor = Self.countPillFill
            count.textColor = HQPalette.headCount()
        }
        countPill.setNeedsLayout()

        headerDividerHeight?.constant = HQShape.pixel(traitCollection.displayScale)
        headerDivider.backgroundColor = desktop ? Self.scaledAlpha(UIColor(Color.hqStroke), by: 0.6) : Self.dividerTone

        empty.font = HQFont.preferred(.footnote)
        empty.textColor = HQPalette.label3
    }

    func apply(_ next: [String], changed: Set<String>, animated: Bool) {
        let countChanged = ids.count != next.count
        ids = next
        count.text = "\(next.count)"
        empty.isHidden = !next.isEmpty
        if countChanged { paint() }
        accessibilityLabel = "\(KanbanModel.label(status)), \(next.count) \(next.count == 1 ? "task" : "tasks")"
        var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
        snapshot.appendSections([0])
        snapshot.appendItems(next)
        snapshot.reconfigureItems(next.filter(changed.contains))
        data.apply(snapshot, animatingDifferences: animated && window != nil && !HQMotion.reduced)
    }

    func reconfigure(_ some: [String]) {
        var snapshot = data.snapshot()
        let mine = some.filter { snapshot.indexOfItem($0) != nil }
        guard !mine.isEmpty else { return }
        snapshot.reconfigureItems(mine)
        data.apply(snapshot, animatingDifferences: false)
    }

    func cell(_ id: String) -> UIView? {
        data.indexPath(for: id).flatMap { list.cellForItem(at: $0) }
    }

    // MARK: Clicks and menus

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        if let id = data.itemIdentifier(for: indexPath) { board?.onOpen(id) }
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let path = indexPaths.first, let id = data.itemIdentifier(for: path) else { return nil }
        let cell = collectionView.cellForItem(at: path)
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            self?.board?.menu(id, cell)
        }
    }

    // MARK: Drag a card to another column

    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        guard let id = data.itemIdentifier(for: indexPath) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider(object: (board?.row(id)?.title ?? id) as NSString))
        item.localObject = KanbanCardDrag(id: id)
        return [item]
    }

    func collectionView(_ collectionView: UICollectionView, dragPreviewParametersForItemAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        guard let cell = collectionView.cellForItem(at: indexPath) else { return nil }
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        let radius = Theme.isDesktop ? HQShape.desktopRadius(.control) : KanbanCardView.radius
        parameters.visiblePath = UIBezierPath(roundedRect: cell.bounds, cornerRadius: radius)
        return parameters
    }

    /// The task a drag carries, when this column may take it: another status's card, and a status a person may set.
    private func taken(_ session: UIDropSession) -> String? {
        guard !KanbanModel.isLocked(status), status != "archived",
              let id = (session.localDragSession?.items.first?.localObject as? KanbanCardDrag)?.id,
              let from = board?.statusOf(id), from != status else { return nil }
        return id
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        session.localDragSession?.items.first?.localObject is KanbanCardDrag
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        let allowed = taken(session) != nil
        dropping = allowed
        return UICollectionViewDropProposal(operation: allowed ? .move : .forbidden, intent: .unspecified)
    }

    func collectionView(_ collectionView: UICollectionView, dropSessionDidExit session: UIDropSession) { dropping = false }
    func collectionView(_ collectionView: UICollectionView, dropSessionDidEnd session: UIDropSession) { dropping = false }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        dropping = false
        guard let id = taken(coordinator.session) else { return }
        board?.onMove(id, status)
    }
}

/// What a card's drag carries inside the app.
private final class KanbanCardDrag {
    let id: String
    init(id: String) { self.id = id }
}

/// A task's card: title, optional alert or live running badge, then a structured footer (assignee leading, priority,
/// comments and age trailing). At accessibility sizes the footer flows cleanly so nothing clips.
struct KanbanCardView: View {
    var row: KanbanRowModel
    var selected: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    static let radius: CGFloat = MacIdiom.pt(10)

    var body: some View {
        let _ = Theme.touch()
        let desktop = Theme.isDesktop
        let shape = RoundedRectangle(cornerRadius: desktop ? HQShape.desktopRadius(.control) : Self.radius, style: .continuous)
        let cardFill: Color = desktop ? Color.hqGroupedCard : Color(uiColor: HQPalette.card)
        let strokeColor: Color = selected
            ? Color.hqTint.opacity(0.65)
            : Color(uiColor: desktop ? UIColor(Color.hqStroke) : HQPalette.cardEdge)

        VStack(alignment: .leading, spacing: dp(8)) {
            Text(row.title.isEmpty ? row.id : row.title)
                .font(Font.hq(.subheadline).weight(.medium))
                .foregroundStyle(row.isDone ? Color.hqLabel.opacity(0.78) : Color.hqLabel)
                .lineSpacing(1.5)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if !row.alertBits.isEmpty {
                VStack(alignment: .leading, spacing: dp(4)) {
                    ForEach(Array(row.alertBits.enumerated()), id: \.offset) { _, bit in
                        HStack(alignment: .firstTextBaseline, spacing: dp(5)) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqRed)
                            Text(bit.text)
                                .font(Font.hq(.caption).weight(.semibold))
                                .foregroundStyle(Color.hqRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, dp(7))
                        .padding(.vertical, dp(4))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            let badge = RoundedRectangle(cornerRadius: desktop ? HQShape.desktopRadius(.inline) : 6, style: .continuous)
                            badge.fill(Color.hqRed.opacity(0.10))
                                .overlay(badge.strokeBorder(Color.hqRed.opacity(0.22), lineWidth: HQShape.hairline))
                        }
                    }
                }
            }
            if let running = row.runningText {
                HStack(spacing: dp(5)) {
                    Circle()
                        .fill(Color.hqGreen)
                        .frame(width: dp(6), height: dp(6))
                    Text(running)
                        .font(Font.hq(.caption).weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.hqGreen)
                        .lineLimit(1)
                }
                .padding(.horizontal, dp(7))
                .padding(.vertical, dp(3.5))
                .background {
                    let badge = RoundedRectangle(cornerRadius: desktop ? HQShape.desktopRadius(.inline) : 6, style: .continuous)
                    badge.fill(Color.hqGreen.opacity(0.10))
                        .overlay(badge.strokeBorder(Color.hqGreen.opacity(0.20), lineWidth: HQShape.hairline))
                }
            }

            footer
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        // [Mac UI check 2026-11-13] The chosen card is a soft tint with a crisp edge, as other selections are.
        .background {
            ZStack {
                shape.fill(cardFill)
                if selected { shape.fill(Color.hqTint.opacity(0.13)) }
            }
        }
        .overlay(shape.strokeBorder(strokeColor, lineWidth: selected ? HQShape.line(1.5) : HQShape.hairline))
        .shadow(color: !desktop && colorScheme == .light ? Color.black.opacity(selected ? 0.06 : 0.035) : .clear,
                radius: selected ? 3 : 2, x: 0, y: 1)
        // [rest-hands 2026-11-17] A card answers the pointer as the app's other cards do: lit under it, deeper while the
        // button is down (a real pointer found it dead; the column lists sit too deep for the screen's row hover).
        .hqPointerFill(shape, on: !selected)
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spokenLabel)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private var footer: some View {
        if typeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: dp(6)) {
                face
                accessibleMeta.padding(.top, 1)
            }
        } else {
            HStack(alignment: .center, spacing: dp(6)) {
                HStack(alignment: .center, spacing: dp(6)) {
                    face
                    if let who = row.assigneeLabel {
                        Text(who)
                            .font(Font.hq(.caption).weight(row.assignee != nil ? .medium : .regular))
                            .foregroundStyle(row.assignee != nil ? Color.hqLabel2 : Color.hqLabel3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .layoutPriority(0)
                Spacer(minLength: 4)
                HStack(alignment: .center, spacing: dp(6)) {
                    if row.priority > 0 {
                        KanbanPriorityMark(priority: row.priority, compact: true)
                    }
                    if let comments = row.commentCount {
                        HStack(spacing: dp(2.5)) {
                            Image(systemName: "bubble.left")
                                .font(Font.hq(.caption2).weight(.medium))
                            Text("\(comments)").monospacedDigit()
                        }
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize()
                    }
                    if let age = row.ageText {
                        HStack(spacing: dp(3)) {
                            if row.isDone {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqGreen.opacity(0.85))
                            }
                            Text(age)
                                .font(Font.hq(.caption))
                                .monospacedDigit()
                                .foregroundStyle(Color.hqLabel3)
                        }
                        .fixedSize()
                    }
                }
                .layoutPriority(1)
            }
        }
    }

    @ViewBuilder private var face: some View {
        if let who = row.assignee {
            HeadImage(raw: row.head, profile: who, size: dp(18))
        } else {
            KanbanUnassignedAvatar(size: 18, cornerRadius: HQShape.radius(5, .inline), strokeWidth: 1, dash: [2, 2])
        }
    }

    /// Flowing metadata fallback for Accessibility Dynamic Type sizes so no word truncates.
    private var accessibleMeta: some View {
        let nonAlerts = row.bits.filter { !$0.alert }
        var attributed = AttributedString()
        for (index, bit) in nonAlerts.enumerated() {
            if index > 0 {
                var dot = AttributedString("\u{00A0}· ")
                dot.foregroundColor = Color.hqLabel3
                attributed.append(dot)
            }
            var run = AttributedString(bit.text)
            run.foregroundColor = Color.hqLabel2
            attributed.append(run)
        }
        return Text(attributed)
            .font(Font.hq(.footnote))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
