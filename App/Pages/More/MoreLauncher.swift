// The iPhone grid is a presentation of the same sections as the list. A pinned or unavailable
// tool disappears before layout, so even and odd groups change without placeholder cells.
import SwiftUI
import UIKit

@MainActor enum MoreLauncher {
    static let listKey = "hqn.more.compactList"
    static var phone: Bool { !DeviceWord.isMac && UIDevice.current.userInterfaceIdiom == .phone }

    enum Section: Equatable {
        case list, account, tools(Int)

        func wideRow(_ index: Int) -> Bool {
            if case .tools(let n) = self { return !n.isMultiple(of: 2) && index == n - 1 }
            return false
        }
    }

    static func presentation(id: String, rows: [MoreRow], grid: Bool, compactAccount: Bool) -> Section {
        if id == "account", compactAccount, rows.map(\.id) == ["gateway", "settings"],
           rows[1].badge?() == nil { return .account }
        guard grid, id == "workspace" || id == "files", !rows.isEmpty,
              rows.allSatisfy({ $0.card == nil && !$0.dimmed && $0.badge == nil }) else { return .list }
        return .tools(rows.count)
    }

    static let gap: CGFloat = 12
    static let side: CGFloat = 18
    static var titleFont: UIFont { HQFont.preferred(.body).pagesWeight(.semibold) }
    static var tileHeight: CGFloat { max(108, ceil(titleFont.lineHeight) * 2 + 66) }

    static func layout(_ style: Section, width: CGFloat) -> NSCollectionLayoutSection? {
        func size(_ height: CGFloat, width: NSCollectionLayoutDimension = .fractionalWidth(1)) -> NSCollectionLayoutSize {
            NSCollectionLayoutSize(widthDimension: width, heightDimension: .absolute(height))
        }
        switch style {
        case .list: return nil
        case .account:
            let group = NSCollectionLayoutGroup.horizontal(layoutSize: size(68), subitems: [
                NSCollectionLayoutItem(layoutSize: size(68, width: .fractionalWidth(0.65))),
                NSCollectionLayoutItem(layoutSize: size(68, width: .fractionalWidth(0.35)))
            ])
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = .init(top: 10, leading: side, bottom: 0, trailing: side)
            return section
        case .tools(let count):
            let height = tileHeight
            var rows: [NSCollectionLayoutItem] = []
            let column = max(1, (width - side * 2 - gap) / 2)
            for _ in 0..<(count / 2) {
                let tile = NSCollectionLayoutItem(layoutSize: size(height, width: .absolute(column)))
                let pair = NSCollectionLayoutGroup.horizontal(layoutSize: size(height), subitems: [tile, tile])
                pair.interItemSpacing = .fixed(gap)
                rows.append(pair)
            }
            let tail: CGFloat = count.isMultiple(of: 2) ? 0 : 58
            if tail > 0 { rows.append(NSCollectionLayoutItem(layoutSize: size(tail))) }
            let total = CGFloat(count / 2) * height + tail + CGFloat(rows.count - 1) * gap
            let group = NSCollectionLayoutGroup.vertical(layoutSize: size(total), subitems: rows)
            group.interItemSpacing = .fixed(gap)
            let section = NSCollectionLayoutSection(group: group)
            section.contentInsets = .init(top: 0, leading: side, bottom: 0, trailing: side)
            section.boundarySupplementaryItems = [NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: size(ceil(HQSectionHeaderStyle.uiFont.lineHeight) + 30),
                elementKind: MoreToolsHeader.kind, alignment: .top)]
            return section
        }
    }

    static func symbol(_ row: MoreRow) -> UIImage? {
        let name: String?
        switch row.id {
        case QuickTileStore.rowID: name = "star.fill"
        case "files": name = "folder.fill"
        case "review": name = "plus.forwardslash.minus"
        default: name = row.symbol
        }
        let style = UIImage.SymbolConfiguration(pointSize: HQFont.scaled(23, like: .body, cap: 27).pointSize, weight: .medium)
        return (name.flatMap { UIImage(systemName: $0, withConfiguration: style) } ?? row.image)?.withRenderingMode(.alwaysTemplate)
    }
}

final class MoreToolsHeader: UICollectionReusableView {
    static let kind = "more.tools.header"
    private let name = UILabel()
    private let hint = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for label in [name, hint] {
            label.textColor = HQPalette.label2
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
        }
        name.accessibilityTraits = .header
        hint.isAccessibilityElement = false
        hint.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            name.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            hint.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 8),
            hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            hint.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ title: String?, pinHint: Bool) {
        name.text = title
        name.font = HQSectionHeaderStyle.uiFont
        hint.font = HQFont.preferred(.footnote)
        hint.text = pinHint ? "Hold to pin" : nil
    }
}

final class MoreToolCell: UICollectionViewCell {
    private let name = UILabel()
    private let icon = UIImageView()
    private let value = UILabel()
    private let options = UIButton(type: .system)
    private var wide = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.layer.cornerRadius = 20
        contentView.layer.cornerCurve = .continuous
        contentView.backgroundColor = HQPalette.lifted
        name.textColor = HQPalette.label
        name.numberOfLines = 2
        icon.contentMode = .scaleAspectFit
        value.numberOfLines = 2
        options.setImage(UIImage(systemName: "ellipsis", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)), for: .normal)
        options.tintColor = HQPalette.label2
        options.showsMenuAsPrimaryAction = true
        for child in [name, icon, value, options] { contentView.addSubview(child) }
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(_ row: MoreRow, wide: Bool, status: MoreRowStatus?, menu: UIMenu?) {
        self.wide = wide
        name.font = MoreLauncher.titleFont
        name.text = row.title
        icon.image = MoreLauncher.symbol(row)
        // Terminal's charcoal list tile is a backdrop for a white glyph. Here the glyph
        // stands alone, so use the theme's foreground ink on both light and dark cards.
        let tint = row.id == "terminal" ? HQPalette.label.withAlphaComponent(0.68) : row.tile
        icon.tintColor = Theme.inkIcons == nil ? tint : HQPalette.label
        value.font = HQFont.preferred(.footnote)
        value.text = status?.text
        value.textColor = status?.isIssue == true ? HQPalette.red : HQPalette.label2
        options.isHidden = menu == nil
        options.menu = menu
        options.accessibilityLabel = "\(row.title) options"
        options.accessibilityIdentifier = "more.options.\(row.id)"
        accessibilityIdentifier = "more-row-\(row.id)"
        accessibilityLabel = row.title
        accessibilityValue = status?.spoken
        setNeedsLayout()
    }

    override var isHighlighted: Bool {
        didSet { contentView.backgroundColor = isHighlighted ? HQPalette.cellPressed : HQPalette.lifted }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width, h = contentView.bounds.height
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func frame(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
            CGRect(x: rtl ? w - x - width : x, y: y, width: max(0, width), height: height)
        }
        let trailing: CGFloat = options.isHidden ? 15 : 46
        value.textAlignment = rtl ? .left : .right
        options.frame = frame(w - 47, wide ? (h - 44) / 2 : 3, 44, 44)
        if wide {
            icon.frame = frame(16, (h - 27) / 2, 27, 27)
            let room = w - 56 - trailing
            let used = min(room, ceil(name.intrinsicContentSize.width))
            name.frame = frame(56, 0, used, h)
            value.frame = frame(64 + used, 0, room - used - 8, h)
        } else {
            let room = w - 15 - trailing
            let lines = name.sizeThatFits(CGSize(width: room, height: .greatestFiniteMagnitude))
            name.frame = frame(15, 13, room, ceil(lines.height))
            icon.frame = frame(15, h - 43, 30, 30)
            value.frame = frame(50, h - 49, w - 65, 42)
        }
    }
}

// The two original rows stay separate, so tapping Settings still pushes its own page and both
// controls retain their accessibility identifiers. A long gateway name keeps its full spoken value.
final class MoreAccountCell: UICollectionViewCell {
    func configure(_ row: MoreRow, services: any AppServices) {
        let gateway = row.id == "gateway"
        let leading = effectiveUserInterfaceLayoutDirection == .leftToRight ? gateway : !gateway
        layer.cornerRadius = 24
        layer.cornerCurve = .continuous
        layer.maskedCorners = leading ? [.layerMinXMinYCorner, .layerMinXMaxYCorner] : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        backgroundColor = HQPalette.lifted
        accessibilityIdentifier = "more-row-\(row.id)"
        if gateway {
            let model = SettingsRootModel(services: services)
            contentConfiguration = UIHostingConfiguration {
                HStack(spacing: 10) {
                    if model.isOpenClaw { OpenClawMark().frame(width: 44, height: 44) }
                    else { WornAppIcon(side: 44) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.gatewayName).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                            .lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 6) {
                            Circle().fill(model.dotColor).frame(width: 8, height: 8)
                            Text(model.rosterCount > 0 ? model.statusPieces.prefix(2).joined(separator: " · ") : model.stateWords)
                                .lineLimit(1).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(SettingsWords.gatewayCardLabel(name: model.gatewayName, status: model.statusLine, host: model.host))
                .accessibilityHint(SettingsWords.gatewayCardHint)
                .accessibilityAddTraits(.isButton)
            }.margins(.leading, 12).margins(.trailing, 2).margins(.vertical, 0)
        } else {
            contentConfiguration = UIHostingConfiguration {
                Label(row.title, systemImage: "gearshape").font(Font.hq(.subheadline, weight: .medium))
                    .foregroundStyle(Color.hqLabel).padding(.horizontal, 12).frame(height: 42)
                    .background(Color(uiColor: HQPalette.fill3), in: Capsule())
                    .accessibilityAddTraits(.isButton)
            }.margins(.leading, 0).margins(.trailing, 12).margins(.vertical, 0)
        }
    }

    override var isHighlighted: Bool {
        didSet { backgroundColor = isHighlighted ? HQPalette.cellPressed : HQPalette.lifted }
    }
}
