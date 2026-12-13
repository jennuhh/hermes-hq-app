// The resting fill follows grouped rows on every skin. Sheet and state treatments remain independent.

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

    @Test func standaloneCardsMatchGroupedRowsAcrossLooks() {
        for skin in SkinCatalog.all {
            for desktop in [false, true] {
                let state = ThemeState(skinID: skin.id, desktopLook: desktop)
                ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
                    for style in [UIUserInterfaceStyle.light, .dark] {
                        for contrast in [UIAccessibilityContrast.normal, .high] {
                            let traits = UITraitCollection { t in
                                t.userInterfaceStyle = style
                                t.accessibilityContrast = contrast
                            }
                            let expected = Self.rgba(HQPalette.card, traits: traits)
                            #expect(Self.rgba(EditorialCard.surface, traits: traits) == expected,
                                    "\(skin.id) desktop=\(desktop) style=\(style.rawValue) contrast=\(contrast.rawValue)")
                        }
                    }
                }
            }
        }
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

    @Test func favoritesUseThePageOrSheetFillWithoutShadows() throws {
        let cell = UICollectionViewCell(frame: CGRect(x: 0, y: 0, width: 160, height: 100))
        for sheet in [false, true] {
            EditorialCard.styleCell(cell, radius: QuickTileCell.radius, inSheet: sheet, dimmed: false, softOverBackdrop: false)
            let config = try #require(cell.backgroundConfiguration)
            #expect(config.cornerRadius == QuickTileCell.radius)
            #expect(config.backgroundColor === (sheet ? HQPalette.sheetCard : HQPalette.paneCard))
            #expect(config.strokeColor === (sheet ? HQPalette.glassEdge : EditorialCard.edge))
            #expect(cell.layer.shadowOpacity == 0)
        }
    }

    @Test func dimmingReducesTheExistingOpacityEvenOnGlass() throws {
        let cell = UICollectionViewCell()
        EditorialCard.styleCell(cell, radius: QuickTileCell.radius, inSheet: true, dimmed: true)
        let dimmed = try #require(cell.backgroundConfiguration?.backgroundColor)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection { t in
                t.userInterfaceStyle = style
                t[GlassSheetTrait.self] = true
            }
            let base = HQPalette.sheetCard.resolvedColor(with: traits).cgColor.alpha
            let alpha = dimmed.resolvedColor(with: traits).cgColor.alpha
            #expect(base < 1 && abs(alpha - base * 0.56) < 0.001)
        }
    }
}
