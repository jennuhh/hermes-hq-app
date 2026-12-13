import UIKit

extension DrawerChatFilter {
    var title: String {
        switch self {
        case .needsYou: "Needs You"
        case .working: "Working"
        case .unread: "Unread"
        case .drafts: "Drafts & Unsent"
        case .archived: "Archived"
        case .otherApps: "Other Apps"
        case .runs: "Background & Scheduled Runs"
        }
    }

    var symbol: String {
        switch self {
        case .needsYou: "hand.raised.fill"
        case .working: "circle.dotted"
        case .unread: "envelope.fill"
        case .drafts: "square.and.pencil"
        case .archived: "archivebox"
        case .otherApps: "bubble.left.and.bubble.right"
        case .runs: "gearshape.2"
        }
    }

    var color: UIColor {
        switch self {
        case .needsYou: HQPalette.orange
        case .working: SessionStrip.workingColor
        default: HQPalette.tint
        }
    }
}

/// Search replaces the activity controls, so the list keeps the same height as the keyboard opens.
final class DrawerToolbar: UIView, UITextFieldDelegate {
    let more = UIButton(type: .system)
    private let search = UIButton(type: .system)
    private let cancel = UIButton(type: .system)
    private let field = UISearchTextField()
    private let bar = UIStackView()
    private let countsBar = UIStackView()
    private let searchBar = UIStackView()
    private let filters: [DrawerChatFilter] = [.needsYou, .working, .unread]
    private var counts: [DrawerChatFilter: Int] = [:]
    private var selected: DrawerChatFilter?
    private var compact = false
    var onPick: ((DrawerChatFilter) -> Void)?
    var onBegin: (() -> Void)?
    var onSearch: (() -> Void)?
    var searching: Bool { !searchBar.isHidden }
    var query: String { (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

    init() {
        super.init(frame: .zero)
        for (button, name, label, id) in [(search, "magnifyingglass", "Search chats", "search"),
                                          (more, "ellipsis", "More chat options", "more"),
                                          (cancel, "xmark", "Cancel search", "cancel-search")] {
            button.setImage(UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .medium)), for: .normal)
            button.tintColor = HQPalette.label
            button.accessibilityLabel = label
            button.accessibilityIdentifier = "bot-chats-drawer." + id
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        }
        search.addAction(UIAction { [weak self] _ in self?.beginSearch() }, for: .primaryActionTriggered)
        cancel.addAction(UIAction { [weak self] _ in self?.endSearch() }, for: .primaryActionTriggered)
        more.showsMenuAsPrimaryAction = true
        field.font = HQFont.preferred(.body)
        field.adjustsFontForContentSizeCategory = true
        field.returnKeyType = .search
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.delegate = self
        field.accessibilityIdentifier = "bot-chats-drawer.query"
        field.addAction(UIAction { [weak self] _ in self?.onSearch?() }, for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countsBar.spacing = 4
        countsBar.distribution = .fillProportionally
        for filter in filters {
            let button = UIButton(type: .system)
            button.addAction(UIAction { [weak self] _ in self?.onPick?(filter) }, for: .primaryActionTriggered)
            button.accessibilityIdentifier = "bot-chats-drawer.filter." + filter.rawValue
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.8
            countsBar.addArrangedSubview(button)
        }
        [search, countsBar, more].forEach(bar.addArrangedSubview)
        [field, cancel].forEach(searchBar.addArrangedSubview)
        searchBar.isHidden = true
        for stack in [bar, searchBar] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: stack === bar ? 6 : 16),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
                stack.topAnchor.constraint(equalTo: topAnchor),
                stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        searchBar.alignment = .center
        cancel.heightAnchor.constraint(equalToConstant: 44).isActive = true
        field.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        heightAnchor.constraint(equalToConstant: 44).isActive = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: DrawerToolbar, _) in
            view.render()
        }
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func beginSearch() {
        if !searching {
            bar.isHidden = true
            searchBar.isHidden = false
            onBegin?()
            layoutIfNeeded()
        }
        field.becomeFirstResponder()
    }

    func restoreSearch(_ query: String?) {
        field.resignFirstResponder()
        field.text = query
        searchBar.isHidden = query == nil
        bar.isHidden = query != nil
    }

    func endSearch() {
        restoreSearch(nil)
        onSearch?()
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }

    func update(counts: [DrawerChatFilter: Int], selected: DrawerChatFilter?, placeholder: String) {
        field.placeholder = placeholder
        guard counts != self.counts || selected != self.selected else { return }
        self.counts = counts
        self.selected = selected
        render()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let compact = bounds.width < 375 || traitCollection.preferredContentSizeCategory > .large ||
            filters.contains { counts[$0, default: 0] > 9 }
        if self.compact != compact {
            self.compact = compact
            render()
        }
    }

    private func render() {
        for (kind, view) in zip(filters, countsBar.arrangedSubviews) {
            guard let button = view as? UIButton else { continue }
            let picked = selected == kind
            let count = counts[kind, default: 0]
            let ink = count == 0 && !picked ? HQPalette.label2 : kind.color
            let number = count > 99 ? "99+" : String(count)
            var config = UIButton.Configuration.plain()
            config.title = compact ? number : "\(kind.title) \(number)"
            config.image = compact ? UIImage(systemName: kind.symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)) : nil
            config.imagePadding = 5
            config.contentInsets = .init(top: 0, leading: 3, bottom: 0, trailing: 3)
            config.titleLineBreakMode = .byClipping
            config.baseForegroundColor = picked ? HQPalette.label : (count == 0 ? HQPalette.label2 : HQPalette.label)
            config.background.cornerRadius = 16
            config.background.backgroundInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
            config.background.backgroundColor = ink.withAlphaComponent(picked ? 0.23 : count > 0 ? 0.1 : 0.065)
            config.background.strokeColor = picked ? ink : .clear
            config.background.strokeWidth = picked ? 1 : 0
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = HQFont.preferred(.footnote).pagesWeight(picked || count > 0 ? .semibold : .regular)
                return result
            }
            button.configuration = config
            button.accessibilityLabel = "\(kind.title), \(count)"
            button.accessibilityTraits = picked ? [.button, .selected] : .button
        }
    }
}
