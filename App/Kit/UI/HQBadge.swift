// [design-system] Semantic status pill / badge primitive (`HQBadge`).
// Uses WCAG-clamped `HQTone` colours + `HQSemanticTint`, adapts shape between Native (capsule) and
// Desktop Look (4 pt box via `HQPill`), scales with `dp(...)`, and honours Differentiate Without Colour
// by swapping colour-only status dots for distinct glyphs.

import SwiftUI

nonisolated enum HQBadgeStyle: String, CaseIterable, Sendable, Hashable {
    case soft
    case outline
    case solid
}

struct HQBadge: View {
    var text: String
    var tone: HQTone = .neutral
    var style: HQBadgeStyle = .soft
    var symbol: String? = nil
    var showsDot: Bool = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.hqGlassSheet) private var glass

    var body: some View {
        let colors = HQBadgeColors.current(tone, style: style, dark: scheme == .dark,
                                           high: contrast == .increased || HQAccessibility.overrides.contrast,
                                           opaque: reduceTransparency || glass || BackdropCards.live)
        let foregroundColor = Color(uiColor: colors.ink.uiColor)
        HStack(spacing: dp(HQSpace.s4)) {
            if let resolvedSymbol {
                Image(systemName: resolvedSymbol)
                    .font(Font.hq(.caption2, weight: .semibold))
                    .accessibilityHidden(true)
            } else if showsDot {
                Circle()
                    .fill(foregroundColor)
                    .frame(width: dp(HQSpace.s6), height: dp(HQSpace.s6))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(Font.hq(.caption, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(foregroundColor)
        .padding(.horizontal, dp(HQSpace.s8))
        .padding(.vertical, dp(HQSpace.s2))
        .background(HQPill().fill(Color(uiColor: colors.fill.uiColor)))
        .overlay {
            if style == .outline || Theme.isDesktop {
                HQPill().strokeBorder(tone.borderColor, lineWidth: HQShape.hairline)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var resolvedSymbol: String? {
        if let symbol { return symbol }
        if showsDot && HQAccessibility.differentiateWithoutColour {
            return tone.defaultSymbolName
        }
        return nil
    }
}

/// Check the finished badge on the surfaces that host it. On glass and pictures, flatten the wash
/// onto the page first so unrelated content underneath cannot change the contrast.
nonisolated struct HQBadgeColors {
    let ink: RGBA
    let fill: RGBA

    private struct Key: Hashable {
        let tone: HQTone
        let style: HQBadgeStyle
        let dark: Bool
        let high: Bool
        let opaque: Bool
    }

    @MainActor private static var generation = -1
    @MainActor private static var cache: [Key: Self] = [:]

    @MainActor static func current(_ tone: HQTone, style: HQBadgeStyle, dark: Bool, high: Bool, opaque: Bool) -> Self {
        let id = Theme.shared.generation
        if id != generation {
            generation = id
            cache.removeAll(keepingCapacity: true)
        }
        let key = Key(tone: tone, style: style, dark: dark, high: high, opaque: opaque)
        if let colors = cache[key] { return colors }
        let set = ThemeTable.current
        let tokens = set.isStandardLook && high
            ? (dark ? ThemedColor.increasedDark : ThemedColor.increasedLight)
            : set.tokens(dark: dark, increaseContrast: high)
        let colors = resolve(tone, style: style, tokens: tokens, dark: dark, high: high, opaque: opaque)
        cache[key] = colors
        return colors
    }

    static func resolve(_ tone: HQTone, style: HQBadgeStyle, tokens t: ThemeTokens,
                        dark: Bool, high: Bool, opaque: Bool) -> Self {
        let tint: RGBA
        let label: RGBA
        let solidLabel: RGBA
        switch tone {
        case .neutral: (tint, label, solidLabel) = (t.control, t.label2, t.label)
        case .accent: (tint, label, solidLabel) = (t.tint, t.tintText, t.onTint)
        case .success: (tint, label, solidLabel) = (t.green, t.green, .white)
        case .warning: (tint, label, solidLabel) = (t.orange, t.orange, .white)
        case .danger: (tint, label, solidLabel) = (t.red, t.red, .white)
        }
        let fill: RGBA
        switch style {
        case .outline: fill = tint.alpha(0)
        case .soft: fill = tone == .neutral ? tint : tint.alpha(HQSemanticTint.fillOpacity(dark: dark, high: high))
        case .solid: fill = tint
        }
        let source = style == .solid ? solidLabel : label
        let page = t.page.over(.white)
        let base = fill.over(page)
        let grounds = opaque || fill.a == 1 ? [base] :
            [page, t.grouped, t.groupedCard, t.lifted, t.decisionCard].map { fill.over($0.over(page)) }
        let anchor: RGBA = RGBA.white.contrast(with: base) > RGBA.black.contrast(with: base) ? .white : .black
        func passes(_ color: RGBA) -> Bool {
            grounds.allSatisfy { color.over($0).contrast(with: $0) >= 4.5 }
        }
        let ink = passes(source) ? source : (style == .solid ? anchor : ThemeMath.readable(source, text: anchor, on: grounds))
        // A single ink may be impossible on a mix of light and dark cards.
        if !passes(ink) { return Self(ink: anchor, fill: base) }
        return Self(ink: ink, fill: opaque ? base : fill)
    }
}
