import Foundation

/// All rectangles are in the chat container's coordinates. No placement may cover the selection.
nonisolated enum SelectionQuotePlacement {
    static func origin(selection: CGRect, lines: [CGRect] = [], container: CGRect, bar: CGSize,
                       gap: CGFloat = 8) -> CGPoint? {
        guard bar.width <= container.width, bar.height <= container.height else { return nil }
        let glyphs = lines.filter { !$0.isNull && !$0.isEmpty }
        func x(above: Bool) -> CGFloat {
            let edge = above ? glyphs.min(by: { $0.minY < $1.minY }) : glyphs.max(by: { $0.maxY < $1.maxY })
            // A line can have several selected fragments, such as separate styled runs.
            let nearest = edge.map { line in
                glyphs.filter { $0.minY < line.midY && $0.maxY > line.midY }
                    .reduce(CGRect.null) { $0.union($1) }
            } ?? selection
            return max(container.minX, min(nearest.midX - bar.width / 2, container.maxX - bar.width))
        }
        let above = selection.minY - gap - bar.height
        if above >= container.minY, above + bar.height <= container.maxY {
            return CGPoint(x: x(above: true), y: above)
        }
        let below = max(container.minY, selection.maxY + gap)
        if below + bar.height <= container.maxY { return CGPoint(x: x(above: false), y: below) }
        // A selection taller than the available chat leaves no non-overlapping place for the bar.
        return nil
    }
}

/// Pure composition of ordinary Markdown. Draft persistence needs no separate quote state.
nonisolated enum SelectionQuotes {
    static func lineLimit(draft: String, wide: Bool, normal: Int) -> Int {
        wide && draft.components(separatedBy: "\n").contains(where: { $0 == ">" || $0.hasPrefix("> ") })
            ? max(normal, 10) : normal
    }

    static func trim(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func markdown(_ fragment: String) -> String {
        trim(fragment).components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")
    }

    static func appending(_ fragment: String, to draft: String, comment: String = "") -> String {
        guard !trim(fragment).isEmpty else { return draft }
        let separator = draft.isEmpty || draft.hasSuffix("\n\n") ? "" : (draft.hasSuffix("\n") ? "\n" : "\n\n")
        return draft + separator + markdown(fragment) + "\n\n" + comment
    }
}
