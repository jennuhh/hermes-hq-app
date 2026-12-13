#if targetEnvironment(macCatalyst)
import UIKit

/// The Mac's start page has space below the message box. Keep its bot picker and keyboard
/// focus where they are, and use the same editable drafts as an empty conversation.
final class MacChatStarters: UIView {
    private let cards: [Card]
    var onPick: ((ChatStarter) -> Void)?

    init(_ items: [ChatStarter]) {
        cards = items.enumerated().map { Card($0.element, index: $0.offset) }
        super.init(frame: .zero)
        accessibilityIdentifier = "chat.start.suggestions"
        for (card, item) in zip(cards, items) {
            addSubview(card)
            card.addAction(UIAction { [weak self] _ in self?.onPick?(item) }, for: .primaryActionTriggered)
        }
        registerForTraitChanges([ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) {
            (strip: MacChatStarters, _) in strip.superview?.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Equal-width cards where both lines fit. A narrow pane uses three short rows instead.
    /// When the composer itself drops to the foot of a short window, leave it all the room.
    func place(below box: CGRect, in room: CGRect) {
        let top = box.maxY + dp(20)
        let width = box.width
        let gap = dp(14)
        let count = CGFloat(cards.count)
        let column = floor((width - gap * (count - 1)) / max(1, count))
        let font = HQFont.preferred(.callout).pagesWeight(.medium)
        let compact = column < max(dp(172), font.pointSize * 9)
        let cellWidth = compact ? width : column
        let textWidth = cellWidth - 2 * Card.pad - (compact ? dp(70) : 0)
        guard !cards.isEmpty, textWidth >= 4 * font.pointSize else { isHidden = true; return }
        let line = ceil(font.lineHeight)
        let textHeight = cards.map { $0.measure(font: font, width: textWidth) }.max() ?? line
        let cellHeight = compact ? max(dp(52), textHeight + dp(22)) : textHeight + dp(76)
        let rowGap = dp(8)
        let height = compact ? count * cellHeight + (count - 1) * rowGap : cellHeight
        guard top + height + dp(20) <= room.maxY else { isHidden = true; return }
        isHidden = false
        frame = CGRect(x: box.minX, y: top, width: width, height: height)
        let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
        for (index, card) in cards.enumerated() {
            let i = CGFloat(index)
            let x = compact ? 0 : ((width + gap) * i / count).rounded()
            let end = compact ? width : ((width + gap) * (i + 1) / count).rounded() - gap
            card.compact = compact
            card.frame = CGRect(x: rtl ? width - end : x, y: compact ? i * (cellHeight + rowGap) : 0,
                                width: end - x, height: cellHeight)
            card.setNeedsLayout()
        }
    }

    private final class Card: UIButton {
        static let pad = dp(18)
        private let icon = UIImageView()
        private let caption = UILabel()
        private let arrow = UIImageView()
        private let accent: UIColor
        private var pointerInside = false
        var compact = false

        init(_ item: ChatStarter, index: Int) {
            let colors = [ChatPalette.orange, ChatPalette.green, ChatPalette.tint]
            accent = colors[index % colors.count]
            super.init(frame: .zero)
            hqPad()
            isAccessibilityElement = true
            accessibilityIdentifier = "chat.intro.starter.\(index)"
            accessibilityLabel = item.title
            accessibilityHint = "Fills the message box for you to edit."
            toolTip = item.draft
            caption.text = item.title
            caption.textColor = ChatPalette.label
            caption.numberOfLines = 0
            icon.image = UIImage(systemName: item.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: dp(21), weight: .medium))
            arrow.image = UIImage(systemName: "arrow.up.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: dp(16), weight: .medium))
            for child in [icon, caption, arrow] {
                child.isUserInteractionEnabled = false
                addSubview(child)
            }
            layer.cornerCurve = .continuous
            addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
            registerForTraitChanges([ThemeGenerationTrait.self, UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
                (card: Card, _) in card.paint()
            }
            paint()
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        func measure(font: UIFont, width: CGFloat) -> CGFloat {
            caption.font = font
            return ceil(caption.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let pad = Self.pad
            let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
            let y = compact ? bounds.midY : dp(30)
            icon.frame = CGRect(x: rtl ? bounds.width - pad - dp(24) : pad, y: y - dp(12), width: dp(24), height: dp(24))
            icon.contentMode = rtl ? .right : .left
            arrow.frame = CGRect(x: rtl ? pad : bounds.width - pad - dp(20), y: y - dp(10), width: dp(20), height: dp(20))
            arrow.contentMode = rtl ? .left : .right
            let textTop = compact ? 0 : dp(58)
            caption.frame = CGRect(x: pad + (compact ? dp(35) : 0), y: textTop,
                                   width: bounds.width - 2 * pad - (compact ? dp(70) : 0),
                                   height: compact ? bounds.height : bounds.height - textTop - pad)
        }

        override var isHighlighted: Bool { didSet { paint() } }
        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            paint()
        }

        @objc private func hover(_ sender: UIHoverGestureRecognizer) {
            let over = sender.state == .began || sender.state == .changed
            guard over != pointerInside else { return }
            pointerInside = over
            paint()
        }

        private func paint() {
            let active = pointerInside || isFocused
            let border = isFocused ? HQPalette.selectionRing : active ? ChatPalette.strokePrimary : ChatPalette.strokeSecondary
            layer.borderColor = border.resolvedColor(with: traitCollection).cgColor
            layer.borderWidth = isFocused ? HQShape.line(2) : HQShape.hairline
            layer.cornerRadius = HQShape.radius(dp(18), .toolCard)
            backgroundColor = isHighlighted ? HQPalette.controlActive : active ? HQPalette.controlHover :
                Backdrop.chats.showsPicture ? HQPalette.lifted : ChatPalette.fill4
            icon.tintColor = Theme.inkIcons == nil ? accent : ChatPalette.label
            arrow.tintColor = active ? ChatPalette.label : ChatPalette.label2
        }
    }
}
#endif
