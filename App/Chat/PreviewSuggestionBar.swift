import UIKit

/// Compact links above the composer. Each opens or dismisses independently. Phone and iPad keep one scrollable
/// line so four links and the onscreen keyboard still leave room to read the conversation.
@MainActor final class PreviewSuggestionBar: UIView {
    var onOpen: ((String) -> Void)?
    var onDismiss: ((PreviewSuggestion) -> Void)?

    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private(set) var items: [PreviewSuggestion] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "composer.previews"
        stack.axis = DeviceWord.isMac ? .vertical : .horizontal
        stack.spacing = DeviceWord.isMac ? 0 : dp(6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        if DeviceWord.isMac {
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        } else {
            scroll.showsHorizontalScrollIndicator = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            addSubview(scroll)
            scroll.addSubview(stack)
            let content = scroll.contentLayoutGuide
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
                scroll.topAnchor.constraint(equalTo: topAnchor),
                scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
                stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                stack.topAnchor.constraint(equalTo: content.topAnchor),
                stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
            ])
        }
        registerForTraitChanges([ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) { (bar: PreviewSuggestionBar, _) in
            bar.rebuild()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func show(_ links: [PreviewSuggestion]) {
        guard items != links else { return }
        items = links
        rebuild()
        scroll.setContentOffset(.zero, animated: false)
    }

    private func rebuild() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let mac = DeviceWord.isMac
        if mac { style(stack) }
        for (index, item) in items.enumerated() {
            let row = UIStackView()
            stack.addArrangedSubview(row)
            if !mac {
                style(row)
                // A glimpse of the next item indicates that more links are available.
                row.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: items.count > 1 ? 0.88 : 1).isActive = true
            }
            let size = mac ? MacCanvas.accessoryTargetSize : 44
            var config = UIButton.Configuration.plain()
            config.title = item.label
            let symbol: String
            switch item {
            case .web: symbol = "globe"
            case .html: symbol = "doc.richtext"
            }
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small))
            config.imagePadding = dp(7)
            config.contentInsets = NSDirectionalEdgeInsets(top: dp(4), leading: dp(12), bottom: dp(4), trailing: dp(4))
            config.titleLineBreakMode = .byTruncatingMiddle
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
                var output = input
                output.font = HQFont.preferred(.footnote)
                return output
            }
            config.baseForegroundColor = ChatPalette.label
            let open = UIButton(configuration: config).hqPad()
            open.contentHorizontalAlignment = .leading
            open.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            open.accessibilityIdentifier = "composer.preview.open.\(index)"
            open.accessibilityLabel = "Preview \(item.target)"
            open.toolTip = item.target
            open.addAction(UIAction { [weak self] _ in self?.onOpen?(item.target) }, for: .primaryActionTriggered)

            var close = UIButton.Configuration.plain()
            close.baseForegroundColor = ChatPalette.label2
            close.image = UIImage(systemName: "xmark", withConfiguration: mac ? MacGlyph.close() : UIImage.SymbolConfiguration(textStyle: .footnote))
            close.contentInsets = .zero
            let dismiss = UIButton(configuration: close).hqPad()
            dismiss.accessibilityLabel = "Dismiss preview for \(item.label)"
            dismiss.accessibilityIdentifier = "composer.preview.dismiss.\(index)"
            dismiss.toolTip = "Dismiss Preview"
            dismiss.addAction(UIAction { [weak self] _ in self?.onDismiss?(item) }, for: .primaryActionTriggered)
            row.addArrangedSubview(open)
            row.addArrangedSubview(dismiss)
            dismiss.widthAnchor.constraint(equalToConstant: size).isActive = true
            let floor = row.heightAnchor.constraint(greaterThanOrEqualToConstant: size)
            floor.priority = .init(999)
            floor.isActive = true
            PointerEffects.button(open)
            PointerEffects.button(dismiss)
        }
    }

    private func style(_ card: UIView) {
        card.backgroundColor = ChatPalette.promptCard
        card.layer.cornerRadius = HQShape.radius(dp(14), .card)
        card.layer.cornerCurve = .continuous
        card.clipsToBounds = true
        card.layer.borderWidth = HQShape.pixel(traitCollection.displayScale)
        card.layer.borderColor = ChatPalette.promptEdge.resolvedColor(with: traitCollection).cgColor
    }
}
