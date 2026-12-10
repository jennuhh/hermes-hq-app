import UIKit

/// Fonts and text metrics for one Dynamic Type size. Built once per content size category (on any thread) and handed
/// to the off-main layout code; UIFont and UIColor are thread-safe.
nonisolated struct ChatStyle: @unchecked Sendable {
    let category: UIContentSizeCategory
    let isAccessibilitySize: Bool
    /// [a11y] Bold Text: the transcript is drawn by the app, so its weights step up here (HQFont.drawn), but only
    /// when the system has not already handed out heavier fonts (`HQAccessibility.stepsDrawnWeights`): on a real
    /// phone with Bold Text on, `systemFont` and `preferredFont` are already heavier and a second step would double up.
    /// [portal] Nor is text set in Mona Sans stepped here: the face takes Bold Text's step on its own axis
    /// (`HQFont.portalWeight`). Code, the system monospace, keeps this step.
    let bold: Bool

    /// The message text: your and the bot's bubbles and the Markdown inside replies, and the message box's words.
    /// [type-body] × `ThemeState.chatText` (1 now: the app around it is 15 pt too).
    let body: UIFont
    /// [type-body] The app's own body size around the chat (13 pt on the Mac's screen, the same as `body` on the
    /// iPhone and iPad), for cards and controls in the transcript that are sized from the body but aren't message
    /// text (the Tasks offer and Added cards, the delegate card, the Try Again capsule).
    let chromeBody: CGFloat
    let bodyBold: UIFont
    let bodyItalic: UIFont
    let bodyBoldItalic: UIFont
    /// Body line height (line-height 1.3).
    let bodyLineHeight: CGFloat
    /// "Stopped before <Bot> replied" (13 pt at the default size).
    let stoppedLine: UIFont
    let inlineCode: UIFont
    let code: UIFont
    let codeLineHeight: CGFloat
    let codeLabel: UIFont
    let table: UIFont
    let tableBold: UIFont
    let tableLineHeight: CGFloat
    let headings: [UIFont]          // h1, h2, h3 (h4–h6 reuse h3's size)
    let time: UIFont
    /// "Show More" under a clamped message: the time's size, semibold.
    let timeBold: UIFont
    let timeLineHeight: CGFloat
    let day: UIFont
    let tool: UIFont
    let toolMeta: UIFont
    let notice: UIFont
    let caption: UIFont
    let errorTitle: UIFont
    let errorBody: UIFont
    let paragraphGap: CGFloat
    let listIndent: CGFloat
    /// The tool row's glyph and chevron: 18 / 14 pt at the default size, growing with the row's text (spec 06 §10).
    let toolGlyph: CGFloat
    let toolChevron: CGFloat

    /// [type] The same face at another weight: the system font by weight (a system descriptor's name pins its weight),
    /// a skin's family by its weight trait; italic kept. [portal] Mona Sans by the desktop's step for the weight
    /// (`HQFont.portalWeighted`), its slant and a table's fixed-width figures kept.
    static func weighted(_ f: UIFont, _ weight: UIFont.Weight) -> UIFont {
        if let made = HQFont.portalWeighted(f, weight) { return made }
        let italic = f.fontDescriptor.symbolicTraits.contains(.traitItalic)
        var made: UIFont
        if f.familyName.hasPrefix(".") {   // a system face: monospaced in a mono skin, else SF
            let mono = f.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
            made = HQFont.face(size: f.pointSize, weight: weight, family: mono ? Skin.monospacedFamily : nil)
        } else {
            made = UIFont(descriptor: UIFontDescriptor(fontAttributes: [
                .family: f.familyName, .traits: [UIFontDescriptor.TraitKey.weight: weight.rawValue]]), size: f.pointSize)
        }
        if italic, let d = made.fontDescriptor.withSymbolicTraits(made.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            made = UIFont(descriptor: d, size: f.pointSize)
        }
        return made
    }

    static func make(category: UIContentSizeCategory, bold: Bool = HQAccessibility.stepsDrawnWeights) -> ChatStyle {
        ChatStyle(category: category, bold: bold)
    }

    private init(category: UIContentSizeCategory, bold: Bool) {
        self.category = category
        self.bold = bold
        // [portal] Mona Sans is the face in Portal alone (`ThemeState.effectiveSansFamily`).
        let portal = HQFont.sansStepsItself
        // The look's own text: Bold Text's step by weight, [portal] but not for Mona Sans, which steps itself.
        let sansBold = bold && !portal
        // `w`: code (the system monospace in every look). `ws`: the look's own text.
        func w(_ weight: UIFont.Weight) -> UIFont.Weight { HQFont.drawn(weight, bold: bold) }
        func ws(_ weight: UIFont.Weight) -> UIFont.Weight { HQFont.drawn(weight, bold: sansBold) }
        isAccessibilitySize = category.isAccessibilityCategory
        let traits = UITraitCollection(preferredContentSizeCategory: category)
        func font(_ style: UIFont.TextStyle) -> UIFont {
            let preferred = HQFont.preferred(style, compatibleWith: traits)
            guard sansBold else { return preferred }
            let heavy = style == .headline ? UIFont.Weight.bold : .semibold
            return HQFont.face(ofSize: preferred.pointSize, weight: heavy)
        }
        func capped(_ style: UIFont.TextStyle, _ cap: CGFloat, weight: UIFont.Weight = .regular, tabular: Bool = false) -> UIFont {
            let size = min(font(style).pointSize, cap)
            var f = HQFont.face(ofSize: size, weight: ws(weight))
            if tabular, let fixed = HQFont.portalTabular(f) {   // [portal] Mona Sans, by CoreText so its weight stays
                f = fixed
            } else if tabular {
                let d = f.fontDescriptor.addingAttributes([.featureSettings: [[
                    UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                    UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
                ]]])
                f = UIFont(descriptor: d, size: f.pointSize)
            }
            return f
        }
        func withTraits(_ f: UIFont, _ t: UIFontDescriptor.SymbolicTraits) -> UIFont {
            if t == .traitItalic, let slanted = HQFont.portalItalic(f) { return slanted }   // [portal] no italic face
            guard let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(t)) else { return f }
            return UIFont(descriptor: d, size: f.pointSize)
        }
        // [type-body] The chat's one factor (`ThemeState.chatText`, 15 / 13 on the Mac, 1 elsewhere): the message
        // text and everything in the reply that keeps its relation to it (bold, italic, inline code, code blocks and
        // their label, tables, headings, line heights, paragraph gaps, list indents). Times, the day line, tool
        // rows, notices and error cards stay the app's size.
        // [portal] On the Mac in Portal the factor carries the desktop's transcript step too, 14 px beside the app's
        // 15 pt (`PortalTranscript.textFactor`; redesign.css:7, measured 14px): 14 pt at UI Scale 100 %, and UI Scale
        // still multiplies it. Mona Sans is made again at the new size, so its weight axis is kept.
        let chat = CGFloat(ThemeState.chatText) * PortalTranscript.textFactor(ThemeTable.current.state)
        func chatFont(_ f: UIFont, weight: UIFont.Weight = .regular) -> UIFont {
            guard chat != 1 else { return f }
            let size = MacTypeSteps.whole((f.pointSize * chat * 2).rounded() / 2)
            return portal ? HQFont.face(ofSize: size, weight: ws(weight)) : f.withSize(size)
        }
        let uiBody = font(.body)
        chromeBody = uiBody.pointSize
        let nativeChat = !ThemeTable.desktopLook
        let baseBody = chatFont(uiBody)
        let body: UIFont
        if nativeChat {
            // Larger, lighter-weight chat prose in Native Look (18 pt on iOS/iPad, 16 pt on Mac at default scale),
            // scaling with Dynamic Type and UI Scale; Accessibility Bold Text and monospaced skins keep their weight.
            let scale: CGFloat = DeviceWord.isMac ? (16.0 / 15.0) : (18.0 / 17.0)
            let size = MacTypeSteps.whole((baseBody.pointSize * scale * 2).rounded() / 2)
            let usesLight = !sansBold && !HQAccessibility.systemBoldsFonts && !ThemeTable.current.state.skin.usesMonospacedUI
            body = usesLight ? HQFont.face(ofSize: size, weight: .light) : baseBody.withSize(size)
        } else {
            body = baseBody
        }
        self.body = body
        // Strong bold emphasis in Native Look so rich formatting pops against lighter prose; Portal/Desktop Look keep
        // semibold. Bold Text (`sansBold`) keeps heavy.
        let emphasisWeight: UIFont.Weight = nativeChat ? .bold : .semibold
        bodyBold = sansBold ? HQFont.face(ofSize: body.pointSize, weight: .heavy) : Self.weighted(body, emphasisWeight)
        bodyItalic = withTraits(body, .traitItalic)
        bodyBoldItalic = sansBold ? withTraits(bodyBold, .traitItalic) : Self.weighted(bodyItalic, emphasisWeight)
        // [mac] Grok Bot's 22 pt lines for 15 pt text: the Mac reads at arm's length, with room to spare.
        // [calm-chat] Slightly roomier 1.36× pitch on iOS/iPad so long structured briefings breathe cleanly.
        // [portal] The desktop's transcript leading, 1.6 (components/assistant-ui/thread/redesign.css:19, :86, :564):
        // Mona Sans stands 1.41 em tall, over the iPhone's 1.36 pitch.
        bodyLineHeight = (body.pointSize * (portal ? 1.6 : DeviceWord.isMac ? 1.45 : 1.36)).rounded(.up)
        // [portal] The desktop's inline code is 0.9 em as it falls, 12.6 beside 14 (`PortalTranscript.inlineCodeSize`;
        // measurements :75), where the whole point made 13.
        inlineCode = portal ? HQFont.monoBase(ofSize: PortalTranscript.inlineCodeSize(bodySize: body.pointSize), weight: w(.regular))
                            : HQFont.monoFace(ofSize: (body.pointSize * 0.9).rounded(), weight: w(.regular))
        let footnote = font(.footnote)
        let chatFootnote = chatFont(footnote)
        // [portal] The desktop's code is 0.8 of the reply's text on a 1.625 line (`PortalTranscript.codeShare`,
        // `codeLeading`; measured 11.2px / 18.2px beside 14px): 11 pt on 18 at the Mac's 14.
        let codeSize = portal ? (body.pointSize * PortalTranscript.codeShare).rounded() : chatFootnote.pointSize
        code = HQFont.monoFace(ofSize: codeSize, weight: w(.regular))
        codeLineHeight = (codeSize * (portal ? PortalTranscript.codeLeading : 1.5)).rounded(.up)
        codeLabel = chatFont(capped(.caption1, 20, weight: .medium), weight: .medium)
        // [tables] Figures of one width (owner 2026-12-07, "it just needs to be better"): a column of numbers lines up
        // digit under digit.
        // [portal] The desktop's cells are the reply's own size and its head the caption step under it
        // (`PortalTranscript.tableHeadShare`, `tableLeading`; measured 14px / 19.25px cells, a 12px weight-600 head).
        // On the Mac, whose window the measure is: the iPhone and iPad keep the footnote cell, or a table that fits
        // a 402 pt screen at 13 pt wraps and runs sideways at the body's 17.
        let deskCells = portal && PortalTranscript.onMac
        let cellSize = deskCells ? body.pointSize : chatFootnote.pointSize
        let headSize = deskCells ? (body.pointSize * PortalTranscript.tableHeadShare).rounded() : chatFootnote.pointSize
        table = HQFont.monoDigitFace(ofSize: cellSize, weight: ws(.regular))
        // [mac-polish-1209] Header cells semibold on the Mac too (medium barely stood out from the cells under them).
        tableBold = HQFont.monoDigitFace(ofSize: headSize, weight: ws(.semibold))
        // [portal] Never under the face's own line: Mona Sans is taller than the pitches tuned on the system font.
        tableLineHeight = max((cellSize * (portal ? PortalTranscript.tableLeading : 1.4)).rounded(.up),
                              portal ? table.lineHeight.rounded(.up) : 0)
        // Native Look keeps distinct bold heading hierarchy (1.25× / 1.125× / 1.0625×) over lighter prose;
        // Portal / Desktop Look keep their flatter semibold heading steps.
        let headingScales: [CGFloat] = nativeChat ? [1.25, 1.125, 1.0625] : [1.18, 1.08, 1.0]
        let headingWeight: UIFont.Weight = nativeChat ? .bold : .semibold
        headings = headingScales.map { HQFont.face(ofSize: (body.pointSize * $0).rounded(), weight: ws(headingWeight)) }
        time = capped(.caption2, 20, tabular: true)
        timeBold = capped(.caption2, 20, weight: .semibold)
        timeLineHeight = max((time.pointSize * 1.15).rounded(.up), portal ? time.lineHeight.rounded(.up) : 0)   // [portal] as the table's
        day = capped(.caption1, 22, tabular: true)
        tool = font(.subheadline)
        toolGlyph = max(18, min(36, (tool.pointSize * 1.2).rounded()))
        toolChevron = max(14, min(26, (tool.pointSize * 0.93).rounded()))
        toolMeta = HQFont.monoDigitFace(ofSize: footnote.pointSize, weight: ws(.regular))
        notice = font(.footnote)
        stoppedLine = font(.footnote)
        caption = capped(.caption1, 22)
        errorTitle = font(.headline)
        errorBody = font(.subheadline)
        paragraphGap = (11.2 * body.pointSize / 17).rounded()
        // Native Look uses a clearer 1.45 em list indent; Portal / Desktop Look keep their tighter indent.
        listIndent = ((nativeChat ? 1.45 : 1.25) * body.pointSize).rounded()
    }

    /// Footnote-scaled copy for Markdown inside an extension slash command's output row (spec 1x §8.4): prose, bold,
    /// italic, inline code, headings and lists stay at the row's Footnote size instead of jumping to bubble body size.
    func forSlashMarkdown() -> ChatStyle {
        let base = notice
        let sansBold = bold && base.familyName != Skin.portalSansFamily   // [portal] as in `init`
        func w(_ weight: UIFont.Weight) -> UIFont.Weight { HQFont.drawn(weight, bold: bold) }
        func withTraits(_ f: UIFont, _ t: UIFontDescriptor.SymbolicTraits) -> UIFont {
            // [portal] Mona Sans has no italic face, and its bold is a step of its axis (`HQFont.portalWeighted`).
            if t == .traitItalic, let slanted = HQFont.portalItalic(f) { return slanted }
            if t == .traitBold, let heavier = HQFont.portalWeighted(f, .bold) { return heavier }
            guard let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(t)) else { return f }
            return UIFont(descriptor: d, size: f.pointSize)
        }
        let boldFont = sansBold ? HQFont.face(ofSize: base.pointSize, weight: .heavy) : withTraits(base, .traitBold)
        let italicFont = withTraits(base, .traitItalic)
        let boldItalicFont = withTraits(boldFont, .traitItalic)
        // [portal] Never under Mona Sans's own line (see `bodyLineHeight`).
        let lineHeight = max((base.pointSize * (DeviceWord.isMac ? 1.4 : 1.35)).rounded(.up),
                             base.familyName == Skin.portalSansFamily ? base.lineHeight.rounded(.up) : 0)
        let monoInline = HQFont.monoFace(ofSize: (base.pointSize * 0.92).rounded(), weight: w(.regular))
        let headingFonts = [1.15, 1.08, 1.0].map { HQFont.face(ofSize: (base.pointSize * $0).rounded(), weight: HQFont.drawn(.semibold, bold: sansBold)) }
        let gap = (7 * base.pointSize / 13).rounded()
        let indent = min((1.5 * base.pointSize).rounded(), (24 * base.pointSize / 13).rounded())
        return ChatStyle(category: category, isAccessibilitySize: isAccessibilitySize, bold: bold,
                         body: base, chromeBody: chromeBody, bodyBold: boldFont, bodyItalic: italicFont,
                         bodyBoldItalic: boldItalicFont, bodyLineHeight: lineHeight, stoppedLine: stoppedLine,
                         inlineCode: monoInline, code: code, codeLineHeight: codeLineHeight, codeLabel: codeLabel,
                         table: table, tableBold: tableBold, tableLineHeight: tableLineHeight, headings: headingFonts,
                         time: time, timeBold: timeBold, timeLineHeight: timeLineHeight, day: day, tool: tool,
                         toolMeta: toolMeta, notice: notice, caption: caption, errorTitle: errorTitle,
                         errorBody: errorBody, paragraphGap: gap, listIndent: indent, toolGlyph: toolGlyph,
                         toolChevron: toolChevron)
    }

    private init(category: UIContentSizeCategory, isAccessibilitySize: Bool, bold: Bool, body: UIFont, chromeBody: CGFloat,
                 bodyBold: UIFont, bodyItalic: UIFont, bodyBoldItalic: UIFont, bodyLineHeight: CGFloat, stoppedLine: UIFont,
                 inlineCode: UIFont, code: UIFont, codeLineHeight: CGFloat, codeLabel: UIFont, table: UIFont,
                 tableBold: UIFont, tableLineHeight: CGFloat, headings: [UIFont], time: UIFont, timeBold: UIFont,
                 timeLineHeight: CGFloat, day: UIFont, tool: UIFont, toolMeta: UIFont, notice: UIFont, caption: UIFont,
                 errorTitle: UIFont, errorBody: UIFont, paragraphGap: CGFloat, listIndent: CGFloat, toolGlyph: CGFloat,
                 toolChevron: CGFloat) {
        self.category = category; self.isAccessibilitySize = isAccessibilitySize; self.bold = bold
        self.body = body; self.chromeBody = chromeBody; self.bodyBold = bodyBold; self.bodyItalic = bodyItalic
        self.bodyBoldItalic = bodyBoldItalic; self.bodyLineHeight = bodyLineHeight; self.stoppedLine = stoppedLine
        self.inlineCode = inlineCode; self.code = code; self.codeLineHeight = codeLineHeight; self.codeLabel = codeLabel
        self.table = table; self.tableBold = tableBold; self.tableLineHeight = tableLineHeight; self.headings = headings
        self.time = time; self.timeBold = timeBold; self.timeLineHeight = timeLineHeight; self.day = day
        self.tool = tool; self.toolMeta = toolMeta; self.notice = notice; self.caption = caption
        self.errorTitle = errorTitle; self.errorBody = errorBody; self.paragraphGap = paragraphGap
        self.listIndent = listIndent; self.toolGlyph = toolGlyph; self.toolChevron = toolChevron
    }
}

/// Process-wide cache of styles per Dynamic Type size (thread-safe).
nonisolated final class ChatStyleCache: @unchecked Sendable {
    static let shared = ChatStyleCache()
    private let lock = NSLock()
    private var styles: [String: ChatStyle] = [:]

    func style(for category: UIContentSizeCategory) -> ChatStyle {
        lock.lock(); defer { lock.unlock() }
        // [desktoplook] One style per size and theme layout (the look, UI Scale, the typeface drawn: `layoutSignature`
        // hashes `effectiveSansFamily`, so Portal's face never outlives a switch of look, skin or account side).
        // [a11y] Bold Text is part of the key: bold text is wider, so it is a different style. The system's own
        // bolding changes every font too, so it is part of the key as well. [portal] And Mona Sans's own step for it.
        let bold = HQAccessibility.stepsDrawnWeights
        let key = category.rawValue + ThemeTable.layoutTag + (bold ? "|bold" : "") + (HQAccessibility.systemBoldsFonts ? "|system-bold" : "")
            + (HQFont.sansStepsItself && HQFont.portalBoldText ? "|portal-bold" : "")
        if let s = styles[key] { return s }
        let s = ChatStyle.make(category: category, bold: bold)
        styles[key] = s
        return s
    }
}
