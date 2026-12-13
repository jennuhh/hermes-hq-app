// Tasks, Tiles, Favorites, Goals and project headers share the grouped row fill with More and Settings.
// The outer shape clips media. Inner wells, quiet goals, sheets and Soft Cards keep their own treatments.

import SwiftUI
import UIKit

@MainActor enum EditorialCard {
    /// Two card radius tiers (plus `.well` for recessed inner blocks) so every surface speaks one geometric language.
    enum Tier: Sendable, Hashable {
        /// Large full-bleed dashboard tiles (`PinTileView`), aligned with `ProjectCard.radius` (22 pt).
        case tile
        /// Standalone & grouped medium cards (Favorites, Tasks Overview, Offers/Suggested, Goals, `PinCardView`, `ProjectPageHeader`).
        case card
        /// Recessed inner blocks inside a card (icon wells, compact metric/note blocks).
        case well

        @MainActor var radius: CGFloat {
            switch self {
            case .tile:
                return Theme.isDesktop ? DesktopRows.radius : HQShape.radius(22, .card)
            case .card:
                return Theme.isDesktop ? DesktopRows.radius : HQShape.radius(16, .card)
            case .well:
                return Theme.isDesktop ? HQShape.desktopRadius(.inline) : HQShape.radius(10, .card)
            }
        }
    }

    // MARK: - Tokens

    nonisolated static let surface = HQPalette.paneCard

    /// A light outline keeps a standalone card legible when its fill matches a plain page.
    /// Keep the stronger outline in the desktop look and with Increase Contrast.
    nonisolated static let edge = UIColor { @Sendable traits in
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        if high || ThemeTable.withSet(generation: traits[ThemeGenerationTrait.self], { $0.state.desktopLook }) {
            return ChatPalette.decisionEdge.resolvedColor(with: traits)
        }
        return HQPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.09 : 0.06)
    }

    /// Recessed inner well fill: steps slightly deeper toward `page` in dark mode (staying in the skin's exact hue)
    /// and uses `fill4` in light mode so nested icon wells and metric trays sit subtly *inside* the card.
    nonisolated static let wellFill = UIColor { @Sendable traits in
        if traits.userInterfaceStyle == .dark {
            let card = rgba(surface.resolvedColor(with: traits))
            let page = rgba(HQPalette.page.resolvedColor(with: traits))
            let ground = page.over(.white)
            let base = card.over(ground)
            // Mix 58 % surface toward 42 % page so the well is always gently recessed in the skin's hue.
            return base.mixOklab(58, ground).uiColor
        }
        return ChatPalette.fill4.resolvedColor(with: traits)
    }

    /// Fine hairline framing a recessed well.
    nonisolated static let wellEdge = UIColor { @Sendable traits in
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let base = ChatPalette.separator.resolvedColor(with: traits)
        if high { return base }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        return UIColor(red: r, green: g, blue: b, alpha: a * (traits.userInterfaceStyle == .dark ? 0.72 : 0.68))
    }

    /// Quiet card fill (completed/paused goals): recessed tone with a soft hairline and no shadow.
    nonisolated static let quietSurface = UIColor { @Sendable traits in
        if traits.userInterfaceStyle == .dark {
            let page = rgba(HQPalette.page.resolvedColor(with: traits)).over(.white)
            let card = rgba(surface.resolvedColor(with: traits)).over(page)
            return card.mixOklab(52, page).uiColor
        }
        return ChatPalette.fill4.resolvedColor(with: traits)
    }

    /// Contrast-checked semantic glyph color against `wellFill` (3.0:1 graphical minimum, 4.5:1 under Increase Contrast)
    /// so yellow/amber/grey icons always read crisply inside a recessed well in both light and dark themes.
    nonisolated static func readableWellGlyph(_ tone: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            let ground = rgba(HQPalette.page.resolvedColor(with: traits)).over(.white)
            let card = rgba(surface.resolvedColor(with: traits)).over(ground)
            let well = rgba(wellFill.resolvedColor(with: traits)).over(card)
            let ink = rgba(HQPalette.label.resolvedColor(with: traits)).over(well)
            let raw = rgba(tone.resolvedColor(with: traits))
            let ratio = high ? 4.5 : 3.1
            return ThemeMath.readable(raw, text: ink, on: well, ratio: ratio).uiColor
        }
    }

    /// Whether a standalone card should hand off to `SoftCardSurface` over an active App Background.
    static var usesSoftBacking: Bool {
        !Theme.isDesktop && BackdropCards.live
    }

    // MARK: - UIKit cell styling (QuickTileCell)

    /// Use the same surface for UIKit Favorites as for SwiftUI cards.
    static func styleCell(_ cell: UICollectionViewCell, radius: CGFloat, inSheet: Bool, dimmed: Bool, softOverBackdrop: Bool = true) {
        let soft = softOverBackdrop && !inSheet && usesSoftBacking

        var background = UIBackgroundConfiguration.clear()
        background.cornerRadius = radius
        if soft {
            let surface = SoftCardSurface()
            surface.radius = radius
            surface.backdrop = .app
            surface.alpha = dimmed ? 0.56 : 1
            background.customView = surface
        } else {
            let fill = inSheet ? HQPalette.sheetCard : Self.surface
            background.backgroundColor = dimmed ? UIColor { @Sendable traits in
                let color = fill.resolvedColor(with: traits)
                return color.withAlphaComponent(color.cgColor.alpha * 0.56)
            } : fill
            let stroke = inSheet ? HQPalette.glassEdge : Self.edge
            background.strokeColor = stroke
            background.strokeWidth = HQShape.pixel(cell.traitCollection.displayScale)
        }
        cell.backgroundConfiguration = background
    }

    nonisolated private static func rgba(_ colour: UIColor) -> RGBA {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
    }
}

// MARK: - SwiftUI Surfaces

/// SoftCard backing anchored to `.app` backdrop at a custom editorial card radius.
private struct EditorialSoftBacking: UIViewRepresentable {
    var radius: CGFloat

    func makeUIView(context: Context) -> SoftCardSurface {
        let view = SoftCardSurface()
        updateUIView(view, context: context)
        return view
    }

    func updateUIView(_ view: SoftCardSurface, context: Context) {
        view.shape = .card
        view.radius = radius
        view.backdrop = .app
    }
}

/// The shared outer card for SwiftUI containers.
struct EditorialCardModifier: ViewModifier {
    var tier: EditorialCard.Tier = .card
    var inSheet: Bool = false
    var softOverBackdrop: Bool = false
    var quiet: Bool = false
    var clipContent: Bool = true

    func body(content: Content) -> some View {
        let _ = Theme.touch()
        let _ = Backdrop.app.revision
        let radius = tier.radius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let soft = softOverBackdrop && !inSheet && EditorialCard.usesSoftBacking
        let framed = Group {
            if clipContent {
                content.clipShape(shape)
            } else {
                content
            }
        }
        framed
            .background {
                if soft {
                    EditorialSoftBacking(radius: radius)
                } else {
                    let fill: UIColor = inSheet ? HQPalette.sheetCard : (quiet ? EditorialCard.quietSurface : EditorialCard.surface)
                    shape.fill(Color(uiColor: fill))
                }
            }
            .overlay {
                if !soft {
                    let rim: UIColor = inSheet ? HQPalette.glassEdge : (quiet ? EditorialCard.wellEdge : EditorialCard.edge)
                    shape.strokeBorder(Color(uiColor: rim), lineWidth: HQShape.hairline).allowsHitTesting(false)
                }
            }
    }
}

/// Recessed inner well modifier for nested blocks inside an Editorial card.
struct EditorialWellModifier: ViewModifier {
    var radius: CGFloat? = nil

    func body(content: Content) -> some View {
        let _ = Theme.touch()
        let r = radius ?? EditorialCard.Tier.well.radius
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        content
            .background { shape.fill(Color(uiColor: EditorialCard.wellFill)) }
            .overlay { shape.strokeBorder(Color(uiColor: EditorialCard.wellEdge), lineWidth: HQShape.hairline).allowsHitTesting(false) }
            .clipShape(shape)
    }
}

/// Recessed square icon container: calm neutral well + fine inner hairline + contrast-checked semantic glyph.
struct EditorialIconWell: View {
    var symbol: String
    var color: UIColor
    var side: CGFloat
    var weight: Font.Weight = .semibold

    var body: some View {
        let _ = Theme.touch()
        let radius = Theme.isDesktop ? HQShape.desktopRadius(.inline) : side * 0.28
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(Color(uiColor: EditorialCard.wellFill))
            .overlay { shape.strokeBorder(Color(uiColor: EditorialCard.wellEdge), lineWidth: HQShape.hairline) }
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: side * 0.48, weight: weight))   // a11y-font-ok: glyph sized to its scaled well
                    .foregroundStyle(Color(uiColor: EditorialCard.readableWellGlyph(color)))
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }
}

extension View {
    /// A grouped card with a single hairline around its content.
    func hqEditorialCard(_ tier: EditorialCard.Tier = .card, inSheet: Bool = false,
                         softOverBackdrop: Bool = false, quiet: Bool = false, clipContent: Bool = true) -> some View {
        modifier(EditorialCardModifier(tier: tier, inSheet: inSheet, softOverBackdrop: softOverBackdrop, quiet: quiet, clipContent: clipContent))
    }

    /// Applies the Editorial Layered recessed inner well (`wellFill` + `wellEdge`).
    func hqEditorialWell(radius: CGFloat? = nil) -> some View {
        modifier(EditorialWellModifier(radius: radius))
    }
}
