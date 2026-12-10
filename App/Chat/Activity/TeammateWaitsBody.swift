import UIKit

// Waiting on teammates card on the chat's activity shelf (Hermes 0.23.3+, `bot_delivery.list`).
// Lists unsettled `message_agent` deliveries sent by this bot, lets the user jump to the teammate's chat,
// and lets the user dismiss any row cleanly. Read-only: never resends automatically.

final class TeammateWaitsBody: UIView, ShelfMeasuredBody {
    private var revision = ShelfRevision()
    var layoutRevision: Int { revision.value }
    var onOpen: ((String) -> Void)?
    var onDismiss: ((String, BotDeliveryState) -> Void)?

    private let stack = UIStackView()
    private let list = UIStackView()
    private let notice = ShelfText.label(ShelfText.footnote, color: ChatPalette.label2, lines: 0)
    private var rows: [String: TeammateWaitRow] = [:]
    private var lastRows: [BotDeliveryRow] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.spacing = dp(6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: dp(2)),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(6)),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(6)),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(8)),
        ])
        list.axis = .vertical
        list.spacing = dp(2)
        stack.addArrangedSubview(list)
        notice.text = BotDeliveryRow.neverResentNotice
        notice.isHidden = true
        notice.accessibilityIdentifier = "chat.teammates.notice"
        let noticeWrap = UIStackView(arrangedSubviews: [notice])
        noticeWrap.layoutMargins = UIEdgeInsets(top: dp(2), left: dp(10), bottom: dp(2), right: dp(10))
        noticeWrap.isLayoutMarginsRelativeArrangement = true
        stack.addArrangedSubview(noticeWrap)
        accessibilityIdentifier = "chat.teammates.list"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func update(_ deliveries: [BotDeliveryRow], displayName: (String) -> String, now: Double) {
        lastRows = deliveries
        var h = Hasher()
        for d in deliveries {
            h.combine(d.deliveryId); h.combine(d.target); h.combine(d.state.rawValue)
            h.combine(d.statusLine); h.combine(d.preview); h.combine(d.isUnknownOutcome)
        }
        revision.note(h.finalize())

        let ids = Set(deliveries.map(\.deliveryId))
        for (id, view) in rows where !ids.contains(id) {
            view.removeFromSuperview()
            rows[id] = nil
        }
        var arranged: [UIView] = []
        for (index, delivery) in deliveries.enumerated() {
            let row = rows[delivery.deliveryId] ?? {
                let r = TeammateWaitRow()
                r.onOpen = { [weak self] target in self?.onOpen?(target) }
                r.onDismiss = { [weak self] id, state in self?.onDismiss?(id, state) }
                rows[delivery.deliveryId] = r
                return r
            }()
            row.update(delivery, displayName: displayName(delivery.target), showsDivider: index < deliveries.count - 1, now: now)
            arranged.append(row)
        }
        if list.arrangedSubviews != arranged {
            for view in list.arrangedSubviews { list.removeArrangedSubview(view); view.removeFromSuperview() }
            for view in arranged { list.addArrangedSubview(view) }
        }
        let showNotice = deliveries.contains(where: \.isUnknownOutcome)
        notice.isHidden = !showNotice
        notice.superview?.isHidden = !showNotice
    }

    func tick(now: Double) {
        for delivery in lastRows {
            rows[delivery.deliveryId]?.updateAge(since: delivery.since, now: now)
        }
    }
}

private final class PassThroughStackView: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

private final class TeammateWaitRow: ShelfRowControl {
    var onOpen: ((String) -> Void)?
    var onDismiss: ((String, BotDeliveryState) -> Void)?

    private let spinner = GlyphSpinner(style: .braille, color: ChatPalette.label2, size: HQFont.symbolSize(15, like: .subheadline, cap: 24))
    private let mark = UIImageView()
    private let title = ShelfText.label(ShelfText.footnoteBold, color: ChatPalette.label)
    private let age = UILabel()
    private let status = ShelfText.label(ShelfText.footnote, color: ChatPalette.label2, lines: 2)
    private let preview = ShelfText.label(ShelfText.footnote, color: ChatPalette.label2, lines: 2)
    private let openButton = UIButton(type: .system).hqPad()
    private let dismissButton = UIButton(type: .system).hqPad()
    private let col = PassThroughStackView()
    private let divider = UIView()
    private var dividerHeight: NSLayoutConstraint?
    private var target = ""
    private var deliveryId = ""
    private var currentState: BotDeliveryState = .queued

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.cornerRadius = HQShape.radius(12, .card)
        layer.cornerCurve = .continuous

        spinner.isUserInteractionEnabled = false
        mark.contentMode = .center
        mark.isUserInteractionEnabled = false
        title.lineBreakMode = .byTruncatingTail
        title.isUserInteractionEnabled = false
        status.isUserInteractionEnabled = false
        preview.lineBreakMode = .byTruncatingTail
        preview.isUserInteractionEnabled = false

        age.font = HQFont.monoDigitFace(ofSize: ShelfText.footnote.pointSize, weight: .regular)
        age.textColor = ChatPalette.label2
        age.textAlignment = .right
        age.isUserInteractionEnabled = false
        age.setContentHuggingPriority(.required, for: .horizontal)
        age.setContentCompressionResistancePriority(.required, for: .horizontal)

        let buttonFont = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = HQFont.preferred(.footnote).withWeight(.medium)
            return out
        }

        var openCfg = UIButton.Configuration.tinted()
        openCfg.title = "Open"
        openCfg.cornerStyle = .capsule
        openCfg.baseBackgroundColor = ChatPalette.tint
        openCfg.baseForegroundColor = ChatPalette.tintText
        openCfg.titleTextAttributesTransformer = buttonFont
        openCfg.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(12), bottom: dp(6), trailing: dp(12))
        openButton.configuration = openCfg
        openButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.target.isEmpty else { return }
            Haptics.play(.selection)
            self.onOpen?(self.target)
        }, for: .touchUpInside)

        var dismissCfg = UIButton.Configuration.plain()
        dismissCfg.title = "Dismiss"
        dismissCfg.baseForegroundColor = ChatPalette.label2
        dismissCfg.titleTextAttributesTransformer = buttonFont
        dismissCfg.contentInsets = NSDirectionalEdgeInsets(top: dp(6), leading: dp(10), bottom: dp(6), trailing: dp(10))
        dismissButton.configuration = dismissCfg
        dismissButton.addAction(UIAction { [weak self] _ in
            guard let self, !self.deliveryId.isEmpty else { return }
            Haptics.play(.selection)
            self.onDismiss?(self.deliveryId, self.currentState)
        }, for: .touchUpInside)

        addTarget(self, action: #selector(rowTapped), for: .touchUpInside)

        let header = UIStackView(arrangedSubviews: [title, age])
        header.axis = .horizontal
        header.alignment = .firstBaseline
        header.spacing = dp(8)
        header.isUserInteractionEnabled = false

        let spacer = UIView()
        spacer.isUserInteractionEnabled = false
        let buttons = PassThroughStackView(arrangedSubviews: [openButton, dismissButton, spacer])
        buttons.axis = .horizontal
        buttons.spacing = dp(4)
        buttons.alignment = .center

        for v: UIView in [header, status, preview, buttons] { col.addArrangedSubview(v) }
        col.axis = .vertical
        col.spacing = dp(2)
        col.setCustomSpacing(dp(6), after: preview)
        col.translatesAutoresizingMaskIntoConstraints = false

        divider.backgroundColor = ChatPalette.separator
        divider.isUserInteractionEnabled = false
        divider.translatesAutoresizingMaskIntoConstraints = false

        for v: UIView in [spinner, mark, col, divider] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let dHeight = divider.heightAnchor.constraint(equalToConstant: HQShape.pixel(traitCollection.displayScale))
        dividerHeight = dHeight
        registerForTraitChanges([UITraitDisplayScale.self]) { (row: TeammateWaitRow, _) in
            row.dividerHeight?.constant = HQShape.pixel(row.traitCollection.displayScale)
        }

        NSLayoutConstraint.activate([
            spinner.leadingAnchor.constraint(equalTo: leadingAnchor, constant: dp(10)),
            spinner.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            spinner.widthAnchor.constraint(equalToConstant: dp(16)),
            mark.centerXAnchor.constraint(equalTo: spinner.centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: title.firstBaselineAnchor, constant: -ShelfText.footnote.capHeight / 2),
            col.topAnchor.constraint(equalTo: topAnchor, constant: dp(8)),
            col.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: dp(10)),
            col.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(10)),
            col.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -dp(8)),
            divider.leadingAnchor.constraint(equalTo: col.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -dp(10)),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            dHeight,
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func rowTapped() {
        guard !target.isEmpty else { return }
        Haptics.play(.selection)
        onOpen?(target)
    }

    func update(_ row: BotDeliveryRow, displayName: String, showsDivider: Bool, now: Double) {
        target = row.target
        deliveryId = row.deliveryId
        currentState = row.state
        layer.cornerRadius = HQShape.radius(12, .card)
        title.text = displayName.isEmpty ? "@\(row.targetHandle)" : displayName
        updateAge(since: row.since, now: now)
        status.text = row.statusLine

        let iconSize = HQFont.symbolSize(14, like: .footnote, cap: 22)
        switch row.state {
        case .working:
            spinner.isHidden = false
            mark.isHidden = true
            status.textColor = ChatPalette.label2
        case .queued:
            spinner.isHidden = true
            mark.isHidden = false
            mark.image = SubagentLook.image("clock", size: iconSize)
            mark.tintColor = ChatPalette.label2
            status.textColor = ChatPalette.label2
        case .claimed:
            spinner.isHidden = true
            mark.isHidden = false
            mark.image = SubagentLook.image("arrow.turn.down.right", size: iconSize)
            mark.tintColor = ChatPalette.label2
            status.textColor = ChatPalette.label2
        case .waitingOnYou:
            spinner.isHidden = true
            mark.isHidden = false
            mark.image = SubagentLook.image("exclamationmark.circle.fill", size: iconSize)
            mark.tintColor = ChatPalette.orange
            status.textColor = ChatPalette.orange
        case .failed:
            spinner.isHidden = true
            mark.isHidden = false
            if row.isCancelled {
                mark.image = SubagentLook.image("xmark.circle", size: iconSize)
                mark.tintColor = ChatPalette.label2
                status.textColor = ChatPalette.label2
            } else {
                mark.image = SubagentLook.image("exclamationmark.triangle.fill", size: iconSize)
                mark.tintColor = ChatPalette.red
                status.textColor = ChatPalette.red
            }
        }

        let trimmedPreview = row.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        preview.text = trimmedPreview
        preview.isHidden = trimmedPreview.isEmpty
        col.setCustomSpacing(trimmedPreview.isEmpty ? 6 : 2, after: status)
        divider.isHidden = !showsDivider

        let name = title.text ?? row.target
        accessibilityIdentifier = "chat.teammates.row.\(row.deliveryId)"
        openButton.accessibilityLabel = "Open \(name)"
        openButton.accessibilityIdentifier = "chat.teammates.open.\(row.deliveryId)"
        dismissButton.accessibilityLabel = "Dismiss \(name)"
        dismissButton.accessibilityIdentifier = "chat.teammates.dismiss.\(row.deliveryId)"
    }

    func updateAge(since: Double, now: Double) {
        age.text = BotDeliveryRow.compactAge(since: since, now: now)
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        if let made = HQFont.portalWeighted(self, weight) { return made }   // [portal] Mona Sans, by its axis
        let descriptor = fontDescriptor.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}
