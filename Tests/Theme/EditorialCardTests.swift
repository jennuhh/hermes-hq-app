// [editorial-cards] Shared Editorial Layered card system: radius tiers, shadow rules, recessed-well glyph legibility,
// and UIKit cell styling.

import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite struct EditorialCardTests {
    private static func rgba(_ colour: UIColor, traits: UITraitCollection) -> RGBA {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        colour.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
    }

    @Test func radiusTiersAreOrderedAndSharedAcrossPages() {
        #expect(EditorialCard.Tier.tile.radius >= EditorialCard.Tier.card.radius)
        #expect(EditorialCard.Tier.card.radius >= EditorialCard.Tier.well.radius)
        #expect(PinTileView.radius == EditorialCard.Tier.tile.radius)
        #expect(QuickTileCell.radius == EditorialCard.Tier.card.radius)
        #expect(ProjectPageHeader.cardRadius == EditorialCard.Tier.card.radius)
    }

    @Test func contactShadowOnlyAppliesInLightNativeNormalContrast() {
        let lightNative = EditorialCard.shadow(dark: false, desktop: false, increaseContrast: false)
        #expect(lightNative.opacity > 0)
        #expect(lightNative.radius > 0)

        #expect(EditorialCard.shadow(dark: true, desktop: false, increaseContrast: false) == .none)
        #expect(EditorialCard.shadow(dark: false, desktop: true, increaseContrast: false) == .none)
        #expect(EditorialCard.shadow(dark: false, desktop: false, increaseContrast: true) == .none)
        #expect(EditorialCard.shadow(dark: false, desktop: false, increaseContrast: false, inSheet: true) == .none)
        #expect(EditorialCard.shadow(dark: false, desktop: false, increaseContrast: false, soft: true) == .none)
        #expect(EditorialCard.shadow(dark: false, desktop: false, increaseContrast: false, quiet: true) == .none)
    }

    @Test func everyQuickTileGlyphReadsOnRecessedWellInLightAndDark() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for contrast in [UIAccessibilityContrast.normal, .high] {
                let traits = UITraitCollection { t in
                    t.userInterfaceStyle = style
                    t.accessibilityContrast = contrast
                    t[ThemeGenerationTrait.self] = ThemeTable.generation
                }
                let page = Self.rgba(HQPalette.page, traits: traits).over(.white)
                let card = Self.rgba(EditorialCard.surface, traits: traits).over(page)
                let well = Self.rgba(EditorialCard.wellFill, traits: traits).over(card)
                let goal = contrast == .high ? 4.4 : 3.0
                for color in QuickTileColor.allCases {
                    let glyph = Self.rgba(EditorialCard.readableWellGlyph(QuickTileLook.color(color)), traits: traits).over(well)
                    #expect(glyph.contrast(with: well) >= goal,
                            "\(color) in \(style == .dark ? "dark" : "light") contrast=\(contrast.rawValue) measured \(glyph.contrast(with: well))")
                }
            }
        }
    }

    @Test func styleCellAppliesBorderAndShadowRules() {
        let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 160, height: 100))
        EditorialCard.styleCell(cell, radius: EditorialCard.Tier.card.radius, inSheet: false, dimmed: false, softOverBackdrop: false)
        #expect(cell.backgroundConfiguration?.cornerRadius == EditorialCard.Tier.card.radius)
        #expect((cell.backgroundConfiguration?.strokeWidth ?? 0) > 0)
        #expect(cell.backgroundConfiguration?.strokeColor != nil)

        EditorialCard.styleCell(cell, radius: EditorialCard.Tier.card.radius, inSheet: true, dimmed: false, softOverBackdrop: false)
        #expect(cell.layer.shadowOpacity == 0)
    }
}
