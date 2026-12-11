import UIKit

// Tapback badges under a message (ChatGatewayExtras.swift): one capsule per emoji, with a count past one, on the
// message's side and tucked in from the bubble's corner. Yours is in your bubble's colour and, with Message Reactions
// on, taps off. Frames come from the precomputed layout, like every chat row.

nonisolated struct ReactionsLayout: @unchecked Sendable {
    struct Chip {
        var frame: CGRect
        var text: NSAttributedString
        var mine: Bool
    }
    var chips: [Chip]
    var spoken: String
    /// Your badge's target (at least 44 pt), when you have one.
    var mineTap: CGRect?
}

extension TextLayout {
    nonisolated static let reactionInset: CGFloat = MacIdiom.pt(10)

    nonisolated static func reactions(_ r: ReactionsRow, gap: CGFloat, width: CGFloat, style: ChatStyle) -> RowLayout {
        let font = style.notice
        let height = ceil(font.lineHeight) + MacIdiom.pt(8)
        let side = ChatMetrics.sideInset + reactionInset
        let available = max(60, width - 2 * side)
        var chips: [ReactionsLayout.Chip] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        for chip in r.chips {
            let words = chip.count > 1 ? "\(chip.emoji) \(chip.count)" : chip.emoji
            let text = NSAttributedString(string: words, attributes: [
                .font: font, .foregroundColor: chip.mine ? ChatPalette.meText : ChatPalette.label2,
            ])
            let w = ceil(text.size().width) + dp(16)
            if x > 0, x + w > available { x = 0; y += height + dp(4) }
            chips.append(.init(frame: CGRect(x: x, y: y, width: max(height, w), height: height), text: text, mine: chip.mine))
            x += max(height, w) + 4
        }
        let rowH = y + height
        // Lines run from the message's side: yours from the trailing edge, the bot's from the leading one.
        for i in chips.indices {
            var f = chips[i].frame
            f.origin.y += gap
            f.origin.x = r.mine ? width - side - f.maxX : side + f.minX
            chips[i].frame = f
        }
        let mine = chips.first(where: \.mine).map { c in
            c.frame.insetBy(dx: -max(0, (44 - c.frame.width) / 2), dy: -max(0, (44 - c.frame.height) / 2))
        }
        return RowLayout(height: ceil(gap + rowH + dp(2)),
                         content: .reactions(ReactionsLayout(chips: chips, spoken: r.spoken, mineTap: mine)))
    }
}

final class ChatReactionsCell: ChatBaseCell {
    static let reuse = "reactions"
    private var chipViews: [(capsule: UIView, label: UILabel)] = []
    private weak var mineCapsule: UIView?
    private let tap = UIControl()
    private var hasMine = false

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        tap.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        PointerEffects.outline(tap) { [weak self] in
            guard let self, let capsule = self.mineCapsule, !capsule.isHidden, capsule.superview != nil else { return nil }
            let frame = self.tap.convert(capsule.bounds, from: capsule)
            guard frame.width > 0, frame.height > 0 else { return nil }
            return PointerEffects.Outline(rect: frame, radius: capsule.layer.cornerRadius, plate: capsule)
        }
        contentView.addSubview(tap)
        isAccessibilityElement = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (cell: ChatReactionsCell, _) in
            let border = Self.edge.resolvedColor(with: cell.traitCollection).cgColor
            for pair in cell.chipViews where !pair.capsule.isHidden { pair.capsule.layer.borderColor = border }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func configure(_ row: ChatRow, layout: RowLayout) {
        super.configure(row, layout: layout)
        guard case .reactions(let l) = layout.content else { return }
        let desktop = Theme.isDesktop
        let borderWidth = HQShape.line(desktop ? 1 : 1.5)
        let borderColor = Self.edge.resolvedColor(with: traitCollection).cgColor
        while chipViews.count < l.chips.count {
            let capsule = UIView()
            capsule.isUserInteractionEnabled = false
            let label = UILabel()
            label.textAlignment = .center
            label.isAccessibilityElement = false
            capsule.addSubview(label)
            contentView.insertSubview(capsule, belowSubview: tap)
            chipViews.append((capsule, label))
        }
        mineCapsule = nil
        for (i, pair) in chipViews.enumerated() {
            guard i < l.chips.count else {
                pair.capsule.isHidden = true
                continue
            }
            let chip = l.chips[i]
            if chip.mine, mineCapsule == nil { mineCapsule = pair.capsule }
            pair.capsule.isHidden = false
            pair.capsule.frame = chip.frame
            pair.capsule.backgroundColor = chip.mine ? ChatPalette.meBubble : ChatPalette.botBubble
            // Desktop Look: the bubbles are outlined boxes on the page, so the badge is one too (filled with the
            // bubble colour it was a chip the page's own colour, invisible in dark).
            pair.capsule.layer.cornerRadius = desktop ? min(HQShape.desktopRadius(.tag), chip.frame.height / 2) : chip.frame.height / 2   // [portal] a badge
            pair.capsule.layer.borderWidth = borderWidth
            pair.capsule.layer.borderColor = borderColor
            pair.label.frame = pair.capsule.bounds
            pair.label.attributedText = chip.text
        }
        hasMine = l.mineTap != nil
        tap.frame = l.mineTap ?? .zero
        tap.isHidden = l.mineTap == nil
        PointerEffects.outlineDidLayout(tap)
        accessibilityLabel = l.spoken
        accessibilityIdentifier = "chat.reactions"
        accessibilityTraits = .staticText
        accessibilityCustomActions = hasMine ? [UIAccessibilityCustomAction(name: "Remove Your Reaction") { [weak self] _ in
            self?.tapped()
            return true
        }] : nil
    }


    /// The badge's edge: the page's colour (a gap against the bubble), or in the Desktop Look the bubbles' outline.
    private static var edge: UIColor { Theme.isDesktop ? ChatPalette.strokeSecondary : ChatPalette.page }

    @objc private func tapped() { delegate?.chatCellRemoveReaction(rowId: rowId) }
}
