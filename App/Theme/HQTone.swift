// [design-system] Semantic tones, overlay z-index contract, and container-width breakpoints built on top of
// `HQScale` (`HQSpace`, `HQRadius`, `HQAlpha`) and `HQSemanticTint`.

import SwiftUI
import UIKit

/// Explicit z-index stacking contract for overlays inside a shared coordinate space.
nonisolated enum HQLayer {
    static let base: Double = 0
    static let sticky: Double = 10
    static let dropdown: Double = 40
    static let popover: Double = 60
    static let dialog: Double = 100
    static let toast: Double = 120
    static let tooltip: Double = 240
}

/// Container-width breakpoints (native SwiftUI equivalent of CSS `@container` queries so reusable cards and rows
/// adapt to their own available width in split panes, inspectors, and popovers instead of platform checks).
nonisolated enum HQContainerWidth {
    /// Narrow column: compact inspector, narrow iPhone, or tight card (< 360 pt).
    static let compact: CGFloat = 360
    /// Medium column: standard iPhone / sheet / side panel (< 520 pt).
    static let medium: CGFloat = 520
    /// Wide column: iPad detail / Mac main pane (>= 720 pt).
    static let wide: CGFloat = 720
}

/// Semantic tone shared across `HQBadge`, `HQBanner`, `HQConfirmDialog`, and status indicators.
nonisolated enum HQTone: String, CaseIterable, Sendable, Hashable {
    case neutral
    case accent
    case success
    case warning
    case danger

    @MainActor var uiColor: UIColor {
        switch self {
        case .neutral: HQPalette.label2
        case .accent: HQPalette.tintText
        case .success: HQPalette.green
        case .warning: HQPalette.orange
        case .danger: HQPalette.red
        }
    }

    @MainActor var foregroundColor: Color {
        switch self {
        case .neutral: Color.hqLabel2
        case .accent: Color.hqTintText
        case .success: Color.hqGreen
        case .warning: Color.hqOrange
        case .danger: Color.hqRed
        }
    }

    @MainActor var softFillColor: Color {
        switch self {
        case .neutral: Color.hqControl
        case .accent: Color(uiColor: HQSemanticTint.fill(HQPalette.tint))
        case .success: Color(uiColor: HQSemanticTint.fill(HQPalette.green))
        case .warning: Color(uiColor: HQSemanticTint.fill(HQPalette.orange))
        case .danger: Color(uiColor: HQSemanticTint.fill(HQPalette.red))
        }
    }

    @MainActor var borderColor: Color {
        switch self {
        case .neutral: Color.hqStroke
        case .accent: Color(uiColor: HQSemanticTint.border(HQPalette.tint))
        case .success: Color(uiColor: HQSemanticTint.border(HQPalette.green))
        case .warning: Color(uiColor: HQSemanticTint.border(HQPalette.orange))
        case .danger: Color(uiColor: HQSemanticTint.border(HQPalette.red))
        }
    }

    var defaultSymbolName: String {
        switch self {
        case .neutral: "info.circle.fill"
        case .accent: "sparkles"
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .danger: "xmark.octagon.fill"
        }
    }
}
