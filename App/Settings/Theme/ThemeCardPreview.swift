import SwiftUI

/// A tiny conversation in the candidate theme. Both the Look picker and the palette grid show
/// the same reply and outgoing message, with the candidate's accent, ink, corners and bubble style.
struct ThemeCardPreview: View {
    var state: ThemeState
    var split: Bool
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let set = ThemeResolver.resolve(state)
        let increased = contrast == .increased || HQAccessibility.overrides.contrast
        func tokens(dark: Bool) -> ThemeTokens {
            if increased && set.isStandardLook {
                return dark ? ThemedColor.increasedDark : ThemedColor.increasedLight
            }
            return set.tokens(dark: dark, increaseContrast: increased)
        }
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return HStack(spacing: 0) {
            if split && set.forcedDark == nil {
                conversation(tokens(dark: false))
                conversation(tokens(dark: true))
            } else {
                conversation(tokens(dark: scheme == .dark))
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline))
        .accessibilityHidden(true)
    }

    private func conversation(_ colors: ThemeTokens) -> some View {
        let plain = state.appliedPlainReplies || colors.ownLook?.reply == colors.page
        let corner = CGFloat(state.appliedBubbleCorners)
        return Canvas { context, size in
            let w = size.width, h = size.height
            let inset = min(w * 0.11, h * 0.15)
            let width = w - 2 * inset
            let radius = min(h * 0.13, corner * h / 170)
            func box(_ rect: CGRect, _ radius: CGFloat, _ fill: RGBA, border: RGBA? = nil) {
                let path = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
                context.fill(path, with: .color(Color(uiColor: fill.uiColor)))
                if let border {
                    context.stroke(path, with: .color(Color(uiColor: border.uiColor)), lineWidth: HQShape.hairline)
                }
            }
            func line(_ x: CGFloat, _ y: CGFloat, _ length: CGFloat, _ ink: RGBA) {
                box(CGRect(x: x, y: y, width: length, height: h * 0.05), h * 0.025, ink)
            }
            // A small bot face keeps the accent visible even with a custom outgoing message color.
            let face = min(width * 0.21, h * 0.23)
            let top = h * 0.29 - face / 2
            box(CGRect(x: inset, y: top, width: face, height: face), face * 0.36, colors.tintFill)
            for offset in [0.26, 0.60] as [CGFloat] {
                box(CGRect(x: inset + face * offset, y: top + face * 0.35, width: face * 0.14, height: face * 0.30),
                    face * 0.07, colors.onTintFill)
            }
            let start = inset + face + width * 0.065
            let reply = CGRect(x: start, y: h * 0.12, width: width * 0.68, height: h * 0.34)
            if !plain { box(reply, radius, colors.botBubble, border: colors.replyEdge) }
            let x = start + (plain ? 0 : reply.width * 0.14)
            line(x, h * 0.21, reply.width * 0.71, colors.label)
            line(x, h * 0.32, reply.width * 0.46, colors.label2)

            let mine = CGRect(x: inset + width * 0.46, y: h * 0.60, width: width * 0.54, height: h * 0.27)
            box(mine, radius, colors.meBubble, border: colors.meBorder)
            line(mine.minX + mine.width * 0.20, h * 0.71, mine.width * 0.60, colors.meText)
        }
        .background(Color(uiColor: colors.page.uiColor))
    }
}

/// Eager like Grid, so the enclosing List always gets a stable height. Measure each row at its
/// final column width, then give its cards the same height without clipping longer descriptions.
struct ThemeCardLayout: Layout {
    var minimumWidth: CGFloat
    var maxColumns: Int
    var spacing: CGFloat

    func columns(for width: CGFloat) -> Int {
        for count in stride(from: maxColumns, through: 2, by: -1) {
            if CGFloat(count) * minimumWidth + CGFloat(count - 1) * spacing <= width { return count }
        }
        return 1
    }

    private func rows(_ width: CGFloat, _ subviews: Subviews, placeAt origin: CGPoint? = nil) -> CGFloat {
        let count = columns(for: width)
        let cell = max(0, (width + spacing) / CGFloat(count) - spacing)
        var y: CGFloat = 0
        for start in stride(from: 0, to: subviews.count, by: count) {
            let row = subviews[start..<min(start + count, subviews.count)]
            let height = row.map { $0.sizeThatFits(.init(width: cell, height: nil)).height }.max() ?? 0
            if start > 0 { y += spacing }
            if let origin {
                for (i, view) in row.enumerated() {
                    view.place(at: CGPoint(x: origin.x + CGFloat(i) * (cell + spacing), y: origin.y + y),
                               anchor: .topLeading, proposal: .init(width: cell, height: height))
                }
            }
            y += height
        }
        return y
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimumWidth
        return CGSize(width: width, height: rows(width, subviews))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = rows(bounds.width, subviews, placeAt: bounds.origin)
    }
}
