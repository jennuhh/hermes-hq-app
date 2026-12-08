import UIKit

// [alerts] Native elevated rich card for incoming notifications & external events across all channels:
// - Elevated `decisionCard` surface with `decisionEdge` hairline and soft light-mode ambient shadow (matching Ask & Draft cards).
// - Real brand icon tile (`AppBrandTileView`), app + workspace/repo/channel header, optional severity-tinted badge pill.
// - Sender initials avatar circle + sender/organizer name + timestamp.
// - Optional headline/subject + message body beside a 3 pt brand/severity accent rail, clamped at 6 lines with "More" / "Show less".
// - Compact structured metadata fact pills (Status, Branch, Events, Amount, Attendees, Due, …).
// - Optional borderless `fill4` attachment chips, reaction pills, and "Show Thread (N)" disclosure.
// - Context-appropriate footer action bar: Open / Join Meeting + Reply / Respond / Investigate / Follow Up (auto-stacks cleanly at AX / narrow widths).

// MARK: - Geometry

nonisolated enum MessageAlertButton: Sendable, Hashable {
    case reply
    case openLink
}

nonisolated enum MessageAlertRailTone: Sendable, Hashable {
    case critical
    case warning
    case positive
    case slack
    case crimson
    case blurple
    case blue
    case green
    case orange
    case neutral
    case tint

    static func resolve(for alert: MessageAlertCards.Alert) -> Self {
        switch alert.severity {
        case .critical: return .critical
        case .warning: return .warning
        case .positive: return .positive
        case .normal: break
        }
        let lower = alert.app.lowercased()
        if alert.isSlack { return .slack }
        if lower.contains("gmail") || lower.contains("calendar") || lower.contains("missed call") { return .crimson }
        if lower.contains("discord") || lower.contains("linear") || lower.contains("stripe")
            || lower.contains("figma") || lower.contains("teams") || lower.contains("clickup") { return .blurple }
        if lower.contains("outlook") || lower.contains("mail") || lower.contains("spark") || lower.contains("jira")
            || lower.contains("zoom") || lower.contains("linkedin") || lower.contains("signal")
            || lower.contains("telegram") || lower.contains("asana") || lower.contains("trello")
            || lower.contains("intercom") || lower.contains("calendly") || lower.contains("paypal")
            || lower.contains("salesforce") || lower.contains("dropbox") { return .blue }
        if lower.contains("whatsapp") || lower.contains("message") || lower.contains("sms")
            || lower.contains("phone") || lower.contains("voicemail") || lower.contains("shopify")
            || lower.contains("pagerduty") || lower.contains("better stack") || lower.contains("meet")
            || lower.contains("google chat") || lower.contains("supabase") || lower.contains("zendesk") { return .green }
        if lower.contains("gitlab") || lower.contains("cloudflare") || lower.contains("hubspot")
            || lower.contains("sentry") || lower.contains("datadog") || lower.contains("reddit") { return .orange }
        if lower.contains("github") || lower.contains("notion") || lower.contains("vercel")
            || lower == "x" || lower.contains("twitter") || lower.contains("circleci") || lower.contains("aws") { return .neutral }
        return .tint
    }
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
    var badgeSeverity: MessageAlertCards.Severity
    var avatar: Avatar?
    /// Embedded rounded surface framing the actual external message preview (nil when only a bot note is shown).
    var previewBox: CGRect?
    var accentBar: CGRect?
    var railTone: MessageAlertRailTone
    var bodyToggle: CGRect?
    var bodyToggleTitle: String
    var metaPills: [CGRect]
    var chips: [(chip: CGRect, icon: CGRect)]
    var reactionPills: [CGRect]
    var threadToggle: CGRect?
    var threadToggleTitle: String
    var dividers: [CGRect]
    var buttons: [(MessageAlertButton, CGRect)]
    var buttonFont: UIFont
    var stacked: Bool
    var linkTitle: String
    var isMeetingLink: Bool
    var actionTitle: String
    var actionSymbol: String
    var hasReplied: Bool
    var disabled: Bool
}

// MARK: - Layout

nonisolated enum MessageAlertCardLayout {
    static let side: CGFloat = 16
    static let padH: CGFloat = 16
    static let padV: CGFloat = 14
    static let bodyClampLines = 6

    private static let badgeCriticalFg = UIColor.chatDynamic(
        light: UIColor(hex: 0xB31B12), dark: UIColor(hex: 0xFF8A80),
        highLight: UIColor(hex: 0x8C1009), highDark: UIColor(hex: 0xFFB4AE)
    )
    private static let badgeWarningFg = UIColor.chatDynamic(
        light: UIColor(hex: 0x8F4900), dark: UIColor(hex: 0xFFCC66),
        highLight: UIColor(hex: 0x6E3500), highDark: UIColor(hex: 0xFFDF99)
    )
    private static let badgePositiveFg = UIColor.chatDynamic(
        light: UIColor(hex: 0x11662A), dark: UIColor(hex: 0x6EE7B7),
        highLight: UIColor(hex: 0x0B4A1E), highDark: UIColor(hex: 0xA7F3D0)
    )

    private static func badgeTextColor(for severity: MessageAlertCards.Severity) -> UIColor {
        switch severity {
        case .normal: ChatPalette.decisionTagFg
        case .critical: badgeCriticalFg
        case .warning: badgeWarningFg
        case .positive: badgePositiveFg
        }
    }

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

    private static let inlineMarkdownRx = TRx(#"\*\*([^\n*]+?)\*\*|__([^\n_]+?)__|`([^`\n]+?)`|(?<!\*)\*([^\s*\n][^*\n]*?[^\s*\n]|[^\s*\n])\*(?!\*)"#)

    /// Formats inline markdown (`**bold**`, `__bold__`, `` `code` ``, `*italic*`) inside card bodies so natural-prose
    /// alerts render crisp emphasis without leaking raw markdown punctuation.
    static func bodyAttributed(_ string: String, _ category: UIContentSizeCategory,
                               color: UIColor = ChatPalette.label) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byWordWrapping
        p.lineHeightMultiple = 1.18
        let regular = font(.subheadline, category, weight: .regular)
        let baseAttrs: [NSAttributedString.Key: Any] = [.font: regular, .foregroundColor: color, .paragraphStyle: p]
        guard string.contains("*") || string.contains("_") || string.contains("`") else {
            return NSAttributedString(string: string, attributes: baseAttrs)
        }
        let bold = font(.subheadline, category, weight: .semibold)
        let italic = PromptFonts.italic(.subheadline, category)
        let mono = PromptFonts.mono(category)

        let out = NSMutableAttributedString()
        let fullRange = NSRange(string.startIndex..., in: string)
        var cursor = string.startIndex
        for m in inlineMarkdownRx.re.matches(in: string, range: fullRange) {
            guard let matchRange = Range(m.range, in: string) else { continue }
            if cursor < matchRange.lowerBound {
                out.append(NSAttributedString(string: String(string[cursor..<matchRange.lowerBound]), attributes: baseAttrs))
            }
            if let r = Range(m.range(at: 1), in: string) ?? Range(m.range(at: 2), in: string) {
                out.append(NSAttributedString(string: String(string[r]), attributes: [.font: bold, .foregroundColor: color, .paragraphStyle: p]))
            } else if let r = Range(m.range(at: 3), in: string) {
                out.append(NSAttributedString(string: String(string[r]), attributes: [.font: mono, .foregroundColor: color, .paragraphStyle: p]))
            } else if let r = Range(m.range(at: 4), in: string) {
                out.append(NSAttributedString(string: String(string[r]), attributes: [.font: italic, .foregroundColor: color, .paragraphStyle: p]))
            }
            cursor = matchRange.upperBound
        }
        if cursor < string.endIndex {
            out.append(NSAttributedString(string: String(string[cursor...]), attributes: baseAttrs))
        }
        return out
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

        // 1. Header bar: real brand tile + "App · Workspace/Place" + optional severity-tinted badge pill.
        let headPadV: CGFloat = dp(10)
        let headStrong = font(.footnote, category, weight: .semibold, cap: 22)
        let headQuiet = font(.footnote, category, weight: .regular, cap: 22)
        let tagFont = font(.caption1, category, weight: .semibold, cap: 18)

        let brandSpec = AppBrandResolver.resolve(alert: a)
        let brandSide: CGFloat = brandSpec != nil ? ceil(min(28, max(22, headStrong.pointSize * 1.65))) : 0
        let textX = brandSide > 0 ? x + brandSide + dp(10) : x

        var badgeLayout: TextKitLayout?
        var badgePillW: CGFloat = 0
        var badgePillH: CGFloat = 0
        var badgeInline = false
        if !a.badge.isEmpty {
            let bl = TextKitLayout(PromptLayout.text(a.badge, tagFont, badgeTextColor(for: a.severity)), width: nil)
            badgeLayout = bl
            badgePillW = ceil(bl.size.width) + dp(16)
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
                frame: CGRect(x: pillRect.minX + dp(8), y: pillRect.minY + ((badgePillH - bl.size.height) / 2).rounded(),
                              width: bl.size.width, height: bl.size.height)
            ))
        }

        let spokenHead = [a.app, a.workspace, a.place, a.badge].filter { !$0.isEmpty }.joined(separator: ", ")
        if !spokenHead.isEmpty { spoken.append(spokenHead) }

        y = headerBottom + headPadV
        dividers.append(CGRect(x: side, y: y, width: cardW, height: 0))
        y += dp(14)

        var avatar: MessageAlertCardGeometry.Avatar?
        var previewBox: CGRect?
        var accentBar: CGRect?
        var bodyToggle: CGRect?
        var bodyToggleTitle = ""

        let senderFont = font(.subheadline, category, weight: .semibold, cap: 24)
        let whenFont = font(.footnote, category, weight: .regular, cap: 22)

        if !a.body.isEmpty {
            // 2. Optional bot message / commentary above the embedded actual-message preview.
            var noteCut = false
            var noteLines = 0
            if !a.note.isEmpty {
                let noteAttr = bodyAttributed(a.note, category, color: ChatPalette.label)
                let (noteLayout, cut) = PromptLayout.clamped(
                    noteAttr,
                    width: innerW,
                    maxLines: card.bodyExpanded ? 0 : bodyClampLines
                )
                noteCut = cut
                noteLines = PromptLayout.lineCount(noteLayout)
                texts.append(PromptPlacedText(
                    text: noteLayout,
                    frame: CGRect(x: x, y: y, width: innerW, height: noteLayout.size.height)
                ))
                spoken.append(noteAttr.string)
                y += noteLayout.size.height + dp(12)
            }

            // 3. Embedded actual-message preview surface (inset `fill4` container + 3 pt brand/severity rail).
            let boxTop = y
            let boxPadV: CGFloat = dp(10)
            let barX = x + dp(10)
            let contentX = x + dp(22)
            let contentW = max(60, innerW - dp(22) - dp(12))
            var py = boxTop + boxPadV

            if !a.from.isEmpty || !a.when.isEmpty {
                let initials = MessageAlertCards.initials(for: a.from)
                let avatarSide: CGFloat = !initials.isEmpty ? ceil(min(26, max(22, senderFont.pointSize * 1.45))) : 0
                let nameX = avatarSide > 0 ? contentX + avatarSide + dp(8) : contentX
                let nameMaxW = max(60, contentX + contentW - nameX)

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
                    let af = CGRect(x: contentX, y: py + ((rowH - avatarSide) / 2).rounded(), width: avatarSide, height: avatarSide)
                    avatar = MessageAlertCardGeometry.Avatar(frame: af, initials: initials, colorIndex: avatarColorIndex(for: a.from))
                }
                texts.append(PromptPlacedText(
                    text: senderLayout,
                    frame: CGRect(x: nameX, y: py + ((rowH - senderLayout.size.height) / 2).rounded(),
                                  width: senderLayout.size.width, height: senderLayout.size.height)
                ))
                spoken.append([a.from.isEmpty ? nil : "Message preview from \(a.from)", a.when.isEmpty ? nil : a.when].compactMap { $0 }.joined(separator: ", "))
                py += rowH + dp(8)
            } else if !a.note.isEmpty {
                spoken.append("Message preview")
            }

            if !a.title.isEmpty {
                let titleFont = font(.subheadline, category, weight: .semibold)
                let (titleLayout, _) = PromptLayout.clamped(PromptLayout.text(a.title, titleFont, ChatPalette.label),
                                                            width: contentW, maxLines: 2)
                texts.append(PromptPlacedText(text: titleLayout, frame: CGRect(x: contentX, y: py, width: contentW, height: titleLayout.size.height)))
                spoken.append(a.title)
                py += titleLayout.size.height + dp(6)
            }

            let bodyAttr = bodyAttributed(a.body, category, color: ChatPalette.label)
            let (bodyLayout, bodyCut) = PromptLayout.clamped(
                bodyAttr,
                width: contentW,
                maxLines: card.bodyExpanded ? 0 : bodyClampLines
            )
            texts.append(PromptPlacedText(
                text: bodyLayout,
                frame: CGRect(x: contentX, y: py, width: contentW, height: bodyLayout.size.height)
            ))
            py += bodyLayout.size.height
            spoken.append(bodyAttr.string)

            let bodyLines = PromptLayout.lineCount(bodyLayout)
            if bodyCut || noteCut || (card.bodyExpanded && (bodyLines > bodyClampLines || noteLines > bodyClampLines)) {
                bodyToggleTitle = card.bodyExpanded ? "Show less" : "More"
                let moreFont = font(.footnote, category, weight: .medium, cap: 22)
                let moreLayout = TextKitLayout(linkText(bodyToggleTitle, moreFont, ChatPalette.tintText), width: nil)
                let moreFrame = CGRect(x: contentX, y: py + dp(6), width: moreLayout.size.width, height: moreLayout.size.height)
                texts.append(PromptPlacedText(text: moreLayout, frame: moreFrame))
                bodyToggle = moreFrame.insetBy(dx: -dp(8), dy: -max(0, (44 - moreFrame.height) / 2))
                py = moreFrame.maxY
            }

            py += boxPadV
            let boxRect = CGRect(x: x, y: boxTop, width: innerW, height: ceil(py - boxTop))
            previewBox = boxRect
            accentBar = CGRect(x: barX, y: boxRect.minY + dp(10), width: dp(3), height: max(16, boxRect.height - dp(20)))
            y = boxRect.maxY
        } else if !a.note.isEmpty {
            // Note-only alert (bot commentary without a verbatim external excerpt): render cleanly with no quote box.
            if !a.from.isEmpty || !a.when.isEmpty {
                let initials = MessageAlertCards.initials(for: a.from)
                let avatarSide: CGFloat = !initials.isEmpty ? ceil(min(30, max(24, senderFont.pointSize * 1.65))) : 0
                let nameX = avatarSide > 0 ? x + avatarSide + dp(10) : x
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

            if !a.title.isEmpty {
                let titleFont = font(.subheadline, category, weight: .semibold)
                let (titleLayout, _) = PromptLayout.clamped(PromptLayout.text(a.title, titleFont, ChatPalette.label),
                                                            width: innerW, maxLines: 2)
                texts.append(PromptPlacedText(text: titleLayout, frame: CGRect(x: x, y: y, width: innerW, height: titleLayout.size.height)))
                spoken.append(a.title)
                y += titleLayout.size.height + dp(8)
            }

            let noteAttr = bodyAttributed(a.note, category, color: ChatPalette.label)
            let (noteLayout, cut) = PromptLayout.clamped(
                noteAttr,
                width: innerW,
                maxLines: card.bodyExpanded ? 0 : bodyClampLines
            )
            texts.append(PromptPlacedText(
                text: noteLayout,
                frame: CGRect(x: x, y: y, width: innerW, height: noteLayout.size.height)
            ))
            y += noteLayout.size.height
            spoken.append(noteAttr.string)

            if cut || (card.bodyExpanded && PromptLayout.lineCount(noteLayout) > bodyClampLines) {
                bodyToggleTitle = card.bodyExpanded ? "Show less" : "More"
                let moreFont = font(.footnote, category, weight: .medium, cap: 22)
                let moreLayout = TextKitLayout(linkText(bodyToggleTitle, moreFont, ChatPalette.tintText), width: nil)
                let moreFrame = CGRect(x: x, y: y + dp(6), width: moreLayout.size.width, height: moreLayout.size.height)
                texts.append(PromptPlacedText(text: moreLayout, frame: moreFrame))
                bodyToggle = moreFrame.insetBy(dx: -dp(8), dy: -max(0, (44 - moreFrame.height) / 2))
                y = moreFrame.maxY
            }
        }

        // 5. Compact structured metadata pills (Status, Branch, Events, Amount, Attendees, Due, …).
        var metaPills: [CGRect] = []
        if !a.meta.isEmpty {
            y += dp(10)
            let labelFont = font(.caption1, category, weight: .regular, cap: 18)
            let valFont = font(.caption1, category, weight: .medium, cap: 18)
            let padX: CGFloat = dp(8)
            let pillH = ceil(valFont.lineHeight) + dp(8)
            let pillGap: CGFloat = dp(6)
            var mx = x
            for field in a.meta {
                let attr = NSMutableAttributedString()
                if !field.label.isEmpty {
                    attr.append(PromptLayout.text(field.label + " ", labelFont, ChatPalette.label2))
                }
                attr.append(PromptLayout.text(field.value, valFont, ChatPalette.label))
                let room = max(40, innerW - 2 * padX)
                let (ml, _) = PromptLayout.clamped(attr, width: room, maxLines: 1)
                let pillW = min(innerW, ceil(ml.size.width) + 2 * padX)
                if mx > x && mx + pillW > x + innerW {
                    mx = x
                    y += pillH + pillGap
                }
                let pill = CGRect(x: mx, y: y, width: pillW, height: pillH)
                texts.append(PromptPlacedText(
                    text: ml,
                    frame: CGRect(x: pill.minX + padX, y: pill.minY + ((pillH - ml.size.height) / 2).rounded(),
                                  width: min(room, ceil(ml.size.width)), height: ml.size.height)
                ))
                metaPills.append(pill)
                mx += pillW + pillGap
                spoken.append(field.displayText)
            }
            y += pillH
        }

        // 6. Borderless `fill4` attachment chips.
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

        // 7. Reaction pills (wrapping cleanly horizontally).
        var reactionPills: [CGRect] = []
        if !a.reactions.isEmpty {
            y += dp(10)
            let rxFont = font(.footnote, category, weight: .medium, cap: 20)
            let rxPadX: CGFloat = dp(10)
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

        // 8. Optional earlier thread disclosure ("Show Thread (N)").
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

        // 9. Replied / handled delivery status line when the user acted from this card.
        if let reply = card.reply {
            y += dp(12)
            let statusFont = font(.footnote, category, weight: .semibold, cap: 22)
            let detailFont = font(.footnote, category, weight: .regular, cap: 22)
            let m = ceil(min(20, max(14, statusFont.pointSize * 1.1)))
            let lineH = ceil(statusFont.lineHeight)
            let firstH = max(lineH, m)

            let retryHint = a.action == .none ? "Not sent" : "Not sent — tap \(a.action.buttonTitle) to try again"
            let statusMeta: (icon: String, style: PromptSymbol.Style, color: UIColor, lead: String) = {
                switch reply.delivery {
                case .sent: ("checkmark.circle.fill", .success, ChatPalette.label2, a.action.receiptLead)
                case .sending: ("clock", .quiet, ChatPalette.label2, a.action.sendingLead)
                case .queued: ("clock", .quiet, ChatPalette.label2, a.action.queuedLead)
                case .failed: ("exclamationmark.circle", .dim, ChatPalette.red, retryHint)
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

        // 10. Footer action bar: Open / Join link + context action (Reply / Respond / Investigate / Follow Up).
        let btnFont = PromptFonts.button(category)
        let linkTitle = a.link?.title ?? MessageAlertCards.defaultLinkTitle(a.app, url: a.link?.url)
        let actionTitle = a.action.buttonTitle
        let actionSymbol: String = {
            switch a.action {
            case .reply, .respond: "arrowshape.turn.up.left.fill"
            case .investigate, .followUp, .custom: "sparkles"
            case .none: ""
            }
        }()

        var order: [MessageAlertButton] = []
        if a.link != nil { order.append(.openLink) }
        if a.action != .none && !actionTitle.isEmpty { order.append(.reply) }

        var placedButtons: [(MessageAlertButton, CGRect)] = []
        var stacked = false
        if !order.isEmpty {
            y += dp(14)
            dividers.append(CGRect(x: side, y: y, width: cardW, height: 0))
            y += dp(12)

            let bh = max(44, ceil(btnFont.lineHeight) + MacIdiom.pt(16))
            let widths = order.map { kind -> CGFloat in
                let title = kind == .reply ? actionTitle : linkTitle
                let textW = ceil((title as NSString).size(withAttributes: [.font: btnFont]).width)
                let iconFactor: CGFloat = (kind == .openLink && a.isMeetingLink) ? 1.75 : 1.35
                let iconAllowance: CGFloat = ceil(btnFont.pointSize * iconFactor) + dp(10)
                return textW + iconAllowance + dp(32)
            }
            stacked = category.isAccessibilityCategory || widths.reduce(0, +) + CGFloat(max(0, order.count - 1)) * dp(8) > innerW

            if stacked {
                for kind in order.reversed() {
                    placedButtons.append((kind, CGRect(x: x, y: y, width: innerW, height: bh)))
                    y += bh + dp(8)
                }
                y -= dp(8)
            } else {
                if order.count == 2 {
                    let openW = widths[0]
                    let actionW = widths[1]
                    placedButtons.append((.openLink, CGRect(x: x, y: y, width: openW, height: bh)))
                    placedButtons.append((.reply, CGRect(x: x + innerW - actionW, y: y, width: actionW, height: bh)))
                } else if let only = order.first, let w = widths.first {
                    placedButtons.append((only, CGRect(x: x + innerW - w, y: y, width: w, height: bh)))
                }
                y += bh
            }
        }

        y += dp(12)
        let cardFrame = CGRect(x: side, y: top, width: cardW, height: ceil(y - top))
        let accessibility = spoken.joined(separator: ". ")

        let geometry = MessageAlertCardGeometry(
            brandFrame: brandFrame,
            brandSpec: brandSpec,
            badgeFrame: badgeFrame,
            badgeSeverity: a.severity,
            avatar: avatar,
            previewBox: previewBox,
            accentBar: accentBar,
            railTone: MessageAlertRailTone.resolve(for: a),
            bodyToggle: bodyToggle,
            bodyToggleTitle: bodyToggleTitle,
            metaPills: metaPills,
            chips: chips,
            reactionPills: reactionPills,
            threadToggle: threadToggle,
            threadToggleTitle: threadToggleTitle,
            dividers: dividers,
            buttons: placedButtons,
            buttonFont: btnFont,
            stacked: stacked,
            linkTitle: linkTitle,
            isMeetingLink: a.isMeetingLink,
            actionTitle: actionTitle,
            actionSymbol: actionSymbol,
            hasReplied: card.hasReplied,
            disabled: card.replying
        )
        var layout = PromptRowLayout(cardFrame: cardFrame, texts: texts, approval: nil, symbols: symbols, rules: [],
                                     accessibility: accessibility)
        layout.alert = geometry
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
    private let previewBoxView = UIView()
    private let avatarView = UIView()
    private let avatarLabel = UILabel()
    private let accentBar = UIView()
    private let bodyToggle = UIControl()
    private let threadToggle = UIControl()
    private var dividerViews: [UIView] = []
    private var metaViews: [UIView] = []
    private var chipViews: [(UIView, UIImageView)] = []
    private var reactionViews: [UIView] = []
    private var actionButtons: [MessageAlertButton: UIButton] = [:]
    private var railTone: MessageAlertRailTone = .slack
    private var badgeSeverity: MessageAlertCards.Severity = .normal
    private var avatarColorIndex = 0
    private var hasReplied = false

    /// VoiceOver focus order after the card summary itself.
    private(set) var ordered: [UIView] = []

    /// Six accessible avatar background colors (WCAG AA+ against white initials in both Light and Dark).
    private static let avatarColorsLight: [UIColor] = [
        UIColor(hex: 0x4A154B),
        UIColor(hex: 0x1264A3),
        UIColor(hex: 0x007A5A),
        UIColor(hex: 0xB85D19),
        UIColor(hex: 0x6D4AFF),
        UIColor(hex: 0xC6285A),
    ]
    private static let avatarColorsDark: [UIColor] = [
        UIColor(hex: 0x7C3085),
        UIColor(hex: 0x1D7EC2),
        UIColor(hex: 0x1E8F6E),
        UIColor(hex: 0xC96E24),
        UIColor(hex: 0x7C5CFF),
        UIColor(hex: 0xD43F6E),
    ]

    // Semantic + brand vertical accent rail colors (Light / Dark / Increase Contrast).
    private static let railCritical = UIColor.chatDynamic(light: UIColor(hex: 0xD93025), dark: UIColor(hex: 0xFF6B63), highLight: UIColor(hex: 0xA50E0E), highDark: UIColor(hex: 0xFF918A))
    private static let railWarning = UIColor.chatDynamic(light: UIColor(hex: 0xB85D00), dark: UIColor(hex: 0xFFB340), highLight: UIColor(hex: 0x8A4400), highDark: UIColor(hex: 0xFFCC70))
    private static let railPositive = UIColor.chatDynamic(light: UIColor(hex: 0x188038), dark: UIColor(hex: 0x34D399), highLight: UIColor(hex: 0x0D652D), highDark: UIColor(hex: 0x6EE7B7))
    private static let railSlack = UIColor.chatDynamic(light: UIColor(hex: 0x4A154B), dark: UIColor(hex: 0xC982DC), highLight: UIColor(hex: 0x360E37), highDark: UIColor(hex: 0xDFA6EE))
    private static let railCrimson = UIColor.chatDynamic(light: UIColor(hex: 0xD93025), dark: UIColor(hex: 0xF28B82), highLight: UIColor(hex: 0xA50E0E), highDark: UIColor(hex: 0xF8B4AE))
    private static let railBlurple = UIColor.chatDynamic(light: UIColor(hex: 0x5865F2), dark: UIColor(hex: 0x9BA5FF), highLight: UIColor(hex: 0x3C45A5), highDark: UIColor(hex: 0xBCC3FF))
    private static let railBlue = UIColor.chatDynamic(light: UIColor(hex: 0x0B6BCB), dark: UIColor(hex: 0x64B5FF), highLight: UIColor(hex: 0x084C91), highDark: UIColor(hex: 0x96CEFF))
    private static let railGreen = UIColor.chatDynamic(light: UIColor(hex: 0x1E8E3E), dark: UIColor(hex: 0x4CD964), highLight: UIColor(hex: 0x13632A), highDark: UIColor(hex: 0x80E893))
    private static let railOrange = UIColor.chatDynamic(light: UIColor(hex: 0xC85A17), dark: UIColor(hex: 0xFFA05C), highLight: UIColor(hex: 0x993F0A), highDark: UIColor(hex: 0xFFBF90))
    private static let railNeutral = UIColor.chatDynamic(light: UIColor(hex: 0x3B434E), dark: UIColor(hex: 0xA8B2C1), highLight: UIColor(hex: 0x1F2328), highDark: UIColor(hex: 0xD0D7DE))

    private static let badgeCriticalBg = UIColor.chatDynamic(
        light: UIColor(hex: 0xD93025, alpha: 0.12), dark: UIColor(hex: 0xFF6B63, alpha: 0.18),
        highLight: UIColor(hex: 0xD93025, alpha: 0.18), highDark: UIColor(hex: 0xFF6B63, alpha: 0.24)
    )
    private static let badgeWarningBg = UIColor.chatDynamic(
        light: UIColor(hex: 0xB85D00, alpha: 0.12), dark: UIColor(hex: 0xFFB340, alpha: 0.18),
        highLight: UIColor(hex: 0xB85D00, alpha: 0.18), highDark: UIColor(hex: 0xFFB340, alpha: 0.24)
    )
    private static let badgePositiveBg = UIColor.chatDynamic(
        light: UIColor(hex: 0x188038, alpha: 0.12), dark: UIColor(hex: 0x34D399, alpha: 0.18),
        highLight: UIColor(hex: 0x188038, alpha: 0.18), highDark: UIColor(hex: 0x34D399, alpha: 0.24)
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

        previewBoxView.isUserInteractionEnabled = false
        previewBoxView.isHidden = true
        previewBoxView.layer.cornerRadius = dp(10)
        previewBoxView.layer.cornerCurve = .continuous
        insertSubview(previewBoxView, at: 0)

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
        railTone = g.railTone
        badgeSeverity = g.badgeSeverity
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

        if let box = g.previewBox {
            previewBoxView.isHidden = false
            previewBoxView.frame = box
        } else {
            previewBoxView.isHidden = true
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

        // Structured metadata fact pills
        while metaViews.count < g.metaPills.count {
            let pill = UIView()
            pill.isUserInteractionEnabled = false
            pill.layer.cornerCurve = .continuous
            pill.layer.cornerRadius = dp(6)
            insertSubview(pill, at: 0)
            metaViews.append(pill)
        }
        for (i, pill) in metaViews.enumerated() {
            let shown = i < g.metaPills.count
            pill.isHidden = !shown
            guard shown else { continue }
            pill.frame = g.metaPills[i]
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

        // Reaction pills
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
            button.configuration = buttonConfig(kind, g: g)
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

    private func buttonConfig(_ kind: MessageAlertButton, g: MessageAlertCardGeometry) -> UIButton.Configuration {
        let font = g.buttonFont
        var c: UIButton.Configuration
        switch kind {
        case .reply:
            c = .filled()
            c.baseBackgroundColor = g.hasReplied ? ChatPalette.fill2 : ChatPalette.tint
            c.baseForegroundColor = g.hasReplied ? ChatPalette.label : ChatPalette.onTint
            c.title = g.actionTitle.isEmpty ? "Reply" : g.actionTitle
            if !g.actionSymbol.isEmpty {
                c.image = UIImage(systemName: g.actionSymbol,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.78, weight: .semibold))
                c.imagePlacement = .leading
                c.imagePadding = dp(6)
            }
        case .openLink:
            c = .filled()
            c.baseBackgroundColor = ChatPalette.fill2
            c.baseForegroundColor = ChatPalette.label
            c.title = g.linkTitle
            if g.isMeetingLink {
                c.image = UIImage(systemName: "video.fill",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.78, weight: .semibold))
                c.imagePlacement = .leading
                c.imagePadding = dp(6)
            } else {
                c.image = UIImage(systemName: "arrow.up.right",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.76, weight: .semibold))
                c.imagePlacement = .trailing
                c.imagePadding = dp(6)
            }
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

    private func railColor() -> UIColor {
        switch railTone {
        case .critical: Self.railCritical.resolvedColor(with: traitCollection)
        case .warning: Self.railWarning.resolvedColor(with: traitCollection)
        case .positive: Self.railPositive.resolvedColor(with: traitCollection)
        case .slack: Self.railSlack.resolvedColor(with: traitCollection)
        case .crimson: Self.railCrimson.resolvedColor(with: traitCollection)
        case .blurple: Self.railBlurple.resolvedColor(with: traitCollection)
        case .blue: Self.railBlue.resolvedColor(with: traitCollection)
        case .green: Self.railGreen.resolvedColor(with: traitCollection)
        case .orange: Self.railOrange.resolvedColor(with: traitCollection)
        case .neutral: Self.railNeutral.resolvedColor(with: traitCollection)
        case .tint: ChatPalette.tint.resolvedColor(with: traitCollection).withAlphaComponent(0.68)
        }
    }

    private func badgeBackgroundColor() -> UIColor {
        switch badgeSeverity {
        case .normal: ChatPalette.decisionTagBg.resolvedColor(with: traitCollection)
        case .critical: Self.badgeCriticalBg.resolvedColor(with: traitCollection)
        case .warning: Self.badgeWarningBg.resolvedColor(with: traitCollection)
        case .positive: Self.badgePositiveBg.resolvedColor(with: traitCollection)
        }
    }

    private func recolor() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let hair = HQShape.pixel(traitCollection.displayScale)
        badgePill.backgroundColor = badgeBackgroundColor()
        let palette = dark ? Self.avatarColorsDark : Self.avatarColorsLight
        avatarView.backgroundColor = palette[avatarColorIndex % palette.count]
        accentBar.backgroundColor = railColor()

        let divColor = ChatPalette.decisionEdge.resolvedColor(with: traitCollection)
        for v in dividerViews { v.backgroundColor = divColor }

        let chipBg = ChatPalette.fill4.resolvedColor(with: traitCollection)
        previewBoxView.backgroundColor = chipBg
        previewBoxView.layer.borderColor = divColor.cgColor
        previewBoxView.layer.borderWidth = hair
        for pill in metaViews {
            pill.backgroundColor = chipBg
            pill.layer.borderWidth = 0
        }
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
