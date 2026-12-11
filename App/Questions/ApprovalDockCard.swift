import UIKit

// [openclaw-look] The live approval, docked above the message box (owner 2026-12-08, the chat mockups' second sheet):
// on an OpenClaw gateway an approval that still waits is pinned over the queue card, Task progress and the box, so it
// cannot scroll away. It shows what the transcript's card showed (`PromptLayout`'s words, HQ's buttons in HQ's order:
// Reject, Always Allow…, Run) with the whole command and how long is left. Once answered it leaves, and its one line
// ("Allowed Once · …") stays in the chat as before (`ApprovalReceiptRow`). A Hermes gateway's chat keeps the card in
// the transcript; this view is never shown there.
//
// One layout, two skins: hairline card with the accent's edge in the OpenClaw Look, a filled rounder card in Native.

private nonisolated enum ApprovalDockFill {
    static let card = ThemedColor.make(\.groupedCard)
    /// The Native look's fill: the grouped page's grey in light (a white card on the white chat would not read).
    static let native = UIColor { @Sendable traits in
        (traits.userInterfaceStyle == .dark ? card : ChatPalette.grouped).resolvedColor(with: traits)
    }
}

/// [approvals] A card that just took another's place ignores taps for half a second: a second tap meant for the card
/// that went must not answer the one that came (system security prompts do the same). Kept by approval id, from when
/// it first showed on either card (the transcript's or the docked one), so scrolling back to it, a rebuild or a
/// relayout never starts it again: a card that has been up a while always takes its tap.
@MainActor enum ApprovalTapGuard {
    static let settle: TimeInterval = 0.5
    /// Ids remembered; past it the oldest half goes (only a card shown again after a thousand others would wait once
    /// more).
    static let kept = 1024
    private static var firstShown: [String: Date] = [:]

    static func shown(_ id: String, now: Date = Date()) {
        guard firstShown[id] == nil else { return }
        if firstShown.count >= kept {
            let oldest = firstShown.sorted { $0.value < $1.value }.prefix(kept / 2).map(\.key)
            for key in oldest { firstShown[key] = nil }
        }
        firstShown[id] = now
    }

    static func ready(_ id: String, now: Date = Date()) -> Bool {
        guard let at = firstShown[id] else { return true }
        return now.timeIntervalSince(at) >= settle
    }
}

final class ApprovalDockCard: UIView {
    /// A button of the card (the same taps the transcript's card sends).
    var onButton: ((_ id: String, _ button: ApprovalButton) -> Void)?
    /// The command is longer than the card shows: the whole of it, in a sheet.
    var onShowAll: ((_ id: String) -> Void)?
    /// "Expires within 1:52" for a card first seen at a time (the prompts controller's clock); "" while not known.
    var expiryLabel: ((_ firstSeen: Date) -> String)?
    /// The card's height changed by itself (a text size, the theme): the screen lays the dock out again.
    var onResize: (() -> Void)?

    private(set) var approval: ApprovalCardRow?
    var hasContent: Bool { approval != nil }

    private let box = UIView()
    private let stack = UIStackView()
    private let headRow = UIStackView()
    private let icon = UIImageView()
    private let titleLabel = UILabel()
    private let countLabel = UILabel()
    private let expiry = UILabel()
    private let lineLabel = UILabel()
    private let paper = UIControl()
    private let paperStack = UIStackView()
    private let commandLabel = UILabel()
    /// Under a command cut short, as the transcript's card draws it: more is there, and the paper shows it.
    private let showAllLabel = UILabel()
    private let reasonLabel = UILabel()
    private let buttonRow = UIStackView()
    private var buttons: [ApprovalButton: UIButton] = [:]
    private var ticker: Timer?
    private var themeWatch: NSObjectProtocol?
    private static let commandLines = 6
    /// What the width decides (measured as the transcript's card measures): the command is cut (Show All), and the
    /// buttons don't fit side by side (one under another).
    private struct Fit: Equatable { var cut = false, stacked = false }
    private var shownFit: Fit?
    private var resizeOwed = false
    private var fitMemo: (key: String, fit: Fit)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        accessibilityIdentifier = "chat.approval.dock"
        box.translatesAutoresizingMaskIntoConstraints = false
        box.layer.cornerCurve = .continuous
        box.clipsToBounds = true   // folded to zero height by the screen while no approval waits
        addSubview(box)
        stack.axis = .vertical
        stack.spacing = dp(8)
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: dp(12), leading: dp(12), bottom: dp(12), trailing: dp(12))
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)

        icon.contentMode = .center
        icon.isAccessibilityElement = false
        icon.setContentHuggingPriority(.required, for: .horizontal)
        icon.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.numberOfLines = 2
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        expiry.textAlignment = .right
        expiry.accessibilityIdentifier = "chat.approval.dock.expiry"
        expiry.setContentHuggingPriority(.required, for: .horizontal)
        expiry.setContentCompressionResistancePriority(.required, for: .horizontal)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headRow.axis = .horizontal
        headRow.alignment = .center
        headRow.spacing = dp(8)
        for part in [icon, titleLabel, countLabel, spacer, expiry] as [UIView] { headRow.addArrangedSubview(part) }
        stack.addArrangedSubview(headRow)

        lineLabel.numberOfLines = 3
        stack.addArrangedSubview(lineLabel)

        commandLabel.numberOfLines = Self.commandLines
        commandLabel.lineBreakMode = .byTruncatingTail
        commandLabel.isUserInteractionEnabled = false
        showAllLabel.text = "Show All"
        showAllLabel.isHidden = true
        showAllLabel.isAccessibilityElement = false   // the paper reads as one button ("Shows all of it")
        showAllLabel.accessibilityIdentifier = "chat.approval.dock.showAll"
        paperStack.axis = .vertical
        paperStack.spacing = dp(4)
        paperStack.isUserInteractionEnabled = false   // the paper takes the tap
        paperStack.translatesAutoresizingMaskIntoConstraints = false
        paperStack.addArrangedSubview(commandLabel)
        paperStack.addArrangedSubview(showAllLabel)
        paper.layer.cornerCurve = .continuous
        paper.addSubview(paperStack)
        paper.addAction(UIAction { [weak self] _ in
            guard let self, let approval = self.approval else { return }
            self.onShowAll?(approval.id)
        }, for: .touchUpInside)
        paper.isAccessibilityElement = true
        paper.accessibilityIdentifier = "chat.approval.dock.command"
        PointerEffects.surface(paper)
        stack.addArrangedSubview(paper)

        reasonLabel.numberOfLines = 3
        stack.addArrangedSubview(reasonLabel)

        buttonRow.spacing = dp(8)
        buttonRow.distribution = .fillEqually
        stack.addArrangedSubview(buttonRow)

        let top = stack.topAnchor.constraint(equalTo: box.topAnchor)
        top.priority = .init(999)
        // Collapsed to zero height while there is no approval: the content gives way instead of fighting the collapse.
        let bottom = stack.bottomAnchor.constraint(equalTo: box.bottomAnchor)
        bottom.priority = .init(999)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: topAnchor),
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.trailingAnchor.constraint(equalTo: trailingAnchor),
            box.bottomAnchor.constraint(equalTo: bottomAnchor),
            top, bottom,
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            paperStack.topAnchor.constraint(equalTo: paper.topAnchor, constant: dp(8)),
            paperStack.bottomAnchor.constraint(equalTo: paper.bottomAnchor, constant: -dp(8)),
            paperStack.leadingAnchor.constraint(equalTo: paper.leadingAnchor, constant: dp(10)),
            paperStack.trailingAnchor.constraint(equalTo: paper.trailingAnchor, constant: -dp(10)),
            icon.widthAnchor.constraint(equalToConstant: dp(18)),
        ])
        applyLook()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (card: ApprovalDockCard, _) in
            card.applyLook()
        }
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (card: ApprovalDockCard, _) in
            card.rebuild()
            card.onResize?()
        }
        // The look's switch, a skin or Corners changed: the edge, the corners and the buttons follow.
        themeWatch = NotificationCenter.default.addObserver(forName: Theme.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.rebuild()
                self?.onResize?()
            }
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        ticker?.invalidate()
        if let themeWatch { NotificationCenter.default.removeObserver(themeWatch) }
    }

    // MARK: State

    /// Shows `approval` (nil = none waits). Returns whether anything changed.
    @discardableResult
    func update(_ approval: ApprovalCardRow?) -> Bool {
        guard approval != self.approval else { return false }
        self.approval = approval
        rebuild()
        syncTicker()
        return true
    }

    /// Who asks, in the card's line: the room's member, else the chat's bot.
    private static func who(_ a: ApprovalCardRow) -> String {
        [a.asker, a.botName].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty } ?? "The bot"
    }

    /// "otto wants to run a command on the gateway."
    static func line(_ a: ApprovalCardRow) -> String {
        if a.expired { return PromptLayout.expiredNote(a) }
        let who = Self.who(a)
        switch a.kind {
        case .command: return "\(who) wants to run a command on the gateway."
        case .access:
            switch a.access {
            case .readWrite: return "\(who) wants to read and write a folder."
            case .read: return "\(who) wants to read a folder."
            case nil: return "\(who) wants to use a folder."
            }
        case .network: return "\(who) wants to reach a website."
        }
    }

    /// The card's own title: "Approval needed" (the transcript card's room title names the command, which the card
    /// shows whole right under it).
    static func title(_ a: ApprovalCardRow) -> String {
        if a.expired { return "Approval expired" }
        switch a.kind {
        case .command: return "Approval needed"
        case .access: return "Folder access needed"
        case .network: return "Website access needed"
        }
    }

    /// The countdown in the mockup's words: "expires in 1:52".
    static func expiryWords(_ label: String) -> String {
        if label == ApprovalExpiry.expired { return "expired" }
        return label.replacingOccurrences(of: "Expires within ", with: "expires in ")
    }

    /// The command's width and the buttons' row at the card's width `width` (the stack's 12 pt margins, the paper's
    /// 10 pt insets), read before the nested views have laid out.
    private func fit(_ a: ApprovalCardRow, width: CGFloat) -> Fit {
        let category = traitCollection.preferredContentSizeCategory
        guard width > 0 else { return Fit(cut: false, stacked: category.isAccessibilityCategory) }
        let key = "\(a.id)|\(a.expired)|\(width)|\(category.rawValue)"
        if let fitMemo, fitMemo.key == key { return fitMemo.fit }
        let rowW = width - dp(24)
        var out = Fit()
        let details = PromptLayout.approvalDetails(a)
        if !details.isEmpty {
            let font = Self.commandFont(a, category)
            out.cut = PromptLayout.clamped(PromptLayout.text(details, font, ChatPalette.label), width: rowW - dp(20),
                                           maxLines: Self.commandLines).1
        }
        // Side by side, the buttons are as wide as each other: the widest title has to fit its share of the row (the
        // transcript card's measure, less the 16 pt its wider insets add over this card's 6 + 6).
        let order = PromptLayout.buttons(a)
        let font = PromptFonts.button(category)
        let widest = order.map { PromptLayout.buttonWidth($0, approvalKind: a.kind, font: font) - 16 }.max() ?? 0
        let needed = widest * CGFloat(order.count) + buttonRow.spacing * CGFloat(max(0, order.count - 1))
        out.stacked = category.isAccessibilityCategory || needed > rowW
        fitMemo = (key, out)
        return out
    }

    private static func commandFont(_ a: ApprovalCardRow, _ category: UIContentSizeCategory) -> UIFont {
        (a.showsDescription || a.kind == .network) ? HQFont.preferred(.footnote) : PromptFonts.mono(category)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Only when what the width decides changed (a new width that cuts the command or crowds the buttons): drawn
        // again inside this pass, so no frame shows the old shape. The dock's width is set by the screen, never by its
        // content, so the second pass measures the same shape and stops. The screen's insets follow once, after.
        guard let a = approval, bounds.width > 0, fit(a, width: bounds.width) != shownFit else { return }
        rebuild()
        super.layoutSubviews()
        guard !resizeOwed else { return }
        resizeOwed = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeOwed = false
            self.onResize?()
        }
    }

    private func rebuild() {
        applyLook()
        guard let a = approval else { return }
        let category = traitCollection.preferredContentSizeCategory
        let shape = fit(a, width: bounds.width)
        shownFit = shape
        ApprovalTapGuard.shown(a.id)   // the next card in a stack takes taps only after a moment
        icon.image = UIImage(systemName: a.expired ? "clock" : "checkmark.shield",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: MacIdiom.half(15), weight: .medium))
        icon.tintColor = a.expired ? ChatPalette.label3 : ChatPalette.tint
        titleLabel.font = HQFont.face(ofSize: HQFont.preferred(.subheadline).pointSize, weight: .semibold)
        titleLabel.textColor = ChatPalette.label
        titleLabel.text = Self.title(a)
        countLabel.font = PromptFonts.tabular(.caption2, category)
        countLabel.textColor = ChatPalette.label3
        countLabel.text = a.total > 1 ? "\(a.position) / \(a.total)" : nil
        countLabel.isHidden = a.total <= 1
        expiry.font = PromptFonts.tabular(.footnote, category, cap: 24)
        expiry.textColor = ChatPalette.label2
        expiry.isHidden = a.expired
        lineLabel.font = HQFont.preferred(.footnote)
        lineLabel.textColor = a.expired ? ChatPalette.label2 : ChatPalette.label
        lineLabel.text = Self.line(a)

        let details = PromptLayout.approvalDetails(a)
        paper.isHidden = details.isEmpty
        commandLabel.font = Self.commandFont(a, category)
        commandLabel.textColor = ChatPalette.label
        commandLabel.text = details
        showAllLabel.font = HQFont.preferred(.footnote)
        showAllLabel.textColor = ChatPalette.tintText
        showAllLabel.isHidden = !shape.cut
        paper.accessibilityLabel = "\(PromptLayout.approvalMetaLabel(a)): \(details)"
        paper.accessibilityHint = "Shows all of it"
        paper.accessibilityTraits = .button

        let reason = (a.risk ?? a.description).trimmingCharacters(in: .whitespacesAndNewlines)
        let showsReason = !a.showsDescription && !reason.isEmpty && !a.expired
        reasonLabel.isHidden = !showsReason
        reasonLabel.font = HQFont.preferred(.footnote)
        reasonLabel.textColor = ChatPalette.label2
        reasonLabel.text = showsReason ? reason : nil

        // Reject | Always Allow… | Run, as wide as each other; one under another (Run first) at the largest text sizes
        // or when their titles don't fit side by side (the transcript card's rule). 44 pt tall on touch.
        let order = PromptLayout.buttons(a)
        let stacked = shape.stacked
        buttonRow.axis = stacked ? .vertical : .horizontal
        buttonRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let font = PromptFonts.button(category)
        let height = max(DeviceWord.isMac ? dp(30) : 44, ceil(font.lineHeight) + MacIdiom.pt(12))
        for kind in stacked ? order.reversed() : order {
            let button = buttons[kind] ?? makeButton(kind)
            buttons[kind] = button
            let busy = a.answering.map { Self.matches(kind, $0) } ?? false
            button.configuration = config(kind, approvalKind: a.kind, font: font, answering: busy)
            button.isEnabled = a.answering == nil || busy
            button.isUserInteractionEnabled = a.answering == nil && !a.leaving
            if kind == .more { button.menu = moreMenu(a) }
            button.constraints.filter { $0.firstAttribute == .height && $0.secondItem == nil }.forEach { $0.isActive = false }
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
            buttonRow.addArrangedSubview(button)
        }
        updateExpiry()
        accessibilityElements = [headRow, lineLabel] + (paper.isHidden ? [] : [paper]) + (reasonLabel.isHidden ? [] : [reasonLabel])
            + (stacked ? buttonRow.arrangedSubviews : buttonRow.arrangedSubviews.reversed())
        headRow.isAccessibilityElement = true
        headRow.accessibilityTraits = .header
        // Answered: the card dims while its answer goes out; the screen takes it away when the request closes.
        box.alpha = a.leaving ? 0.5 : 1
    }

    private static func matches(_ button: ApprovalButton, _ choice: ApprovalChoice) -> Bool {
        switch (button, choice) {
        case (.run, .once), (.reject, .deny), (.dismiss, .deny), (.session, .session), (.always, .always): true
        case (.more, .session), (.more, .always): true
        default: false
        }
    }

    private func makeButton(_ kind: ApprovalButton) -> UIButton {
        let button = UIButton(type: .system).hqPad()
        button.accessibilityIdentifier = "chat.approval.dock.\(kind)"
        if kind == .more {
            button.showsMenuAsPrimaryAction = true
        } else {
            button.addAction(UIAction { [weak self] _ in
                guard let self, let a = self.approval else { return }
                self.tapped(a.id, kind)
            }, for: .primaryActionTriggered)
        }
        #if targetEnvironment(macCatalyst)
        PointerEffects.button(button)
        #endif
        return button
    }

    private func config(_ kind: ApprovalButton, approvalKind: ApprovalKind, font: UIFont, answering: Bool) -> UIButton.Configuration {
        var c = UIButton.Configuration.filled()
        switch kind {
        case .run:
            c.baseBackgroundColor = ChatPalette.tintFill
            c.baseForegroundColor = ChatPalette.onTintFill
        case .more, .session, .always, .reject, .dismiss:
            c.baseBackgroundColor = ChatPalette.fill2
            c.baseForegroundColor = ChatPalette.label
        }
        if Theme.isDesktop {
            c.cornerStyle = .fixed
            c.background.cornerRadius = OCLook.radius(.control)
        } else {
            c.cornerStyle = .capsule
        }
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: dp(6), bottom: 0, trailing: dp(6))
        c.title = PromptLayout.buttonTitle(kind, approvalKind: approvalKind)
        c.titleLineBreakMode = .byTruncatingTail
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = font
            return a
        }
        if kind == .more {
            c.image = UIImage(systemName: "chevron.down",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.7, weight: .semibold))
            c.imagePlacement = .trailing
            c.imagePadding = 6
        }
        c.showsActivityIndicator = answering
        if answering { c.title = nil; c.image = nil }
        return c
    }

    private func moreMenu(_ a: ApprovalCardRow) -> UIMenu {
        var items: [UIMenuElement] = []
        let id = a.id
        if a.allowSession {
            items.append(UIAction(title: PromptLayout.buttonTitle(.session)) { [weak self] _ in self?.tapped(id, .session) })
        }
        if a.allowAlways {
            items.append(UIAction(title: PromptLayout.buttonTitle(.always)) { [weak self] _ in self?.tapped(id, .always) })
        }
        return UIMenu(children: items)
    }

    /// Only while card `id` is the one shown, open, and past its first moment on screen.
    private func tapped(_ id: String, _ kind: ApprovalButton) {
        guard let a = approval, a.id == id, a.answering == nil, !a.leaving, ApprovalTapGuard.ready(id) else { return }
        onButton?(id, kind)
    }

    // MARK: Look

    private func applyLook() {
        let look = Theme.isDesktop
        box.backgroundColor = look ? ApprovalDockFill.card : ApprovalDockFill.native
        box.layer.cornerRadius = look ? OCLook.radius(.card) : dp(DeviceWord.isMac ? 16 : 20)
        // The OpenClaw Look's card wears the accent's edge while it waits (the web's pinned approval); Native has none.
        box.layer.borderWidth = look ? 1 : 0
        let edge = approval?.expired == true ? ChatPalette.strokePrimary : ChatPalette.tint.withAlphaComponent(0.4)
        box.layer.borderColor = look ? edge.resolvedColor(with: traitCollection).cgColor : nil
        paper.backgroundColor = ChatPalette.page
        paper.layer.cornerRadius = look ? OCLook.radius(.small) : dp(10)
        let line = ChatPalette.separator.resolvedColor(with: traitCollection)
        paper.layer.borderColor = line.cgColor
        paper.layer.borderWidth = line.cgColor.alpha > 0 ? HQShape.pixel(traitCollection.displayScale) : 0
    }

    // MARK: Countdown (in place)

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncTicker()
    }

    private func syncTicker() {
        let needed = window != nil && approval != nil
        if needed, ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateExpiry() } }
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        } else if !needed {
            ticker?.invalidate()
            ticker = nil
        }
    }

    private func updateExpiry() {
        guard let a = approval else { return }
        let words = Self.expiryWords(expiryLabel?(a.firstSeen) ?? "")
        if expiry.text != words { expiry.text = words }
        headRow.accessibilityLabel = [Self.title(a), a.total > 1 ? "\(a.position) of \(a.total)" : nil, a.expired || words.isEmpty ? nil : words]
            .compactMap { $0 }.joined(separator: ", ")
    }

    #if DEBUG
    /// Tests: the buttons' words in the order drawn, and the card's lines.
    var debugButtonTitles: [String] { buttonRow.arrangedSubviews.compactMap { ($0 as? UIButton)?.configuration?.title } }
    var debugWords: (title: String?, line: String?, command: String?, expiry: String?) {
        (titleLabel.text, lineLabel.text, commandLabel.text, expiry.text)
    }
    #endif
}
