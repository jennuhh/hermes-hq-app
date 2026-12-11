// [portal] The redesigned Hermes Agent desktop app's grain: Figma's NOISE layer over its panels and, in light, over
// its stage. The three tiles are the desktop's own files, bundled byte for byte (`apps/desktop/src/assets/
// portal-noise-dark.png`, `-light.png`, `-light-stage.png`), each 256 px and laid 128 px a tile
// (app/redesign/portal-artwork.css:40-46). Only Portal draws it: the desktop drops it for every other skin
// (portal-artwork.css:92-96). It has no rule for Reduce Transparency or more contrast, so neither changes it here.

import UIKit

@MainActor enum PortalGrain {
    nonisolated enum Surface: Sendable {
        /// A conversation's or a page's ground (`--artwork-stage-noise`, portal-artwork.css:353; portal-shell.css:27).
        case stage
        /// A side panel: the sessions list, a page's nav, the file and review panes (`--artwork-panel-noise`,
        /// portal-artwork.css:346, :360, :367).
        case panel
    }

    /// A tile's side in points (`0 0 / 128px repeat`, portal-artwork.css:40): the files hold two pixels a point.
    nonisolated static let tile: CGFloat = 128

    /// The bundled tile for a surface, nil where the desktop lays none: the stage in dark
    /// (`linear-gradient(transparent)`, portal-artwork.css:41).
    nonisolated static func asset(_ surface: Surface, dark: Bool) -> String? {
        switch (surface, dark) {
        case (.panel, true): "portal-noise-dark"
        case (.panel, false): "portal-noise-light"
        case (.stage, false): "portal-noise-light-stage"
        case (.stage, true): nil
        }
    }

    /// The tile a state draws: Portal's alone (Nous or Hermes Portal in the Hermes Look on the Hermes side).
    nonisolated static func asset(_ surface: Surface, dark: Bool, state: ThemeState) -> String? {
        state.isPortalDesktop ? asset(surface, dark: dark) : nil
    }

    private static var patterns: [String: UIColor] = [:]

    /// The tile as a pattern colour: Core Animation repeats it, so a surface of any size costs one small bitmap and
    /// nothing per frame. Made once a tile.
    static func pattern(_ name: String) -> UIColor? {
        if let made = patterns[name] { return made }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"), let data = try? Data(contentsOf: url),
              let image = UIImage(data: data, scale: 2) else { return nil }
        let colour = UIColor(patternImage: image)
        patterns[name] = colour
        return colour
    }
}

/// The grain over one surface: a clear view under the surface's content, hidden in every state but Portal. It follows
/// the theme and light or dark by itself.
final class PortalGrainView: UIView {
    private let surface: PortalGrain.Surface

    init(_ surface: PortalGrain.Surface) {
        self.surface = surface
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isOpaque = false
        isAccessibilityElement = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: PortalGrainView, _) in view.refresh() }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Puts the grain at the back of `host`, over its own background colour.
    @discardableResult static func install(_ surface: PortalGrain.Surface, in host: UIView, above sibling: UIView? = nil) -> PortalGrainView {
        let grain = PortalGrainView(surface)
        grain.frame = host.bounds
        if let sibling { host.insertSubview(grain, aboveSubview: sibling) } else { host.insertSubview(grain, at: 0) }
        return grain
    }

    private func refresh() {
        let state = ThemeTable.set(generation: traitCollection[ThemeGenerationTrait.self]).state
        let name = PortalGrain.asset(surface, dark: traitCollection.userInterfaceStyle == .dark, state: state)
        backgroundColor = name.flatMap(PortalGrain.pattern)
        isHidden = backgroundColor == nil
    }
}
