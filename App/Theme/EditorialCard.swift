// [editorial-cards] One shared matte, recessed-well card system across Tiles, Favorites, Tasks, Goals, and Project
// headers: matte lifted elevation (`ChatPalette.decisionCard`), crisp hairline rim (`ChatPalette.decisionEdge`),
// whisper-subtle top highlight in dark mode, tight contact shadow in light mode (off in Dark, Desktop Look, and
// Increase Contrast), recessed inner wells (`wellFill` / `wellEdge`), and automatic handoff to `SoftCardSurface`
// when App Background + Soft Cards are active.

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

    /// Matte elevated card surface (`ChatPalette.decisionCard`: crisp lifted white in light mode, stepped dark card in
    /// dark mode, staying in the active skin's hue).
    nonisolated static let surface: UIColor = ChatPalette.decisionCard

    /// Crisp translucent hairline framing the card in every look, mode, and skin.
    nonisolated static let edge: UIColor = ChatPalette.decisionEdge

    /// Whisper-subtle top-edge highlight in dark Native mode so matte cards read as machined rather than flat slabs.
    nonisolated static let topHighlight = UIColor { @Sendable traits in
        let desktop = ThemeTable.withSet(generation: traits[ThemeGenerationTrait.self]) { $0.state.desktopLook }
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        guard !desktop, !high, traits.userInterfaceStyle == .dark else { return .clear }
        return UIColor(white: 1, alpha: 0.065)
    }

    /// Recessed inner well fill: steps slightly deeper toward `page` in dark mode (staying in the skin's exact hue)
    /// and uses `fill4` in light mode so nested icon wells and metric trays sit subtly *inside* the card.
    nonisolated static let wellFill = UIColor { @Sendable traits in
        if traits.userInterfaceStyle == .dark {
            let card = rgba(ChatPalette.decisionCard.resolvedColor(with: traits))
            let page = rgba(HQPalette.page.resolvedColor(with: traits))
            let ground = page.over(.white)
            let surface = card.over(ground)
            // Mix 58 % surface toward 42 % page so the well is always gently recessed in the skin's hue.
            return surface.mixOklab(58, ground).uiColor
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
            let card = rgba(ChatPalette.decisionCard.resolvedColor(with: traits)).over(page)
            return card.mixOklab(52, page).uiColor
        }
        return ChatPalette.fill4.resolvedColor(with: traits)
    }

    // MARK: - Shadow rules (light Native mode only)

    struct ShadowSpec: Equatable, Sendable {
        let opacity: Double
        let radius: CGFloat
        let y: CGFloat
        static let none = ShadowSpec(opacity: 0, radius: 0, y: 0)
    }

    /// Tight contact shadow in light Native mode; flat in Dark, Desktop Look, Increase Contrast, sheets, and over Soft Cards.
    static func shadow(dark: Bool, desktop: Bool, increaseContrast: Bool, inSheet: Bool = false, soft: Bool = false, quiet: Bool = false) -> ShadowSpec {
        guard !dark, !desktop, !increaseContrast, !inSheet, !soft, !quiet else { return .none }
        return ShadowSpec(opacity: 0.045, radius: 4, y: 1.5)
    }

    /// Contrast-checked semantic glyph color against `wellFill` (3.0:1 graphical minimum, 4.5:1 under Increase Contrast)
    /// so yellow/amber/grey icons always read crisply inside a recessed well in both light and dark themes.
    nonisolated static func readableWellGlyph(_ tone: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            let ground = rgba(HQPalette.page.resolvedColor(with: traits)).over(.white)
            let card = rgba(ChatPalette.decisionCard.resolvedColor(with: traits)).over(ground)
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

    /// Applies the Editorial Layered surface (or SoftCard / glass-sheet surface) to a `UICollectionViewCell`.
    static func styleCell(_ cell: UICollectionViewCell, radius: CGFloat, inSheet: Bool, dimmed: Bool, softOverBackdrop: Bool = true) {
        let traits = cell.traitCollection
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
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
            background.backgroundColor = dimmed ? fill.withAlphaComponent(0.56) : fill
            let stroke = inSheet ? HQPalette.glassEdge : Self.edge
            background.strokeColor = stroke
            background.strokeWidth = HQShape.pixel(traits.displayScale)
        }
        cell.backgroundConfiguration = background

        let spec = shadow(dark: traits.userInterfaceStyle == .dark, desktop: Theme.isDesktop,
                          increaseContrast: high, inSheet: inSheet, soft: soft)
        if spec.opacity > 0 && !dimmed {
            cell.layer.shadowColor = UIColor.black.cgColor
            cell.layer.shadowOpacity = Float(spec.opacity)
            cell.layer.shadowRadius = spec.radius
            cell.layer.shadowOffset = CGSize(width: 0, height: spec.y)
            if cell.bounds.width > 0 && cell.bounds.height > 0 {
                cell.layer.shadowPath = UIBezierPath(roundedRect: cell.bounds, cornerRadius: radius).cgPath
            }
        } else {
            cell.layer.shadowOpacity = 0
            cell.layer.shadowPath = nil
        }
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

/// Editorial Layered card surface modifier for SwiftUI containers.
struct EditorialCardModifier: ViewModifier {
    var tier: EditorialCard.Tier = .card
    var inSheet: Bool = false
    var softOverBackdrop: Bool = false
    var quiet: Bool = false
    var clipContent: Bool = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let _ = Theme.touch()
        let _ = Backdrop.app.revision
        let radius = tier.radius
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let soft = softOverBackdrop && !inSheet && EditorialCard.usesSoftBacking
        let spec = EditorialCard.shadow(dark: scheme == .dark, desktop: Theme.isDesktop,
                                        increaseContrast: contrast == .increased || HQAccessibility.overrides.contrast,
                                        inSheet: inSheet, soft: soft, quiet: quiet)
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
                    shape.strokeBorder(Color(uiColor: rim), lineWidth: HQShape.hairline)
                }
            }
            .overlay {
                if !soft, !inSheet, !quiet, scheme == .dark, !Theme.isDesktop {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color(uiColor: EditorialCard.topHighlight), .clear],
                                startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.35)
                            ),
                            lineWidth: HQShape.hairline
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: spec.opacity > 0 ? Color.black.opacity(spec.opacity) : .clear,
                    radius: spec.radius, x: 0, y: spec.y)
    }
}

/// Outer hairline + dark top highlight + light contact shadow for full-bleed tiles (`PinTileView`) that paint their
/// own interior (HTML snapshots, photos, live webviews).
struct EditorialTileFrameModifier: ViewModifier {
    var radius: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let _ = Theme.touch()
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let spec = EditorialCard.shadow(dark: scheme == .dark, desktop: Theme.isDesktop,
                                        increaseContrast: contrast == .increased || HQAccessibility.overrides.contrast)
        content
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color(uiColor: EditorialCard.edge), lineWidth: HQShape.hairline)
                    .allowsHitTesting(false)
            }
            .overlay {
                if scheme == .dark, !Theme.isDesktop {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color(uiColor: EditorialCard.topHighlight), .clear],
                                startPoint: .top,
                                endPoint: UnitPoint(x: 0.5, y: 0.30)
                            ),
                            lineWidth: HQShape.hairline
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(color: spec.opacity > 0 ? Color.black.opacity(spec.opacity) : .clear,
                    radius: spec.radius, x: 0, y: spec.y)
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
    /// Applies the shared Editorial Layered card shell (matte fill, hairline rim, dark top highlight, light contact shadow).
    func hqEditorialCard(_ tier: EditorialCard.Tier = .card, inSheet: Bool = false,
                         softOverBackdrop: Bool = false, quiet: Bool = false, clipContent: Bool = true) -> some View {
        modifier(EditorialCardModifier(tier: tier, inSheet: inSheet, softOverBackdrop: softOverBackdrop, quiet: quiet, clipContent: clipContent))
    }

    /// Applies the Editorial Layered outer frame (clip, hairline rim, light contact shadow) around a full-bleed tile.
    func hqEditorialTileFrame(radius: CGFloat = EditorialCard.Tier.tile.radius) -> some View {
        modifier(EditorialTileFrameModifier(radius: radius))
    }

    /// Applies the Editorial Layered recessed inner well (`wellFill` + `wellEdge`).
    func hqEditorialWell(radius: CGFloat? = nil) -> some View {
        modifier(EditorialWellModifier(radius: radius))
    }
}
