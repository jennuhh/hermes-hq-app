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

    var body: some View {
        let _ = Theme.touch()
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
        .background(HQPill().fill(fillColor))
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

    private var foregroundColor: Color {
        switch style {
        case .soft, .outline:
            return tone.foregroundColor
        case .solid:
            switch tone {
            case .accent: return Color.hqOnTint
            case .neutral: return Color.hqLabel
            case .success, .warning, .danger: return Color.white
            }
        }
    }

    private var fillColor: Color {
        switch style {
        case .soft: return tone.softFillColor
        case .outline: return Color.clear
        case .solid:
            switch tone {
            case .neutral: return Color.hqControl
            case .accent: return Color.hqTint
            case .success: return Color.hqGreen
            case .warning: return Color.hqOrange
            case .danger: return Color.hqRed
            }
        }
    }
}
