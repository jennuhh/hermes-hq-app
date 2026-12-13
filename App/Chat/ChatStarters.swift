import UIKit

/// An empty chat can offer a draft before the first turn. Use only the bot's
/// introduction and the current project. Never copy another chat into this one.
struct ChatStarter: Equatable {
    let title: String
    let symbol: String
    let draft: String

    static func suggestions(bot: String, role: String?, about: String?, inProject: Bool) -> [Self] {
        let plan = Self(title: "Plan my day", symbol: "checklist",
                        draft: "Help me plan today. Ask what’s on my list, then suggest what to tackle first and why.")
        let update = Self(title: "Draft a project update", symbol: "envelope",
                          draft: "Help me write a short project update. Ask what changed, what’s blocked and what comes next.")
        let notes = Self(title: "Summarize my notes", symbol: "doc.text.fill",
                         draft: "Summarize the notes I share into key decisions, open questions and next steps.")
        let review = Self(title: "Review recent changes", symbol: "plus.forwardslash.minus",
                          draft: "Review recent changes in this project. Flag possible regressions and missing tests. Leave the files unchanged.")
        let next = Self(title: "Pick the next step", symbol: "checklist",
                        draft: "Help me decide what to do next on this project. Ask what matters most and suggest a concrete first step.")
        let compare = Self(title: "Compare my options", symbol: "rectangle.split.2x1",
                           draft: "Help me compare my options. Ask what I’m choosing between and which tradeoffs matter most.")
        let words = Set([bot, role, about].compactMap { $0 }.joined(separator: " ")
            .lowercased().split { !$0.isLetter }.map(String.init))
        if !words.isDisjoint(with: ["code", "coding", "developer", "engineering", "builds", "software"]) {
            return [review, Self(title: "Make a test plan", symbol: "checklist",
                                 draft: "Help me design a test plan for a change. Ask about the feature and the risks first."),
                    Self(title: "Explain the code", symbol: "doc.text.fill",
                         draft: "Walk me through the code I share. Explain the main flow, assumptions and edge cases.")]
        }
        if inProject {
            return [next, Self(title: "Summarize this project", symbol: "folder.fill",
                               draft: "Give me an overview of this project, its main files and what I should read first."), update]
        }
        if !words.isDisjoint(with: ["research", "researcher", "analysis", "analyst", "reading"]) {
            return [compare, Self(title: "Check a claim", symbol: "magnifyingglass",
                                  draft: "Help me check a claim. Ask me for the claim and its source, then separate the evidence from assumptions."), notes]
        }
        if !words.isDisjoint(with: ["notes", "meetings", "notetaker"]) {
            return [notes, Self(title: "Find action items", symbol: "checklist",
                                draft: "Turn the notes I share into action items. Include owners and dates only when the notes mention them."), update]
        }
        if !words.isDisjoint(with: ["writing", "write", "writer", "editor", "email", "replies"]) {
            if words.contains("planning") { return [plan, update, notes] }
            return [update, Self(title: "Polish a draft", symbol: "square.and.pencil",
                draft: "Help me tighten a draft while keeping my voice. Ask me for the text and who will read it."), notes]
        }
        return [plan, compare, notes]
    }
}

/// Three plain action rows. Their labels wrap and the accessory stays at the trailing edge.
final class ChatStartersView: UIView {
    var onPick: ((ChatStarter) -> Void)?

    init(_ suggestions: [ChatStarter]) {
        super.init(frame: .zero)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        // The outer stack can collapse this entire group as the keyboard rises.
        let bottom = stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        bottom.priority = .init(999)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            bottom,
        ])
        let rule = UIView()
        rule.backgroundColor = ChatPalette.separator
        rule.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
        stack.addArrangedSubview(rule)
        stack.setCustomSpacing(8, after: rule)
        let colors = [ChatPalette.orange, ChatPalette.green, ChatPalette.tint]
        for (index, item) in suggestions.enumerated() {
            let row = UIButton(configuration: .plain()).hqPad()
            row.accessibilityIdentifier = "chat.intro.starter.\(index)"
            row.accessibilityLabel = item.title
            row.accessibilityHint = "Fills the message box for you to edit."
            row.addAction(UIAction { [weak self] _ in self?.onPick?(item) }, for: .touchUpInside)
            let icon = UIImageView(image: UIImage(systemName: item.symbol))
            icon.tintColor = Theme.inkIcons == .plain ? ChatPalette.label : colors[index % colors.count]
            icon.preferredSymbolConfiguration = .init(textStyle: .body)
            icon.contentMode = .scaleAspectFit
            let label = UILabel()
            label.font = HQFont.preferred(.body)
            label.adjustsFontForContentSizeCategory = true
            label.text = item.title
            label.textColor = ChatPalette.label
            label.numberOfLines = 0
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            let arrow = UIImageView(image: UIImage(systemName: "arrow.up.right"))
            arrow.tintColor = ChatPalette.label2
            arrow.preferredSymbolConfiguration = .init(textStyle: .subheadline)
            arrow.contentMode = .scaleAspectFit
            let content = UIStackView(arrangedSubviews: [icon, label, arrow])
            content.isUserInteractionEnabled = false
            content.alignment = .center
            content.spacing = 12
            content.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(content)
            NSLayoutConstraint.activate([
                icon.widthAnchor.constraint(equalToConstant: 24),
                arrow.widthAnchor.constraint(equalToConstant: 18),
                content.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                content.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                content.centerYAnchor.constraint(equalTo: row.centerYAnchor),
                content.topAnchor.constraint(greaterThanOrEqualTo: row.topAnchor, constant: 8),
                row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52),
            ])
            row.configurationUpdateHandler = { button in button.alpha = button.isHighlighted ? 0.5 : 1 }
            stack.addArrangedSubview(row)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}
