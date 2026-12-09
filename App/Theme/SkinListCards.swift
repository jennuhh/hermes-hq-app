// skin-list-cards: a grouped list's rows take the skin's card (owner 2026-11-02, Rosé Pine's More page: "This grey
// against the purple looks awful"). `HQPalette.card` was in the skin's hue, but a list row left to iOS (no background
// colour of its own: the More page, Settings, every SwiftUI Form) drew iOS's raised card, #1C1C1E on Rosé Pine's
// #191724. Rather than give each of the ~120 lists its own row background, a row's background is looked at as it is
// updated for its state (`updateConfiguration(using:)`, exchanged on UICollectionViewListCell and UITableViewCell,
// public API only): one that would draw iOS's grouped card is given
// `HQPalette.card`, and `HQPalette.cellPressed` while pressed. Only with a skin that paints its own grouped page and
// the Desktop Look off (which clears its rows itself, DesktopLists.swift); the standard look and the iOS System skin
// keep iOS's own rows. A row with its own colour, picture or blur (a glass sheet's frosted card, a clear row) is left.

import ObjectiveC
import UIKit

@MainActor enum SkinListCards {
    private static var installed = false
    fileprivate static let ownKey = malloc(1)!

    static func install() {
        guard !installed else { return }
        installed = true
        exchange(UICollectionViewListCell.self, #selector(UICollectionViewListCell.updateConfiguration(using:)),
                 #selector(UICollectionViewListCell.hqSkinUpdateConfiguration(using:)))
        exchange(UITableViewCell.self, #selector(UITableViewCell.updateConfiguration(using:)),
                 #selector(UITableViewCell.hqSkinTableUpdateConfiguration(using:)))
        // A row's `configurationUpdateHandler` runs after `updateConfiguration(using:)` and may put iOS's card back
        // (the Mac's rows: `MacSelection.groupedRow`); the row's layout comes after both.
        exchange(UICollectionViewListCell.self, #selector(UIView.layoutSubviews), #selector(UICollectionViewListCell.hqSkinLayoutSubviews))
        exchange(UICollectionViewListCell.self, #selector(UICollectionReusableView.prepareForReuse),
                 #selector(UICollectionViewListCell.hqSkinPrepareForReuse))
        exchange(UITableViewCell.self, #selector(UIView.layoutSubviews), #selector(UITableViewCell.hqSkinTableLayoutSubviews))
        exchange(UISegmentedControl.self, #selector(UIView.didMoveToWindow), #selector(UISegmentedControl.hqSkinDidMoveToWindow))
    }

    /// Added on the class itself first, so a superclass's method is never swapped for every subclass.
    private static func exchange(_ type: AnyClass, _ selector: Selector, _ hook: Selector) {
        guard let original = class_getInstanceMethod(type, selector), let replacement = class_getInstanceMethod(type, hook) else { return }
        if class_addMethod(type, selector, method_getImplementation(replacement), method_getTypeEncoding(replacement)) {
            class_replaceMethod(type, hook, method_getImplementation(original), method_getTypeEncoding(original))
        } else if let own = class_getInstanceMethod(type, selector) {
            method_exchangeImplementations(own, replacement)
        }
    }

    /// The skin is painting its own grouped page and the Desktop Look is off, for this view's theme generation.
    static func skinned(_ traits: UITraitCollection) -> Bool {
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        // [mac-audit] #8: the Mac in dark too, whose page is the look's own there (`ThemedColor.macDarkGrouped`).
        return ThemedColor.paintsGroupedPage(traits) && !set.state.desktopLook
    }

    /// The background this row should have, or nil to leave the one given.
    static func adjusted(_ config: UIBackgroundConfiguration?, cell: UIView, pressed: Bool) -> UIBackgroundConfiguration? {
        guard var config else { return nil }
        // Ours only on a row this took over (its own colour is kept under `ownKey`). A row that picks
        // `HQPalette.cellPressed` itself (the Bots rows, group rows: their own `configurationUpdateHandler`) is not:
        // taken for ours, the way back below gave it its own colour of nil, which a cell draws as the tint, so a held bot
        // lifted as a solid blue row before its menu's card (owner 2026-11-04, "weird glitch when you hold down on a bot").
        let taken = objc_getAssociatedObject(cell, ownKey) != nil
        let ours = taken && (config.backgroundColor === HQPalette.card || config.backgroundColor === rowCard || config.backgroundColor === HQPalette.cellPressed
                             || config.backgroundColor === SoftCard.rowClear || config.backgroundColor === SoftCard.rowPressed)
        let traits = cell.traitCollection
        // [soft-cards] A row of a list that stands on soft cards (Theme › App Background › Soft Cards) draws no card of
        // its own, in any skin: the section's one soft card is behind it.
        let soft = BackdropPlates.softRows(for: cell)
        guard soft || skinned(traits) else {
            // The skin went back to iOS's own look: give the row back its own iOS colour. Not nil: to a SwiftUI row nil
            // means the tint, so after Rosé Pine › Nous the Theme page's rows turned solid blue (owner 2026-11-02, 662).
            guard ours else { return nil }
            config.backgroundColor = objc_getAssociatedObject(cell, ownKey) as? UIColor
            objc_setAssociatedObject(cell, ownKey, nil, .OBJC_ASSOCIATION_RETAIN)
            return config
        }
        guard config.customView == nil, config.visualEffect == nil, config.backgroundColorTransformer == nil else { return nil }
        if !ours {
            guard isSystemCard(config, cell: cell) else { return nil }
            // The row's own card colour is kept to give back (NSNull: it had none of its own).
            if let own = config.backgroundColor, isSystem(own), cardNames.contains(where: own.description.contains) {
                objc_setAssociatedObject(cell, ownKey, own, .OBJC_ASSOCIATION_RETAIN)
            } else if objc_getAssociatedObject(cell, ownKey) == nil {
                objc_setAssociatedObject(cell, ownKey, NSNull(), .OBJC_ASSOCIATION_RETAIN)
            }
        }
        let wanted = soft ? (pressed ? SoftCard.rowPressed : SoftCard.rowClear) : (pressed ? HQPalette.cellPressed : rowCard)
        guard config.backgroundColor !== wanted else { return nil }
        config.backgroundColor = wanted
        return config
    }

    /// The card a taken row draws: the skin's. [mac-inside-glass] In dark on the Mac's half-clear glass card (Settings,
    /// owner 2026-12-01) the look's own dark card sat within a step of the see-through page, so it is a faint lit
    /// sheet over the glass there, as a reply's frosted card is in a chat.
    fileprivate static let rowCard = UIColor { @Sendable traits in
        #if targetEnvironment(macCatalyst)
        if traits.userInterfaceStyle == .dark, traits[MacGlassCanvasTrait.self], MacGlassShell.clearCanvas(traits) {
            return UIColor(white: 1, alpha: 0.08)
        }
        #endif
        return HQPalette.card.resolvedColor(with: traits)
    }

    private static let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
    private static let darkSystemCardColor = UIColor.secondarySystemGroupedBackground.resolvedColor(with: darkTraits)
    /// Cache of `ObjectIdentifier(color)` -> whether it is a system grouped card color, avoiding `NSStringFromClass`
    /// and `color.description` string allocations on every single `layoutSubviews()`.
    private static var systemColorCache: [ObjectIdentifier: Bool] = [:]
    private static var systemCardColorCache: [ObjectIdentifier: Bool] = [:]

    /// The row would draw iOS's grouped card: in dark at the row's own level its colour is iOS's raised grouped one
    /// (UIKit names it `tableCellGroupedBackgroundColor`, not `secondarySystemGroupedBackground`), where the grouped card
    /// (#1C1C1E, raised #2C2C2E) and a plain list's row (#000000, raised #1C1C1E) differ; in light both are white. A row
    /// already seen drawing it keeps being ours while iOS swaps in its own press grey (or no colour).
    private static func isSystemCard(_ config: UIBackgroundConfiguration, cell: UIView) -> Bool {
        if objc_getAssociatedObject(cell, ownKey) != nil, config.backgroundColor.map(isSystem) ?? true { return true }
        // [mac] Catalyst's grouped card is its own grey (#323232), so it is known by name there.
        if let color = config.backgroundColor {
            let oid = ObjectIdentifier(color)
            if let hit = systemCardColorCache[oid] {
                if hit { return true }
            } else {
                let isCard = isSystem(color) && cardNames.contains(where: color.description.contains)
                if systemCardColorCache.count > 128 { systemCardColorCache.removeAll(keepingCapacity: true) }
                systemCardColorCache[oid] = isCard
                if isCard { return true }
            }
            if color === UIColor.clear { return false }
        }
        let traits = cell.traitCollection.userInterfaceStyle == .dark ? cell.traitCollection : darkTraits
        let drawn = config.resolvedBackgroundColor(for: cell.tintColor).resolvedColor(with: traits)
        return drawn == darkSystemCardColor
    }

    private static let cardNames = ["name = tableCellGroupedBackgroundColor", "name = secondarySystemGroupedBackgroundColor"]

    /// One of iOS's own named colours (the card, its press grey), not one the app chose.
    private static func isSystem(_ color: UIColor) -> Bool {
        let oid = ObjectIdentifier(color)
        if let hit = systemColorCache[oid] { return hit }
        let yes = NSStringFromClass(type(of: color)).contains("DynamicSystemColor")
        if systemColorCache.count > 128 { systemColorCache.removeAll(keepingCapacity: true) }
        systemColorCache[oid] = yes
        return yes
    }

    private static var mainBundleClassCache: [ObjectIdentifier: Bool] = [:]

    private static func isMainBundleClass(_ type: AnyClass) -> Bool {
        let oid = ObjectIdentifier(type)
        if let hit = mainBundleClassCache[oid] { return hit }
        let yes = Bundle(for: type) == .main
        if mainBundleClassCache.count > 256 { mainBundleClassCache.removeAll(keepingCapacity: true) }
        mainBundleClassCache[oid] = yes
        return yes
    }

    /// Whether `cell` draws no grouped card behind its content (SwiftUI `.listRowBackground(Color.clear)` or
    /// `.hqDesktopBareRow()`). Excludes normal grouped cards, Soft Cards rows (`ownKey`), painted custom backgrounds
    /// (glass sheets' `hqSheetRows`, tinted rows), and UIKit app cells that pair clear rows with section decorations
    /// (`SoftCardListCell`, `Bundle == .main`).
    static func isBareRow(_ cell: UICollectionViewListCell) -> Bool {
        if cell.hqBareRow { return true }
        guard let background = cell.backgroundConfiguration else { return false }
        guard background.visualEffect == nil else { return false }
        guard objc_getAssociatedObject(cell, ownKey) == nil else { return false }
        if let custom = background.customView {
            // Wait until SwiftUI's custom background view has laid out so a painted card isn't misread before draw.
            guard custom.bounds.width > 0.5, custom.bounds.height > 0.5 else { return false }
            if let fill = background.backgroundColor, fill.resolvedColor(with: cell.traitCollection).cgColor.alpha > 0.01 { return false }
            return !viewDraws(custom)
        }
        guard !isMainBundleClass(type(of: cell)), !cell.hqDesktopCleared, !BackdropPlates.softRows(for: cell) else { return false }
        guard let fill = background.backgroundColor else { return false }
        return fill.resolvedColor(with: cell.traitCollection).cgColor.alpha <= 0.01
    }

    /// Whether a `UITableViewCell` draws no grouped card (`.backgroundConfiguration = .clear()`, e.g. empty/state rows).
    static func isBareTableRow(_ cell: UITableViewCell) -> Bool {
        guard let background = cell.backgroundConfiguration else { return false }
        guard background.visualEffect == nil, objc_getAssociatedObject(cell, ownKey) == nil else { return false }
        if let custom = background.customView {
            guard custom.bounds.width > 0.5, custom.bounds.height > 0.5 else { return false }
            if let fill = background.backgroundColor, fill.resolvedColor(with: cell.traitCollection).cgColor.alpha > 0.01 { return false }
            return !viewDraws(custom)
        }
        guard !BackdropPlates.softRows(for: cell), let fill = background.backgroundColor else { return false }
        return fill.resolvedColor(with: cell.traitCollection).cgColor.alpha <= 0.01
    }

    /// Whether a custom background view or its layer subtree paints anything (mirrors `GlassCardOutliner.draws`, plus
    /// `UIVisualEffectView` so blur/glass row backgrounds are always treated as cards).
    static func viewDraws(_ view: UIView, depth: Int = 0) -> Bool {
        if view.isHidden || view.alpha < 0.01 { return false }
        if view is UIVisualEffectView { return true }
        if layerDraws(view.layer) { return true }
        guard depth < 6 else { return true }
        return view.subviews.contains { viewDraws($0, depth: depth + 1) }
    }

    private static func layerDraws(_ layer: CALayer, depth: Int = 0) -> Bool {
        if layer.isHidden || layer.opacity < 0.01 { return false }
        if let fill = layer.backgroundColor, fill.alpha > 0.01 { return true }
        if layer.borderWidth > 0 || layer.contents != nil { return true }
        if let shape = layer as? CAShapeLayer, shape.path != nil { return true }
        guard depth < 6 else { return true }
        return layer.sublayers?.contains { layerDraws($0, depth: depth + 1) } ?? false
    }
}

/// Bare rows in `.insetGrouped` lists (`listRowBackground(Color.clear)`, e.g. Theme's `SkinGrid`, Job Detail's title
/// and action tiles, Kanban task headers, Group sheets' intros, Marketplace's carousel and controls) receive UIKit's
/// ~26 pt cell `cornerConfiguration` clip with `clipsToBounds = true`, slicing off glyphs and outer card corners near
/// the row edges. UIKit's `UICollectionViewListCell.layoutSubviews()` re-applies `cornerConfiguration` on every layout
/// pass, whereas `clipsToBounds = false` stops the corner mask without invalidating layout or fighting UIKit. Restored
/// on reuse or whenever the row switches back to a painted card.
@MainActor enum BareRowCorners {
    private static let unclippedKey = malloc(1)!
    private static let verifyPendingKey = malloc(1)!
    private static let cacheKey = malloc(1)!

    private final class CacheEntry {
        let customID: ObjectIdentifier?
        let customSize: CGSize
        let customBgID: ObjectIdentifier?
        let customSublayers: Int
        let customSubviews: Int
        let fillID: ObjectIdentifier?
        let hasEffect: Bool
        let bareFlag: Bool
        let desktop: Bool
        let themeGen: Int
        let result: Bool
        init(customID: ObjectIdentifier?, customSize: CGSize, customBgID: ObjectIdentifier?, customSublayers: Int, customSubviews: Int,
             fillID: ObjectIdentifier?, hasEffect: Bool, bareFlag: Bool, desktop: Bool, themeGen: Int, result: Bool) {
            self.customID = customID; self.customSize = customSize; self.customBgID = customBgID
            self.customSublayers = customSublayers; self.customSubviews = customSubviews
            self.fillID = fillID; self.hasEffect = hasEffect; self.bareFlag = bareFlag
            self.desktop = desktop; self.themeGen = themeGen; self.result = result
        }
    }

    static func apply(_ cell: UICollectionViewListCell, forceRecheck: Bool = false) {
        let desktop = Theme.isDesktop
        let bare: Bool
        if desktop {
            bare = cell.hqBareRow
        } else if cell.hqBareRow {
            bare = true
        } else {
            let bg = cell.backgroundConfiguration
            let custom = bg?.customView
            let customID = custom.map(ObjectIdentifier.init)
            let customSize = custom?.bounds.size ?? .zero
            let customBgID = custom?.backgroundColor.map(ObjectIdentifier.init)
            let customSublayers = custom?.layer.sublayers?.count ?? 0
            let customSubviews = custom?.subviews.count ?? 0
            let fillID = bg?.backgroundColor.map(ObjectIdentifier.init)
            let hasEffect = bg?.visualEffect != nil
            let gen = ThemeTable.generation
            if !forceRecheck,
               let cached = objc_getAssociatedObject(cell, cacheKey) as? CacheEntry,
               cached.customID == customID, cached.customSize == customSize,
               cached.customBgID == customBgID, cached.customSublayers == customSublayers, cached.customSubviews == customSubviews,
               cached.fillID == fillID, cached.hasEffect == hasEffect,
               cached.bareFlag == cell.hqBareRow, cached.desktop == desktop, cached.themeGen == gen {
                bare = cached.result
            } else {
                let computed = SkinListCards.isBareRow(cell)
                // Only cache once customView (if present) has non-zero bounds so pre-layout checks still re-run.
                if custom == nil || (customSize.width > 0.5 && customSize.height > 0.5) {
                    let entry = CacheEntry(customID: customID, customSize: customSize, customBgID: customBgID,
                                           customSublayers: customSublayers, customSubviews: customSubviews,
                                           fillID: fillID, hasEffect: hasEffect, bareFlag: cell.hqBareRow, desktop: desktop,
                                           themeGen: gen, result: computed)
                    objc_setAssociatedObject(cell, cacheKey, entry, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                }
                bare = computed
            }
        }
        if bare {
            if cell.clipsToBounds {
                objc_setAssociatedObject(cell, unclippedKey, true, .OBJC_ASSOCIATION_RETAIN)
                cell.clipsToBounds = false
            }
            // If bareness came from an unpainted SwiftUI `customView`, re-verify after the current run-loop turn in
            // case SwiftUI commits its background layer (e.g. `.hqSheetRows()`) right after layoutSubviews.
            if !desktop, !forceRecheck, !cell.hqBareRow, cell.backgroundConfiguration?.customView != nil {
                verifyLater(cell)
            }
        } else if isUnclipped(cell) {
            objc_setAssociatedObject(cell, unclippedKey, nil, .OBJC_ASSOCIATION_RETAIN)
            if !cell.clipsToBounds { cell.clipsToBounds = true }
        }
    }

    static func resetOnReuse(_ cell: UICollectionViewListCell) {
        cell.hqBareRow = false
        objc_setAssociatedObject(cell, verifyPendingKey, nil, .OBJC_ASSOCIATION_RETAIN)
        objc_setAssociatedObject(cell, cacheKey, nil, .OBJC_ASSOCIATION_RETAIN)
        if isUnclipped(cell) {
            objc_setAssociatedObject(cell, unclippedKey, nil, .OBJC_ASSOCIATION_RETAIN)
            if !cell.clipsToBounds { cell.clipsToBounds = true }
        }
    }

    private static func verifyLater(_ cell: UICollectionViewListCell) {
        guard (objc_getAssociatedObject(cell, verifyPendingKey) as? Bool) != true else { return }
        objc_setAssociatedObject(cell, verifyPendingKey, true, .OBJC_ASSOCIATION_RETAIN)
        DispatchQueue.main.async { [weak cell] in
            MainActor.assumeIsolated {
                guard let cell else { return }
                objc_setAssociatedObject(cell, verifyPendingKey, nil, .OBJC_ASSOCIATION_RETAIN)
                apply(cell, forceRecheck: true)
            }
        }
    }

    private static func isUnclipped(_ cell: UIView) -> Bool {
        (objc_getAssociatedObject(cell, unclippedKey) as? Bool) ?? false
    }
}

extension UISegmentedControl {
    @objc dynamic func hqSkinDidMoveToWindow() {
        hqSkinDidMoveToWindow()
        if window != nil { HQSegmentStyle.skin(self) }
    }
}

private extension UICellConfigurationState {
    var hqPressed: Bool { isHighlighted || isSelected }
}

extension UICollectionViewListCell {
    @objc dynamic func hqSkinUpdateConfiguration(using state: UICellConfigurationState) {
        hqSkinUpdateConfiguration(using: state)
        if let bg = backgroundConfiguration, let fixed = SkinListCards.adjusted(bg, cell: self, pressed: state.hqPressed) {
            backgroundConfiguration = fixed
        }
        BareRowCorners.apply(self)
    }

    @objc dynamic func hqSkinLayoutSubviews() {
        hqSkinLayoutSubviews()
        if let bg = backgroundConfiguration, let fixed = SkinListCards.adjusted(bg, cell: self, pressed: configurationState.hqPressed) {
            backgroundConfiguration = fixed
        }
        BareRowCorners.apply(self)
    }

    @objc dynamic func hqSkinPrepareForReuse() {
        BareRowCorners.resetOnReuse(self)
        hqSkinPrepareForReuse()
    }
}

extension UITableViewCell {
    @objc dynamic func hqSkinTableUpdateConfiguration(using state: UICellConfigurationState) {
        hqSkinTableUpdateConfiguration(using: state)
        guard !(self is ChatBaseCell), let bg = backgroundConfiguration else { return }
        if let fixed = SkinListCards.adjusted(bg, cell: self, pressed: state.hqPressed) { backgroundConfiguration = fixed }
    }

    @objc dynamic func hqSkinTableLayoutSubviews() {
        hqSkinTableLayoutSubviews()
        guard !(self is ChatBaseCell), let bg = backgroundConfiguration else { return }
        if let fixed = SkinListCards.adjusted(bg, cell: self, pressed: configurationState.hqPressed) { backgroundConfiguration = fixed }
    }
}
