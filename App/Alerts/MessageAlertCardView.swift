import UIKit

// [alerts] Native elevated rich card for incoming Slack / external channel notifications:
// - Elevated `decisionCard` surface with `decisionEdge` hairline and soft light-mode ambient shadow (matching Ask & Draft cards).
// - Real brand icon tile (`AppBrandTileView`), app + workspace + channel header, optional WCAG-checked badge pill (DM / Mention / Thread / Urgent).
// - Sender initials avatar circle + sender name + timestamp.
// - Message body beside a 3 pt Slack-plum accent rail (or app tint for non-Slack apps), clamped at 6 lines with "More" / "Show less".
// - Optional borderless `fill4` attachment chips, Slack-style reaction pills, and "Show Thread (N)" disclosure.
// - Footer action bar with quick Reply and Open in Slack buttons (auto-stacks cleanly at AX / narrow widths).

// MARK: - Geometry

nonisolated enum MessageAlertButton: Sendable, Hashable {
    case reply
    case openLink
}

nonisolated struct MessageAlertCardGeometry: @unchecked Sendable {
    struct Avatar: Sendable, Equatable {
        var frame: CGRect
        var initials: String
        var colorIndex: Int
    }

    var brandFrame: CGRect?
    var brandSpec: AppBrandResolver.Spec?
    var badgeFrame: CGRect?
    var avatar: Avatar?
    var accentBar: CGRect?
    var isSlack: Bool
    var bodyToggle: CGRect?
    var bodyToggleTitle: String
    var chips: [(chip: CGRect, icon: CGRect)]
    var reactionPills: [CGRect]
    var threadToggle: CGRect?
    var threadToggleTitle: String
    var dividers: [CGRect]
    var buttons: [(MessageAlertButton, CGRect)]
    var buttonFont: UIFont
    var stacked: Bool
    var linkTitle: String
    var hasReplied: Bool
    var disabled: Bool
}

// MARK: - Layout

nonisolated enum MessageAlertCardLayout {
    static let side: CGFloat = 16
    static let padH: CGFloat = 16
    static let padV: CGFloat = 14
    static let bodyClampLines = 6

    private static func font(_ style: UIFont.TextStyle, _ category: UIContentSizeCategory,
                             weight: UIFont.Weight = .regular, cap: CGFloat? = nil) -> UIFont {
        let stepped = HQFont.drawn(weight, bold: HQAccessibility.stepsDrawnWeights)
        return PromptFonts.font(style, category, weight: stepped, cap: cap)
    }

    private static func linkText(_ string: String, _ font: UIFont, _ color: UIColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: p]
        if HQAccessibility.buttonShapes { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return NSAttributedString(string: string, attributes: attrs)
    }

    private static func bodyAttributed(_ string: String, _ font: UIFont, _ color: UIColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.lineHeightMultiple = 1.18
        return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: p])
    }

    /// Deterministic color bucket (0..<6) for a sender's initials circle.
    static func avatarColorIndex(for name: String) -> Int {
        var h: UInt32 = 2166136261
        for byte in name.lowercased().utf8 {
            h ^= UInt32(byte)
            h &*= 16777619
        }
        return Int(h % 6)
    }

    static func make(_ card: MessageAlertCardRow, gap: CGFloat, width: CGFloat,
                     category: UIContentSizeCategory) -> RowLayout {
        let a = card.alert
        let cardW = PromptLayout.cardWidth(for: width)
        let innerW = cardW - 2 * padH
        let top = max(0, gap) + dp(8)
        let x = side + padH

        var texts: [PromptPlacedText] = []
        var symbols: [PromptSymbol] = []
        var dividers: [CGRect] = []
        var spoken: [String] = []

        var y = top

        // 1. Header bar: real brand tile + "Slack · Workspace · #channel" + optional badge pill.
        let headPadV: CGFloat = dp(11)
        let headStrong = font(.footnote, category, weight: .semibold, cap: 22)
        let headQuiet = font(.footnote, category, weight: .regular, cap: 22)
        let tagFont = font(.caption1, category, weight: .semibold, cap: 18)

        let brandSpec = AppBrandResolver.resolve(alert: a)
        let brandSide: CGFloat = brandSpec != nil ? ceil(min(28, max(22, headStrong.pointSize * 1.65))) : 0
        let textX = brandSide > 0 ? x + brandSide + dp(9) : x

        var badgeLayout: TextKitLayout?
        var badgePillW: CGFloat = 0
        var badgePillH: CGFloat = 0
        var badgeInline = false
        if !a.badge.isEmpty {
            let bl = TextKitLayout(PromptLayout.text(a.badge, tagFont, ChatPalette.decisionTagFg), width: nil)
            badgeLayout = bl
            badgePillW = ceil(bl.size.width) + dp(14)
            badgePillH = ceil(bl.size.height) + dp(6)
        }

        let headStr = NSMutableAttributedString(attributedString: PromptLayout.text(a.app, headStrong, ChatPalette.label))
        let detail = MessageAlertCards.headerDetail(a)
        if !detail.isEmpty {
            headStr.append(PromptLayout.text(" · " + detail, headQuiet, ChatPalette.label2))
        }
        let availableHeadW = max(60, x + innerW - textX)
        if badgeLayout != nil && !category.isAccessibilityCategory && availableHeadW - badgePillW - dp(8) >= 90 {
            badgeInline = true
        }
        let titleMaxW = badgeInline ? max(60, availableHeadW - badgePillW - dp(8)) : availableHeadW
        let (headLayout, _) = PromptLayout.clamped(headStr, width: titleMaxW, maxLines: 2)

        let headContentY = top + headPadV
        let firstLineH = max(brandSide, headLayout.size.height, badgeInline ? badgePillH : 0)
        let brandFrame: CGRect? = brandSide > 0
            ? CGRect(x: x, y: headContentY + ((firstLineH - brandSide) / 2).rounded(), width: brandSide, height: brandSide)
            : nil

        texts.append(PromptPlacedText(
            text: headLayout,
            frame: CGRect(x: textX, y: headContentY + ((firstLineH - headLayout.size.height) / 2).rounded(),
                          width: headLayout.size.width, height: headLayout.size.height)
        ))

        var badgeFrame: CGRect?
        var headerBottom = headContentY + firstLineH
        if let bl = badgeLayout {
            let pillRect: CGRect
            if badgeInline {
                pillRect = CGRect(x: x + innerW - badgePillW,
                                  y: headContentY + ((firstLineH - badgePillH) / 2).rounded(),
                                  width: badgePillW, height: badgePillH)
            } else {
                pillRect = CGRect(x: textX, y: headerBottom + dp(6), width: badgePillW, height: badgePillH)
                headerBottom = pillRect.maxY
            }
            badgeFrame = pillRect
            texts.append(PromptPlacedText(
                text: bl,
                frame: CGRect(x: pillRect.minX + dp(7), y: pillRect.minY + ((badgePillH - bl.size.height) / 2).rounded(),
                              width: bl.size.width, height: bl.size.height)
            ))
        }

        let spokenHead = [a.app, a.workspace, a.place, a.badge].filter { !$0.isEmpty }.joined(separator: ", ")
        if !spokenHead.isEmpty { spoken.append(spokenHead) }

        y = headerBottom + headPadV
        dividers.append(CGRect(x: side, y: y, width: cardW, height: 0))
        y += dp(14)

        // 2. Sender row (circular initials avatar + bold sender name + muted timestamp).
        var avatar: MessageAlertCardGeometry.Avatar?
        let senderFont = font(.subheadline, category, weight: .semibold, cap: 24)
        let whenFont = font(.footnote, category, weight: .regular, cap: 22)
        if !a.from.isEmpty || !a.when.isEmpty {
            let initials = MessageAlertCards.initials(for: a.from)
            let avatarSide: CGFloat = !initials.isEmpty ? ceil(min(30, max(24, senderFont.pointSize * 1.65))) : 0
            let nameX = avatarSide > 0 ? x + avatarSide + dp(9) : x
            let nameMaxW = max(60, x + innerW - nameX)

            let senderAttr = NSMutableAttributedString()
            if !a.from.isEmpty {
                senderAttr.append(PromptLayout.text(a.from, senderFont, ChatPalette.label))
            }
            if !a.when.isEmpty {
                let prefix = a.from.isEmpty ? "" : " · "
                senderAttr.append(PromptLayout.text(prefix + a.when, whenFont, ChatPalette.label2))
            }
            let (senderLayout, _) = PromptLayout.clamped(senderAttr, width: nameMaxW, maxLines: 2)
            let rowH = max(avatarSide, senderLayout.size.height)

            if avatarSide > 0 {
                let af = CGRect(x: x, y: y + ((rowH - avatarSide) / 2).rounded(), width: avatarSide, height: avatarSide)
                avatar = MessageAlertCardGeometry.Avatar(frame: af, initials: initials, colorIndex: avatarColorIndex(for: a.from))
            }
            texts.append(PromptPlacedText(
                text: senderLayout,
                frame: CGRect(x: nameX, y: y + ((rowH - senderLayout.size.height) / 2).rounded(),
                              width: senderLayout.size.width, height: senderLayout.size.height)
            ))
            spoken.append([a.from.isEmpty ? nil : "From \(a.from)", a.when.isEmpty ? nil : a.when].compactMap { $0 }.joined(separator: ", "))
            y += rowH + dp(10)
        }

        // 3. Optional headline / subject above the message body.
        if !a.title.isEmpty {
            let titleFont = font(.subheadline, category, weight: .semibold)
            let (titleLayout, _) = PromptLayout.clamped(PromptLayout.text(a.title, titleFont, ChatPalette.label),
                                                        width: innerW, maxLines: 2)
            texts.append(PromptPlacedText(text: titleLayout, frame: CGRect(x: x, y: y, width: innerW, height: titleLayout.size.height)))
            spoken.append(a.title)
            y += titleLayout.size.height + dp(8)
        }

        // 4. Message body beside a 3 pt Slack-plum (or app tint) vertical accent rail.
        let bodyFont = font(.subheadline, category, weight: .regular)
        let barInset: CGFloat = dp(12)
        let bodyW = max(60, innerW - barInset)
        let (bodyLayout, cut) = PromptLayout.clamped(
            bodyAttributed(a.body, bodyFont, ChatPalette.label),
            width: bodyW,
            maxLines: card.bodyExpanded ? 0 : bodyClampLines
        )
        texts.append(PromptPlacedText(
            text: bodyLayout,
            frame: CGRect(x: x + barInset, y: y, width: bodyW, height: bodyLayout.size.height)
        ))
        let accentBar = CGRect(x: x, y: y + dp(2), width: dp(3), height: max(16, bodyLayout.size.height - dp(4)))
        y += bodyLayout.size.height
        spoken.append(a.body)

        var bodyToggle: CGRect?
        var bodyToggleTitle = ""
        if cut || (card.bodyExpanded && PromptLayout.lineCount(bodyLayout) > bodyClampLines) {
            bodyToggleTitle = card.bodyExpanded ? "Show less" : "More"
            let moreFont = font(.footnote, category, weight: .medium, cap: 22)
            let moreLayout = TextKitLayout(linkText(bodyToggleTitle, moreFont, ChatPalette.tintText), width: nil)
            let moreFrame = CGRect(x: x + barInset, y: y + dp(5), width: moreLayout.size.width, height: moreLayout.size.height)
            texts.append(PromptPlacedText(text: moreLayout, frame: moreFrame))
            bodyToggle = moreFrame.insetBy(dx: -dp(8), dy: -max(0, (44 - moreFrame.height) / 2))
            y = moreFrame.maxY
        }

        // 5. Borderless `fill4` attachment chips.
        var chips: [(CGRect, CGRect)] = []
        if !a.attachments.isEmpty {
            y += dp(10)
            let chipFont = font(.footnote, category, cap: 22)
            let nameFont = font(.footnote, category, weight: .medium, cap: 22)
            let lineH = ceil(chipFont.lineHeight)
            let iconSide = ceil(chipFont.pointSize * 1.0)
            let padX: CGFloat = dp(10)
            let h = lineH + dp(10)
            for (i, file) in a.attachments.enumerated() {
                if i > 0 { y += dp(6) }
                let words = NSMutableAttributedString(attributedString: PromptLayout.text(file.name, nameFont, ChatPalette.label))
                if !file.note.isEmpty { words.append(PromptLayout.text(" · " + file.note, chipFont, ChatPalette.label2)) }
                let room = max(40, innerW - 2 * padX - iconSide - dp(6))
                let (t, _) = PromptLayout.clamped(words, width: room, maxLines: 1)
                let chipW = min(innerW, ceil(t.size.width) + 2 * padX + iconSide + dp(6))
                let chip = CGRect(x: x, y: y, width: chipW, height: h)
                let iconFrame = CGRect(x: x + padX, y: y + ((h - iconSide) / 2).rounded(), width: iconSide, height: iconSide)
                texts.append(PromptPlacedText(
                    text: t,
                    frame: CGRect(x: iconFrame.maxX + dp(6), y: y + ((h - t.size.height) / 2).rounded(),
                                  width: min(room, ceil(t.size.width)), height: t.size.height)
                ))
                chips.append((chip, iconFrame))
                y += h
                spoken.append(["Attachment", file.name, file.note].filter { !$0.isEmpty }.joined(separator: ", "))
            }
        }

        // 6. Slack-style reaction pills (wrapping cleanly horizontally).
        var reactionPills: [CGRect] = []
        if !a.reactions.isEmpty {
            y += dp(10)
            let rxFont = font(.footnote, category, weight: .medium, cap: 20)
            let rxPadX: CGFloat = dp(9)
            let rxH = ceil(rxFont.lineHeight) + dp(8)
            let rxGap: CGFloat = dp(6)
            var rxX = x
            for reaction in a.reactions {
                let labelLayout = TextKitLayout(PromptLayout.text(reaction.label, rxFont, ChatPalette.label), width: nil)
                let pillW = min(innerW, ceil(labelLayout.size.width) + 2 * rxPadX)
                if rxX > x && rxX + pillW > x + innerW {
                    rxX = x
                    y += rxH + rxGap
                }
                let pill = CGRect(x: rxX, y: y, width: pillW, height: rxH)
                texts.append(PromptPlacedText(
                    text: labelLayout,
                    frame: CGRect(x: pill.minX + rxPadX, y: pill.minY + ((rxH - labelLayout.size.height) / 2).rounded(),
                                  width: min(pillW - 2 * rxPadX, labelLayout.size.width), height: labelLayout.size.height)
                ))
                reactionPills.append(pill)
                rxX += pillW + rxGap
            }
            y += rxH
            spoken.append("Reactions: " + a.reactions.map(\.label).joined(separator: ", "))
        }

        // 7. Optional earlier thread disclosure ("Show Thread (N)").
        var threadToggle: CGRect?
        var threadToggleTitle = ""
        if !a.thread.isEmpty {
            y += dp(10)
            threadToggleTitle = MessageAlertCards.threadTitle(a)
            let tf = font(.footnote, category, weight: .medium, cap: 22)
            let tLayout = TextKitLayout(linkText(threadToggleTitle, tf, ChatPalette.tintText), width: innerW)
            let tFrame = CGRect(x: x, y: y, width: tLayout.size.width, height: tLayout.size.height)
            texts.append(PromptPlacedText(text: tLayout, frame: tFrame))
            threadToggle = tFrame.insetBy(dx: -dp(8), dy: -max(0, (44 - tFrame.height) / 2))
            y = tFrame.maxY
        }

        // 8. Replied / delivery status line when the user has replied from this card.
        if let reply = card.reply {
            y += dp(12)
            let statusFont = font(.footnote, category, weight: .semibold, cap: 22)
            let detailFont = font(.footnote, category, weight: .regular, cap: 22)
            let m = ceil(min(20, max(14, statusFont.pointSize * 1.1)))
            let lineH = ceil(statusFont.lineHeight)
            let firstH = max(lineH, m)

            let statusMeta: (icon: String, style: PromptSymbol.Style, color: UIColor, lead: String) = {
                switch reply.delivery {
                case .sent: ("checkmark.circle.fill", .success, ChatPalette.label2, "Replied")
                case .sending: ("clock", .quiet, ChatPalette.label2, "Sending reply…")
                case .queued: ("clock", .quiet, ChatPalette.label2, "Reply queued")
                case .failed: ("exclamationmark.circle", .dim, ChatPalette.red, "Not sent — tap Reply to try again")
                }
            }()

            let statusAttr = NSMutableAttributedString(attributedString: PromptLayout.text(statusMeta.lead, statusFont, statusMeta.color))
            if reply.delivery != .failed && !reply.text.isEmpty {
                let preview = reply.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                statusAttr.append(PromptLayout.text(" · " + preview, detailFont, ChatPalette.label2))
            }
            let statusW = max(60, innerW - m - dp(6))
            let (st, _) = PromptLayout.clamped(statusAttr, width: statusW, maxLines: 1)
            texts.append(PromptPlacedText(
                text: st,
                frame: CGRect(x: x + m + dp(6), y: y + ((firstH - st.size.height) / 2).rounded(),
                              width: statusW, height: st.size.height)
            ))
            symbols.append(PromptSymbol(
                frame: CGRect(x: x, y: y + ((firstH - m) / 2).rounded(), width: m, height: m),
                name: statusMeta.icon, style: statusMeta.style
            ))
            y += firstH
            spoken.append(reply.delivery == .failed ? statusMeta.lead : "\(statusMeta.lead): \(reply.text)")
        }

        // 9. Footer action bar: Open in Slack (when link exists) + Reply.
        y += dp(14)
        dividers.append(CGRect(x: side, y: y, width: cardW, height: 0))
        y += dp(11)

        let btnFont = PromptFonts.button(category)
        let linkTitle = a.link?.title ?? MessageAlertCards.defaultLinkTitle(a.app)
        var order: [MessageAlertButton] = []
        if a.link != nil { order.append(.openLink) }
        order.append(.reply)

        let bh = max(44, ceil(btnFont.lineHeight) + MacIdiom.pt(16))
        let iconAllowance: CGFloat = ceil(btnFont.pointSize * 1.15) + dp(8)
        let widths = order.map { kind -> CGFloat in
            let title = kind == .reply ? "Reply" : linkTitle
            let textW = ceil((title as NSString).size(withAttributes: [.font: btnFont]).width)
            return textW + iconAllowance + dp(28)
        }
        let stacked = category.isAccessibilityCategory || widths.reduce(0, +) + CGFloat(max(0, order.count - 1)) * dp(8) > innerW

        var placedButtons: [(MessageAlertButton, CGRect)] = []
        if stacked {
            // Stacked: primary Reply on top, Open in Slack below.
            for kind in order.reversed() {
                placedButtons.append((kind, CGRect(x: x, y: y, width: innerW, height: bh)))
                y += bh + dp(8)
            }
            if !order.isEmpty { y -= dp(8) }
        } else {
            // Side by side: Open in Slack on the leading edge, Reply on the trailing edge (matching Ask & Draft cards).
            if order.count == 2 {
                let openW = widths[0]
                let replyW = widths[1]
                placedButtons.append((.openLink, CGRect(x: x, y: y, width: openW, height: bh)))
                placedButtons.append((.reply, CGRect(x: x + innerW - replyW, y: y, width: replyW, height: bh)))
            } else if let only = order.first, let w = widths.first {
                placedButtons.append((only, CGRect(x: x + innerW - w, y: y, width: w, height: bh)))
            }
            y += bh
        }

        y += dp(12)
        let cardFrame = CGRect(x: side, y: top, width: cardW, height: ceil(y - top))
        let accessibility = spoken.joined(separator: ". ")

        let geometry = MessageAlertCardGeometry(
            brandFrame: brandFrame,
            brandSpec: brandSpec,
            badgeFrame: badgeFrame,
            avatar: avatar,
            accentBar: accentBar,
            isSlack: a.isSlack,
            bodyToggle: bodyToggle,
            bodyToggleTitle: bodyToggleTitle,
            chips: chips,
            reactionPills: reactionPills,
            threadToggle: threadToggle,
            threadToggleTitle: threadToggleTitle,
            dividers: dividers,
            buttons: placedButtons,
            buttonFont: btnFont,
            stacked: stacked,
            linkTitle: linkTitle,
            hasReplied: card.hasReplied,
            disabled: card.replying
        )
        var layout = PromptRowLayout(cardFrame: cardFrame, texts: texts, approval: nil, symbols: symbols, rules: [],
                                     accessibility: accessibility)
        layout.alert = geometry
        // Bottom clearance (+10 pt) so soft light-mode ambient shadows never clip against cell bounds.
        return RowLayout(height: ceil(cardFrame.maxY + dp(10)), content: .prompt(layout))
    }
}

// MARK: - View

final class MessageAlertCardView: UIView {
    var onReply: (() -> Void)?
    var onOpenLink: (() -> Void)?
    var onBodyToggle: (() -> Void)?
    var onThread: (() -> Void)?

    private let brandTile = AppBrandTileView()
    private let badgePill = UIView()
    private let avatarView = UIView()
    private let avatarLabel = UILabel()
    private let accentBar = UIView()
    private let bodyToggle = UIControl()
    private let threadToggle = UIControl()
    private var dividerViews: [UIView] = []
    private var chipViews: [(UIView, UIImageView)] = []
    private var reactionViews: [UIView] = []
    private var actionButtons: [MessageAlertButton: UIButton] = [:]
    private var isSlack = true
    private var avatarColorIndex = 0
    private var hasReplied = false

    /// VoiceOver focus order after the card summary itself.
    private(set) var ordered: [UIView] = []

    /// Six accessible avatar background colors (WCAG AA+ against white initials in both Light and Dark).
    private static let avatarColorsLight: [UIColor] = [
        UIColor(hex: 0x4A154B), // Slack plum
        UIColor(hex: 0x1264A3), // Slack blue
        UIColor(hex: 0x007A5A), // Slack emerald
        UIColor(hex: 0xB85D19), // Warm ochre
        UIColor(hex: 0x6D4AFF), // Indigo
        UIColor(hex: 0xC6285A), // Berry
    ]
    private static let avatarColorsDark: [UIColor] = [
        UIColor(hex: 0x7C3085),
        UIColor(hex: 0x1D7EC2),
        UIColor(hex: 0x1E8F6E),
        UIColor(hex: 0xC96E24),
        UIColor(hex: 0x7C5CFF),
        UIColor(hex: 0xD43F6E),
    ]

    /// Slack-plum vertical accent rail color (adapts to Light, Dark, and Increase Contrast).
    private static let slackRailColor = UIColor.chatDynamic(
        light: UIColor(hex: 0x4A154B),
        dark: UIColor(hex: 0xC982DC),
        highLight: UIColor(hex: 0x360E37),
        highDark: UIColor(hex: 0xDFA6EE)
    )

    override init(frame: CGRect) {
        super.init(frame: frame)

        brandTile.isHidden = true
        addSubview(brandTile)

        badgePill.isUserInteractionEnabled = false
        badgePill.isHidden = true
        badgePill.layer.cornerRadius = dp(8)
        badgePill.layer.cornerCurve = .continuous
        addSubview(badgePill)

        avatarView.isUserInteractionEnabled = false
        avatarView.isHidden = true
        avatarView.clipsToBounds = true
        avatarLabel.textAlignment = .center
        avatarLabel.textColor = .white
        avatarLabel.isUserInteractionEnabled = false
        avatarLabel.isAccessibilityElement = false
        avatarView.addSubview(avatarLabel)
        addSubview(avatarView)

        accentBar.isUserInteractionEnabled = false
        accentBar.isHidden = true
        accentBar.layer.cornerRadius = dp(2)
        accentBar.layer.cornerCurve = .continuous
        addSubview(accentBar)

        for (control, id, label) in [
            (bodyToggle, "alert.bodyToggle", "More"),
            (threadToggle, "alert.thread", "Show Thread"),
        ] {
            control.isHidden = true
            control.isAccessibilityElement = true
            control.accessibilityTraits = .button
            control.accessibilityIdentifier = id
            control.accessibilityLabel = label
            addSubview(control)
            PointerEffects.outline(control) { [weak control] in
                guard let box = control?.bounds, box.width > 0, box.height > 0 else { return nil }
                let h = min(box.height, max(26, ceil(HQFont.preferred(.footnote).lineHeight) + MacIdiom.pt(8)))
                let rect = CGRect(x: 0, y: ((box.height - h) / 2).rounded(), width: box.width, height: h)
                return PointerEffects.Outline(rect: rect, radius: HQShape.radius(6, .control), strong: false)
            }
        }
        bodyToggle.addAction(UIAction { [weak self] _ in self?.onBodyToggle?() }, for: .touchUpInside)
        threadToggle.addAction(UIAction { [weak self] _ in self?.onThread?() }, for: .touchUpInside)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: MessageAlertCardView, _) in
            view.recolor()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func cancelLoads() {
        brandTile.cancel()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    func configure(_ g: MessageAlertCardGeometry) {
        isSlack = g.isSlack
        hasReplied = g.hasReplied

        if let bf = g.brandFrame, let spec = g.brandSpec {
            brandTile.frame = bf
            brandTile.configure(spec)
        } else {
            brandTile.configure(nil)
        }

        if let bdf = g.badgeFrame {
            badgePill.isHidden = false
            badgePill.frame = bdf
        } else {
            badgePill.isHidden = true
        }

        if let av = g.avatar {
            avatarView.isHidden = false
            avatarView.frame = av.frame
            avatarView.layer.cornerRadius = av.frame.height / 2
            avatarLabel.frame = avatarView.bounds
            avatarLabel.text = av.initials
            avatarLabel.font = HQFont.system(ofSize: max(10, (av.frame.height * 0.42).rounded()), weight: .semibold)
            avatarColorIndex = av.colorIndex
        } else {
            avatarView.isHidden = true
        }

        if let bar = g.accentBar {
            accentBar.isHidden = false
            accentBar.frame = bar
        } else {
            accentBar.isHidden = true
        }

        // Hairline dividers
        let hair = HQShape.pixel(traitCollection.displayScale)
        while dividerViews.count < g.dividers.count {
            let v = UIView()
            v.isUserInteractionEnabled = false
            addSubview(v)
            dividerViews.append(v)
        }
        for (i, v) in dividerViews.enumerated() {
            guard i < g.dividers.count else { v.isHidden = true; continue }
            v.isHidden = false
            let d = g.dividers[i]
            v.frame = CGRect(x: d.minX, y: d.minY, width: d.width, height: hair)
        }

        // Borderless attachment chips
        while chipViews.count < g.chips.count {
            let chip = UIView()
            chip.isUserInteractionEnabled = false
            chip.layer.cornerCurve = .continuous
            chip.layer.cornerRadius = dp(8)
            let icon = UIImageView(image: UIImage(systemName: "paperclip"))
            icon.contentMode = .scaleAspectFit
            icon.isUserInteractionEnabled = false
            insertSubview(chip, at: 0)
            addSubview(icon)
            chipViews.append((chip, icon))
        }
        for (i, (chip, icon)) in chipViews.enumerated() {
            let shown = i < g.chips.count
            chip.isHidden = !shown
            icon.isHidden = !shown
            guard shown else { continue }
            chip.frame = g.chips[i].chip
            icon.frame = g.chips[i].icon
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: icon.frame.height * 0.85, weight: .medium)
        }

        // Slack reaction pills
        while reactionViews.count < g.reactionPills.count {
            let pill = UIView()
            pill.isUserInteractionEnabled = false
            pill.layer.cornerCurve = .continuous
            insertSubview(pill, at: 0)
            reactionViews.append(pill)
        }
        for (i, pill) in reactionViews.enumerated() {
            let shown = i < g.reactionPills.count
            pill.isHidden = !shown
            guard shown else { continue }
            let frame = g.reactionPills[i]
            pill.frame = frame
            pill.layer.cornerRadius = frame.height / 2
        }

        ordered = []

        if let bt = g.bodyToggle {
            bodyToggle.isHidden = false
            bodyToggle.frame = bt
            bodyToggle.accessibilityLabel = g.bodyToggleTitle
            PointerEffects.outlineDidLayout(bodyToggle)
            ordered.append(bodyToggle)
        } else {
            bodyToggle.isHidden = true
        }

        if let tt = g.threadToggle {
            threadToggle.isHidden = false
            threadToggle.frame = tt
            threadToggle.accessibilityLabel = g.threadToggleTitle
            PointerEffects.outlineDidLayout(threadToggle)
            ordered.append(threadToggle)
        } else {
            threadToggle.isHidden = true
        }

        var shownButtons = Set<MessageAlertButton>()
        for (kind, frame) in g.buttons {
            let button = actionButtons[kind] ?? makeActionButton(kind)
            button.isHidden = false
            button.frame = frame
            button.configuration = buttonConfig(kind, font: g.buttonFont, linkTitle: g.linkTitle, hasReplied: g.hasReplied)
            button.isEnabled = kind == .openLink || !g.disabled
            shownButtons.insert(kind)
            ordered.append(button)
        }
        for (kind, button) in actionButtons where !shownButtons.contains(kind) { button.isHidden = true }

        recolor()
    }

    private func makeActionButton(_ kind: MessageAlertButton) -> UIButton {
        let button = UIButton(type: .system).hqPad()
        button.accessibilityIdentifier = kind == .reply ? "alert.reply" : "alert.open"
        button.accessibilityTraits = kind == .openLink ? .link : .button
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            switch kind {
            case .reply: self.onReply?()
            case .openLink: self.onOpenLink?()
            }
        }, for: .primaryActionTriggered)
        addSubview(button)
        if kind == .reply {
            PointerEffects.button(button)
        } else {
            PointerEffects.surface(button, pill: true)
        }
        actionButtons[kind] = button
        return button
    }

    private func buttonConfig(_ kind: MessageAlertButton, font: UIFont, linkTitle: String,
                              hasReplied: Bool) -> UIButton.Configuration {
        var c: UIButton.Configuration
        switch kind {
        case .reply:
            c = .filled()
            c.baseBackgroundColor = hasReplied ? ChatPalette.fill2 : ChatPalette.tint
            c.baseForegroundColor = hasReplied ? ChatPalette.label : ChatPalette.onTint
            c.title = "Reply"
            c.image = UIImage(systemName: "arrowshape.turn.up.left.fill",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.78, weight: .semibold))
            c.imagePlacement = .leading
            c.imagePadding = dp(6)
        case .openLink:
            c = .filled()
            c.baseBackgroundColor = ChatPalette.fill2
            c.baseForegroundColor = ChatPalette.label
            c.title = linkTitle
            c.image = UIImage(systemName: "arrow.up.right",
                              withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.76, weight: .semibold))
            c.imagePlacement = .trailing
            c.imagePadding = dp(5)
        }
        c.cornerStyle = .capsule
        c.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: dp(14), bottom: 0, trailing: dp(14))
        c.titleLineBreakMode = .byTruncatingTail
        c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attrs in
            var a = attrs
            a.font = font
            return a
        }
        return c
    }

    private func recolor() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let hair = HQShape.pixel(traitCollection.displayScale)
        badgePill.backgroundColor = ChatPalette.decisionTagBg.resolvedColor(with: traitCollection)
        let palette = dark ? Self.avatarColorsDark : Self.avatarColorsLight
        avatarView.backgroundColor = palette[avatarColorIndex % palette.count]
        accentBar.backgroundColor = isSlack
            ? Self.slackRailColor.resolvedColor(with: traitCollection)
            : ChatPalette.tint.resolvedColor(with: traitCollection).withAlphaComponent(0.68)

        let divColor = ChatPalette.decisionEdge.resolvedColor(with: traitCollection)
        for v in dividerViews { v.backgroundColor = divColor }

        let chipBg = ChatPalette.fill4.resolvedColor(with: traitCollection)
        for (chip, icon) in chipViews {
            chip.backgroundColor = chipBg
            chip.layer.borderWidth = 0
            icon.tintColor = ChatPalette.label2
        }
        for pill in reactionViews {
            pill.backgroundColor = chipBg
            pill.layer.borderColor = divColor.cgColor
            pill.layer.borderWidth = hair
        }
    }
}
