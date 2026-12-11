// [mac-tools] Owner 2026-11-09 (the Tools sketch, "go ahead with what you sketched"): Files and Changes on the Mac are
// a table, as the Finder's list view, not a phone's grouped cards. A path trail and the columns' names stay at the
// top, the rows are one compact line each (the file's name, then its kind; a change's status and its lines), a folder
// opens in place, and the file on show beside the table keeps its row marked. The bot's pop-up and the folder's menu
// are in the bar. The parts here are drawn by `MoreWorkspaceController` when it is that table (`isTable`).
//
// Hermes lists a folder as names and "is a folder" only (`/api/fs/list`): there is no size or date to show, so the
// columns are Name and Kind.

import UIKit

@MainActor enum MacFilesTable {
    static var rowHeight: CGFloat { HQFont.scaled(30).rounded() }
    static var trailHeight: CGFloat { HQFont.scaled(34).rounded() }
    static var columnsHeight: CGFloat { HQFont.scaled(24).rounded() }
    static let margin: CGFloat = MacIdiom.pt(16)
    /// The glyph's room before a name.
    static var glyph: CGFloat { HQFont.scaled(26).rounded() }
    /// The trailing columns. Files: Kind. Changes: Status, Lines. Each widens with the table, between two limits.
    enum Column {
        case kind, status, lines
        /// `need`: the widest kind word listed (`MacFilesTable.kindNeed`), when known.
        func width(in table: CGFloat, need: CGFloat? = nil) -> CGFloat {
            let (share, least, most): (CGFloat, CGFloat, CGFloat) = switch self {
            case .kind: (0.24, 112, 260)
            case .status: (0.16, 84, 190)
            // [macpass-tools 2026-11-14] 72 at the least cut a big change's count to "+1000 −10…" at 900 wide: the
            // least now holds two four-figure counts ("+1000 −1000") at the standard text size.
            case .lines: (0.15, 104, 160)
            }
            let width = min(HQFont.scaled(most), max(HQFont.scaled(least), table * share))
            // [Mac UI check 2026-11-13] In a narrow list (a file open beside it) Kind kept its least width and squeezed
            // Name to a few letters: the kind gives way first (a long one is cut at its end), never past a third.
            // [macpass r4 tools] A third (82 pt at 900 wide with a file open) cut "QuickTime Movie" to "QuickTime…": the
            // kind may take what its widest word listed needs, up to 55% of the row, and the name keeps the rest.
            if self == .kind {
                let need = need ?? 0
                return min(max(width, need), max(table / 3, min(need, table * 0.55))).rounded()
            }
            // [macpass-tools 2026-11-14] Changes beside an open diff: Status and Lines at their least took the whole
            // narrow list and the file's name was gone. Each gives way to a quarter, so the name keeps half.
            return min(width, table / 4).rounded()
        }
    }

    static var text: UIFont { HQFont.preferred(.subheadline) }
    /// [type] A row's name: callout, every Mac list's row title (Sessions, Jobs, Tasks, Artifacts); its columns `text`.
    static var name: UIFont { HQFont.preferred(.callout) }
    static var detail: UIFont { HQFont.preferred(.footnote) }

    /// The room the widest of `kinds` needs in the Kind column (its words in `text`).
    static func kindNeed(_ kinds: [String]) -> CGFloat {
        let font = text
        return ceil(kinds.reduce(0) { max($0, ($1 as NSString).size(withAttributes: [.font: font]).width) }) + 4
    }

    /// Every other row's faint band in the skin's own ink hue, inset and rounded as the selection's box is.
    nonisolated static let stripe = UIColor { @Sendable traits in
        HQPalette.label.resolvedColor(with: traits).withAlphaComponent(HQAlpha.steps[1])
    }

    /// Where the trailing columns start in a row `width` wide: each column's leading x, left to right.
    static func columns(_ columns: [Column], in width: CGFloat, kindNeed: CGFloat? = nil) -> (starts: [CGFloat], widths: [CGFloat]) {
        let widths = columns.map { $0.width(in: width, need: kindNeed) }
        var x = width - margin - ScrollBarLane.listTrailing - widths.reduce(0, +)
        return (widths.map { w in defer { x += w }; return x }, widths)
    }
}

// MARK: - A row

final class MacFileRowCell: UITableViewCell {
    private let icon = UIImageView()
    private let nameLabel = UILabel()
    private let columnLabels = [UILabel(), UILabel()]
    private let additionsLabel = UILabel()
    private var fullPath: String?
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var columns: [MacFilesTable.Column] = []
    /// The listed kinds' widest word (`MacFilesTable.kindNeed`), as the columns' names over the rows use it.
    var kindNeed: CGFloat? { didSet { if kindNeed != oldValue { setNeedsLayout() } } }
    var striped = false { didSet { if striped != oldValue { setNeedsUpdateConfiguration() } } }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        icon.contentMode = .center
        nameLabel.lineBreakMode = .byTruncatingMiddle
        nameLabel.adjustsFontForContentSizeCategory = true
        spinner.hidesWhenStopped = true
        spinner.transform = CGAffineTransform(scaleX: 0.7, y: 0.7)
        for view in [icon, nameLabel, spinner, additionsLabel] + columnLabels { contentView.addSubview(view) }
        for label in columnLabels {
            label.lineBreakMode = .byTruncatingTail
            label.adjustsFontForContentSizeCategory = true
        }
        #if targetEnvironment(macCatalyst)
        let tip = UIToolTipInteraction()
        tip.delegate = self
        addInteraction(tip)
        #endif
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// `columns`: each trailing column's words and width, left to right (at most two).
    func set(symbol: String, tint: UIColor, name: NSAttributedString, columns: [(NSAttributedString, MacFilesTable.Column)], busy: Bool, fullPath: String? = nil, additions: NSAttributedString? = nil) {
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: MacFilesTable.text))
        icon.tintColor = tint
        icon.isHidden = busy
        if busy { spinner.startAnimating() } else { spinner.stopAnimating() }
        self.fullPath = fullPath
        nameLabel.attributedText = name
        additionsLabel.attributedText = additions
        additionsLabel.isHidden = additions == nil
        self.columns = columns.map(\.1)
        for (index, label) in columnLabels.enumerated() {
            label.isHidden = index >= columns.count
            label.attributedText = index < columns.count ? columns[index].0 : nil
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // [macpass r4 tools] The columns are laid out on the row's whole width, as the columns' names over them are:
        // the content view is a few points narrower, and Kind's words sat 6 pt left of "Kind" in a wide window.
        let bounds = self.bounds
        let shift = contentView.frame.minX
        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func place(_ view: UIView, x: CGFloat, width: CGFloat) {
            view.frame = CGRect(x: (rightToLeft ? bounds.width - x - width : x) - shift, y: 0, width: max(0, width),
                                height: contentView.bounds.height)
        }
        let margin = MacFilesTable.margin, glyph = MacFilesTable.glyph
        let (starts, widths) = MacFilesTable.columns(columns, in: bounds.width, kindNeed: kindNeed)
        place(icon, x: margin, width: glyph - 6)
        spinner.center = icon.center
        let nameEnd = (starts.first ?? bounds.width - margin - ScrollBarLane.listTrailing) - dp(10)
        place(nameLabel, x: margin + glyph, width: nameEnd - margin - glyph)
        for (index, x) in starts.enumerated() {
            let width = widths[index] - (index == starts.count - 1 ? 0 : 8)
            let label = columnLabels[index]
            label.textAlignment = columns[index] == .lines ? (rightToLeft ? .left : .right) : .natural
            if columns[index] == .lines, !additionsLabel.isHidden {
                let half = width * 0.5
                additionsLabel.textAlignment = label.textAlignment
                place(additionsLabel, x: x, width: half - 3)
                place(label, x: x + half + 3, width: half - 3)
            } else {
                place(label, x: x, width: width)
            }
        }
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        #if targetEnvironment(macCatalyst)
        var background = MacListFocus.background(self, state)
        if !state.isSelected, !state.isHighlighted, !state.isFocused, striped {
            background.backgroundColor = MacFilesTable.stripe
            background.backgroundInsets = MacSelection.insets
            background.cornerRadius = MacSelection.radius
        }
        background.backgroundInsets.trailing += ScrollBarLane.listTrailing
        backgroundConfiguration = background
        #endif
    }
}

#if targetEnvironment(macCatalyst)
extension MacFileRowCell: UIToolTipInteractionDelegate {
    func toolTipInteraction(_ interaction: UIToolTipInteraction, configurationAt point: CGPoint) -> UIToolTipConfiguration? {
        let frame = nameLabel.convert(nameLabel.bounds, to: self)
        guard let fullPath, frame.contains(point), let name = nameLabel.attributedText,
              ceil(name.size().width) > nameLabel.bounds.width else { return nil }
        return UIToolTipConfiguration(toolTip: fullPath, in: frame)
    }
}
#endif


// MARK: - The trail and the columns' names

/// The table's sticky top: the folder's trail (each folder a button back to it), what is listed ("12 items"), and
/// under them the columns' names over a hairline.
final class MacFilesHeaderView: UIView {
    struct Crumb { var name: String; var path: String?; var tip: String? = nil }

    var onCrumb: ((String) -> Void)?
    private let scroll = UIScrollView()
    private let trail = UIStackView()
    private let countLabel = UILabel()
    private let nameTitle = UILabel()
    private let columnTitles = [UILabel(), UILabel()]
    private let line = UIView()
    private var columns: [MacFilesTable.Column] = []
    var kindNeed: CGFloat? { didSet { if kindNeed != oldValue { setNeedsLayout() } } }
    private var showsColumns = true
    private var crumbPath: [String] = []
    private var revealTrailEnd = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = HQPalette.page
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceHorizontal = false
        SideWheel.install(on: scroll)   // feel list D32: a plain mouse's wheel reaches a long trail's first folders
        trail.axis = .horizontal
        trail.alignment = .center
        trail.spacing = 0
        scroll.addSubview(trail)
        countLabel.font = MacFilesTable.detail
        countLabel.textColor = HQPalette.label2
        countLabel.textAlignment = .right
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.accessibilityIdentifier = "workspace.count"
        line.backgroundColor = HQPalette.separator
        for label in [nameTitle] + columnTitles {
            label.font = MacFilesTable.detail.pagesWeight(.medium)
            label.textColor = HQPalette.label2
            label.adjustsFontForContentSizeCategory = true
        }
        nameTitle.text = "Name"
        for view in [scroll, countLabel, nameTitle, line] + columnTitles { addSubview(view) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func refreshFonts() {
        countLabel.font = MacFilesTable.detail
        for label in [nameTitle] + columnTitles { label.font = MacFilesTable.detail.pagesWeight(.medium) }
        setNeedsLayout()
    }

    static func height(columns: Bool) -> CGFloat { MacFilesTable.trailHeight + (columns ? MacFilesTable.columnsHeight : 0) }

    func set(crumbs: [Crumb], count: String, columns: [(String, MacFilesTable.Column)]?) {
        let nextPath = crumbs.map { $0.path ?? $0.name }
        if nextPath != crumbPath {
            revealTrailEnd = true
            crumbPath = nextPath
        }
        trail.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (index, crumb) in crumbs.enumerated() {
            let last = index == crumbs.count - 1
            if index > 0 {
                let arrow = UIImageView(image: UIImage(systemName: "chevron.right",
                                                       withConfiguration: UIImage.SymbolConfiguration(font: HQFont.preferred(.caption2), scale: .small)))
                arrow.tintColor = HQPalette.label3
                arrow.setContentHuggingPriority(.required, for: .horizontal)
                trail.addArrangedSubview(arrow)
            }
            var config = UIButton.Configuration.plain()
            config.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(6), bottom: dp(4), trailing: dp(6))
            config.attributedTitle = AttributedString(crumb.name, attributes: AttributeContainer([
                .font: last ? MacFilesTable.text.pagesWeight(.semibold) : MacFilesTable.text,
                .foregroundColor: last ? HQPalette.label : HQPalette.label2]))
            if index == 0 {
                config.image = UIImage(systemName: "folder")
                config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: MacFilesTable.text, scale: .medium)
                config.imagePadding = MacFilesTable.glyph - 20
                config.baseForegroundColor = HQPalette.tint
            }
            config.titleLineBreakMode = .byTruncatingMiddle
            let button = UIButton(configuration: config).hqPad()
            button.isUserInteractionEnabled = !last && crumb.path != nil
            button.accessibilityIdentifier = "workspace.crumb.\(index)"
            button.accessibilityLabel = crumb.name
            if let path = crumb.path {
                button.toolTip = crumb.tip ?? path
                button.addAction(UIAction { [weak self] _ in self?.onCrumb?(path) }, for: .primaryActionTriggered)
                // [Mac AAA 2026-11-16] A crumb that goes somewhere answers the pointer, as a row does: a named folder is
                // wider than the small buttons the window's hover reaches by itself, so "site" lay dead under the pointer
                // (a census of the running app).
                #if targetEnvironment(macCatalyst)
                if button.isUserInteractionEnabled { PointerEffects.surface(button, radius: MacSelection.radius) }
                #endif
            }
            button.widthAnchor.constraint(lessThanOrEqualToConstant: dp(220)).isActive = true
            trail.addArrangedSubview(button)
        }
        countLabel.text = count
        showsColumns = columns != nil
        self.columns = columns?.map(\.1) ?? []
        for (index, label) in columnTitles.enumerated() {
            label.isHidden = index >= (columns?.count ?? 0)
            label.text = index < (columns?.count ?? 0) ? columns?[index].0 : nil
        }
        nameTitle.isHidden = !showsColumns
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let margin = MacFilesTable.margin, top = MacFilesTable.trailHeight
        let rightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
        func flip(_ rect: CGRect) -> CGRect {
            rightToLeft ? CGRect(x: bounds.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height) : rect
        }
        let trailing = margin + ScrollBarLane.listTrailing
        let countWidth = min(bounds.width * 0.4, ceil(countLabel.intrinsicContentSize.width))
        countLabel.frame = flip(CGRect(x: bounds.width - trailing - countWidth, y: 0, width: countWidth, height: top))
        // The crumbs' own 6 pt inset puts the first glyph on the rows' margin.
        let room = bounds.width - (margin - 6) - trailing - countWidth - (countWidth > 0 ? 10 : 0)
        let previousX = scroll.contentOffset.x
        let previousEnd = rightToLeft ? 0 : max(0, scroll.contentSize.width - scroll.bounds.width)
        scroll.frame = flip(CGRect(x: margin - dp(6), y: 0, width: max(0, room), height: top))
        let fitted = trail.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        trail.frame = CGRect(x: 0, y: 0, width: fitted.width, height: top)
        scroll.contentSize = CGSize(width: fitted.width, height: top)
        let maxX = max(0, fitted.width - scroll.bounds.width)
        let followEnd = revealTrailEnd || abs(previousX - previousEnd) < 1
        scroll.contentOffset.x = followEnd ? (rightToLeft ? 0 : maxX) : min(maxX, max(0, previousX))
        if scroll.bounds.width > 0 { revealTrailEnd = false }
        let pixel = HQShape.pixel(traitCollection.displayScale)
        line.frame = CGRect(x: 0, y: bounds.height - pixel, width: bounds.width, height: pixel)
        guard showsColumns else { return }
        let height = bounds.height - top
        let (starts, widths) = MacFilesTable.columns(columns, in: bounds.width, kindNeed: kindNeed)
        let nameEnd = (starts.first ?? bounds.width - trailing) - dp(10)
        nameTitle.frame = flip(CGRect(x: margin + MacFilesTable.glyph, y: top, width: max(0, nameEnd - margin - MacFilesTable.glyph), height: height - 2))
        for (index, x) in starts.enumerated() {
            columnTitles[index].textAlignment = columns[index] == .lines ? (rightToLeft ? .left : .right) : .natural
            columnTitles[index].frame = flip(CGRect(x: x, y: top, width: widths[index], height: height - 2))
        }
    }
}

// MARK: - The bar's leading words and pop-up

/// A tool's bar on the Mac: its name, then (when there is something to pick) a pop-up beside it, as Kanban's board.
@MainActor enum MacToolBar {
    static func lead(title: String, popUp: UIView?) -> UIBarButtonItem {
        let label = UILabel()
        label.font = MacType.pageTitle
        label.textColor = HQPalette.label
        label.adjustsFontForContentSizeCategory = true
        label.text = title
        label.accessibilityTraits = .header
        label.setContentHuggingPriority(.required, for: .horizontal)
        // Align tool title to `MacCanvas.pageLeading` (UIKit starts bar items ~5.5 pt from the edge). [mac-ui-audit
        // 2026-12-04] A fixed lead, not the stack's layout margins: the bar didn't honour those, and "Artifacts" stood
        // 4.5 pt left of "Sessions" and "Jobs" (measured, 7 px apart).
        let lead = UIView()
        lead.isUserInteractionEnabled = false
        lead.widthAnchor.constraint(equalToConstant: max(0, MacCanvas.pageLeading - (MacIdiom.on ? 6.5 : 5.5))).isActive = true   // [mac-idiom] 6.5 measured
        let stack = UIStackView(arrangedSubviews: [lead, label] + (popUp.map { [$0] } ?? []))
        stack.spacing = dp(12)
        stack.setCustomSpacing(0, after: lead)
        stack.alignment = .center
        let item = UIBarButtonItem(customView: stack)
        item.hidesSharedBackground = true   // words and a pop-up on the bar, not a glass button
        return item
    }

    static func popUp(identifier: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.imagePlacement = .trailing
        config.imagePadding = MacPopUpInsets.chevronGap
        config.contentInsets = MacPopUpInsets.content()   // [popup-room]
        config.cornerStyle = .fixed
        config.background.cornerRadius = MacField.radius
        config.background.strokeWidth = 1
        config.background.strokeColor = MacPush.stroke
        config.background.backgroundColor = MacPush.fill
        config.titleLineBreakMode = .byTruncatingMiddle
        config.image = UIImage(systemName: "chevron.up.chevron.down",
                               withConfiguration: MacGlyph.accessory(weight: .semibold))
        let button = UIButton(configuration: config).hqPad()
        button.showsMenuAsPrimaryAction = true
        button.tintColor = HQPalette.label2
        button.accessibilityIdentifier = identifier
        button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.heightAnchor.constraint(equalToConstant: MacForm.controlHeight).isActive = true
        button.widthAnchor.constraint(lessThanOrEqualToConstant: dp(220)).isActive = true
        return button
    }

    static func setTitle(_ title: String, on button: UIButton) {
        button.configuration?.attributedTitle = AttributedString(title, attributes: AttributeContainer([
            .font: HQFont.preferred(.subheadline), .foregroundColor: HQPalette.label]))
    }
}

// MARK: - Back in place

/// [macpass-tools] A page that opens folders in place (Files' table): View › Back, ⌘[ and Escape go up one folder
/// while it shows one under its root, before they go back on the page's stack (`KeyCommands.backStack`).
@MainActor protocol InPlaceBack: AnyObject {
    var canGoBackInPlace: Bool { get }
    func goBackInPlace()
}
