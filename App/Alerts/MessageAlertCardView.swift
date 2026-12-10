import UIKit

// [alerts] Quiet card for incoming notifications & external events across all channels (owner 2026-12-08: the
// first card "felt too intrusive": two bands, a box inside the card, a coloured circle, pills and two filled buttons).
// One flat `decisionCard` surface with a hairline edge and no shadow, and inside it only text:
// - Source line: small real brand tile (`AppBrandTileView`), sender, workspace/place, the badge as a word
//   (coloured only for a critical / warning / positive alert), the time at the trailing edge.
// - The bot's own note, then the sender's subject and words beside a thin quote rail, clamped at 4 lines.
// - One grey line for facts, files and reactions.
// - One line of text actions: Reply / Respond / Investigate, Thread, More, and Open / Join at the trailing edge.
//   Each keeps a 44 pt hit area. They stack at accessibility sizes and when they don't fit.

// MARK: - Geometry

nonisolated enum MessageAlertButton: Sendable, Hashable {
    case reply
    case openLink
}

nonisolated struct MessageAlertCardGeometry: @unchecked Sendable {
    var brandFrame: CGRect?
    var brandSpec: AppBrandResolver.Spec?
    var badgeSeverity: MessageAlertCards.Severity
    /// The thin rail beside the sender's own words (nil when the card only holds the bot's note).
    var accentBar: CGRect?
    /// The grey line of facts, files and reactions, as drawn ("" when the alert has none).
    var foot: String
    var bodyToggle: CGRect?
    var bodyToggleTitle: String
    var threadToggle: CGRect?
    var threadToggleTitle: String
    /// The words as drawn on the action line ("Thread · 2", "More"): what Voice Control hears.
    var threadWord: String = ""
    var bodyWord: String = ""
    /// Reply and Open's tap targets. Their words are drawn with the card's other text, as Thread and More are.
    var buttons: [(MessageAlertButton, CGRect)]
    /// The link's glyph: the arrow after "Open in Slack", the camera before "Join Zoom".
    var linkIcon: CGRect? = nil
    /// The soft capsule behind each action word; `true` = tinted (Reply, a meeting's Join).
    var pills: [(CGRect, Bool)] = []
    var buttonFont: UIFont
    var stacked: Bool
    var linkTitle: String
    var isMeetingLink: Bool
    var actionTitle: String
    var hasReplied: Bool
    var disabled: Bool
}

// MARK: - Layout

nonisolated enum MessageAlertCardLayout {
    // [alerts] The same edge as the approval and travel cards above it, at the Mac idiom's scale too.
    static var side: CGFloat { PromptLayout.cardSide }
    static var padH: CGFloat { dp(14) }
    static var padV: CGFloat { dp(12) }
    static let bodyClampLines = 4
    /// A folded card's subject: two lines, so it never outweighs the words under it.
    static let titleClampLines = 2
    /// How far a text action's hit area reaches past its words on each side.
    static let hitPad: CGFloat = 10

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
        case .normal: ChatPalette.label2
        case .critical: badgeCriticalFg
        case .warning: badgeWarningFg
        case .positive: badgePositiveFg
        }
    }

    private static func font(_ style: UIFont.TextStyle, _ category: UIContentSizeCategory,
                             weight: UIFont.Weight = .regular, cap: CGFloat? = nil) -> UIFont {
        let stepped = HQFont.drawnSans(weight)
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

    /// The grey line under the words: facts, then files, then reactions, joined with " · ".
    static func footLine(_ a: MessageAlertCards.Alert) -> String {
        var parts = a.meta.map { $0.label.isEmpty ? $0.value : "\($0.label) \($0.value)" }
        if a.attachments.count == 1, let file = a.attachments.first {
            parts.append(file.note.isEmpty ? file.name : "\(file.name) (\(file.note))")
        } else if a.attachments.count > 1 {
            parts.append("\(a.attachments.count) files")
        }
        if !a.reactions.isEmpty { parts.append(a.reactions.map(\.label).joined(separator: "  ")) }
        return parts.joined(separator: " · ")
    }

    /// "Thread · 2" on the action line (the sheet's own title stays `MessageAlertCards.threadTitle`).
    static func threadActionTitle(_ a: MessageAlertCards.Alert) -> String {
        a.thread.count == 1 ? "Earlier" : "Thread · \(a.thread.count)"
    }

    static func make(_ card: MessageAlertCardRow, gap: CGFloat, width: CGFloat,
                     category: UIContentSizeCategory) -> RowLayout {
        let a = card.alert
        let ax = category.isAccessibilityCategory
        let cardW = PromptLayout.cardWidth(for: width)
        let innerW = cardW - 2 * padH
        let top = max(0, gap) + dp(8)
        let x = side + padH

        var texts: [PromptPlacedText] = []
        var symbols: [PromptSymbol] = []
        var spoken: [String] = []

        var y = top + padV

        // 1. Source line: brand tile, sender (or the app when nobody is named), workspace/place, badge word, time.
        let leadFont = font(.subheadline, category, weight: .semibold, cap: 24)
        let quietFont = font(.footnote, category, weight: .regular, cap: 22)
        let badgeFont = a.severity == .normal ? quietFont : font(.footnote, category, weight: .semibold, cap: 22)

        let brandSpec = AppBrandResolver.resolve(alert: a)
        let brandSide: CGFloat = brandSpec != nil ? ceil(min(22, max(18, leadFont.pointSize * 1.2))) : 0
        let textX = brandSide > 0 ? x + brandSide + dp(8) : x
        let headRoom = max(60, x + innerW - textX)

        var whenLayout: TextKitLayout?
        if !a.when.isEmpty && !ax {
            let wl = TextKitLayout(PromptLayout.text(a.when, quietFont, ChatPalette.label2), width: nil)
            if wl.size.width <= headRoom * 0.42 { whenLayout = wl }
        }

        let lead = !a.from.isEmpty ? a.from : (a.app.isEmpty ? "Notification" : a.app)
        var details: [String] = []
        // The tile already says which app; without one, name it.
        if !a.from.isEmpty && brandSpec == nil && !a.app.isEmpty { details.append(a.app) }
        let detail = MessageAlertCards.headerDetail(a)
        if !detail.isEmpty { details.append(detail) }
        if whenLayout == nil && !a.when.isEmpty { details.append(a.when) }

        // Never the same word twice on the line ("DM · DM").
        let said = ([a.app, lead] + details.flatMap { $0.components(separatedBy: " · ") }).map { $0.lowercased() }
        let showBadge = !a.badge.isEmpty && !said.contains(a.badge.lowercased())
        func headLine(_ details: [String]) -> NSAttributedString {
            let s = NSMutableAttributedString(attributedString: PromptLayout.text(lead, leadFont, ChatPalette.label))
            for part in details { s.append(PromptLayout.text(" · " + part, quietFont, ChatPalette.label2)) }
            if showBadge {
                s.append(PromptLayout.text(" · ", quietFont, ChatPalette.label2))
                s.append(PromptLayout.text(a.badge, badgeFont, badgeTextColor(for: a.severity)))
            }
            return s
        }
        let whenW = whenLayout.map { ceil($0.size.width) + dp(8) } ?? 0
        let headW = max(60, headRoom - whenW)
        // One line: when it is too long the grey details go first, last one first, so the badge word (the one that
        // says "Incident" or "Urgent") is never the part that is cut. Accessibility sizes wrap instead.
        var shown = details.flatMap { $0.components(separatedBy: " · ") }
        if !ax {
            while !shown.isEmpty, TextKitLayout(headLine(shown), width: nil).size.width > headW { shown.removeLast() }
        }
        let (headLayout, _) = PromptLayout.clamped(headLine(shown), width: headW, maxLines: ax ? 4 : 1)

        let headH = max(brandSide, headLayout.size.height)
        let firstLineH = min(headH, max(brandSide, ceil(leadFont.lineHeight)))
        let brandFrame: CGRect? = brandSide > 0
            ? CGRect(x: x, y: y + ((firstLineH - brandSide) / 2).rounded(), width: brandSide, height: brandSide)
            : nil
        let headY = y + ((headH - headLayout.size.height) / 2).rounded()
        texts.append(PromptPlacedText(
            text: headLayout,
            frame: CGRect(x: textX, y: headY, width: headLayout.size.width, height: headLayout.size.height)
        ))
        if let wl = whenLayout {
            // On the sender's baseline, not centred on its own (the two sizes then sit a hair apart).
            texts.append(PromptPlacedText(
                text: wl,
                frame: CGRect(x: x + innerW - ceil(wl.size.width), y: headY + headLayout.lastBaseline - wl.lastBaseline,
                              width: ceil(wl.size.width), height: wl.size.height)
            ))
        }
        let spokenHead = ([a.app, a.workspace, a.place] + (showBadge ? [a.badge] : [])).filter { !$0.isEmpty }.joined(separator: ", ")
        if !spokenHead.isEmpty { spoken.append(spokenHead) }
        let spokenFrom = [a.from.isEmpty ? nil : "From \(a.from)", a.when.isEmpty ? nil : a.when]
            .compactMap { $0 }.joined(separator: ", ")
        if !spokenFrom.isEmpty { spoken.append(spokenFrom) }
        y += headH

        var accentBar: CGRect?
        var wordsCut = false
        var wordsLong = false
        let clamp = card.bodyExpanded ? 0 : bodyClampLines
        let titleClamp = card.bodyExpanded ? 0 : titleClampLines
        let titleFont = font(.subheadline, category, weight: .semibold)

        if !a.body.isEmpty {
            // 2. The bot's own note above the sender's words.
            if !a.note.isEmpty {
                y += dp(8)
                let noteAttr = bodyAttributed(a.note, category, color: ChatPalette.label)
                let (noteLayout, cut) = PromptLayout.clamped(noteAttr, width: innerW, maxLines: clamp)
                wordsCut = wordsCut || cut
                wordsLong = wordsLong || (card.bodyExpanded && PromptLayout.clamped(noteAttr, width: innerW, maxLines: bodyClampLines).1)
                texts.append(PromptPlacedText(text: noteLayout,
                                              frame: CGRect(x: x, y: y, width: innerW, height: noteLayout.size.height)))
                spoken.append(noteAttr.string)
                y += noteLayout.size.height
            }

            // 3. The sender's subject and words beside a thin quote rail.
            y += dp(8)
            let quoteTop = y
            let contentX = x + dp(12)
            let contentW = max(60, innerW - dp(12))
            if !a.title.isEmpty {
                // [alerts] A long subject keeps to two lines, and More shows all of it.
                let titleAttr = PromptLayout.text(a.title, titleFont, ChatPalette.label)
                let (titleLayout, titleCut) = PromptLayout.clamped(titleAttr, width: contentW, maxLines: titleClamp)
                wordsCut = wordsCut || titleCut
                wordsLong = wordsLong || (card.bodyExpanded && PromptLayout.clamped(titleAttr, width: contentW, maxLines: titleClampLines).1)
                texts.append(PromptPlacedText(text: titleLayout,
                                              frame: CGRect(x: contentX, y: y, width: contentW, height: titleLayout.size.height)))
                spoken.append(a.title)
                y += titleLayout.size.height + dp(3)
            }
            let bodyAttr = bodyAttributed(a.body, category, color: ChatPalette.label)
            let (bodyLayout, cut) = PromptLayout.clamped(bodyAttr, width: contentW, maxLines: clamp)
            wordsCut = wordsCut || cut
            wordsLong = wordsLong || (card.bodyExpanded && PromptLayout.clamped(bodyAttr, width: contentW, maxLines: bodyClampLines).1)
            texts.append(PromptPlacedText(text: bodyLayout,
                                          frame: CGRect(x: contentX, y: y, width: contentW, height: bodyLayout.size.height)))
            spoken.append(bodyAttr.string)
            y += bodyLayout.size.height
            accentBar = CGRect(x: x, y: quoteTop + dp(2), width: dp(2), height: max(8, y - quoteTop - dp(4)))
        } else if !a.note.isEmpty || !a.title.isEmpty {
            // Note-only alert (the bot's words, nothing quoted): plain lines, no rail.
            y += dp(8)
            if !a.title.isEmpty {
                let titleAttr = PromptLayout.text(a.title, titleFont, ChatPalette.label)
                let (titleLayout, titleCut) = PromptLayout.clamped(titleAttr, width: innerW, maxLines: titleClamp)
                wordsCut = wordsCut || titleCut
                wordsLong = wordsLong || (card.bodyExpanded && PromptLayout.clamped(titleAttr, width: innerW, maxLines: titleClampLines).1)
                texts.append(PromptPlacedText(text: titleLayout,
                                              frame: CGRect(x: x, y: y, width: innerW, height: titleLayout.size.height)))
                spoken.append(a.title)
                y += titleLayout.size.height + (a.note.isEmpty ? 0 : dp(3))
            }
            if !a.note.isEmpty {
                let noteAttr = bodyAttributed(a.note, category, color: ChatPalette.label)
                let (noteLayout, cut) = PromptLayout.clamped(noteAttr, width: innerW, maxLines: clamp)
                wordsCut = wordsCut || cut
                wordsLong = wordsLong || (card.bodyExpanded && PromptLayout.clamped(noteAttr, width: innerW, maxLines: bodyClampLines).1)
                texts.append(PromptPlacedText(text: noteLayout,
                                              frame: CGRect(x: x, y: y, width: innerW, height: noteLayout.size.height)))
                spoken.append(noteAttr.string)
                y += noteLayout.size.height
            }
        }

        // 4. One grey line: facts, files, reactions (all of it once More is open).
        let foot = footLine(a)
        if !foot.isEmpty {
            y += dp(8)
            let footAttr = PromptLayout.text(foot, quietFont, ChatPalette.label2)
            let footClamp = ax ? 3 : 2
            let (footLayout, cut) = PromptLayout.clamped(footAttr, width: innerW, maxLines: card.bodyExpanded ? 0 : footClamp)
            wordsCut = wordsCut || cut
            wordsLong = wordsLong || (card.bodyExpanded && PromptLayout.clamped(footAttr, width: innerW, maxLines: footClamp).1)
            texts.append(PromptPlacedText(text: footLayout,
                                          frame: CGRect(x: x, y: y, width: innerW, height: footLayout.size.height)))
            y += footLayout.size.height
            spoken.append(contentsOf: a.meta.map(\.displayText))
            spoken.append(contentsOf: a.attachments.map { ["Attachment", $0.name, $0.note].filter { !$0.isEmpty }.joined(separator: ", ") })
            if !a.reactions.isEmpty { spoken.append("Reactions: " + a.reactions.map(\.label).joined(separator: ", ")) }
        }

        // 5. Replied / handled delivery status line when the user acted from this card.
        if let reply = card.reply {
            y += dp(8)
            let statusFont = font(.footnote, category, weight: .semibold, cap: 22)
            let m = ceil(min(20, max(14, statusFont.pointSize * 1.1)))
            let firstH = max(ceil(statusFont.lineHeight), m)

            let statusMeta: (icon: String, style: PromptSymbol.Style, color: UIColor, lead: String) = {
                switch reply.delivery {
                // [alerts] Sent to the bot, not yet done by it: a plain arrow, never a green check.
                case .sent: ("arrow.up.circle", .quiet, ChatPalette.label2, a.action.receiptLead)
                case .sending: ("clock", .quiet, ChatPalette.label2, a.action.sendingLead)
                case .queued: ("clock", .quiet, ChatPalette.label2, a.action.queuedLead)
                // [alerts] On a live chat a reply kept with an error mark may well have gone (a refused one is
                // removed), so it reads as the ask cards do, never as a retry.
                case .failed: ("exclamationmark.circle", .quiet, ChatPalette.label2, "Delivery unconfirmed")
                }
            }()

            let statusAttr = NSMutableAttributedString(attributedString: PromptLayout.text(statusMeta.lead, statusFont, statusMeta.color))
            if !reply.text.isEmpty {
                let preview = reply.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                statusAttr.append(PromptLayout.text(" · " + preview, quietFont, ChatPalette.label2))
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
            spoken.append(reply.text.isEmpty ? statusMeta.lead : "\(statusMeta.lead): \(reply.text)")
        }

        // 6. Action line, words on small soft pills: Reply / Respond / Investigate, Thread, More … Open / Join at the trailing edge.
        let actionFont = font(.subheadline, category, weight: .medium, cap: 24)
        var linkTitle = a.link?.title ?? MessageAlertCards.defaultLinkTitle(a.app, url: a.link?.url)
        let actionTitle = a.action.buttonTitle
        let showReply = a.action != .none && !actionTitle.isEmpty
        let showOpen = a.link != nil
        let threadTitle = a.thread.isEmpty ? "" : threadActionTitle(a)
        let moreTitle = (wordsCut || (card.bodyExpanded && wordsLong)) ? (card.bodyExpanded ? "Less" : "More") : ""

        func textW(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: [.font: actionFont]).width) + 1 }
        let linkIconSide = ceil(actionFont.pointSize * (a.isMeetingLink ? 1.15 : 0.72))
        func openW(_ title: String) -> CGFloat { textW(title) + linkIconSide + dp(4) }
        let replyColor = card.hasReplied ? ChatPalette.label2 : ChatPalette.tintText
        let openColor = a.isMeetingLink ? ChatPalette.tintText : ChatPalette.label2
        var linkIcon: CGRect?

        var placedButtons: [(MessageAlertButton, CGRect)] = []
        var bodyToggle: CGRect?
        var threadToggle: CGRect?
        var stacked = false
        var pills: [(CGRect, Bool)] = []

        if showReply || showOpen || !threadTitle.isEmpty || !moreTitle.isEmpty {
            let lineH = ceil(actionFont.lineHeight)
            let hitH = max(44, lineH + dp(12))
            // Each action is a word on a small soft pill (owner, 2026-12-08: "The pills help.").
            let padX: CGFloat = dp(11)
            let pillH = lineH + dp(10)
            let wordGap: CGFloat = dp(8)
            let leftWidths = [showReply ? textW(actionTitle) : nil, threadTitle.isEmpty ? nil : textW(threadTitle),
                              moreTitle.isEmpty ? nil : textW(moreTitle)].compactMap { $0 }.map { $0 + 2 * padX }
            let leftTotal = leftWidths.reduce(0, +) + CGFloat(max(0, leftWidths.count - 1)) * wordGap
            func fits(_ title: String) -> Bool {
                leftTotal + (showOpen ? (leftWidths.isEmpty ? 0 : wordGap) + openW(title) + 2 * padX : 0) <= innerW
            }
            if ax {
                stacked = true
            } else if !fits(linkTitle) {
                if showOpen && !a.isMeetingLink && fits("Open") { linkTitle = "Open" } else { stacked = true }
            }

            func hit(_ minX: CGFloat, _ lineY: CGFloat, _ w: CGFloat) -> CGRect {
                CGRect(x: minX - hitPad, y: lineY + ((lineH - hitH) / 2).rounded(), width: max(44, w + 2 * hitPad), height: hitH)
            }
            func word(_ title: String, _ minX: CGFloat, _ lineY: CGFloat, _ color: UIColor = ChatPalette.label2) -> CGRect {
                let layout = TextKitLayout(linkText(title, actionFont, color), width: nil)
                texts.append(PromptPlacedText(text: layout, frame: CGRect(x: minX, y: lineY + ((lineH - layout.size.height) / 2).rounded(),
                                                                          width: layout.size.width, height: layout.size.height)))
                return hit(minX, lineY, ceil(layout.size.width))
            }

            /// The link's words and its glyph (a meeting's camera leads, the arrow trails), starting at `minX`.
            func open(_ minX: CGFloat, _ lineY: CGFloat) -> CGRect {
                let iconY = lineY + ((lineH - linkIconSide) / 2).rounded()
                let textMinX = a.isMeetingLink ? minX + linkIconSide + dp(4) : minX
                _ = word(linkTitle, textMinX, lineY, openColor)
                let iconX = a.isMeetingLink ? minX : minX + textW(linkTitle) + dp(4) - 1
                linkIcon = CGRect(x: iconX, y: iconY, width: linkIconSide, height: linkIconSide)
                return hit(minX, lineY, openW(linkTitle))
            }

            y += dp(10)
            if stacked {
                // One action per line, each a full hit row.
                y += ((hitH - lineH) / 2).rounded()
                let pitch = hitH + dp(2)
                var first = true
                func nextLine() -> CGFloat {
                    if !first { y += pitch }
                    first = false
                    return y
                }
                func plate(_ lineY: CGFloat, _ w: CGFloat, _ tinted: Bool) {
                    pills.append((CGRect(x: x, y: lineY - ((pillH - lineH) / 2).rounded(), width: min(innerW, w + 2 * padX), height: pillH), tinted))
                }
                if showReply { let ly = nextLine(); plate(ly, textW(actionTitle), !card.hasReplied); placedButtons.append((.reply, word(actionTitle, x + padX, ly, replyColor))) }
                if !threadTitle.isEmpty { let ly = nextLine(); plate(ly, textW(threadTitle), false); threadToggle = word(threadTitle, x + padX, ly) }
                if !moreTitle.isEmpty { let ly = nextLine(); plate(ly, textW(moreTitle), false); bodyToggle = word(moreTitle, x + padX, ly) }
                if showOpen { let ly = nextLine(); plate(ly, openW(linkTitle), a.isMeetingLink); placedButtons.append((.openLink, open(x + padX, ly))) }
                y += lineH + ((hitH - lineH) / 2).rounded() - dp(6)
            } else {
                var lx = x
                let ly = y + ((pillH - lineH) / 2).rounded()
                func plate(_ minX: CGFloat, _ w: CGFloat, _ tinted: Bool) {
                    pills.append((CGRect(x: minX, y: y, width: w + 2 * padX, height: pillH), tinted))
                }
                if showReply {
                    plate(lx, textW(actionTitle), !card.hasReplied)
                    placedButtons.append((.reply, word(actionTitle, lx + padX, ly, replyColor)))
                    lx += textW(actionTitle) + 2 * padX + wordGap
                }
                if !threadTitle.isEmpty {
                    plate(lx, textW(threadTitle), false)
                    let frame = word(threadTitle, lx + padX, ly)
                    threadToggle = frame
                    lx += textW(threadTitle) + 2 * padX + wordGap
                }
                if !moreTitle.isEmpty {
                    plate(lx, textW(moreTitle), false)
                    bodyToggle = word(moreTitle, lx + padX, ly)
                }
                if showOpen {
                    let start = x + innerW - openW(linkTitle) - 2 * padX
                    plate(start, openW(linkTitle), a.isMeetingLink)
                    placedButtons.append((.openLink, open(start + padX, ly)))
                }
                // The words' 44 pt tap targets end inside the card at every text size.
                y += pillH + max(0, ceil((hitH - pillH) / 2) - padV)
            }
        }

        y += padV
        let cardFrame = CGRect(x: side, y: top, width: cardW, height: ceil(y - top))
        let accessibility = spoken.joined(separator: ". ")

        let geometry = MessageAlertCardGeometry(
            brandFrame: brandFrame,
            brandSpec: brandSpec,
            badgeSeverity: a.severity,
            accentBar: accentBar,
            foot: foot,
            bodyToggle: bodyToggle,
            bodyToggleTitle: moreTitle.isEmpty ? "" : (card.bodyExpanded ? "Show less" : "More"),
            threadToggle: threadToggle,
            threadToggleTitle: a.thread.isEmpty ? "" : MessageAlertCards.threadTitle(a),
            threadWord: threadTitle,
            bodyWord: moreTitle,
            buttons: placedButtons,
            linkIcon: linkIcon,
            pills: pills,
            buttonFont: actionFont,
            stacked: stacked,
            linkTitle: linkTitle,
            isMeetingLink: a.isMeetingLink,
            actionTitle: actionTitle,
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
    private let accentBar = UIView()
    private let bodyToggle = AlertWordControl()
    private let threadToggle = AlertWordControl()
    private var actionButtons: [MessageAlertButton: AlertWordControl] = [:]
    private let linkIcon = UIImageView()
    private var pillViews: [UIView] = []
    private var pillTinted: [Bool] = []
    private var linkTinted = false
    private var severity: MessageAlertCards.Severity = .normal

    /// VoiceOver focus order after the card summary itself.
    private(set) var ordered: [UIView] = []

    // The quote rail's colour for an alert that carries a severity (Light / Dark / Increase Contrast).
    private static let railCritical = UIColor.chatDynamic(light: UIColor(hex: 0xD93025), dark: UIColor(hex: 0xFF6B63), highLight: UIColor(hex: 0xA50E0E), highDark: UIColor(hex: 0xFF918A))
    private static let railWarning = UIColor.chatDynamic(light: UIColor(hex: 0xB85D00), dark: UIColor(hex: 0xFFB340), highLight: UIColor(hex: 0x8A4400), highDark: UIColor(hex: 0xFFCC70))
    private static let railPositive = UIColor.chatDynamic(light: UIColor(hex: 0x188038), dark: UIColor(hex: 0x34D399), highLight: UIColor(hex: 0x0D652D), highDark: UIColor(hex: 0x6EE7B7))

    override init(frame: CGRect) {
        super.init(frame: frame)

        brandTile.isHidden = true
        addSubview(brandTile)

        accentBar.isUserInteractionEnabled = false
        accentBar.isHidden = true
        accentBar.layer.cornerRadius = dp(1)   // scale-ok: half of the 2 pt rail, so its ends are round
        accentBar.layer.cornerCurve = .continuous
        addSubview(accentBar)

        linkIcon.isHidden = true
        linkIcon.contentMode = .scaleAspectFit
        linkIcon.isUserInteractionEnabled = false
        addSubview(linkIcon)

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
            Self.outline(control)
        }
        bodyToggle.addAction(UIAction { [weak self] _ in self?.onBodyToggle?() }, for: .touchUpInside)
        threadToggle.addAction(UIAction { [weak self] _ in self?.onThread?() }, for: .touchUpInside)

        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self, UITraitAccessibilityContrast.self]) { (view: MessageAlertCardView, _) in
            view.recolor()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The Mac pointer's outline around an action: its pill, not the whole 44 pt hit area.
    private static func outline(_ control: AlertWordControl) {
        PointerEffects.outline(control) { [weak control] in
            guard let control, control.bounds.width > 0, control.bounds.height > 0 else { return nil }
            let rect = control.plateRect
            return PointerEffects.Outline(rect: rect, radius: HQShape.radius(rect.height / 2, .capsule), strong: false)
        }
    }

    func cancelLoads() {
        brandTile.cancel()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    func configure(_ g: MessageAlertCardGeometry) {
        severity = g.badgeSeverity

        if let bf = g.brandFrame, let spec = g.brandSpec {
            brandTile.frame = bf
            brandTile.configure(spec)
        } else {
            brandTile.configure(nil)
        }

        if let bar = g.accentBar {
            accentBar.isHidden = false
            accentBar.frame = bar
        } else {
            accentBar.isHidden = true
        }

        ordered = []

        while pillViews.count < g.pills.count {
            let v = UIView(); v.isUserInteractionEnabled = false; v.layer.cornerCurve = .continuous
            insertSubview(v, at: 0); pillViews.append(v)
        }
        pillTinted = g.pills.map(\.1)
        func pill(under frame: CGRect) -> CGRect? {
            g.pills.first { frame.contains(CGPoint(x: $0.0.midX, y: $0.0.midY)) }.map { $0.0.offsetBy(dx: -frame.minX, dy: -frame.minY) }
        }
        for (i, v) in pillViews.enumerated() {
            v.isHidden = i >= g.pills.count
            if i < g.pills.count { v.frame = g.pills[i].0; v.layer.cornerRadius = HQShape.radius(g.pills[i].0.height / 2, .capsule) }
        }

        var shownButtons = Set<MessageAlertButton>()
        for (kind, frame) in g.buttons {
            let button = actionButtons[kind] ?? makeActionButton(kind)
            button.isHidden = false
            button.frame = frame
            button.pill = pill(under: frame)
            button.accessibilityLabel = kind == .reply ? (g.actionTitle.isEmpty ? "Reply" : g.actionTitle) : g.linkTitle
            button.isEnabled = kind == .openLink || !g.disabled
            PointerEffects.outlineDidLayout(button)
            shownButtons.insert(kind)
        }
        if let frame = g.linkIcon {
            linkIcon.isHidden = false
            linkIcon.frame = frame
            linkTinted = g.isMeetingLink
            linkIcon.image = UIImage(systemName: g.isMeetingLink ? "video.fill" : "arrow.up.right",
                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: frame.height * (g.isMeetingLink ? 0.68 : 0.82),
                                                                                    weight: g.isMeetingLink ? .medium : .semibold))
        } else {
            linkIcon.isHidden = true
        }
        for (kind, button) in actionButtons where !shownButtons.contains(kind) { button.isHidden = true }
        if shownButtons.contains(.reply), let reply = actionButtons[.reply] { ordered.append(reply) }

        if let tt = g.threadToggle {
            threadToggle.isHidden = false
            threadToggle.frame = tt
            threadToggle.pill = pill(under: tt)
            threadToggle.accessibilityLabel = g.threadToggleTitle
            threadToggle.accessibilityUserInputLabels = [g.threadWord, g.threadToggleTitle].filter { !$0.isEmpty }
            PointerEffects.outlineDidLayout(threadToggle)
            ordered.append(threadToggle)
        } else {
            threadToggle.isHidden = true
        }

        if let bt = g.bodyToggle {
            bodyToggle.isHidden = false
            bodyToggle.frame = bt
            bodyToggle.pill = pill(under: bt)
            bodyToggle.accessibilityLabel = g.bodyToggleTitle
            bodyToggle.accessibilityUserInputLabels = [g.bodyWord, g.bodyToggleTitle].filter { !$0.isEmpty }
            PointerEffects.outlineDidLayout(bodyToggle)
            ordered.append(bodyToggle)
        } else {
            bodyToggle.isHidden = true
        }

        if shownButtons.contains(.openLink), let open = actionButtons[.openLink] { ordered.append(open) }

        recolor()
    }

    private func makeActionButton(_ kind: MessageAlertButton) -> AlertWordControl {
        let button = AlertWordControl()
        button.isAccessibilityElement = true
        button.accessibilityIdentifier = kind == .reply ? "alert.reply" : "alert.open"
        button.accessibilityTraits = kind == .openLink ? .link : .button
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            switch kind {
            case .reply: self.onReply?()
            case .openLink: self.onOpenLink?()
            }
        }, for: .touchUpInside)
        addSubview(button)
        Self.outline(button)
        actionButtons[kind] = button
        return button
    }

    private func recolor() {
        for (i, v) in pillViews.enumerated() where i < pillTinted.count {
            v.backgroundColor = (pillTinted[i] ? ChatPalette.tintText.withAlphaComponent(0.12) : ChatPalette.label.withAlphaComponent(0.06))
                .resolvedColor(with: traitCollection)
        }
        linkIcon.tintColor = (linkTinted ? ChatPalette.tintText : ChatPalette.label2).resolvedColor(with: traitCollection)
        switch severity {
        case .critical: accentBar.backgroundColor = Self.railCritical.resolvedColor(with: traitCollection)
        case .warning: accentBar.backgroundColor = Self.railWarning.resolvedColor(with: traitCollection)
        case .positive: accentBar.backgroundColor = Self.railPositive.resolvedColor(with: traitCollection)
        case .normal: accentBar.backgroundColor = ChatPalette.label3.resolvedColor(with: traitCollection)
        }
    }
}

/// A drawn word's tap target ("Thread · 2", "More"). The word itself is in the cell's text layer above, so a finger
/// down shows as a faint plate behind it, as the plain buttons beside it dim.
final class AlertWordControl: UIControl {
    private let plate = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        plate.isUserInteractionEnabled = false
        plate.alpha = 0
        plate.layer.cornerCurve = .continuous
        addSubview(plate)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The action's pill in this control's coordinates: where the press tint and the pointer's outline go.
    var pill: CGRect? { didSet { setNeedsLayout() } }
    var plateRect: CGRect {
        if let pill { return pill }
        let h = min(bounds.height, 30)
        return CGRect(x: dp(2), y: ((bounds.height - h) / 2).rounded(), width: max(0, bounds.width - dp(4)), height: h)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        plate.frame = plateRect
        plate.layer.cornerRadius = HQShape.radius(plate.frame.height / 2, .capsule)
    }

    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            plate.backgroundColor = ChatPalette.label.resolvedColor(with: traitCollection).withAlphaComponent(0.1)
            UIView.animate(withDuration: isHighlighted ? 0.05 : 0.2) { self.plate.alpha = self.isHighlighted ? 1 : 0 }   // motion-ok: press tint fades only, nothing moves
        }
    }
}
