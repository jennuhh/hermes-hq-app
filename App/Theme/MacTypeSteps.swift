// The Mac snaps text styles to whole screen points after the look and UI Scale are applied.
// Only Debug builds can opt out with -HQTypeSteps off. A screen point is a window point with the
// Mac idiom and 1 / 0.77 window points with the older iPad idiom.

import UIKit

nonisolated enum MacTypeSteps {
    /// Screen points per window point: Catalyst's iPad idiom drew the window at 77 %; [mac-idiom] the Mac idiom draws it
    /// at 100 %.
    static let catalyst: CGFloat = ThemeState.macIdiom ? 1 : 0.77

    /// Whole-point type snapping is active on Mac Catalyst by default (`-HQTypeSteps off` disables it in Debug).
    static let on: Bool = {
        #if targetEnvironment(macCatalyst)
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-HQTypeSteps"), at + 1 < arguments.count {
            return arguments[at + 1] != "off"
        }
        #endif
        return true
        #else
        return false
        #endif
    }()

    /// Base steps at 100%. Apply the legibility floor after scaling and rounding.
    static func step(_ style: UIFont.TextStyle, desktopLook: Bool) -> CGFloat? {
        switch style {
        case .largeTitle, .extraLargeTitle, .extraLargeTitle2: desktopLook ? 22 : 26
        case .title1: desktopLook ? 20 : 22
        case .title2: desktopLook ? 18 : 20
        case .title3: desktopLook ? 16 : 17
        case .headline, .body: 15
        case .callout: 14
        case .subheadline: 13
        case .footnote, .caption1: 12
        case .caption2: 11
        default: nil
        }
    }

    /// A literal or derived size (the app's points, before the 77 %) on the nearest whole point on the screen.
    static func whole(_ size: CGFloat) -> CGFloat {
        guard on, size > 0 else { return size }
        return max(1, (size * catalyst).rounded()) / catalyst
    }

    /// Body and smaller text must remain at least as legible as metadata. Keep the floor in screen points
    /// so the earlier legibility pass cannot be undone by a low scale or a caption's snapped step.
    static func screenPoints(_ style: UIFont.TextStyle, desktopLook: Bool, factor: CGFloat) -> CGFloat? {
        guard let step = step(style, desktopLook: desktopLook) else { return nil }
        return max(12, (step * factor).rounded())
    }

    /// Snap once in screen points, then convert back to the active window's units.
    static func style(_ style: UIFont.TextStyle, size: CGFloat, state: ThemeState) -> CGFloat {
        guard on else { return size }
        let factor = CGFloat(Double(state.uiScalePercent) / 100 * ThemeState.macBody)
        guard let points = screenPoints(style, desktopLook: state.desktopLook, factor: factor) else { return whole(size) }
        return points / catalyst
    }

    /// A font made elsewhere in HQFont, on a whole point.
    static func font(_ font: UIFont) -> UIFont {
        guard on else { return font }
        let size = whole(font.pointSize)
        return size == font.pointSize ? font : font.withSize(size)
    }
}
