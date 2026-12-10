// [portal] The redesigned Mac Hermes Agent desktop app's composer card, as far as the app's text box copies it: the
// spectrum edge along its foot, the card's shadow, and which line it draws at rest. Values are the desktop's own
// (paths under its `app/redesign`); only `ThemeState.isPortalDesktop` states draw them.

import CoreGraphics
import Foundation

nonisolated enum PortalComposer {
    // MARK: The spectrum edge (portal-composer.css:127-158)

    /// The edge's height in the desktop's pixels (`height: 2px`, portal-composer.css:135).
    static let edgeHeight: CGFloat = 2
    /// The gradient, left to right (portal-composer.css:138-143): `--portal-surface-brand` (the brand blue,
    /// tokens/color.css:15, tokens/raw.css:6, :35), `--portal-spectrum-red` (tokens/raw.css:89) and
    /// `--portal-spectrum-yellow` (tokens/raw.css:90).
    static let edgeColours = [RGBA(hex: 0x0000F2), RGBA(hex: 0xAA1515), RGBA(hex: 0xDDD61C)]
    /// Where each colour sits: the first and last stops carry no position, the red is at 84.135 %
    /// (portal-composer.css:141).
    static let edgeStops: [Double] = [0, 0.84135, 1]
    /// The edge at rest (`opacity: 0.4`, portal-composer.css:137).
    static let edgeRest: Double = 0.4
    /// While the composer holds focus (`:focus-within`, portal-composer.css:152-154).
    static let edgeFocused: Double = 0.8
    /// The change of opacity: `--portal-motion-fast` on `--portal-ease` (portal-composer.css:146-150;
    /// tokens/motion.css:6, :32), and none under Reduce Motion (the rule sits inside `prefers-reduced-motion:
    /// no-preference`).
    static let edgeFade: TimeInterval = 0.12
    static let edgeEase: (x1: Double, y1: Double, x2: Double, y2: Double) = (0.2, 0.8, 0.2, 1)

    /// Whether the edge is drawn at all: only as Portal. Every other Hermes Look skin, the OpenClaw side and the Native
    /// Look have no edge.
    static func showsEdge(_ state: ThemeState) -> Bool { state.isPortalDesktop }

    /// The edge's opacity for the composer's state. The pointer over the composer is not one of the desktop's states
    /// (it has no `:hover` rule for the edge), so it is not a parameter here. The desktop's third state, 1 while a file
    /// is dragged over the composer (`[data-drag-active]`, portal-composer.css:156-158), has no counterpart: the app's
    /// text box has no drop-over state.
    static func edgeOpacity(focused: Bool) -> Double { focused ? edgeFocused : edgeRest }

    /// The edge's frame in a box of `box` with a line `border` wide all round: the foot of the box's padding box,
    /// inside the line (`position: absolute; inset: auto 0 0`, portal-composer.css:131-135), `height` tall. Never
    /// taller or wider than the room inside the line.
    static func edgeFrame(box: CGSize, border: CGFloat, height: CGFloat) -> CGRect {
        let width = max(0, box.width - 2 * border)
        let tall = min(height, max(0, box.height - 2 * border))
        return CGRect(x: border, y: box.height - border - tall, width: width, height: tall)
    }

    // MARK: The card's shadow (portal-composer.css:823, :828)

    /// The card's drop shadow as a layer's: `0 1px 2px` of `--portal-raw-shadow-4` (black at 4 %, tokens/raw.css:98)
    /// in light, where a layer's `shadowRadius` is half the CSS blur; none in dark (`box-shadow: none`).
    static func shadow(dark: Bool) -> (opacity: Float, radius: CGFloat, offset: CGSize) {
        dark ? (0, 0, .zero) : (0.04, 1, CGSize(width: 0, height: 1))
    }
}

nonisolated extension ThemeTokens {
    /// The message bar's outline at rest: the look's own where it names one (`composerRest`, Portal's card border),
    /// `strokeSecondary` everywhere else, as ever.
    var composerRestLine: RGBA { composerRest ?? strokeSecondary }
}
