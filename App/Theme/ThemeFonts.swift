// desktoplook: the one place fonts are made (spec 3x-desktoplook §3.4, §5.1, §7). With the Desktop Look off every
// call returns exactly the system font it replaced. With it on: the desktop's sizes × the Dynamic Type ratio × UI Scale,
// in the typeface the state draws in (`ThemeState.effectiveSansFamily`: the skin's own, [portal] or Mona Sans in Portal).

import CoreText
import os
import SwiftUI
import UIKit

nonisolated enum HQFont {
    private struct PreferredKey: Hashable {
        var generation: Int
        var bold: Bool    // [portal] `portalBoldText`: Mona Sans is a step heavier under Bold Text
        var style: String
        var category: String
    }
    private struct SizedKey: Hashable {
        var generation: Int
        var bold: Bool    // [portal] as `PreferredKey.bold`
        var kind: UInt8   // 0=system, 1=mono, 2=monoDigit, 3=face, 4=monoFace, 5=monoDigitFace
        var sizeQ: Int    // size * 100 rounded
        var weightQ: Int  // weight.rawValue * 1000 rounded
    }
    private struct FontCacheStorage {
        var generation: Int = -1
        var preferred: [PreferredKey: UIFont] = [:]
        var sized: [SizedKey: UIFont] = [:]
    }
    private static let fontCache = OSAllocatedUnfairLock(initialState: FontCacheStorage())

    private static var canUseFontCache: Bool {
        #if DEBUG
        if ThemeTable.testSet != nil { return false }
        #endif
        return true
    }

    private static func cachedSized(kind: UInt8, size: CGFloat, weight: UIFont.Weight, build: () -> UIFont) -> UIFont {
        guard canUseFontCache else { return build() }
        let gen = ThemeTable.generation
        let key = SizedKey(generation: gen, bold: sansStepsItself && portalBoldText, kind: kind, sizeQ: Int((size * 100).rounded()), weightQ: Int((weight.rawValue * 1000).rounded()))
        if let hit = fontCache.withLock({ s -> UIFont? in
            if s.generation != gen { s.generation = gen; s.preferred.removeAll(keepingCapacity: true); s.sized.removeAll(keepingCapacity: true); return nil }
            return s.sized[key]
        }) { return hit }
        let font = build()
        fontCache.withLock { s in
            if s.generation != gen { s.generation = gen; s.preferred.removeAll(keepingCapacity: true); s.sized.removeAll(keepingCapacity: true) }
            if s.sized.count > 256 { s.sized.removeAll(keepingCapacity: true) }
            s.sized[key] = font
        }
        return font
    }
    /// iOS's largest text setting over its default (AX5 body 53 pt / 17 pt): Dynamic Type × UI Scale never goes past it.
    static let ratioCap: CGFloat = 53.0 / 17.0

    /// The desktop's size and weight for a text style (phone-ui-desktop.css:67-113).
    static func desktopSpec(_ style: UIFont.TextStyle) -> (size: CGFloat, weight: UIFont.Weight) {
        switch style {
        case .largeTitle, .extraLargeTitle, .extraLargeTitle2: (22, .semibold)
        case .title1: (20, .semibold)
        case .title2: (18, .semibold)
        case .title3: (16, .semibold)
        case .headline: (15, .semibold)
        case .body: (15, .regular)
        case .callout: (14, .regular)
        case .subheadline: (13.5, .regular)
        case .footnote: (12.5, .regular)
        case .caption1: (12, .regular)
        case .caption2: (11, .regular)
        default: (15, .regular)
        }
    }

    /// Dynamic Type's ratio (the web's `--ios-s`): body at this size over body at the default size.
    static func dynamicRatio(_ traits: UITraitCollection?) -> CGFloat {
        // [mac-idiom] The Mac idiom's text styles are the Mac's (body 13) and it has no Dynamic Type: 1.
        if ThemeState.macIdiom { return 1 }
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize / 17
    }

    /// [mac-idiom] The iPad's text style sizes and weights (iOS's Large, the default), which the rest of the app
    /// was tuned on. Under the Mac idiom `preferredFont` answers the Mac's own (body 13), so the iOS look makes its
    /// fonts from these instead and UI Scale (× 0.77 there, `ThemeState.macBase`) puts them on the same screen sizes.
    static func iPadStyle(_ style: UIFont.TextStyle) -> (size: CGFloat, weight: UIFont.Weight) {
        switch style {
        case .extraLargeTitle: (36, .bold)
        case .extraLargeTitle2: (28, .bold)
        case .largeTitle: (34, .regular)
        case .title1: (28, .regular)
        case .title2: (22, .regular)
        case .title3: (20, .regular)
        case .headline: (17, .semibold)
        case .body: (17, .regular)
        case .callout: (16, .regular)
        case .subheadline: (15, .regular)
        case .footnote: (13, .regular)
        case .caption1: (12, .regular)
        case .caption2: (11, .regular)
        default: (17, .regular)
        }
    }

    /// The system font for a text style: iOS's own, or under the Mac idiom the iPad's size for it.
    static func systemPreferred(_ style: UIFont.TextStyle, compatibleWith traits: UITraitCollection?) -> UIFont {
        guard ThemeState.macIdiom else { return UIFont.preferredFont(forTextStyle: style, compatibleWith: traits) }
        let spec = iPadStyle(style)
        return UIFont.systemFont(ofSize: spec.size, weight: spec.weight)
    }

    /// Dynamic Type × UI Scale, capped (§7 DECISION).
    static func factor(_ traits: UITraitCollection?, state: ThemeState = ThemeTable.current.state) -> CGFloat {
        min(dynamicRatio(traits) * CGFloat(state.scale), max(ratioCap, dynamicRatio(traits)))
    }

    /// [density] The iOS look's UI Scale over a system font Dynamic Type already sized: capped like `factor`, so
    /// iOS's largest text at 150 % stays iOS's largest text.
    static func iosFactor(_ traits: UITraitCollection?, state: ThemeState = ThemeTable.current.state) -> CGFloat {
        min(CGFloat(state.scale), max(1, ratioCap / dynamicRatio(traits)))
    }

    /// UI Scale alone, for sizes that Dynamic Type already scaled (`UIFontMetrics`) and for faces and icons.
    static var scale: CGFloat { CGFloat(ThemeTable.current.state.scale) }

    /// [mac] The Mac draws the app at 77 % (Catalyst's iPad scaling), so a caption's 11 pt came out at 8.5 pt on its
    /// screen. There no text style is smaller than Footnote's 13 pt, 10 pt on the Mac (owner 2026-10-23: "no text
    /// under about 10 pt"). Captions take Footnote's style rather than a fixed size, so they still follow the text size.
    /// 15 since 2026-11-16 (11.5 pt on the Mac's screen, the Mac's own small text): at 10 pt times, counts and
    /// captions were "so tiny … that it's hard to see" (owner).
    static let macSmallest: CGFloat = 15 * MacIdiom.design   // [mac-idiom] design points: 11.5 pt on the screen

    static func legibleStyle(_ style: UIFont.TextStyle) -> UIFont.TextStyle {
        #if targetEnvironment(macCatalyst)
        style == .caption1 || style == .caption2 ? .footnote : style
        #else
        style
        #endif
    }

    /// A size made from a text style, kept at the Mac's smallest.
    static func legible(_ size: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        max(size, macSmallest)
        #else
        size
        #endif
    }

    /// [type-body] A literal size (before UI Scale, for `system`, `Font.hqSystem`) that lands on the Mac's screen no
    /// smaller than `legible`'s floor once UI Scale and the Mac's 13 pt body (`ThemeState.macBody`) are applied:
    /// 12 pt in the iOS look came out at 9.2 pt. The size itself wherever it already lands above the floor.
    static func legibleLiteral(_ size: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        max(size, macSmallest / max(scale, 0.01))
        #else
        size
        #endif
    }

    /// [mac] The tab bar's labels (`MacWindow.tabLabels`): the Mac has no text size setting for bars.
    static let macTabLabel = UIFont.systemFont(ofSize: macSmallest, weight: .medium)

    // MARK: [portal] Mona Sans, the redesigned desktop app's UI face
    //
    // Paths are under the desktop's `apps/desktop/src`. The face is one variable file (`fonts/MonaSans.ttf`, bundled
    // here byte for byte) with a weight axis and no italic; the desktop names it for every line of UI that is not a
    // display title or code (`--portal-font-body`, app/redesign/tokens/type.css:27; app/redesign/portal-typography.css:2-18).

    /// The variable font's weight axis, 'wght'.
    private static let weightAxis = 0x7767_6874

    #if DEBUG
    /// Tests only: Bold Text for Mona Sans in the current task (`HQFont.$testBoldText.withValue(true) { … }`).
    @TaskLocal static var testBoldText: Bool?
    #endif

    /// Bold Text is on, as Mona Sans reads it (`portalWeight`).
    static var portalBoldText: Bool {
        #if DEBUG
        if let testBoldText { return testBoldText }
        #endif
        return HQAccessibility.boldText
    }

    /// Text is set in Mona Sans, which takes Bold Text's step on its own axis (`portalWeight`): the weights of text
    /// the app draws itself are not stepped a second time for it (`drawnSans`, `ChatStyle`).
    static var sansStepsItself: Bool { ThemeTable.current.state.effectiveSansFamily == Skin.portalSansFamily }

    /// The font `HQAccessibility` asks whether the system has already made its fonts heavier: the app's 17 pt text.
    /// In Portal the system's own font, never the look's: Mona Sans's regular (axis 500) reads as heavier than regular
    /// by its trait with Bold Text off, which read as "already bold" and left Bold Text with no effect; and iOS never
    /// makes a bundled face heavier, the app does (`portalWeight`).
    static var boldProbe: UIFont {
        guard sansStepsItself else { return system(ofSize: 17) }
        return UIFont.systemFont(ofSize: 17)   // a11y-font-ok: the system's own font, asked about Bold Text
    }

    /// The weight the desktop draws Mona Sans at, one step up from the name (app/redesign/tokens/type.css:81-89):
    /// light 300 (:84), regular 500 (:85, :88), medium and semibold 600 (:86-87, :89), bold 700 ("600/700 unchanged",
    /// :81-82).
    /// `bold`: Bold Text. iOS makes its own fonts heavier and leaves a bundled face as it is, so Mona Sans is stepped
    /// here, for UIKit and SwiftUI text alike. The desktop has no Bold Text. Derived: the next step up its own ladder
    /// (300 to 500, 500 to 600, 600 to 700), and past the ladder's top the same 100 again (700 to 800; the file's
    /// axis runs to 900).
    static func portalWeight(_ weight: UIFont.Weight, bold: Bool = portalBoldText) -> CGFloat {
        let step: CGFloat = weight.rawValue >= UIFont.Weight.bold.rawValue ? 700
            : weight.rawValue >= UIFont.Weight.medium.rawValue ? 600
            : weight.rawValue >= UIFont.Weight.regular.rawValue ? 500 : 300
        guard bold else { return step }
        return step == 300 ? 500 : step + 100
    }

    /// The slant of an italic in a face that has none. The desktop sets no value: it declares only upright faces and
    /// no `font-synthesis` (app/redesign/tokens/type.css:4-19), so its italics are the browser's synthesized oblique,
    /// 14° by CSS Fonts 4's default for `oblique`. A skew of tan 14°, one part in four.
    static let portalObliqueSkew = CGFloat(tan(14.0 * Double.pi / 180))

    /// Mona Sans at the desktop's weight for `weight`, built by axis value so every step is the one the desktop
    /// draws (the file's instances named Regular and Medium are 400 and 500, a step under it). `tabular`: figures of
    /// one width, the desktop's `tabular-nums` (components/assistant-ui/thread/redesign.css:967,
    /// portal-composer.css:1418, portal-shell.css:528); the face's own figures are proportional.
    /// `italic`: slanted by `portalObliqueSkew`. Scripts the file lacks (Cyrillic, Greek) fall to the system font at
    /// the same weight, as the desktop's stack ends in `system-ui` (themes/portal.ts:61). The width axis stays at its
    /// 100: nothing on the desktop sets `font-stretch`. The system font if the file did not register.
    static func portalSans(size: CGFloat, weight: UIFont.Weight, tabular: Bool = false, italic: Bool = false) -> UIFont {
        let system = UIFont.systemFont(ofSize: size, weight: weight)
        var attributes: [UIFontDescriptor.AttributeName: Any] = [
            .family: Skin.portalSansFamily,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: portalWeight(weight)],
            .cascadeList: [system.fontDescriptor],
        ]
        if tabular {
            attributes[.featureSettings] = [[
                UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
            ]]
        }
        // Through CoreText: it takes the variation and the slant on every platform (`UIFontDescriptor.withMatrix` is
        // not on the Mac).
        let descriptor = UIFontDescriptor(fontAttributes: attributes) as CTFontDescriptor
        var skew = CGAffineTransform(a: 1, b: 0, c: portalObliqueSkew, d: 1, tx: 0, ty: 0)
        let font = (italic ? CTFontCreateWithFontDescriptor(descriptor, size, &skew)
                           : CTFontCreateWithFontDescriptor(descriptor, size, nil)) as UIFont
        guard font.familyName == Skin.portalSansFamily else {
            let fallback = tabular ? UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight) : system
            guard italic, let slanted = fallback.fontDescriptor.withSymbolicTraits(fallback.fontDescriptor.symbolicTraits.union(.traitItalic)) else { return fallback }
            return UIFont(descriptor: slanted, size: size)
        }
        return font
    }

    /// `font` slanted, where it is Mona Sans (its weight, figures and fallbacks kept); nil for any other face, whose
    /// italic is its own (`withSymbolicTraits(.traitItalic)` at the call site, as ever).
    static func portalItalic(_ font: UIFont) -> UIFont? {
        guard font.familyName == Skin.portalSansFamily else { return nil }
        if isItalic(font) { return font }
        var skew = CGAffineTransform(a: 1, b: 0, c: portalObliqueSkew, d: 1, tx: 0, ty: 0)
        return CTFontCreateCopyWithAttributes(font as CTFont, font.pointSize, &skew, nil) as UIFont
    }

    /// `font` at another weight, where it is Mona Sans: the desktop's step for `weight`, its slant and fixed-width
    /// figures kept. Nil for any other face, which is weighted by its own descriptor at the call site, as ever. (A
    /// weight or bold trait added to a Mona Sans descriptor does not move its axis, and nor do SwiftUI's `.weight`,
    /// `.bold()` and `.fontWeight` on a `Font` made from one: `Font.hq(_:weight:)`, `hqWeight`.)
    static func portalWeighted(_ font: UIFont, _ weight: UIFont.Weight) -> UIFont? {
        guard font.familyName == Skin.portalSansFamily else { return nil }
        return portalSans(size: font.pointSize, weight: weight, tabular: hasFixedFigures(font), italic: isItalic(font))
    }

    /// `font` with figures of one width, where it is Mona Sans (weight, slant and fallbacks kept); nil for any other
    /// face, which takes the number-spacing feature on its own descriptor at the call site.
    static func portalTabular(_ font: UIFont) -> UIFont? {
        guard font.familyName == Skin.portalSansFamily else { return nil }
        let figures = UIFontDescriptor(fontAttributes: [.featureSettings: [[
            UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
            UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
        ]]]) as CTFontDescriptor
        return CTFontCreateCopyWithAttributes(font as CTFont, font.pointSize, nil, figures) as UIFont
    }

    /// The font was made with figures of one width (`portalSans(tabular:)`, `portalTabular`).
    static func hasFixedFigures(_ font: UIFont) -> Bool {
        let settings = CTFontCopyFeatureSettings(font as CTFont) as? [[String: Any]] ?? []
        return settings.contains { setting in
            (setting[kCTFontFeatureTypeIdentifierKey as String] as? Int) == kNumberSpacingType
                && (setting[kCTFontFeatureSelectorIdentifierKey as String] as? Int) == kMonospacedNumbersSelector
        }
    }

    /// The font is italic: by its trait, or by a slant of its own (`portalItalic`, which no trait reports).
    static func isItalic(_ font: UIFont) -> Bool {
        font.fontDescriptor.symbolicTraits.contains(.traitItalic) || CTFontGetMatrix(font as CTFont).c != 0
    }

    /// The Mona Sans weight a font was built at (`portalSans`), nil for any other font.
    static func portalWeight(of font: UIFont) -> CGFloat? {
        guard font.familyName == Skin.portalSansFamily,
              let variation = CTFontCopyVariation(font as CTFont) as? [NSNumber: NSNumber],
              let value = variation[NSNumber(value: weightAxis)] else { return nil }
        return CGFloat(value.doubleValue)
    }

    // MARK: [portal] Oswald and JetBrains Mono, the desktop app's display and mono faces
    //
    // Both files are the desktop's own, bundled byte for byte (`fonts/Oswald.ttf`, `fonts/JetBrainsMono-*.woff2`;
    // @font-face at app/redesign/tokens/type.css:4-10 and styles.css:102-122). Only Portal draws in them.

    /// `--portal-font-display` (type.css:25): page, panel, dialog and drawer titles and the wordmark.
    static let portalDisplayFamily = "Oswald"
    /// `--portal-font-mono` (type.css:30; styles.css:490): code, paths, ids, keycaps and chips.
    static let portalMonoFamily = "JetBrains Mono"
    /// The desktop's display sizes in its pixels: the smallest, the wordmark's (`--portal-type-display-sm-size`,
    /// type.css:41; measured 20px/32px), and a panel's heading as the running app draws it, 32px/36px on "Chats"
    /// (desktop-measurements.txt:39). The token behind that heading reads 30 (type.css:37); the picture wins.
    static let portalDisplaySmall: CGFloat = 20
    static let portalDisplayPanel: CGFloat = 32
    /// The same heading in the desktop's 400 px window: 24 px. Read from desktop-07b-narrow-400-nav-open-dark.png,
    /// where "Chats" stands 39 px of ink tall at 2x against 52 in the wide window's 32 px heading (desktop-01).
    static let portalDisplayNarrow: CGFloat = 24
    /// A page's H1, 40px/48px on Settings (`--portal-type-display-xl-size`, type.css:35; desktop-measurements.txt:598).
    /// It stands in a 68 px title block of its own (`--portal-page-title-block`), which no bar of the app's is, so a
    /// bar's title is the panel heading and this is only the most Dynamic Type and UI Scale may make it.
    static let portalDisplayPage: CGFloat = 40
    /// `--portal-tracking-title` and `--portal-tracking-display`: -1 px at every display size (type.css:93-95;
    /// measured `ls -1px` on the 20, 32 and 40 px titles), a length on the desktop's screen, so one screen point in
    /// a Mac window drawn at 77 % too.
    static var portalDisplayKern: CGFloat { -1 / PortalTranscript.screen }

    /// Oswald at `--portal-weight-display`, 400 (type.css:83; portal-pages.css:150-154), at `size` as given. Glyphs it
    /// lacks fall to Mona Sans, as the desktop's stack does (type.css:25). nil if the file did not register.
    static func portalDisplay(size: CGFloat) -> UIFont? {
        let attributes: [UIFontDescriptor.AttributeName: Any] = [
            .family: portalDisplayFamily,
            UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String): [weightAxis: 400],
            .cascadeList: [portalSans(size: size, weight: .regular).fontDescriptor],
        ]
        let font = CTFontCreateWithFontDescriptor(UIFontDescriptor(fontAttributes: attributes) as CTFontDescriptor, size, nil) as UIFont
        return font.familyName == portalDisplayFamily ? font : nil
    }

    /// A display title in Portal: Oswald at one of the desktop's display sizes × Dynamic Type × UI Scale, as the
    /// look's text styles are sized (`buildPreferred`). nil in every other state, where the caller's own font stands.
    /// `most`: the largest it may grow to, on the screen (a bar's title, whose bar does not grow with the text).
    static func displayTitle(_ size: CGFloat, most: CGFloat? = nil, compatibleWith traits: UITraitCollection? = nil) -> UIFont? {
        guard sansStepsItself else { return nil }
        let state = ThemeTable.current.state
        var points = legible((size * factor(traits, state: state) * 2).rounded() / 2)
        if let most { points = min(points, max(size, most) / PortalTranscript.screen) }
        return portalDisplay(size: MacTypeSteps.whole(points))
    }
    /// A bar's title in Portal: the desktop's panel heading, 32 px (its "Chats" heading, and by the same token a
    /// dialog's and a drawer's title, type.css:36-37), and never past its page title's 40. nil outside Portal.
    /// On the iPhone and iPad, whose bars are a phone's, it is that heading as the desktop draws it in its narrowest
    /// window (`portalDisplayNarrow`), and never past the wide window's 32.
    static func barDisplayTitle(compatibleWith traits: UITraitCollection? = nil) -> UIFont? {
        PortalTranscript.onMac ? displayTitle(portalDisplayPanel, most: portalDisplayPage, compatibleWith: traits)
                               : displayTitle(portalDisplayNarrow, most: portalDisplayPanel, compatibleWith: traits)
    }

    /// The system monospace, [portal] and JetBrains Mono in Portal: the desktop loads a regular, a bold and an italic
    /// (styles.css:102-122), so semibold and up is its bold and the rest its regular. The app bundles the two it
    /// draws; nothing here sets code in italics, so the italic file is left out. `size` as given. The system's
    /// monospace stands behind it for glyphs it lacks, and in its place if the files did not register.
    static func monoBase(ofSize size: CGFloat, weight: UIFont.Weight) -> UIFont {
        let system = UIFont.monospacedSystemFont(ofSize: size, weight: weight)
        guard sansStepsItself else { return system }
        let name = weight.rawValue >= UIFont.Weight.semibold.rawValue ? "JetBrainsMono-Bold" : "JetBrainsMono-Regular"
        let descriptor = UIFontDescriptor(fontAttributes: [.name: name, .cascadeList: [system.fontDescriptor]])
        let font = UIFont(descriptor: descriptor, size: size)
        return font.familyName == portalMonoFamily ? font : system
    }

    /// A typeface by family: nil is the system font, `Skin.monospacedFamily` the system monospace, [portal]
    /// `Skin.portalSansFamily` Mona Sans at the desktop's weights (`tabular` is its alone: a family iOS ships is asked
    /// for by name and takes what it gives).
    static func face(size: CGFloat, weight: UIFont.Weight, family: String?, tabular: Bool = false) -> UIFont {
        guard let family else { return UIFont.systemFont(ofSize: size, weight: weight) }
        if family == Skin.monospacedFamily { return UIFont.monospacedSystemFont(ofSize: size, weight: weight) }
        if family == Skin.portalSansFamily { return portalSans(size: size, weight: weight, tabular: tabular) }
        let bold = weight.rawValue >= UIFont.Weight.semibold.rawValue
        var descriptor = UIFontDescriptor(fontAttributes: [.family: family])
        if bold, let heavier = descriptor.withSymbolicTraits(.traitBold) { descriptor = heavier }
        let font = UIFont(descriptor: descriptor, size: size)
        return font.familyName == family ? font : UIFont.systemFont(ofSize: size, weight: weight)
    }

    /// `UIFont.preferredFont(forTextStyle:compatibleWith:)` when the look is off.
    static func preferred(_ style: UIFont.TextStyle, compatibleWith traits: UITraitCollection? = nil) -> UIFont {
        let useCache = canUseFontCache && (traits == nil || traits?.preferredContentSizeCategory != .unspecified)
        let gen = useCache ? ThemeTable.generation : -1
        let category = traits?.preferredContentSizeCategory.rawValue ?? ""
        if useCache {
            let key = PreferredKey(generation: gen, bold: sansStepsItself && portalBoldText, style: style.rawValue, category: category)
            if let hit = fontCache.withLock({ s -> UIFont? in
                if s.generation != gen { s.generation = gen; s.preferred.removeAll(keepingCapacity: true); s.sized.removeAll(keepingCapacity: true); return nil }
                return s.preferred[key]
            }) { return hit }
            let built = buildPreferred(style, compatibleWith: traits)
            fontCache.withLock { s in
                if s.generation != gen { s.generation = gen; s.preferred.removeAll(keepingCapacity: true); s.sized.removeAll(keepingCapacity: true) }
                if s.preferred.count > 128 { s.preferred.removeAll(keepingCapacity: true) }
                s.preferred[key] = built
            }
            return built
        }
        return buildPreferred(style, compatibleWith: traits)
    }

    private static func buildPreferred(_ style: UIFont.TextStyle, compatibleWith traits: UITraitCollection?) -> UIFont {
        let state = ThemeTable.current.state
        guard state.desktopLook else {
            let font = systemPreferred(legibleStyle(style), compatibleWith: traits)
            // UI Scale in the iOS look too: the Mac's text size, and [density] on the iPhone and iPad on top of iOS's.
            let factor = iosFactor(traits, state: state)
            let scaled = factor == 1 ? font.pointSize : (font.pointSize * factor * 2).rounded() / 2
            let size = factor == 1 ? scaled : MacTypeSteps.style(legibleStyle(style), size: DeviceWord.isMac ? legible(scaled) : scaled, state: state)
            if state.skin.usesMonospacedUI {
                let weight: UIFont.Weight = style == .headline || style == .largeTitle || style == .title1 || style == .title2 || style == .title3 ? .semibold : .regular
                return UIFont.monospacedSystemFont(ofSize: size, weight: weight)
            }
            return factor == 1 ? font : font.withSize(size)
        }
        let spec = desktopSpec(style)
        let size = MacTypeSteps.style(style, size: legible((spec.size * factor(traits, state: state) * 2).rounded() / 2), state: state)
        return face(size: size, weight: spec.weight, family: state.effectiveSansFamily)
    }

    /// [page-tabs] What a UISegmentedControl draws its titles in when none is set: 13 pt, the chosen one semibold (the
    /// widest). Neither UI Scale nor the text size changes it, so segments are measured in it as drawn.
    static let segmentedDefault = UIFont.systemFont(ofSize: dp(13), weight: .semibold)   // a11y-font-ok: measures iOS's own segments

    /// `UIFont.systemFont(ofSize:weight:)` when the look is off; × UI Scale in the look's typeface when it is on.
    static func system(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        cachedSized(kind: 0, size: size, weight: weight) {
            let state = ThemeTable.current.state
            let size = MacTypeSteps.whole(size * CGFloat(state.scale))
            guard state.desktopLook else {
                if state.skin.usesMonospacedUI { return UIFont.monospacedSystemFont(ofSize: size, weight: weight) }
                return UIFont.systemFont(ofSize: size, weight: weight)
            }
            let capped = weight.rawValue > UIFont.Weight.semibold.rawValue ? UIFont.Weight.semibold : weight
            return face(size: size, weight: capped, family: state.effectiveSansFamily)
        }
    }

    /// Code is the system monospace in every skin (§3.4 DECISION) and follows UI Scale. [portal] Portal is that
    /// decision's one exception, and is not a skin's doing: it draws the desktop's own mono (`monoBase`), as it
    /// draws the desktop's text face.
    static func mono(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        cachedSized(kind: 1, size: size, weight: weight) {
            monoBase(ofSize: MacTypeSteps.whole(size * scale), weight: weight)
        }
    }

    static func monoDigit(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        cachedSized(kind: 2, size: size, weight: weight) {
            let state = ThemeTable.current.state
            let size = MacTypeSteps.whole(size * CGFloat(state.scale))
            let family = state.effectiveSansFamily
            guard (state.desktopLook && family != nil) || state.skin.usesMonospacedUI else {
                return UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            }
            return face(size: size, weight: weight, family: family, tabular: true)   // [portal] Mona Sans's figures, fixed
        }
    }

    // Sizes read back from a font this file already made (`HQFont.preferred(...).pointSize` and anything derived
    // from it) carry Dynamic Type and UI Scale already: these three apply the look's typeface and nothing else.
    // `system` / `mono` / `monoDigit` are for literal sizes only.
    static func face(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        cachedSized(kind: 3, size: size, weight: weight) {
            let state = ThemeTable.current.state
            let size = MacTypeSteps.whole(size)
            guard state.desktopLook else {
                if state.skin.usesMonospacedUI { return UIFont.monospacedSystemFont(ofSize: size, weight: weight) }
                return UIFont.systemFont(ofSize: size, weight: weight)
            }
            let capped = weight.rawValue > UIFont.Weight.semibold.rawValue ? UIFont.Weight.semibold : weight
            return face(size: size, weight: capped, family: state.effectiveSansFamily)
        }
    }

    static func monoFace(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        cachedSized(kind: 4, size: size, weight: weight) {
            monoBase(ofSize: MacTypeSteps.whole(size), weight: weight)
        }
    }

    static func monoDigitFace(ofSize size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        cachedSized(kind: 5, size: size, weight: weight) {
            let state = ThemeTable.current.state
            let size = MacTypeSteps.whole(size)
            let family = state.effectiveSansFamily
            guard (state.desktopLook && family != nil) || state.skin.usesMonospacedUI else {
                return UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            }
            return face(size: size, weight: weight, family: family, tabular: true)   // [portal] as `monoDigit`
        }
    }

    /// A length that follows UI Scale (faces, icons, the roster's row height). Gutters, hairlines and radii do not.
    static func scaled(_ length: CGFloat) -> CGFloat { (length * scale * 2).rounded() / 2 }
}

extension Font {
    private static func uiStyle(_ style: Font.TextStyle) -> UIFont.TextStyle {
        switch style {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }

    /// [mac] Captions take Footnote's style on the Mac (`HQFont.legibleStyle`).
    private static func legible(_ style: Font.TextStyle) -> Font.TextStyle {
        #if targetEnvironment(macCatalyst)
        style == .caption || style == .caption2 ? .footnote : style
        #else
        style
        #endif
    }

    private static func plain(_ style: Font.TextStyle) -> Font {
        switch legible(style) {
        case .largeTitle: .largeTitle
        case .title: .title
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption
        case .caption2: .caption2
        default: .body
        }
    }

    /// `.font(.body)` when the Desktop Look is off (the very same font); the desktop's size, the look's typeface and
    /// UI Scale when it is on.
    static func hq(_ style: Font.TextStyle) -> Font {
        Theme.touch()
        let state = ThemeTable.current.state
        guard state.desktopLook else {
            if state.skin.usesMonospacedUI {
                return state.scale == 1
                    ? Font.system(legible(style), design: .monospaced)
                    : Font(HQFont.preferred(uiStyle(style)) as CTFont)
            }
            // [mac] The iOS look at a UI Scale (the Mac's text size): the very font UIKit text gets.
            return state.scale == 1 ? plain(style) : Font(HQFont.preferred(uiStyle(style)) as CTFont)
        }
        let spec = HQFont.desktopSpec(uiStyle(style))
        let size = MacTypeSteps.style(uiStyle(style), size: HQFont.legible((spec.size * HQFont.factor(nil, state: state) * 2).rounded() / 2), state: state)
        let weight: Font.Weight = spec.weight == .semibold ? .semibold : .regular
        if state.skin.usesMonospacedUI { return Font.system(size: size, weight: weight, design: .monospaced) }
        // [portal] The very face UIKit text gets: `Font.custom` can carry neither the desktop's weights nor the
        // fallback to the system font for the scripts Mona Sans lacks.
        if state.effectiveSansFamily == Skin.portalSansFamily { return Font(HQFont.portalSans(size: size, weight: spec.weight) as CTFont) }
        if let family = state.skin.sansFamily { return Font.custom(family, fixedSize: size).weight(weight) }
        return Font.system(size: size, weight: weight)
    }

    /// [portal] SwiftUI text is set in Mona Sans (`hq`'s own test for it).
    static var hqPortalSans: Bool {
        let state = ThemeTable.current.state
        return state.desktopLook && !state.skin.usesMonospacedUI && state.effectiveSansFamily == Skin.portalSansFamily
    }

    /// A style at a weight: `Font.hq(style).weight(weight)`, and that very font in every state but Portal.
    /// [portal] In Portal it is Mona Sans made at the desktop's step for `weight` (`HQFont.portalWeight`). The face's
    /// axis is set when the font is made, and `.weight`, `.bold()` and `.fontWeight` on the finished font do not move
    /// it, so a weight is asked for here and never chained on.
    static func hq(_ style: Font.TextStyle, weight: Font.Weight) -> Font {
        guard hqPortalSans else { return hq(style).weight(weight) }
        Theme.touch()
        let state = ThemeTable.current.state
        let spec = HQFont.desktopSpec(uiStyle(style))
        let size = MacTypeSteps.style(uiStyle(style), size: HQFont.legible((spec.size * HQFont.factor(nil, state: state) * 2).rounded() / 2), state: state)
        return Font(HQFont.portalSans(size: size, weight: uiWeight(weight)) as CTFont)
    }

    /// A row's line under its title, a help line under a control, a section's footer: Footnote. [portal] In Portal
    /// the desktop's description, which is the row label's own 14 px (rowSubtitle 14px/19.6px beside rowTitle
    /// 14px/19.6px, desktop-measurements.txt:600-601): the look's Callout, 14 at 100 %. Its ink is `Color.hqDetail`.
    static var hqDetail: Font { hq(hqPortalSans ? .callout : .footnote) }

    /// Keys, commands and ids: `Font.hq(style).monospaced()` at `weight`, and that very font in every state but
    /// Portal. [portal] In Portal `.monospaced()` cannot start from Mona Sans (it has no monospace, and SwiftUI falls
    /// out of the family to Menlo, in bold), so it is the desktop's mono at the look's size, as UIKit's code is
    /// (`HQFont.mono`, `HQFont.monoBase`).
    static func hqMono(_ style: Font.TextStyle, weight: Font.Weight? = nil) -> Font {
        if hqPortalSans { return hqSystem(style, design: .monospaced, weight: weight) }
        guard let weight else { return hq(style).monospaced() }
        return hq(style).monospaced().weight(weight)
    }

    /// A font the app made (`HQFont`) at a weight: `Font(font).weight(weight)`, [portal] and Mona Sans at the
    /// desktop's step for it (`HQFont.portalWeighted`).
    static func hqWeighted(_ font: UIFont, _ weight: Font.Weight) -> Font {
        Theme.touch()
        guard let made = HQFont.portalWeighted(font, uiWeight(weight)) else { return Font(font as CTFont).weight(weight) }
        return Font(made as CTFont)
    }

    /// [portal] `UIFont.Weight` for a SwiftUI weight, so SwiftUI text in Portal takes the desktop's step for it.
    fileprivate static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }

    /// `.font(.system(size:weight:design:))` when the look is off; × UI Scale when it is on.
    static func hqSystem(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        Theme.touch()
        let state = ThemeTable.current.state
        let size = MacTypeSteps.whole(size * CGFloat(state.scale))
        let effectiveDesign: Font.Design = design == .default && state.skin.usesMonospacedUI ? .monospaced : design
        guard state.desktopLook else { return Font.system(size: size, weight: weight, design: effectiveDesign) }
        if design == .default, !state.skin.usesMonospacedUI, state.effectiveSansFamily == Skin.portalSansFamily {
            return Font(HQFont.portalSans(size: size, weight: uiWeight(weight)) as CTFont)   // [portal] as `hq`
        }
        if design == .default, !state.skin.usesMonospacedUI, let family = state.skin.sansFamily {
            return Font.custom(family, fixedSize: size).weight(weight)
        }
        // [portal] Monospaced in Portal is the desktop's mono, as UIKit's (`HQFont.monoBase`).
        if design == .monospaced, HQFont.sansStepsItself { return Font(HQFont.monoBase(ofSize: size, weight: uiWeight(weight)) as CTFont) }
        return Font.system(size: size, weight: weight, design: effectiveDesign)
    }

    static func hqSystem(_ style: Font.TextStyle, design: Font.Design? = nil, weight: Font.Weight? = nil) -> Font {
        Theme.touch()
        let state = ThemeTable.current.state
        let effectiveDesign = design ?? (state.skin.usesMonospacedUI ? .monospaced : .default)
        guard state.desktopLook else {
            guard state.scale != 1 else { return Font.system(legible(style), design: design ?? (state.skin.usesMonospacedUI ? .monospaced : nil), weight: weight) }
            // [mac] The iOS look at a UI Scale: the style's own size, scaled.
            let size = HQFont.preferred(uiStyle(style)).pointSize
            return Font.system(size: size, weight: weight ?? (style == .headline ? .semibold : .regular), design: effectiveDesign)
        }
        let spec = HQFont.desktopSpec(uiStyle(style))
        let size = MacTypeSteps.style(uiStyle(style), size: HQFont.legible((spec.size * HQFont.factor(nil, state: state) * 2).rounded() / 2), state: state)
        // [portal] A style asked for with no design of its own is the look's text: Mona Sans beside `hq`'s.
        if design == nil, !state.skin.usesMonospacedUI, state.effectiveSansFamily == Skin.portalSansFamily {
            return Font(HQFont.portalSans(size: size, weight: weight.map(uiWeight) ?? spec.weight) as CTFont)
        }
        if design == .monospaced, HQFont.sansStepsItself {   // [portal] as `hqSystem(size:weight:design:)`
            return Font(HQFont.monoBase(ofSize: size, weight: weight.map(uiWeight) ?? spec.weight) as CTFont)
        }
        return Font.system(size: size, weight: weight ?? (spec.weight == .semibold ? .semibold : .regular), design: effectiveDesign)
    }
}

extension Text {
    /// Words at a weight inside a line set in `style`: `.fontWeight(weight)`, and exactly that in every state but
    /// Portal. [portal] In Portal the words take the line's font made at that weight (`Font.hq(_:weight:)`):
    /// `.fontWeight` does not move Mona Sans's axis.
    func hqWeight(_ weight: Font.Weight, in style: Font.TextStyle) -> Text {
        hqWeight(weight, portal: .hq(style, weight: weight))
    }

    /// As `hqWeight(_:in:)` for a line whose font is not a text style: `font` is that font made at `weight`.
    func hqWeight(_ weight: Font.Weight, portal font: @autoclosure () -> Font) -> Text {
        Theme.touch()
        return Font.hqPortalSans ? self.font(font()) : fontWeight(weight)
    }

    /// Italic words. [portal] `.italic()` leaves Mona Sans upright (it has no italic face), so in Portal the words take
    /// their font slanted: `base` where the text is set in a font of its own, else the look's body.
    func hqItalic(_ base: UIFont? = nil) -> Text {
        Theme.touch()
        guard ThemeTable.current.state.effectiveSansFamily == Skin.portalSansFamily,
              let slanted = HQFont.portalItalic(base ?? HQFont.preferred(.body)) else { return italic() }
        return font(Font(slanted as CTFont))
    }
}

extension View {
    /// `.fontWeight(weight)` for a view that takes its font from the views around it, and exactly that in every state
    /// but Portal. [portal] In Portal the font it was given, made again at the desktop's step for `weight`
    /// (`.fontWeight` does not move Mona Sans's axis). Goes where `.fontWeight` went: inside the `.font` it re-weights.
    func hqWeight(_ weight: Font.Weight) -> some View { modifier(HQWeight(weight: weight)) }
}

private struct HQWeight: ViewModifier {
    @Environment(\.font) private var font
    @Environment(\.fontResolutionContext) private var context
    let weight: Font.Weight

    func body(content: Content) -> some View {
        let _ = Theme.touch()
        if Font.hqPortalSans, let font,
           let made = HQFont.portalWeighted(font.resolve(in: context).ctFont as UIFont, Font.uiWeight(weight)) {
            content.font(Font(made as CTFont))
        } else {
            content.fontWeight(weight)
        }
    }
}

/// [ui-sizing 2026-11-09] A SwiftUI list's own texts on the iPhone and iPad when the page's default font is set
/// (`HQScaledRoot`): iOS's header and footer at the UI Scale in use, so they don't take the rows' body size.
@MainActor enum HQListText {
    /// The page's default font is the scaled body: the Desktop Look, or the iOS look at a UI Scale other than 100 %.
    static var scaledRoot: Bool {
        Theme.touch()
        let state = ThemeTable.current.state
        return state.desktopLook || state.scale != 1
    }

    /// iOS's list header and footer, × UI Scale (the iOS look; nil when nothing is set and iOS draws its own).
    static var header: Font? { iosLook(UIListContentConfiguration.header().textProperties.font) }
    static var footer: Font? { iosLook(UIListContentConfiguration.footer().textProperties.font) }

    private static func iosLook(_ font: UIFont) -> Font? {
        guard scaledRoot, !Theme.isDesktop else { return nil }
        let scale = HQFont.iosFactor(nil)
        return Font(font.withSize(MacTypeSteps.whole((font.pointSize * scale * 2).rounded() / 2)) as CTFont)
    }
}

/// [mac-idiom] SwiftUI's Label sets its title 5 pt closer to its icon under the Mac idiom than the iPad idiom did (on the
/// screen): every hosted page (`HQScaledRoot`) puts the 5 back. The inner Label takes the automatic style, so a toolbar
/// or menu still picks icon or title as it would. Nothing on the iPhone and iPad.
struct HQMacLabelGap: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        Label { configuration.title.padding(.leading, 6) } icon: { configuration.icon }
            .labelStyle(.automatic)
    }

    struct Applied: ViewModifier {
        func body(content: Content) -> some View {
            if MacIdiom.on { content.labelStyle(HQMacLabelGap()) } else { content }
        }
    }
}

/// [mac-idiom] A SwiftUI Menu as the iPad idiom drew it: its own label, as given, that opens the menu. Under the Mac
/// idiom a Menu became an AppKit pop-up button that drew the label's words inside its own bezel and chevron ("◇ Install
/// To ⌄" for a row that reads "Install To … Hermes ◇"). Nothing on the iPhone and iPad.
struct HQPadMenuStyle: MenuStyle {
    func makeBody(configuration: Configuration) -> some View {
        Menu(configuration)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
    }

    struct Applied: ViewModifier {
        func body(content: Content) -> some View {
            if MacIdiom.on { content.menuStyle(HQPadMenuStyle()) } else { content }
        }
    }
}

/// [mac] The root of a hosted SwiftUI page. Text that names no font of its own (a Form row's label) is the system's
/// body, which carries no UI Scale, the Mac's text size: such rows came out smaller than the scaled text beside them
/// (stress test 2026-10-28: Settings and More pages at 150 %). On the Mac the page's default font is the scaled body;
/// elsewhere the content is as it was. Members read and write through, so `rootView.router` keeps working.
@dynamicMemberLookup
struct HQScaledRoot<Content: View>: View {
    var content: Content
    /// [mac-layout] The page's soft top edge only once it's scrolled (Settings window pages; sweep 2026-11-03). Mac polish
    /// #2: every Mac page by default; the pages that left it out (Device Access, Notifications, Theme, Gateway, About,
    /// Capabilities, Tool Calls) opened with a frosted band over their first rows.
    var softEdgeOnlyScrolled = DeviceWord.isMac

    init(_ content: Content, softEdgeOnlyScrolled: Bool = DeviceWord.isMac) {
        self.content = content
        self.softEdgeOnlyScrolled = softEdgeOnlyScrolled
    }

    var body: some View {
        #if targetEnvironment(macCatalyst)
        content.font(.hq(.body)).scrollIndicators(.hidden).modifier(SoftEdgeOnlyScrolled(on: softEdgeOnlyScrolled)).modifier(HQMacLabelGap.Applied()).modifier(HQPadMenuStyle.Applied())
        #else
        // [ui-sizing 2026-11-09] The iPhone and iPad too, now that UI Scale reaches the iOS look there: at 150 % a row's
        // own title stayed 17 pt under a 25 pt subtitle (Providers, Bot Info, Settings), and in the Desktop Look it was
        // 17 pt beside the look's 15. At 100 % in the iOS look nothing is set, so every page is as it was.
        content.font(HQListText.scaledRoot ? .hq(.body) : nil).scrollIndicators(.hidden)
        #endif
    }

    subscript<T>(dynamicMember path: KeyPath<Content, T>) -> T { content[keyPath: path] }

    subscript<T>(dynamicMember path: WritableKeyPath<Content, T>) -> T {
        get { content[keyPath: path] }
        set { content[keyPath: path] = newValue }
    }
}

extension UIListContentConfiguration {
    /// [mac] A list row's own fonts are the system's, with no UI Scale, so More's rows came out smaller than the card
    /// above them (stress test 2026-10-28). Scaled like the rest of the text; [density] on the iPhone and iPad too
    /// since UI Scale reaches the iOS look there (capped as `HQFont.iosFactor`). Fonts a row sets afterwards (`HQFont`)
    /// are already scaled.
    /// [mac-idiom] A list cell's own font is the Mac's (body 13 pt) under the Mac idiom, but UI Scale here carries the
    /// 77 % design factor, so start from the iPad's size for the same text style (body 17 pt), as `HQFont` does.
    private static func iPadPointSize(_ font: UIFont) -> CGFloat {
        guard ThemeState.macIdiom,
              let style = font.fontDescriptor.object(forKey: .textStyle) as? String else { return font.pointSize }
        return HQFont.iPadStyle(UIFont.TextStyle(rawValue: style)).size
    }

    func hqScaled() -> UIListContentConfiguration {
        let scale = HQFont.iosFactor(nil)
        guard scale != 1 else { return self }
        var copy = self
        let text = copy.textProperties.font, secondary = copy.secondaryTextProperties.font
        copy.textProperties.font = text.withSize(MacTypeSteps.whole((Self.iPadPointSize(text) * scale * 2).rounded() / 2))
        copy.secondaryTextProperties.font = secondary.withSize(MacTypeSteps.whole((Self.iPadPointSize(secondary) * scale * 2).rounded() / 2))
        return copy
    }
}

extension UIContentUnavailableConfiguration {
    /// [mac] An empty or error state's own fonts carry no UI Scale (see `UIListContentConfiguration.hqScaled`).
    /// [design-study step 2] Owner 2026-12-05: every state, on every device and in both looks, takes the one empty
    /// state's look (`HQEmptyState.style`): its title, line and symbol sizes, gaps, and the Mac's lift.
    @MainActor func hqScaled() -> UIContentUnavailableConfiguration {
        HQEmptyState.style(self)
    }
}

extension View {
    /// [mac] A font for text whose container picks its own (ContentUnavailableView), on the Mac only, where that
    /// font carries no UI Scale; elsewhere the view as it was.
    @ViewBuilder func hqMacFont(_ font: @autoclosure () -> Font) -> some View {
        #if targetEnvironment(macCatalyst)
        self.font(font())
        #else
        self
        #endif
    }
}

// [mac] One heading weight on the Mac. The Mac's own scale stops at semibold for titles and section heads (MacType,
// and the Desktop Look's cap in HQFont.face), but SwiftUI `.weight(.bold)` slipped past that cap, so a few heroes and
// heads drew bold beside semibold siblings of the same role. `.hqBold` is bold on iPhone and semibold on the Mac.
extension Font.Weight {
    static var hqBold: Font.Weight { DeviceWord.isMac ? .semibold : .bold }
}

extension UIFont.Weight {
    static var hqBold: UIFont.Weight { DeviceWord.isMac ? .semibold : .bold }
}
