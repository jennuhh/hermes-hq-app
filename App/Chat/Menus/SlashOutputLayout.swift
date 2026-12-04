import UIKit

extension TextLayout {
    /// A slash command's output row (spec 1x §8.4): centred, at most 85 % of the content width, Footnote in label-2.
    /// Built-in commands stay plain/monospaced so padded columns line up; extension commands (quick and plugin commands,
    /// `markdown: true`) draw prose and list blocks through `MarkdownRenderer` and fall back to monospaced text whenever
    /// the output contains a table, code block, or other non-prose block. Drawn by `ChatLineCell`.
    nonisolated static func slashOutput(command: String, output: String, gap: CGFloat, width: CGFloat, style: ChatStyle,
                                        markdown: Bool = false) -> RowLayout {
        let font = style.notice
        let mono = HQFont.monoFace(ofSize: font.pointSize, weight: .regular)
        let color = ChatPalette.label2
        let content = width - 2 * ChatMetrics.sideInset
        let maxWidth = floor(content * 0.85)
        let text = NSMutableAttributedString()
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.lineBreakMode = .byWordWrapping
        let body = output.trimmingCharacters(in: .newlines)
        if markdown, !body.isEmpty, let rendered = slashMarkdown(body, style: style) {
            text.append(NSAttributedString(string: command + "\n", attributes: [.font: mono, .foregroundColor: color, .paragraphStyle: centered]))
            text.append(rendered)
        } else {
            let multiline = body.contains("\n")
            if multiline {
                text.append(NSAttributedString(string: command + "\n", attributes: [.font: mono, .foregroundColor: color, .paragraphStyle: centered]))
                let left = NSMutableParagraphStyle()
                left.alignment = .natural
                left.lineBreakMode = .byWordWrapping
                left.paragraphSpacingBefore = 2
                // Monospaced as the command is: space-padded columns (names, numbers, usage tables) only line up in it.
                text.append(NSAttributedString(string: body, attributes: [.font: mono, .foregroundColor: color, .paragraphStyle: left]))
            } else {
                text.append(NSAttributedString(string: command, attributes: [.font: mono, .foregroundColor: color, .paragraphStyle: centered]))
                if !body.isEmpty {
                    text.append(NSAttributedString(string: " · " + body, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: centered]))
                }
            }
            linkURLs(in: text, from: text.length - body.utf16.count)
        }
        let tk = TextKitLayout(text, width: maxWidth)
        let x = ((width - maxWidth) / 2).rounded()
        return RowLayout(height: ceil(gap + dp(6) + tk.size.height + dp(6)),
                         content: .line(LineLayout(text: tk, frame: CGRect(x: x, y: gap + dp(6), width: maxWidth, height: tk.size.height))))
    }

    /// Renders extension slash output as Footnote Markdown only when every block is prose (paragraphs, headings, lists).
    /// Any table, code block, quote, or other block returns `nil` so the row falls back to monospaced text.
    nonisolated private static func slashMarkdown(_ body: String, style: ChatStyle) -> NSAttributedString? {
        guard body.utf16.count <= MarkdownRenderer.plainTextLimit else { return nil }
        let rendered = MarkdownRenderer.render(body, style: style.forSlashMarkdown(), theme: .slash)
        guard !rendered.blocks.isEmpty, rendered.blocks.allSatisfy(\.isProse) else { return nil }
        let out = NSMutableAttributedString()
        for block in rendered.blocks {
            if case .text(let chunk) = block { out.append(chunk) }
        }
        guard out.length > 0 else { return nil }
        // Keep the same 2 pt separation under the centred command header as the monospaced multiline row.
        let firstParagraph = (out.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        if firstParagraph.length > 0 {
            let existing = out.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            let updated = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            updated.paragraphSpacingBefore = max(updated.paragraphSpacingBefore, 2)
            out.addAttribute(.paragraphStyle, value: updated, range: firstParagraph)
        }
        return out
    }

    /// Explicit web addresses in the output (from `start`) become tappable links (spec 1x §8.4): `.chatLink`, tint text.
    /// Only http and https; bare domains and other schemes stay text.
    nonisolated private static func linkURLs(in text: NSMutableAttributedString, from start: Int) {
        guard start >= 0, start < text.length, let detector = slashLinkDetector else { return }
        let range = NSRange(location: start, length: text.length - start)
        for match in detector.matches(in: text.string, range: range) {
            guard let url = match.url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
            // Written out in the text, not inferred from a bare "example.com".
            let written = (text.string as NSString).substring(with: match.range).lowercased()
            guard written.hasPrefix("http://") || written.hasPrefix("https://") else { continue }
            text.addAttributes([.chatLink: url, .foregroundColor: ChatPalette.tintText], range: match.range)
        }
    }

    nonisolated private static let slashLinkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
}
