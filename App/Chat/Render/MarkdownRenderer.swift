import UIKit
import Markdown

// Markdown → attributed text blocks for chat bubbles (spec 03 §9.5, the M1 subset on swift-markdown).
// Pure and thread-safe: call it from any thread. Colours are dynamic, so one render serves light and dark.

extension NSAttributedString.Key {
    /// A tappable link inside chat text (URL). We don't use `.link`: string drawing would restyle it.
    nonisolated static let chatLink = NSAttributedString.Key("HQChatLink")
    /// [morepages] A Markdown link's destination as written, on the link's text (3x-morepages §3).
    nonisolated static let markdownDestination = NSAttributedString.Key("HQMarkdownDestination")
    /// Inline code's text as written (String): one tap copies it, as Telegram copies its monospace spans.
    nonisolated static let chatCopy = NSAttributedString.Key("HQChatCopy")
    /// Inline code: `ChatLayoutManager` draws its `.backgroundColor` as a rounded box around the glyphs.
    nonisolated static let inlineCodeBox = NSAttributedString.Key("HQInlineCodeBox")
    /// A code block flattened into a page's text (a Markdown file's Preview): `ChatLayoutManager` draws its
    /// `.backgroundColor` as one padded box across the column.
    nonisolated static let codeBlockBox = NSAttributedString.Key("HQCodeBlockBox")
    /// A diff's added or removed line (`WorkspaceTextPage`): `ChatLayoutManager` washes the whole row, edge to edge.
    nonisolated static let lineWash = NSAttributedString.Key("HQLineWash")
    /// [transcript] F17: a formula's drawn text (readable or, when it can't be drawn, its TeX source) — never treated
    /// as a bare file path by `linkBarePaths` (an inline fraction can read "(a+b)/c").
    nonisolated static let mathFormula = NSAttributedString.Key("HQMathFormula")
    /// [transcript] F17: a big operator's limit (`MathStyle`) carries its own baseline shift *on top of* the
    /// paragraph's line-centring offset (CGFloat); `appendParagraph` adds it in after setting the uniform offset, since
    /// that call would otherwise overwrite a per-run `.baselineOffset` across the whole paragraph.
    nonisolated static let mathLimitOffset = NSAttributedString.Key("HQMathLimitOffset")
}

/// One block of a rendered message, stacked vertically inside a bubble.
nonisolated enum MarkdownBlock: @unchecked Sendable {
    /// Prose: paragraphs, headings and lists, merged into one attributed string (paragraph spacing inside).
    case text(NSAttributedString)
    /// A block quote (leading bar) or, when `alert` is set, a GFM alert callout.
    case quote(NSAttributedString, alert: MarkdownAlert?)
    /// A fenced or indented code block: plain monospace, language label (nil = none), raw code for Copy.
    case code(label: String?, code: String, text: NSAttributedString, lineCount: Int)
    /// A GFM table: a grid that scrolls sideways inside the bubble (spec 03 §9.5).
    case table(MarkdownTable)
    /// `---`: quiet vertical space, no rule.
    case spacer(CGFloat)
    /// [attachments] A paragraph of media only (`MEDIA:` links, images, file-path links): photos and file rows
    /// (docs/spec/1x-attachments.md §7.5).
    case media([MediaRef])
    /// [transcript] A web address alone on its paragraph of a reply: a chip under it with the site's icon, the page's
    /// title and the host (docs/spec/3x-transcript.md §3.7).
    case linkChip(URL)
    /// An HTML page alone on its paragraph of a settled reply (`::preview{file="…"}`, a `MEDIA:` page): a card with a
    /// picture of the page that opens it live (`PageCardView`).
    case pageCard(MediaRef)
    /// A video a bot hands over (`MEDIA:`, a file-path link, or a bare/backticked `.mp4`/`.mov`/`.m4v` path): a rich
    /// inline player card (`VideoCardView`) with poster frame, duration, inline playback, and native full-window expand.
    case videoCard(MediaRef)
    case phoneProposal(URL, PhoneProposal)
    /// [mermaid] A rendered Mermaid diagram block (flowchart, sequence, state, pie, or structured fallback).
    case mermaid(MermaidDiagram)

    var isProse: Bool { if case .text = self { return true } else { return false } }
}

/// A GFM table's cells (13 pt text; the header semibold in the secondary colour), column alignments, and copy text.
nonisolated struct MarkdownTable: @unchecked Sendable {
    var header: [NSAttributedString]
    var rows: [[NSAttributedString]]
    var alignments: [NSTextAlignment]
    /// Tab-separated rows, header first (Copy).
    var plain: String
    /// The same as attributed lines: a table inside a quote reads as prose.
    var flat: NSAttributedString
    /// [transcript] Columns of numbers only ("20.7%", "$5"): with no alignment of their own they read right-aligned.
    var numeric: [Bool] = []
    /// [transcript] The words above the table that name it ("Rep by rep (minimum 40 orders):"): the Table page's
    /// title. Nil when the prose before it doesn't introduce it.
    var caption: String? = nil

    var columnCount: Int { max(header.count, rows.map(\.count).max() ?? 0) }

    /// How column `c` lines up: its own Markdown alignment, else right for a column of numbers.
    func alignment(_ c: Int) -> NSTextAlignment {
        let own = c < alignments.count ? alignments[c] : .natural
        if own == .natural, c < numeric.count, numeric[c] { return .right }
        return own
    }

    /// Every row's cells as plain words, header first.
    var words: [[String]] { ([header] + rows).map { $0.map(\.string) } }
}

nonisolated struct MarkdownAlert: Sendable, Hashable {
    let title: String
    let symbol: String
}

nonisolated struct RenderedMarkdown: @unchecked Sendable {
    var blocks: [MarkdownBlock]
    /// Plain text for Copy.
    var plainText: String
    /// A code card's or quote's leading indent, by block index: one written inside a list item sits under the item's
    /// text, not at the bubble's edge.
    var indents: [Int: CGFloat] = [:]
    /// The last block is prose, so the bubble time can share its last line (spec 06 §2.3).
    var endsWithProse: Bool { blocks.last?.isProse ?? true }
}

/// Colours that differ between your bubble and a bot's.
nonisolated struct MarkdownTheme: @unchecked Sendable, Hashable {
    let text: UIColor
    /// [type-mac-light] Ink for headings and bold emphasis (full `label` contrast against softened body prose on Mac).
    var emphasisText: UIColor
    let secondary: UIColor
    let marker: UIColor
    let link: UIColor
    let underlineLinks: Bool
    let inlineCodeFill: UIColor
    let variant: Int   // part of cache keys

    // A list's bullets and numbers in the secondary ink: the tertiary one was about 2:1 on a white page and less on a
    // bot's grey bubble (2026-10-29 screenshot review).
    static let bot = MarkdownTheme(text: ChatPalette.replyText, emphasisText: ChatPalette.label, secondary: ChatPalette.label2, marker: ChatPalette.label2,
                                   link: ChatPalette.tintText, underlineLinks: false,
                                   inlineCodeFill: ChatPalette.inlineCodeFill, variant: 0)
    /// Extension slash command output (spec 1x §8.4): secondary ink matching built-in slash rows, tint links.
    static let slash = MarkdownTheme(text: ChatPalette.label2, emphasisText: ChatPalette.label2, secondary: ChatPalette.label2, marker: ChatPalette.label2,
                                     link: ChatPalette.tintText, underlineLinks: false,
                                     inlineCodeFill: ChatPalette.inlineCodeFill, variant: 2)
    /// [theme review M2] Your bubble's quotes, table headers and list markers: its time colour, moved toward your text's
    /// ink until it reads at 4.5:1 on the bubble (the Desktop Look's 54 % time colour left quotes at 2 to 3:1).
    static let meSecondary = UIColor { @Sendable traits in
        func rgba(_ colour: UIColor) -> RGBA {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
        }
        let bubble = rgba(ChatPalette.meBubble).over(rgba(HQPalette.page).over(.white))
        return ThemeMath.readable(rgba(ChatPalette.meTime), text: rgba(ChatPalette.meText), on: bubble).uiColor
    }
    // Inline code's box in your bubble is your text's own ink at 18 % (white over the tint; dark on a skin whose own
    // bubble is light with dark words, where a fixed white box couldn't be seen). [bubble-ink] Where that would leave the
    // code's words under 4.5:1 (a white box under white words: the default blue's code was 4.25:1), it is a shade the
    // other way instead (`ThemeMath.inlineCodeBox`).
    static let me = MarkdownTheme(text: ChatPalette.meText, emphasisText: ChatPalette.meText, secondary: meSecondary, marker: meSecondary,
                                  link: ChatPalette.meText, underlineLinks: true,
                                  inlineCodeFill: UIColor { @Sendable traits in
                                      func rgba(_ colour: UIColor) -> RGBA {
                                          var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                                          colour.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
                                          return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
                                      }
                                      let page = rgba(HQPalette.page)
                                      let bubble = rgba(ChatPalette.meBubble).over(page.over(.white))
                                      return ThemeMath.inlineCodeBox(ink: rgba(ChatPalette.meText), bubble: bubble).uiColor
                                  }, variant: 1)

    /// [paper-links] Links are underlined where they ask for it (your bubble) and wherever the skin's accent can't be
    /// told from its text (`Skin.accentReadsAsText`): a link there is otherwise a plain word.
    var underlinesLinks: Bool { underlineLinks || ThemeTable.current.state.skin.accentReadsAsText }

    static func == (a: MarkdownTheme, b: MarkdownTheme) -> Bool { a.variant == b.variant }
    func hash(into hasher: inout Hasher) { hasher.combine(variant) }
}

nonisolated enum MarkdownRenderer {
    /// Text over this many characters is drawn as plain text (spec 03 §9.3).
    static let plainTextLimit = 200_000

    /// Completed, preprocessed top-level paragraphs. Each pass copies their attributed text into its own
    /// builder to preserve the full renderer's separators, spacing and inline attributes.
    struct ProsePrefix: @unchecked Sendable {
        var source: String
        var prose: NSAttributedString
    }

    final class StreamPass {
        var previous: ProsePrefix?
        var next: ProsePrefix?
        var reused = false

        init(previous: ProsePrefix? = nil) { self.previous = previous }
    }

    private static func incremental(_ source: String, shown: String, style: ChatStyle, theme: MarkdownTheme,
                                    filePaths: Bool, pageCards: Bool, phoneProposals: Bool,
                                    pass: StreamPass) -> RenderedMarkdown? {
        // A blank line is independent after paragraphs/headings. Reference definitions and complex blocks
        // can reinterpret earlier content, so use the whole document for those.
        guard let boundary = source.range(of: "\n\n", options: .backwards)?.upperBound,
              !source.contains("]:"), !source.contains("```"), !source.contains("~~~"),
              !source.contains("|"), !source.contains("<"), !source.contains("!["), !source.contains("MEDIA:"),
              !source.contains("://phone-call") else { return nil }
        let prefix = source[..<boundary]
        var builder = BlockBuilder(style: style, theme: theme)
        builder.streaming = true
        builder.filePaths = filePaths
        builder.pageCards = pageCards
        builder.phoneProposals = phoneProposals && source.range(of: "://phone-call", options: .caseInsensitive) != nil
        var remainder = prefix
        if let saved = pass.previous {
            guard prefix.utf8.starts(with: saved.source.utf8) else { return nil }
            let offset = prefix.utf8.index(prefix.startIndex, offsetBy: saved.source.utf8.count)
            remainder = prefix[offset...]
            builder.prose = NSMutableAttributedString(attributedString: saved.prose)
            pass.reused = true
        }
        if !remainder.isEmpty {
            let completed = Document(parsing: String(remainder), options: [.disableSmartOpts, .disableSourcePosOpts])
            guard completed.children.allSatisfy({ $0 is Paragraph || $0 is Heading }) else { return nil }
            builder.blocks(of: completed)
            guard builder.out.isEmpty else { return nil }
            pass.next = ProsePrefix(source: String(prefix), prose: NSAttributedString(attributedString: builder.prose))
        } else { pass.next = pass.previous }
        let tail = Document(parsing: String(source[boundary...]), options: [.disableSmartOpts, .disableSourcePosOpts])
        builder.blocks(of: tail)
        builder.flush()
        return RenderedMarkdown(blocks: builder.out, plainText: shown, indents: builder.indents)
    }

    /// Render markdown for a bubble. Text past the size or complexity limits is drawn as plain text (spec 03 §9.3).
    /// `highlight`: colour code blocks by token (spec 06 §2.6) — only once the message has stopped streaming.
    /// `filePaths`: a path in inline code is a link that opens the file (`FileLinks`): a bot's reply in the chat.
    /// `streaming`: the reply is still arriving (an unclosed thinking tag on its own line hides what follows it).
    static func render(_ markdown: String, style: ChatStyle, theme: MarkdownTheme = .bot, highlight: Bool = false,
                       linkChips: Bool = false, filePaths: Bool = false, streaming: Bool = false,
                       pageCards: Bool = false, phoneProposals: Bool = false, streamPass: StreamPass? = nil) -> RenderedMarkdown {
        // Copy, Share and VoiceOver start from `plainText`: the reply as written, less its hidden thinking.
        let shown = ReasoningTags.strip(markdown, streaming: streaming)
        if markdown.utf16.count > plainTextLimit {
            return RenderedMarkdown(blocks: [.text(plain(shown, style: style, theme: theme))], plainText: shown)
        }
        // [transcript] §3.5 / F17: formulas come out before Markdown can eat their `_`/`\`.
        let math = MathText.extract(MarkdownPreprocess.run(shown, streaming: streaming, alreadyStripped: true))
        let source = math.text
        let formulas = math.formulas
        switch MarkdownComplexity.verdict(source) {
        case .tooComplex:
            return RenderedMarkdown(blocks: [.text(plain(shown, style: style, theme: theme))], plainText: shown)
        case .deep:
            // Within the limits but deeply nested: parse where the stack is big (the recursion is per nesting level).
            let rendered = BigStackRunner.shared.run {
                UncheckedSendable(parse(source, style: style, theme: theme, highlight: highlight, linkChips: linkChips,
                                        filePaths: filePaths, streaming: streaming, pageCards: pageCards, phoneProposals: phoneProposals, formulas: formulas, plainText: shown))
            }
            return rendered.value
        case .simple:
            if let streamPass, streaming, !highlight, !linkChips, formulas.isEmpty,
               let result = incremental(source, shown: shown, style: style, theme: theme, filePaths: filePaths,
                                        pageCards: pageCards, phoneProposals: phoneProposals, pass: streamPass) {
                return result
            }
            return parse(source, style: style, theme: theme, highlight: highlight, linkChips: linkChips,
                         filePaths: filePaths, streaming: streaming, pageCards: pageCards, phoneProposals: phoneProposals, formulas: formulas, plainText: shown)
        }
    }

    /// Your own message: inline markdown and code fences only (`UserMarkdown`); plain text when there is none.
    static func renderUser(_ text: String, style: ChatStyle) -> RenderedMarkdown {
        guard text.utf16.count <= plainTextLimit, UserMarkdown.hasMarkup(text) else {
            return RenderedMarkdown(blocks: [.text(plain(text, style: style, theme: .me))], plainText: text)
        }
        let source = MarkdownPreprocess.escapeURLMarkup(UserMarkdown.escapeBlocks(text))
        guard MarkdownComplexity.verdict(source) == .simple else {
            return RenderedMarkdown(blocks: [.text(plain(text, style: style, theme: .me))], plainText: text)
        }
        return parse(source, style: style, theme: .me, highlight: false, plainText: text)
    }

    /// [transcript] The paragraph is one bare https address and nothing else (an address the author gave words to,
    /// A bot's HTML page on its computer (a page card, not a file row).
    nonisolated static func isPage(_ ref: MediaRef) -> Bool {
        ref.attachment.gatewayPath.map { HTMLPageSheet.opens(name: $0) } ?? false
    }

    /// A bot's video on its computer (a rich inline video card, not a plain file row).
    nonisolated static func isVideo(_ ref: MediaRef) -> Bool {
        ref.kind == .video && ref.attachment.gatewayPath != nil
    }

    /// `[text](url)`, is not bare: its paragraph's plain text is the words).
    static func loneWebAddress(_ paragraph: String) -> URL? {
        let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("https://"), text.count <= 2048, !text.contains(where: \.isWhitespace),
              let url = URL(string: text), let host = url.host, host.contains(".") else { return nil }
        return url
    }

    private static func parse(_ source: String, style: ChatStyle, theme: MarkdownTheme, highlight: Bool,
                              linkChips: Bool = false, filePaths: Bool = false, streaming: Bool = false,
                              pageCards: Bool = false, phoneProposals: Bool = false,
                              formulas: [MathText.Span.Taken] = [], plainText: String) -> RenderedMarkdown {
        let document = Document(parsing: source, options: [.disableSmartOpts, .disableSourcePosOpts])
        var builder = BlockBuilder(style: style, theme: theme)
        builder.highlight = highlight
        builder.streaming = streaming
        builder.linkChips = linkChips
        builder.pageCards = pageCards || linkChips
        builder.phoneProposals = phoneProposals && source.range(of: "://phone-call", options: .caseInsensitive) != nil
        builder.filePaths = filePaths
        builder.formulas = formulas
        builder.blocks(of: document)
        builder.flush()
        return RenderedMarkdown(blocks: builder.out, plainText: plainText, indents: builder.indents)
    }

    /// Plain text (your own messages): single newlines kept, no markdown (spec 03 §9.5, user bubbles).
    static func plain(_ text: String, style: ChatStyle, theme: MarkdownTheme) -> NSAttributedString {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let para = paragraphStyle(lineHeight: style.bodyLineHeight, font: style.body, spacingBefore: 0)
        return NSAttributedString(string: normalized.replacingOccurrences(of: "\n", with: "\u{2028}"), attributes: [
            .font: style.body, .foregroundColor: theme.text, .paragraphStyle: para,
            .baselineOffset: baselineOffset(lineHeight: style.bodyLineHeight, font: style.body),
        ])
    }

    // MARK: Helpers shared with the layout code

    /// A fixed line pitch of `lineHeight` (CSS `line-height`). TextKit 1 adds the font's own leading under every line
    /// after the min/max clamp (SF at 17 pt: 23 became 24.7 pt, 7 % looser than the web; verification round 2), so the
    /// clamp is the pitch less that leading.
    static func paragraphStyle(lineHeight: CGFloat, font: UIFont, spacingBefore: CGFloat, headIndent: CGFloat = 0,
                               firstLineHeadIndent: CGFloat = 0, tabStop: CGFloat? = nil,
                               lineBreak: NSLineBreakMode = .byWordWrapping) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let line = max(font.ascender - font.descender, lineHeight - max(0, font.leading))
        p.minimumLineHeight = line
        p.maximumLineHeight = line
        p.paragraphSpacingBefore = spacingBefore
        p.headIndent = headIndent
        p.firstLineHeadIndent = firstLineHeadIndent
        p.lineBreakMode = lineBreak
        if let tabStop { p.tabStops = [NSTextTab(textAlignment: .left, location: tabStop)]; p.defaultTabInterval = tabStop }
        return p
    }

    /// Centres the glyphs in a fixed line pitch (CSS half-leading). Where TextKit leaves the glyphs inside the clamped
    /// line depends on the font's metrics, so it is measured once per font and pitch: one line laid out with no offset.
    /// (The old fixed formula sat body text on the line's top with all the room below it.)
    static func baselineOffset(lineHeight: CGFloat, font: UIFont) -> CGFloat {
        // The metrics are in the key, not only the name and size: the Desktop Look's body is the same SF Pro at the same
        // size with no leading, and the iOS look's offset (leading 2.1 pt) reused there drew every reply 2 pt low after
        // a live switch into it (Mac polish #81).
        let key = "\(font.fontName)|\(font.pointSize)|\(font.leading)|\(font.ascender)|\(font.descender)|\(lineHeight)"
        offsetLock.lock()
        if let known = offsets[key] { offsetLock.unlock(); return known }
        offsetLock.unlock()
        let para = paragraphStyle(lineHeight: lineHeight, font: font, spacingBefore: 0)
        let storage = NSTextStorage(string: "Hg", attributes: [.font: font, .paragraphStyle: para])
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 1000, height: 1000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        let top = manager.location(forGlyphAt: 0).y - font.ascender          // where TextKit leaves the glyphs
        let wanted = max(0, lineHeight - (font.ascender - font.descender)) / 2
        // TextKit honours a raised baseline but not a lowered one in a clamped line: at most 0.4 pt off centre.
        let offset = max(0, top - wanted).rounded(toPlaces: 2)
        offsetLock.lock()
        if offsets.count > 512 { offsets.removeAll() }
        offsets[key] = offset
        offsetLock.unlock()
        return offset
    }

    private static let offsetLock = NSLock()
    nonisolated(unsafe) private static var offsets: [String: CGFloat] = [:]

    /// `codeLanguageLabel` (spec 06 §2.6): `CodeLanguage.label`, which VoiceOver's code summary shares.
    static func codeLanguageLabel(_ raw: String?) -> String? { CodeLanguage.label(raw) }

    /// Bare URLs, by the web's own rule (spec 03 §9.5): `*` never joins, trailing `.,;:!?` peel off, and so does a
    /// closing `)` or `]` nothing in the address opened (`bareURLEnd`). Full-width punctuation (`。`, `，`, `）`, `」`…)
    /// ends an address too: a Chinese or Japanese sentence runs straight on from one with no space.
    static let bareURL: NSRegularExpression = {
        let stops = "。，、；：！？（）「」『』【】《》〈〉"
        // swiftlint:disable:next force_try
        return try! NSRegularExpression(pattern: "https?://[^\\s<>\"'`*\(stops)]+[^\\s<>\"'`*.,;:!?\(stops)]",
                                        options: [.caseInsensitive])
    }()

    /// How much of a bare-URL match is the address (UTF-16 units): the web's `bareUrlEnd`. A trailing `)` or `]` stays
    /// only when the address opened it (`…/wiki/Foo_(bar)`, `http://[::1]/`), so "(see https://site.com/page)" links
    /// ".../page"; punctuation that peel exposes goes too ("(https://x.)").
    static func bareURLEnd(_ url: NSString) -> Int {
        var end = url.length
        while end > 0 {
            let last = url.character(at: end - 1)
            let stray = (last == 0x29 || last == 0x5D) && !pairedCloser(url, at: end - 1)
            guard stray || ".,;:!?".utf16.contains(last) else { break }
            end -= 1
        }
        return end
    }

    private static func pairedCloser(_ url: NSString, at index: Int) -> Bool {
        let close = url.character(at: index)
        let open: unichar = close == 0x29 ? 0x28 : 0x5B
        var depth = 0
        for i in 0..<index {
            let c = url.character(at: i)
            if c == open { depth += 1 } else if c == close && depth > 0 { depth -= 1 }
        }
        return depth > 0
    }
}

nonisolated extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let m = pow(10, CGFloat(places))
        return (self * m).rounded() / m
    }
}

// MARK: - Block walker

nonisolated private struct InlineContext {
    var bold = false
    var italic = false
    var strike = false
    var link: URL?
    /// [morepages] The link's destination as written (a note's relative link has no URL): `.markdownDestination`.
    var dest: String?
    var font: UIFont?          // overrides body (headings)
    var color: UIColor?
    /// [tables] Inline code's size when it isn't the reply's (a table cell's code matches the cell's words).
    var codeSize: CGFloat?
}

nonisolated private struct BlockBuilder {
    let style: ChatStyle
    let theme: MarkdownTheme
    var highlight = false
    var streaming = false
    /// [transcript] The chat's replies: a bare web address alone on its paragraph gets a chip (§3.7).
    var linkChips = false
    /// [page-cards] A page alone on its line is a page card: a bot's reply in the chat, settled or still arriving (the
    /// card is the same size either way, so the reply settling moves nothing; it was a file's row until then).
    var pageCards = false
    var phoneProposals = false
    /// A path in inline code opens the file (`FileLinks`).
    var filePaths = false
    /// [transcript] F17: the reply's formulas, by the index their tokens carry (`MathText.extract`).
    var formulas: [MathText.Span.Taken] = []
    var out: [MarkdownBlock] = []
    /// A code card's or quote's indent inside a list item, by its index in `out`.
    var indents: [Int: CGFloat] = [:]
    /// Prose accumulated since the last non-prose block.
    var prose = NSMutableAttributedString()

    init(style: ChatStyle, theme: MarkdownTheme) {
        self.style = style
        self.theme = theme
    }

    mutating func flush() {
        if prose.length > 0 {
            out.append(.text(prose))
            prose = NSMutableAttributedString()
        }
    }

    /// Paragraph gap before the next prose paragraph: none at the start of a block.
    private func gapBefore(_ gap: CGFloat) -> CGFloat { prose.length == 0 ? 0 : gap }

    mutating func blocks(of container: Markup) {
        for child in container.children { block(child) }
    }

    mutating func block(_ node: Markup) {
        switch node {
        case let p as Paragraph:
            if phoneProposals && appendPhoneProposals(in: p) { return }
            if let refs = MarkdownMedia.mediaOnly(p) {                       // [attachments] spec §7.5
                flush()
                // A settled reply's pages: each a page card (the desktop draws them live in the reply).
                if pageCards, refs.allSatisfy(MarkdownRenderer.isPage) {
                    out.append(contentsOf: refs.map(MarkdownBlock.pageCard))
                    return
                }
                // Videos in a reply: rich inline player cards (`VideoCardView`). Mixed paragraphs keep images/files in `.media`.
                if pageCards, refs.contains(where: MarkdownRenderer.isVideo) {
                    var pending: [MediaRef] = []
                    func flushPending() {
                        guard !pending.isEmpty else { return }
                        if case .media(let before)? = out.last {
                            out[out.count - 1] = .media(before + pending)
                        } else {
                            out.append(.media(pending))
                        }
                        pending = []
                    }
                    for ref in refs {
                        if MarkdownRenderer.isVideo(ref) {
                            flushPending()
                            out.append(.videoCard(ref))
                        } else {
                            pending.append(ref)
                        }
                    }
                    flushPending()
                    return
                }
                // Pictures one paragraph after another, nothing between, are one set (a grid; the viewer pages them).
                if case .media(let before)? = out.last {
                    out[out.count - 1] = .media(before + refs)
                } else {
                    out.append(.media(refs))
                }
                return
            }
            if let index = MathText.blockToken(p.plainText), index >= 0, index < formulas.count {   // [transcript] F17
                appendDisplayFormula(formulas[index])
                return
            }
            let text = inlineText(p.children, InlineContext())
            if text.length == 0 { return }
            // item 14: a paragraph that is only the bare link gets a card and nothing else — the line of blue text
            // above it repeated the same address. A link inside a sentence keeps its text (the chip is skipped).
            if linkChips, let url = MarkdownRenderer.loneWebAddress(p.plainText) {   // [transcript] §3.7
                flush()
                out.append(.linkChip(url))
                return
            }
            appendParagraph(text, font: style.body, lineHeight: style.bodyLineHeight, before: gapBefore(style.paragraphGap))
        case let h as Heading:
            let level = min(max(h.level, 1), 3)
            let font = style.headings[level - 1]
            var ctx = InlineContext()
            ctx.font = font
            ctx.bold = true
            let text = inlineText(h.children, ctx)
            if text.length == 0 { return }
            // Optical heading tracking: gentle tightening so semibold headings breathe cleanly.
            let trackingFactor: CGFloat = level == 1 ? -0.005 : level == 2 ? -0.002 : 0
            if trackingFactor != 0 {
                text.addAttribute(.kern, value: font.pointSize * trackingFactor, range: NSRange(location: 0, length: text.length))
            }
            let line = ceil((font.pointSize * 1.28) / 2) * 2
            appendParagraph(text, font: font, lineHeight: line, before: gapBefore((font.pointSize * 1.2).rounded()),
                            after: (font.pointSize * 0.4).rounded())
        case let list as UnorderedList:
            appendList(list, ordered: false, start: 1, depth: 0)
        case let list as OrderedList:
            appendList(list, ordered: true, start: Int(list.startIndex), depth: 0)
        case let quote as BlockQuote:
            flush()
            appendQuote(quote)
        case let code as CodeBlock:
            flush()
            appendCode(code)
        case let table as Markdown.Table:
            flush()
            appendTable(table)
        case is ThematicBreak:
            flush()
            out.append(.spacer(ChatMetrics.ruleSpace))
        case let html as HTMLBlock:
            let raw = html.rawHTML.trimmingCharacters(in: .newlines)
            if raw.isEmpty { return }
            let text = styled(raw.replacingOccurrences(of: #"<br\s*/?>"#, with: "\u{2028}", options: [.regularExpression, .caseInsensitive])
                .replacingOccurrences(of: "\n", with: "\u{2028}"), InlineContext())
            appendParagraph(text, font: style.body, lineHeight: style.bodyLineHeight, before: gapBefore(style.paragraphGap))
        default:
            // Unknown block (directives etc.): render its children as blocks, else its text.
            if node.childCount > 0 { blocks(of: node) }
        }
    }

    /// A proposal on its own line breaks the paragraph into prose and a call card (including when the agent wrapped
    /// the standalone link in bold or italics).
    private mutating func appendPhoneProposals(in paragraph: Paragraph) -> Bool {
        let nodes = Array(paragraph.children)
        func isBreak(_ node: Markup) -> Bool { node is SoftBreak || node is LineBreak }
        func standaloneLink(_ node: Markup) -> Markdown.Link? {
            if let link = node as? Markdown.Link { return link }
            if (node is Strong || node is Emphasis), node.childCount == 1,
               let only = node.children.first(where: { _ in true }) {
                return standaloneLink(only)
            }
            return nil
        }
        var previous = 0
        var added = false
        for (index, node) in nodes.enumerated() {
            guard (index == 0 || isBreak(nodes[index - 1])),
                  (index + 1 == nodes.count || isBreak(nodes[index + 1])),
                  let destination = standaloneLink(node)?.destination, let url = URL(string: destination),
                  let proposal = PhoneProposal.parse(url) else { continue }
            if previous < index {
                let end = index > 0 && isBreak(nodes[index - 1]) ? index - 1 : index
                let text = inlineText(nodes[previous..<max(previous, end)], InlineContext())
                if text.length > 0 {
                    appendParagraph(text, font: style.body, lineHeight: style.bodyLineHeight, before: gapBefore(style.paragraphGap))
                }
            }
            flush()
            out.append(.phoneProposal(url, proposal))
            added = true
            previous = min(index + 2, nodes.count)
        }
        if added, previous < nodes.count {
            let text = inlineText(nodes[previous...], InlineContext())
            if text.length > 0 {
                appendParagraph(text, font: style.body, lineHeight: style.bodyLineHeight, before: 0)
            }
        }
        return added
    }

    private mutating func appendParagraph(_ text: NSAttributedString, font: UIFont, lineHeight: CGFloat, before: CGFloat,
                                          after: CGFloat = 0, headIndent: CGFloat = 0, firstIndent: CGFloat = 0,
                                          tabStop: CGFloat? = nil, centred: Bool = false) {
        let plain = MarkdownRenderer.paragraphStyle(lineHeight: lineHeight, font: font, spacingBefore: before, headIndent: headIndent,
                                                    firstLineHeadIndent: firstIndent, tabStop: tabStop)
        var para = plain
        if centred, let centre = plain.mutableCopy() as? NSMutableParagraphStyle {   // [transcript] F17: a display formula
            centre.alignment = .center
            para = centre
        }
        let m = NSMutableAttributedString(attributedString: text)
        let full = NSRange(location: 0, length: m.length)
        // A typeset formula taller than the words' line (a fraction in a sentence): its line grows to hold it. The
        // fixed pitch would cut its top off and run it into the line above (2026-11-09 pictures); the other lines
        // keep the pitch through the minimum.
        var tall = false
        m.enumerateAttribute(.attachment, in: full, options: []) { value, _, stop in
            if let set = value as? MathAttachment, set.bounds.height > para.maximumLineHeight - 2 { tall = true; stop.pointee = true }
        }
        if tall, let loose = para.mutableCopy() as? NSMutableParagraphStyle {
            loose.maximumLineHeight = 0
            para = loose
        }
        m.addAttribute(.paragraphStyle, value: para, range: full)
        let lineOffset = MarkdownRenderer.baselineOffset(lineHeight: lineHeight, font: font)
        m.addAttribute(.baselineOffset, value: lineOffset, range: full)
        // [transcript] F17: a big operator's limit (MathStyle) keeps its own extra shift on top of the line's offset —
        // the blanket assignment above would otherwise overwrite it.
        m.enumerateAttribute(.mathLimitOffset, in: full, options: []) { value, range, _ in
            guard let delta = value as? CGFloat else { return }
            m.addAttribute(.baselineOffset, value: lineOffset + delta, range: range)
        }
        if after > 0 {
            // Space below a heading: carried by the next paragraph's spacingBefore would be lost at a block end, so a
            // heading adds it as paragraphSpacing (ignored after the last line).
            let p2 = (para.mutableCopy() as! NSMutableParagraphStyle)
            p2.paragraphSpacing = after
            m.addAttribute(.paragraphStyle, value: p2, range: full)
        }
        if prose.length > 0 {
            // The separator ends the previous paragraph, so it carries that paragraph's attributes.
            let previous = prose.attributes(at: prose.length - 1, effectiveRange: nil)
                .filter { $0.key == .font || $0.key == .paragraphStyle || $0.key == .baselineOffset }
            prose.append(NSAttributedString(string: "\n", attributes: previous))
        }
        prose.append(m)
    }

    // MARK: Lists

    /// A list at `leading` (its markers' edge): each item's text hangs at `leading` plus the indent, which is the
    /// style's (1.625 em) or, when a marker is wider than that ("100." at the default size, any number at the largest
    /// text sizes), the widest marker and a gap, so every first line lines up with the lines that wrap under it.
    private mutating func appendList(_ list: ListItemContainer, ordered: Bool, start: Int, depth: Int, leading: CGFloat = 0) {
        let items = list.children.compactMap { $0 as? ListItem }
        let markers: [String] = items.enumerated().map { offset, item in
            if let box = item.checkbox { return box == .checked ? "☑︎" : "☐" }
            if ordered { return "\(start + offset)." }
            return ["•", "◦", "▪︎"][min(depth, 2)]
        }
        // [portal] The desktop's list: bullets and numbers at 0.85 of the words, ending a set gap short of them, and
        // the words 20 px in at 14 px text (`PortalTranscript.listLead`, `listMarkerShare`, `listMarkerGap`). A ticked
        // box keeps the words' size.
        let portal = ThemeTable.portalDesktop
        let boxes = items.contains { $0.checkbox != nil }
        // Mona Sans is made again at the size, so its weight axis is kept (as `ChatStyle`'s chat font).
        let markerFont = portal && !boxes ? HQFont.face(ofSize: (style.body.pointSize * PortalTranscript.listMarkerShare * 2).rounded() / 2, weight: .regular)
                                          : style.body
        func markerWidth(_ marker: String) -> CGFloat { ceil((marker as NSString).size(withAttributes: [.font: markerFont]).width) }
        let widest = Set(markers).map(markerWidth).max() ?? 0
        let markerGap = portal ? PortalTranscript.listMarkerGap(bodySize: style.body.pointSize) : (style.body.pointSize * 0.35).rounded()
        let indent = max(portal ? PortalTranscript.listLead(bodySize: style.body.pointSize) : style.listIndent, widest + markerGap)
        let head = leading + indent
        /// Where an item's marker starts: tucked `markerGap` before the words in Native Look and Portal so narrow
        /// bullets never float far from their text; other Desktop Look skins keep the list's edge.
        func markerLead(_ marker: String) -> CGFloat {
            (portal || !ThemeTable.desktopLook) ? max(leading, head - markerGap - markerWidth(marker)) : leading
        }
        var first = true
        for (item, marker) in zip(items, markers) {
            var firstPara = true
            for child in item.children {
                switch child {
                case let p as Paragraph:
                    let content = inlineText(p.children, InlineContext())
                    // [type] One rhythm: a list item's gap is a step of the paragraph gap (4 pt at 15-17 pt text, was 6),
                    // so a list reads as one block of the reply, not loose lines.
                    // [portal] On the Mac the desktop's pitch (`PortalTranscript.listPitchGap`): 24.4 px a line, where
                    // the app's 23 pt line and 4 pt gap made 27.
                    let itemGap: CGFloat = ThemeTable.portalFillsColumn
                        ? PortalTranscript.listPitchGap(bodySize: style.body.pointSize, lineHeight: style.bodyLineHeight)
                        : max(2, (style.paragraphGap * (depth == 0 ? 0.4 : 0.25)).rounded())
                    let gap: CGFloat = (first && firstPara) ? gapBefore(depth == 0 ? style.paragraphGap : 4) : itemGap
                    if firstPara {
                        let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                            .font: markerFont, .foregroundColor: theme.marker,
                        ])
                        line.append(content)
                        appendParagraph(line, font: style.body, lineHeight: style.bodyLineHeight, before: gap,
                                        headIndent: head, firstIndent: markerLead(marker), tabStop: head)
                    } else {
                        appendParagraph(content, font: style.body, lineHeight: style.bodyLineHeight, before: gap,
                                        headIndent: head, firstIndent: head)
                    }
                    firstPara = false
                case let sub as UnorderedList:
                    if firstPara { appendEmptyMarker(marker, font: markerFont, leading: markerLead(marker), head: head); firstPara = false }
                    appendList(sub, ordered: false, start: 1, depth: depth + 1, leading: head)
                case let sub as OrderedList:
                    if firstPara { appendEmptyMarker(marker, font: markerFont, leading: markerLead(marker), head: head); firstPara = false }
                    appendList(sub, ordered: true, start: Int(sub.startIndex), depth: depth + 1, leading: head)
                default:
                    // A code block or quote inside a list item: a block of its own, set in under the item's text.
                    if firstPara { appendEmptyMarker(marker, font: markerFont, leading: markerLead(marker), head: head) }
                    let at = out.count
                    block(child)
                    for index in at..<out.count {
                        switch out[index] {
                        case .code, .quote, .mermaid: indents[index] = head
                        default: break
                        }
                    }
                    firstPara = false
                }
            }
            if firstPara { appendEmptyMarker(marker, font: markerFont, leading: markerLead(marker), head: head) }
            first = false
        }
    }

    private mutating func appendEmptyMarker(_ marker: String, font: UIFont, leading: CGFloat, head: CGFloat) {
        let line = NSAttributedString(string: marker, attributes: [.font: font, .foregroundColor: theme.marker])
        appendParagraph(line, font: style.body, lineHeight: style.bodyLineHeight, before: gapBefore(4),
                        headIndent: head, firstIndent: leading)
    }

    // MARK: Quotes, code, tables

    /// [portal] A quote mark's attributes: its neighbour's paragraph and line, in the quote's own face and ink (the
    /// neighbour may be a link or inline code).
    private func quoteMarkAttributes(_ text: NSAttributedString, at index: Int) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.font: style.body, .foregroundColor: theme.secondary]
        for key in [NSAttributedString.Key.paragraphStyle, .baselineOffset] {
            if let value = text.attribute(key, at: index, effectiveRange: nil) { attrs[key] = value }
        }
        return attrs
    }

    private mutating func appendQuote(_ quote: BlockQuote) {
        var inner = BlockBuilder(style: style, theme: theme)
        inner.filePaths = filePaths
        inner.formulas = formulas
        var alert: MarkdownAlert?
        var children = Array(quote.children)
        // GFM alert: "[!NOTE]" (+ optional spaces and one newline) at the start of the first paragraph.
        if let p = children.first as? Paragraph, let t = p.children.first(where: { _ in true }) as? Markdown.Text,
           let match = t.string.range(of: #"^\[!(note|tip|important|warning|caution)\][ \t]*$"#,
                                      options: [.regularExpression, .caseInsensitive]) {
            let kind = t.string[match].dropFirst(2).prefix { $0 != "]" }.lowercased()
            let titles: [String: (String, String)] = [
                "note": ("Note", "info.circle"), "tip": ("Tip", "lightbulb"), "important": ("Important", "exclamationmark.bubble"),
                "warning": ("Warning", "exclamationmark.triangle"), "caution": ("Caution", "exclamationmark.octagon"),
            ]
            if let (title, symbol) = titles[kind] {
                alert = MarkdownAlert(title: title, symbol: symbol)
                // Drop the marker text node and the soft break that follows it.
                var rest = Array(p.children.dropFirst())
                if rest.first is SoftBreak || rest.first is LineBreak { rest.removeFirst() }
                let text = inner.inlineText(rest, InlineContext())
                if text.length > 0 {
                    inner.appendParagraph(text, font: style.body, lineHeight: style.bodyLineHeight, before: 0)
                }
                children.removeFirst()
            }
        }
        for child in children { inner.block(child) }
        inner.flush()
        // Flatten the quote's blocks into one attributed string (nested code in quotes reads as monospace prose).
        let joined = NSMutableAttributedString()
        for b in inner.out {
            let piece: NSAttributedString
            switch b {
            case .text(let t), .quote(let t, _): piece = t
            case .table(let table): piece = table.flat
            case .code(_, _, let t, _): piece = t
            case .mermaid(let diagram): piece = NSAttributedString(string: diagram.source, attributes: [.font: style.code, .foregroundColor: ChatPalette.codeText])
            case .spacer, .linkChip, .pageCard, .videoCard, .phoneProposal: continue
            case .media(let refs): piece = styled(refs.map(\.label).joined(separator: ", "), InlineContext())   // [attachments]
            }
            if joined.length > 0 { joined.append(NSAttributedString(string: "\n")) }
            joined.append(piece)
        }
        if alert == nil {
            // Quotes read secondary and italic. [portal] Upright in Portal: the redesigned desktop app sets its quotes
            // `font-style: normal` behind their bar (components/assistant-ui/thread/redesign.css:820-826).
            let upright = ThemeTable.current.state.isPortalDesktop
            joined.enumerateAttribute(.font, in: NSRange(location: 0, length: joined.length)) { value, range, _ in
                guard !upright, let f = value as? UIFont, !f.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) else { return }
                if let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(.traitItalic)) {
                    joined.addAttribute(.font, value: UIFont(descriptor: d, size: f.pointSize), range: range)
                }
            }
            joined.enumerateAttribute(.chatLink, in: NSRange(location: 0, length: joined.length)) { value, range, _ in
                if value == nil { joined.addAttribute(.foregroundColor, value: theme.secondary, range: range) }
            }
        }
        if joined.length == 0 && alert == nil { return }
        // [portal] The desktop draws a quote's marks round its words (`PortalTranscript.quoteOpen`).
        if alert == nil, ThemeTable.portalDesktop, joined.length > 0 {
            joined.insert(NSAttributedString(string: PortalTranscript.quoteOpen, attributes: quoteMarkAttributes(joined, at: 0)), at: 0)
            joined.append(NSAttributedString(string: PortalTranscript.quoteClose, attributes: quoteMarkAttributes(joined, at: joined.length - 1)))
        }
        out.append(.quote(joined, alert: alert))
    }

    private mutating func appendCode(_ code: CodeBlock) {
        var body = code.code
        if body.hasSuffix("\n") { body.removeLast() }
        body = body.replacingOccurrences(of: "\t", with: "  ")
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }   // empty fences are dropped
        if !streaming, MermaidParser.isMermaidLanguage(code.language), let diagram = MermaidParser.parse(body) {
            out.append(.mermaid(diagram))
            return
        }
        let para = MarkdownRenderer.paragraphStyle(lineHeight: style.codeLineHeight, font: style.code, spacingBefore: 0,
                                                   lineBreak: ChatRenderOptions.codeBlocksWrap ? .byWordWrapping : .byClipping)
        let text = NSMutableAttributedString(string: body, attributes: [
            .font: style.code, .foregroundColor: ChatPalette.codeText, .paragraphStyle: para,
            .baselineOffset: MarkdownRenderer.baselineOffset(lineHeight: style.codeLineHeight, font: style.code),
        ])
        // Token colours only (same fonts, so the same geometry as the plain card the streaming message showed).
        if highlight, let tokens = SyntaxHighlighter.tokens(body, language: code.language) {
            SyntaxHighlighter.apply(tokens, to: text)
        }
        let lines = body.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        out.append(.code(label: MarkdownRenderer.codeLanguageLabel(code.language), code: body, text: text, lineCount: lines))
    }

    // MARK: Formulas ([transcript] F17, spec §3.5)

    /// A display formula on its own lines: centred in the bubble, 8 pt more above and below; outside the readable
    /// subset, its TeX source as a code card — the same card every other code block uses, so wide source (like
    /// `\begin{aligned}…\end{aligned}`) scrolls sideways instead of clipping (§12.3; `appendCodeText`).
    private mutating func appendDisplayFormula(_ formula: MathText.Span.Taken) {
        // Typeset when it can be (`MathTypeset`): its own centred paragraph, a line as tall as the formula.
        if let set = MathTypeset.attachment(formula.source, block: true, base: style.body, maxWidth: MathTypeset.blockWidth) {
            appendTypesetFormula(set, copy: formula.source)
            return
        }
        guard let readable = MathText.readable(formula.source, block: true) else {
            flush()
            appendCodeText(formula.source)
            return
        }
        let text = MathStyle.attributed(readable, base: style.body, color: theme.text, copy: formula.source)
        appendParagraph(text, font: style.body, lineHeight: style.bodyLineHeight,
                        before: prose.length == 0 ? 0 : style.paragraphGap + MathStyle.blockGap, after: MathStyle.blockGap, centred: true)
    }

    /// A typeset display formula as its own paragraph. Its line is the formula's height (the words' fixed pitch
    /// would cut a matrix), and the formula stands on the line's floor: TextKit puts a clamped line's baseline the
    /// font's descent above its floor, so the attachment hangs that far below the baseline.
    private mutating func appendTypesetFormula(_ set: MathAttachment, copy: String) {
        let font = style.body
        let height = set.bounds.height
        set.bounds.origin.y = font.descender
        let para = NSMutableParagraphStyle()
        para.minimumLineHeight = height
        para.maximumLineHeight = height
        para.alignment = .center
        para.paragraphSpacingBefore = prose.length == 0 ? 0 : style.paragraphGap + MathStyle.blockGap
        para.paragraphSpacing = MathStyle.blockGap
        let m = NSMutableAttributedString(attributedString: MathTypeset.attributed(set, base: font, color: theme.text, copy: copy))
        m.addAttributes([.paragraphStyle: para, .mathFormula: true], range: NSRange(location: 0, length: m.length))
        if prose.length > 0 {
            let previous = prose.attributes(at: prose.length - 1, effectiveRange: nil)
                .filter { $0.key == .font || $0.key == .paragraphStyle || $0.key == .baselineOffset }
            prose.append(NSAttributedString(string: "\n", attributes: previous))
        }
        prose.append(m)
    }

    /// A formula inside a sentence: typeset, or readable text in the serif, or its source in the code font.
    fileprivate func inlineFormula(_ formula: MathText.Span.Taken, _ ctx: InlineContext) -> NSAttributedString {
        var attrs = attributes(ctx)
        let base = attrs[.font] as? UIFont ?? style.body
        let color = attrs[.foregroundColor] as? UIColor ?? theme.text
        let needsTypeset = MathTypeset.needsTypesetting(formula.source)
        let cachedReadable = needsTypeset ? nil : MathText.readable(formula.source, block: false)
        if needsTypeset || cachedReadable == nil,
           let set = MathTypeset.attachment(formula.source, block: false, base: base,
                                            maxHeight: (base.lineHeight * MathTypeset.inlineHeightRatio).rounded(),
                                            maxWidth: MathTypeset.blockWidth) {
            let out = NSMutableAttributedString(attributedString: MathTypeset.attributed(set, base: base, color: color,
                                                                                      copy: ctx.link == nil ? formula.source : nil))
            let full = NSRange(location: 0, length: out.length)
            out.addAttribute(.mathFormula, value: true, range: full)
            if let link = ctx.link { out.addAttribute(.chatLink, value: link, range: full) }
            return out
        }
        guard let readable = cachedReadable ?? MathText.readable(formula.source, block: false) else {
            attrs[.font] = style.inlineCode.withSize(base.pointSize * style.inlineCode.pointSize / max(1, style.body.pointSize))
            attrs[.mathFormula] = true
            if ctx.link == nil { attrs[.chatCopy] = formula.source }
            return NSAttributedString(string: formula.written, attributes: attrs)
        }
        // Every space inside an inline formula is non-breaking: `readable`'s own spaces ("i = 1", "a = b") are
        // ordinary line-break points to TextKit like any other word gap, so a long inline formula could break across
        // lines in its own middle (screenshot review of the n20 revisit, 2026-10-31: "∑…i" ended one line and
        // "= n(n+1)/2." began the next). Either the whole formula fits on the line, or the whole formula moves down.
        let unbroken = readable.replacingOccurrences(of: "\n", with: "\u{A0}").replacingOccurrences(of: " ", with: "\u{A0}")
        let out = NSMutableAttributedString(attributedString: MathStyle.attributed(unbroken, base: base, color: color,
                                                                                  copy: ctx.link == nil ? formula.source : nil))
        // Spaces aren't the only break points: TextKit also breaks after a slash ("n(n+1)/" then "2." on the next line,
        // owner review 2026-10-31). A word joiner after every character forbids a break anywhere inside the formula.
        // Insert at Swift grapheme-cluster boundaries so surrogate pairs and combining marks are never split.
        // It carries no kern, so the stacked limits' and italic correction's spacing stays where MathStyle put it.
        let string = out.string
        let joined: NSMutableAttributedString
        if string.count > 1 {
            // [perf] Single O(N) forward pass instead of O(N²) `out.insert(at:)` attribute-run shifting.
            joined = NSMutableAttributedString()
            var utf16Pos = 0
            var idx = string.startIndex
            while idx < string.endIndex {
                let next = string.index(after: idx)
                let len = string[idx..<next].utf16.count
                let range = NSRange(location: utf16Pos, length: len)
                joined.append(out.attributedSubstring(from: range))
                utf16Pos += len
                if next < string.endIndex && utf16Pos > 0 {
                    var joinerAttrs = out.attributes(at: utf16Pos - 1, effectiveRange: nil)
                    joinerAttrs[.kern] = nil
                    joined.append(NSAttributedString(string: "\u{2060}", attributes: joinerAttrs))
                }
                idx = next
            }
        } else {
            joined = out
        }
        let full = NSRange(location: 0, length: joined.length)
        joined.addAttribute(.mathFormula, value: true, range: full)
        if let link = ctx.link { joined.addAttribute(.chatLink, value: link, range: full) }
        if ctx.strike { joined.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: full) }
        return joined
    }

    /// A formula outside the subset: shown as its TeX source in the same card type fenced code uses (`appendCode`), so
    /// it behaves exactly like any other wide code block — horizontal scroll, not a clipped line (the n20 revisit
    /// screenshot showed "\end{aligned" cut off before this reused the card).
    private mutating func appendCodeText(_ body: String) {
        let para = MarkdownRenderer.paragraphStyle(lineHeight: style.codeLineHeight, font: style.code, spacingBefore: 0,
                                                   lineBreak: ChatRenderOptions.codeBlocksWrap ? .byWordWrapping : .byClipping)
        let text = NSMutableAttributedString(string: body, attributes: [
            .font: style.code, .foregroundColor: ChatPalette.codeText, .paragraphStyle: para,
            .baselineOffset: MarkdownRenderer.baselineOffset(lineHeight: style.codeLineHeight, font: style.code),
        ])
        let lines = body.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
        out.append(.code(label: nil, code: body, text: text, lineCount: lines))
    }

    private mutating func appendTable(_ table: Markdown.Table) {
        // [tables] Word wrapping: a cell laid out unbounded is one line all the same; a narrowed column's wrap.
        let para = MarkdownRenderer.paragraphStyle(lineHeight: style.tableLineHeight, font: style.table, spacingBefore: 0, lineBreak: .byWordWrapping)
        let offset = MarkdownRenderer.baselineOffset(lineHeight: style.tableLineHeight, font: style.table)
        // [tables] Owner 2026-12-07: code in a cell at the cell's size (it stood a size above the cell's words).
        let codeSize = (style.table.pointSize * 0.9).rounded()
        func cell(_ c: Markdown.Table.Cell, header: Bool) -> NSAttributedString {
            var ctx = InlineContext()
            ctx.font = header ? style.tableBold : style.table
            if header { ctx.color = theme.secondary }
            ctx.codeSize = codeSize
            let text = inlineText(c.children, ctx)
            // `<br>` and soft breaks are line breaks inside the cell; trim the ends.
            let trimmed = text.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return NSAttributedString() }
            // Literal, and never NSNotFound into attributedSubstring (it raises; this runs off the main thread).
            let range = (text.string as NSString).range(of: trimmed, options: .literal)
            let out = range.location == NSNotFound
                ? NSMutableAttributedString(string: trimmed, attributes: [.font: ctx.font ?? style.table,
                                                                          .foregroundColor: ctx.color ?? theme.text])
                : NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
            let full = NSRange(location: 0, length: out.length)
            var hasMathAttachment = false
            out.enumerateAttribute(.attachment, in: full) { val, _, stop in
                if val is MathAttachment { hasMathAttachment = true; stop.pointee = true }
            }
            if hasMathAttachment {
                let openPara = (para.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                openPara.maximumLineHeight = 0
                out.addAttribute(.paragraphStyle, value: openPara, range: full)
            } else {
                out.addAttribute(.paragraphStyle, value: para, range: full)
            }
            out.addAttribute(.baselineOffset, value: offset, range: full)
            return out
        }
        func plain(_ c: Markdown.Table.Cell) -> String {
            var s = ""
            for child in c.children { s += Self.plainInline(child) }
            return s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        }
        let headCells = Array(table.head.cells)
        let bodyRows = Array(table.body.rows).map { Array($0.cells) }
        let header = headCells.map { cell($0, header: true) }
        let rows = bodyRows.map { $0.map { cell($0, header: false) } }
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        guard columns > 0 else { return }
        let aligns: [NSTextAlignment] = (0..<columns).map { i in
            switch i < table.columnAlignments.count ? table.columnAlignments[i] : nil {
            case .right?: return .right
            case .center?: return .center
            default: return .natural
            }
        }
        // [transcript] The same text the Table sheet copies (tabs and line breaks inside a cell become spaces).
        // [transcript] F17: a cell's formula tokens back to their written TeX (Copy, the Table sheet's search text).
        let plainBody = bodyRows.map { $0.map(plain) }
        let tsv = MathText.restore(TableText.text([headCells.map(plain)] + plainBody), formulas)
        let flat = NSMutableAttributedString()
        for (i, line) in ([header] + rows).enumerated() {
            if i > 0 { flat.append(NSAttributedString(string: "\n")) }
            for (j, c) in line.enumerated() {
                if j > 0 { flat.append(NSAttributedString(string: "\t", attributes: [.font: style.table])) }
                flat.append(c)
            }
        }
        var made = MarkdownTable(header: header, rows: rows, alignments: aligns, plain: tsv, flat: flat)
        made.numeric = TableData.numericColumns(plainBody, columns: columns)
        if case .text(let before)? = out.last, before.length > 0 {
            // A heading's font is larger than the body's.
            let font = before.attribute(.font, at: before.length - 1, effectiveRange: nil) as? UIFont
            made.caption = TableData.caption(before: before.string, lastLineIsHeading: (font?.pointSize ?? 0) > style.body.pointSize + 0.5)
        }
        out.append(.table(made))
    }

    // MARK: Inlines

    func inlineText<S: Sequence>(_ nodes: S, _ ctx: InlineContext) -> NSMutableAttributedString where S.Element == Markup {
        let out = NSMutableAttributedString()
        for node in nodes { inline(node, ctx, into: out) }
        if filePaths, ctx.link == nil { linkBarePaths(out) }
        return out
    }

    /// A path written out in the words, not in backticks, opens the file too (`FileLinks.bare`). Run over the whole
    /// paragraph: the parser can split one path into several text runs ("_" and "~" are markup characters). Words
    /// already in a link or a code box keep what they had.
    private func linkBarePaths(_ text: NSMutableAttributedString) {
        for (range, path) in FileLinks.bare(in: text.string) {
            var taken = false
            text.enumerateAttributes(in: range) { attrs, _, stop in
                // [transcript] F17: a formula's rendered text is never a path, even when it reads "(a+b)/c".
                if attrs[.chatLink] != nil || attrs[.inlineCodeBox] != nil || attrs[.mathFormula] != nil { taken = true; stop.pointee = true }
            }
            guard !taken, let url = FileLinks.url(path) else { continue }
            text.addAttribute(.chatLink, value: url, range: range)
            text.addAttribute(.foregroundColor, value: theme.link, range: range)
            if theme.underlinesLinks { text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
        }
    }

    private func inline(_ node: Markup, _ ctx: InlineContext, into out: NSMutableAttributedString) {
        switch node {
        case let t as Markdown.Text where !formulas.isEmpty && (t.string.contains(MathText.inlineOpen) || t.string.contains(MathText.blockOpen)):
            // [transcript] F17: a formula inside a sentence.
            for piece in MathText.pieces(t.string) {
                switch piece {
                case .text(let words):
                    if ctx.link == nil { appendAutolinked(words, ctx, into: out) } else { out.append(styled(words, ctx)) }
                case .formula(let i) where i >= 0 && i < formulas.count:
                    out.append(inlineFormula(formulas[i], ctx))
                case .formula: break
                }
            }
        case let t as Markdown.Text:
            if ctx.link == nil {
                appendAutolinked(t.string, ctx, into: out)
            } else {
                out.append(styled(t.string, ctx))
            }
        case is SoftBreak, is LineBreak:
            out.append(styled("\u{2028}", ctx))
        case let c as InlineCode:
            var linked = ctx
            if filePaths, ctx.link == nil, let path = FileLinks.path(inCode: c.code) {
                linked.link = FileLinks.url(path)   // a file the bot names: tapping opens it in Files
            }
            var attrs = attributes(linked)
            let codeFont = ctx.codeSize.map { style.inlineCode.withSize($0) } ?? style.inlineCode
            attrs[.font] = codeFont
            attrs[.backgroundColor] = theme.inlineCodeFill
            attrs[.inlineCodeBox] = true
            // Code reads left to right even inside a right-to-left sentence (spec 03 §9.5 "forced LTR").
            attrs[.writingDirection] = [NSWritingDirection.leftToRight.rawValue | NSWritingDirectionFormatType.embedding.rawValue]
            if linked.link == nil { attrs[.chatCopy] = c.code }
            // Narrow no-break spaces pad the box without letting a line break between the padding and the code.
            let pad = "\u{202F}"
            var padAttrs = attrs
            if ThemeTable.portalDesktop {
                // [portal] A reply's inline code takes the code card's fill and the desktop's own ink.
                if theme.variant == 0 {
                    attrs[.backgroundColor] = ChatPalette.codeFill
                    if linked.link == nil { attrs[.foregroundColor] = ChatPalette.portalInlineCode }
                    padAttrs = attrs
                }
            }
            if ThemeTable.portalDesktop || !ThemeTable.desktopLook {
                // Tighten each monospaced narrow no-break space to a compact proportional chip pad (~4–5 pt) instead
                // of a full monospace character width, preventing bloated pills and stranded trailing punctuation.
                let advance = ceil((pad as NSString).size(withAttributes: [.font: codeFont]).width * 100) / 100
                padAttrs[.kern] = PortalTranscript.chipKern(advance: advance, codeSize: codeFont.pointSize)
            }
            let chip = NSMutableAttributedString(string: pad, attributes: padAttrs)
            chip.append(NSAttributedString(string: InlineCodeText.display(c.code), attributes: attrs))
            chip.append(NSAttributedString(string: pad, attributes: padAttrs))
            out.append(chip)
        case let e as Emphasis:
            var c = ctx; c.italic = true
            for child in e.children { inline(child, c, into: out) }
        case let s as Strong:
            var c = ctx; c.bold = true
            for child in s.children { inline(child, c, into: out) }
        case let s as Strikethrough:
            var c = ctx; c.strike = true
            for child in s.children { inline(child, c, into: out) }
        case let l as Markdown.Link:
            var c = ctx
            c.dest = l.destination   // [morepages]
            if let dest = l.destination, let ref = MarkdownMedia.ref(destination: dest, title: l.plainText, image: false) {
                // [attachments] an inline media or file link: a glyph, then the link (taps open the viewer / preview)
                c.link = MarkdownMedia.linkURL(ref)
                out.append(MarkdownMedia.glyph(ref, font: attributes(ctx)[.font] as? UIFont ?? style.body, color: theme.link))
            } else if let dest = l.destination, !SandboxFileLink.matches(dest),
                      let url = URL(string: dest), url.scheme != nil || dest.hasPrefix("#") {
                // Don't let URL repair a rejected sandbox path (for example, turning %XX into %25XX).
                c.link = url
            }
            let before = out.length
            if let url = c.link, let proposal = PhoneProposal.parse(url) {
                // [phone-calls] An agent's call proposal reads as an action: a phone glyph, "Call <number>", and the goal
                // under it. A tap opens the call sheet filled in (PhoneCallChat.open); nothing dials by itself.
                let font = attributes(ctx)[.font] as? UIFont ?? style.body
                out.append(PhoneProposal.glyph(font: font, color: theme.link))
                out.append(styled("Call " + (proposal.name ?? phoneShown(proposal.to)), c))
                var goal = attributes(c)
                goal[.foregroundColor] = theme.secondary
                goal[.font] = font.withSize(max(11, font.pointSize - 2))
                goal.removeValue(forKey: .underlineStyle)
                out.append(NSAttributedString(string: "\u{2028}" + proposal.goal, attributes: goal))
                break
            }
            if let dest = l.destination, dest.hasPrefix("#media:"), let ref = MarkdownMedia.ref(destination: dest, title: l.plainText, image: false) {
                // [attachments] the glyph says what it is: "File: data.csv" reads "data.csv"
                out.append(styled(MarkdownMedia.inlineTitle(l.plainText, ref: ref), c))
            } else if let dest = l.destination, l.plainText == dest, let words = PaymentApproval.linkTitle(dest) {
                // [shopping] An approval link written as its own words (`<https://…>`) reads as a bare one does.
                var attrs = attributes(c)
                attrs[.chatCopy] = dest
                out.append(NSAttributedString(string: words, attributes: attrs))
            } else {
                for child in l.children { inline(child, c, into: out) }
            }
            if out.length == before, let dest = l.destination { out.append(styled(dest, c)) }
        case let i as Markdown.Image:
            var c = ctx
            let alt = i.plainText.isEmpty ? "Image" : i.plainText
            if let src = i.source, let ref = MarkdownMedia.ref(destination: src, title: alt, image: true) {
                // [attachments] an image inside a sentence: a photo glyph and its alt text as a link to the viewer
                c.link = MarkdownMedia.linkURL(ref)
                out.append(MarkdownMedia.glyph(ref, font: attributes(ctx)[.font] as? UIFont ?? style.body, color: theme.link))
                out.append(styled(alt, c))
            } else {
                if let src = i.source, let url = URL(string: src), url.scheme?.hasPrefix("http") == true { c.link = url }
                out.append(styled("🖼 " + alt, c))
            }
        case let h as InlineHTML:
            if h.rawHTML.range(of: #"^<br\s*/?>$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                out.append(styled("\u{2028}", ctx))
            } else {
                out.append(styled(h.rawHTML, ctx))
            }
        default:
            if node.childCount > 0 {
                for child in node.children { inline(child, ctx, into: out) }
            } else if let inlineNode = node as? InlineMarkup {
                out.append(styled(inlineNode.plainText, ctx))
            }
        }
    }

    private func appendAutolinked(_ text: String, _ ctx: InlineContext, into out: NSMutableAttributedString) {
        guard text.contains("http") else { out.append(styled(text, ctx)); return }
        let ns = text as NSString
        var cursor = 0
        for m in MarkdownRenderer.bareURL.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            // A closing bracket the address didn't open is the sentence's ("(see https://site.com/page)").
            let length = MarkdownRenderer.bareURLEnd(ns.substring(with: m.range) as NSString)
            guard length > 0 else { continue }
            if m.range.location > cursor {
                out.append(styled(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)), ctx))
            }
            let s = ns.substring(with: NSRange(location: m.range.location, length: length))
            var c = ctx
            c.link = URL(string: s)
            if let words = PaymentApproval.linkTitle(s) {
                // [shopping] A payment approval link inside a sentence or a list reads as what it does ("Approve in
                // Link"), not a long address; selecting it copies the address, and a tap opens it as any link.
                var attrs = attributes(c)
                attrs[.chatCopy] = s
                out.append(NSAttributedString(string: words, attributes: attrs))
            } else {
                out.append(styled(s, c))
            }
            cursor = m.range.location + length
        }
        if cursor < ns.length { out.append(styled(ns.substring(from: cursor), ctx)) }
    }

    func styled(_ s: String, _ ctx: InlineContext) -> NSAttributedString {
        NSAttributedString(string: s, attributes: attributes(ctx))
    }

    func attributes(_ ctx: InlineContext) -> [NSAttributedString.Key: Any] {
        var font = ctx.font ?? style.body
        if ctx.font == nil {
            switch (ctx.bold, ctx.italic) {
            case (true, true): font = style.bodyBoldItalic
            case (true, false): font = style.bodyBold
            case (false, true): font = style.bodyItalic
            default: break
            }
        } else {
            // A set font (headings, table cells) still takes bold and italic from the markup.
            let weight = (font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat ?? 0
            // Emphasis matches `ChatStyle.bodyBold` (semibold everywhere).
            let targetWeight: UIFont.Weight = .semibold
            // [portal] Mona Sans is compared on its own axis: its regular is 500, which reads as medium by its trait.
            let lighter = HQFont.portalWeight(of: font).map { $0 < HQFont.portalWeight(targetWeight) } ?? (weight < targetWeight.rawValue)
            if ctx.bold && lighter { font = ChatStyle.weighted(font, targetWeight) }
            var traits = font.fontDescriptor.symbolicTraits
            if ctx.italic { traits.insert(.traitItalic) }
            if ctx.italic, let slanted = HQFont.portalItalic(font) {
                font = slanted   // [portal] Mona Sans has no italic face
            } else if traits != font.fontDescriptor.symbolicTraits, let d = font.fontDescriptor.withSymbolicTraits(traits) {
                font = UIFont(descriptor: d, size: font.pointSize)
            }
        }
        let ink = ctx.color ?? (ctx.bold ? theme.emphasisText : theme.text)
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
        if ctx.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let dest = ctx.dest { attrs[.markdownDestination] = dest }   // [morepages]
        if let link = ctx.link {
            attrs[.chatLink] = link
            attrs[.foregroundColor] = theme.link
            if theme.underlinesLinks { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        }
        return attrs
    }

    private static func plainInline(_ node: Markup) -> String {
        switch node {
        case let t as Markdown.Text: return t.string
        case let c as InlineCode: return c.code
        case is SoftBreak, is LineBreak: return " "
        case let h as InlineHTML:
            return h.rawHTML.range(of: #"^<br\s*/?>$"#, options: [.regularExpression, .caseInsensitive]) != nil ? " " : h.rawHTML
        default: return node.children.map(plainInline).joined()
        }
    }
}

/// Switches for presentation choices the spec leaves open.
nonisolated enum ChatRenderOptions {
    /// Code fences never wrap: long lines scroll sideways inside the card (spec 06 §2.6, which wins on look and feel
    /// over the M1 brief's wrapping).
    static let codeBlocksWrap = false
}

// MARK: - Preprocessing (spec 03 §9.2, the M1 part)

nonisolated enum MarkdownPreprocess {
    // swiftlint:disable force_try
    private static let previewMarker = try! NSRegularExpression(pattern: #"\[Preview:[^\]\n]*\]\(#preview[^)\n]*\)"#)
    // swiftlint:enable force_try

    static func run(_ text: String, streaming: Bool = false, alreadyStripped: Bool = false) -> String {
        // Reasoning blocks go from the prose; a code block that shows such a tag keeps it (`ReasoningTags`).
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let stripped = alreadyStripped ? normalized : ReasoningTags.strip(normalized, streaming: streaming)
        let source = escapeURLMarkup(stripped)
        // Prose-only transforms: leave fenced code untouched. [transcript] F17: display math (`$$`/`\[`) is no longer
        // turned into a code block here — `MathText.extract` takes every formula out after this pass, and the
        // renderer draws it (or its source, when it can't).
        guard source.contains("MEDIA:") || source.contains("![") || source.contains("[Preview:")
                || source.contains("::preview{") || mayHoldBarePath(source) else {
            return source
        }
        var out: [String] = []
        var fence: String?
        // Pictures named inside a list item, quote or table row: they follow once that block has ended.
        var held: [String] = []
        func release() {
            guard !held.isEmpty else { return }
            if let last = out.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { out.append("") }
            out.append(held.map(MediaTags.link).joined(separator: " "))
            out.append("")
            held = []
        }
        for raw in source.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // A new unindented paragraph after a blank line: the block before it is over.
            if !held.isEmpty, fence == nil, !line.isEmpty, raw.first?.isWhitespace == false, out.last?.isEmpty == true,
               !MarkdownPreprocess.continuesBlock(line) {
                release()
            }
            if let f = fence {
                out.append(raw)
                if line.hasPrefix(f) && line.trimmingCharacters(in: CharacterSet(charactersIn: String(f.first!))).isEmpty { fence = nil }
                continue
            }
            if let opened = MathText.opensCodeFence(line) {
                if raw.first?.isWhitespace == false { release() }
                fence = opened
                out.append(raw)
                continue
            }
            var l = raw
            if l.contains("[Preview:") {
                l = previewMarker.stringByReplacingMatches(in: l, range: NSRange(l.startIndex..., in: l), withTemplate: "")
            }
            // [attachments] `MEDIA:` tags (web parity), then bare picture paths (spec §7.5, DECISION A16)
            let tags = MediaTags.renderTags(l)
            l = tags.text
            var mediaLine = tags.mediaOnly
            var follow: [String] = []
            if !mediaLine {
                let bare = MediaTags.renderBarePaths(l)
                l = bare.text
                mediaLine = bare.mediaOnly
                if bare.inBlock {
                    held += bare.images.filter { !held.contains($0) }
                } else {
                    follow = bare.images
                }
            }
            if mediaLine || MarkdownMedia.isImageOnlyLine(l) {
                // [attachments] a line of media only is its own paragraph (an image block, spec §7.5)
                if let last = out.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { out.append("") }
                out.append(l)
                out.append("")
                continue
            }
            out.append(l)
            if !follow.isEmpty {
                // A picture named inside a sentence follows it as its own paragraph.
                out.append("")
                out.append(follow.map(MediaTags.link).joined(separator: " "))
                out.append("")
            }
        }
        release()
        return out.joined(separator: "\n")
    }

    /// A bare web address keeps its `_` and `~`: they are escaped before parsing, so "https://x.com/_draft_/~~a~~"
    /// never turns part of the address into italics or strikethrough (which split the link, and the tap opened a page
    /// cut short). The parser joins the escaped characters back into one text run, which the autolinker links whole.
    /// Prose only: code fences, indented code, inline code spans, `<…>` autolinks and HTML attributes stay as written.
    static func escapeURLMarkup(_ source: String) -> String {
        guard source.contains("http"), source.contains("_") || source.contains("~") else { return source }
        var fence: String?
        var changed = false
        let lines = source.components(separatedBy: "\n").map { raw -> String in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let f = fence {
                if line.hasPrefix(f) && line.trimmingCharacters(in: CharacterSet(charactersIn: String(f.first!))).isEmpty { fence = nil }
                return raw
            }
            if let opened = MathText.opensCodeFence(line) {
                fence = opened
                return raw
            }
            guard raw.contains("http"), raw.contains("_") || raw.contains("~"), !raw.hasPrefix("    "), !raw.hasPrefix("\t") else { return raw }
            let escaped = escapeURLs(inLine: raw)
            if escaped != raw { changed = true }
            return escaped
        }
        return changed ? lines.joined(separator: "\n") : source
    }

    private static func escapeURLs(inLine line: String) -> String {
        let ns = line as NSString
        let full = NSRange(location: 0, length: ns.length)
        let code = inlineCodeSpan.matches(in: line, range: full).map(\.range)
        let out = NSMutableString(string: line)
        for m in MarkdownRenderer.bareURL.matches(in: line, range: full).reversed() {
            if code.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { continue }
            if m.range.location > 0, "<\"'=\\".utf16.contains(ns.character(at: m.range.location - 1)) { continue }
            let url = ns.substring(with: m.range) as NSString
            let end = MarkdownRenderer.bareURLEnd(url)
            var escaped = ""
            var previous: Character?
            for ch in url.substring(to: end) {
                if (ch == "_" || ch == "~") && previous != "\\" { escaped.append("\\") }
                escaped.append(ch)
                previous = ch
            }
            out.replaceCharacters(in: NSRange(location: m.range.location, length: end), with: escaped)
        }
        return out as String
    }

    // swiftlint:disable:next force_try
    private static let inlineCodeSpan = try! NSRegularExpression(pattern: "(`+)[^`\\n]*?\\1")

    /// A line that keeps a list, quote or table going: another item, quote line or row.
    private static func continuesBlock(_ line: String) -> Bool {
        line.hasPrefix(">") || line.hasPrefix("|") || line.range(of: #"^(?:[-*+]|\d+[.)])\s"#, options: .regularExpression) != nil
    }

    private static func mayHoldBarePath(_ source: String) -> Bool {
        (source.contains("/") || source.contains("\\"))
            && source.range(of: #"\.(?:png|jpe?g|gif|webp|bmp|heic|heif|tiff?|mp4|mov|m4v)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// [attachments] the kind table of docs/spec/1x-attachments.md §7.5 (`.svg` is a file).
    static func mediaKind(_ path: String) -> String {
        switch MediaKinds.refKind(ofName: path) {
        case .image: return "Image"
        case .video: return "Video"
        case .audio: return "Audio"
        case .file: return "File"
        }
    }
}

/// Your own message's markdown (docs/spec/03-chat-history.md §9.5, DECISION 2026-10-26): inline styles (bold, italic,
/// strikethrough, inline code, links) and fenced code blocks render; every line-level construct (headings, lists,
/// tables, rules, HTML blocks, indented code, link definitions) stays as you typed it. Quotes render anywhere. The web draws code spans
/// and fences in your bubble (`V:components/assistant-ui/thread/user-message-text.tsx:8-12,122-140`); tester
/// a tester asked for inline markdown and worried it might look "too weird", so the lines keep their shape.
nonisolated enum UserMarkdown {
    // swiftlint:disable force_try
    private static let orderedMarker = try! NSRegularExpression(pattern: #"^(\d{1,9})([.)])(?=\s|$)"#)
    private static let tableDelimiter = try! NSRegularExpression(pattern: #"^\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)+\|?\s*$"#)
    private static let rule = try! NSRegularExpression(pattern: #"^(?:[-*_=]\s*)+$"#)
    private static let linkDefinition = try! NSRegularExpression(pattern: #"^\[[^\]]+\]:"#)
    // swiftlint:enable force_try

    /// Characters that make a message worth parsing; anything else draws exactly as plain text.
    static func hasMarkup(_ text: String) -> Bool {
        text.contains(where: { "*_~`[".contains($0) }) || text.contains("http") || text.components(separatedBy: "\n").contains { $0 == ">" || $0.hasPrefix("> ") || $0.hasPrefix(">\t") }
    }

    /// Your message's words for VoiceOver, as drawn: inline markup gone, the line markers you typed kept.
    static func spoken(_ text: String) -> String {
        let escaped = SpokenMarkdown.plain(escapeBlocks(text), keepsLoneLinks: true)   // [link-chip] yours draw no chip
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        return escaped.replacingOccurrences(of: #"\\([#>|:<\-+*=_.)\[])"#, with: "$1", options: .regularExpression)
    }

    /// The text with every line-level marker escaped, so only inline markdown and fences are left to parse. Leading
    /// spaces become no-break spaces (your indentation stays and never turns into a code block). Quote lines
    /// remain Markdown anywhere in the message, except inside fenced code.
    static func escapeBlocks(_ text: String) -> String {
        var out: [String] = []
        var fence: String?
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if fence == nil, raw == ">" || raw.hasPrefix("> ") || raw.hasPrefix(">\t") {
                out.append("> " + escapeLine(String(raw.dropFirst()).trimmingCharacters(in: .whitespaces)))
                continue
            }
            if let f = fence {
                out.append(raw)
                if trimmed.hasPrefix(f) && trimmed.trimmingCharacters(in: CharacterSet(charactersIn: String(f.first!))).isEmpty { fence = nil }
                continue
            }
            if let opened = MathText.opensCodeFence(trimmed) {
                fence = opened
                out.append(trimmed)
                continue
            }
            let indent = String(raw.prefix(while: { $0 == " " || $0 == "\t" }))
            out.append(String(repeating: "\u{00A0}", count: indent.replacingOccurrences(of: "\t", with: "    ").count) + escapeLine(trimmed))
        }
        return out.joined(separator: "\n")
    }

    private static func escapeLine(_ line: String) -> String {
        guard let first = line.first else { return line }
        let range = NSRange(location: 0, length: (line as NSString).length)
        if rule.firstMatch(in: line, range: range) != nil || tableDelimiter.firstMatch(in: line, range: range) != nil
            || linkDefinition.firstMatch(in: line, range: range) != nil || "#>|:<".contains(first) {
            return "\\" + line
        }
        if "-+*".contains(first), line.dropFirst().first.map({ $0 == " " || $0 == "\t" }) ?? true { return "\\" + line }
        if first.isNumber, let m = orderedMarker.firstMatch(in: line, range: range) {
            let ns = line as NSString
            return ns.substring(with: m.range(at: 1)) + "\\" + ns.substring(from: m.range(at: 2).location)
        }
        return line
    }
}
