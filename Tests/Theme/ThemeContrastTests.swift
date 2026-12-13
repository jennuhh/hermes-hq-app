import Foundation
import Testing
import UIKit
@testable import HermesHQNative

/// UX study 2026-10-19 #95: iOS Increase Contrast turns the Desktop Look's High Contrast on; a picked skin says it keeps
/// its own colours; with the setting off nothing changes.
@Suite struct ThemeContrastTests {
    private func state(look: Bool, contrast: Bool = false, skin: String = "midnight") -> ThemeState {
        ThemeState(skinID: skin, desktopLook: look, highContrast: contrast, uiScalePercent: 100)
    }

    @Test func theLookCarriesItsHighContrastMixesForIncreaseContrast() {
        let off = ThemeResolver.resolve(state(look: true))
        let on = ThemeResolver.resolve(state(look: true, contrast: true))
        for dark in [false, true] {
            #expect(off.tokens(dark: dark, increaseContrast: true) == on.tokens(dark: dark))
            // Increase Contrast off: the owner-tuned colours, unchanged.
            #expect(off.tokens(dark: dark, increaseContrast: false) == off.tokens(dark: dark))
        }
        // The switch on already draws them; the iOS look carries none (the standard look has its own values).
        #expect(on.systemContrastLight == nil && on.systemContrastDark == nil)
        let ios = ThemeResolver.resolve(state(look: false))
        #expect(ios.systemContrastLight == nil && ios.tokens(dark: false, increaseContrast: true) == ios.tokens(dark: false))
    }

    @Test func theSwitchShowsWhyItIsOn() {
        let look = state(look: true)
        #expect(!ThemeContrast.switchOn(look, increaseContrast: false))
        #expect(ThemeContrast.switchOn(look, increaseContrast: true))
        #expect(ThemeContrast.switchNote(look, increaseContrast: true) == ThemeContrast.systemNote)
        #expect(ThemeContrast.switchNote(look, increaseContrast: false) == nil)
        #expect(ThemeContrast.switchNote(state(look: true, contrast: true), increaseContrast: true) == nil)
    }

    @Test func aPickedSkinSaysItKeepsItsColours() {
        #expect(ThemeContrast.skinGridNote(state(look: false), increaseContrast: true) == ThemeContrast.skinNote)
        #expect(ThemeContrast.skinGridNote(state(look: false), increaseContrast: false) == nil)
        #expect(ThemeContrast.skinGridNote(state(look: false, skin: SkinCatalog.defaultID), increaseContrast: true) == nil)
        #expect(ThemeContrast.skinGridNote(state(look: true), increaseContrast: true) == nil)
    }

    /// Check the resolved colours on the surfaces where they appear, including selected rows and the attachment menu.
    /// The two Native system palettes retain their shipped values. Portal has its own measured checks below.
    @Test func detailsAndGlyphsReadAcrossBothThemeCatalogs() {
        for side in ThemeSide.allCases {
            for skin in side.skins {
                for (look, strong) in [(false, false), (true, false), (true, true)] {
                    let state = ThemeState(skinID: skin.id, desktopLook: look, highContrast: strong, side: side)
                    let set = ThemeResolver.resolve(state)
                    for dark in [false, true] {
                        let t = set.tokens(dark: dark)
                        let tag = "\(skin.id) dark=\(dark) look=\(look) highContrast=\(strong)"
                        let page = t.page.over(.white), grouped = t.grouped.over(.white)
                        #expect(Self.reads(t.meTime, on: t.meBubble.over(page)) >= (look ? 4.5 : 3), "\(tag) attachment details")
                        guard !set.groupedPageIsSystem, !set.isPortalDesktop else { continue }
                        let surfaces = [page, grouped, t.groupedCard.over(grouped), t.cellPressed.over(page), t.elevated.over(page), t.editor.over(page),
                                        t.botBubble.over(page), t.promptCard.over(page), t.decisionCard.over(page), t.sidebar.over(page)]
                        func check(_ role: String, _ ink: RGBA, minimum: Double = 4.5) {
                            let weakest = surfaces.map { Self.reads(ink, on: $0) }.min() ?? 0
                            #expect(weakest >= minimum, "\(tag) \(role) at \(weakest)")
                        }
                        check("label", t.label)
                        check("detail", t.label2)
                        check("glyph", t.label3, minimum: strong ? 4.5 : 3)
                        check("muted", t.muted)
                        check("link", t.tintText)
                        check("red", t.red)
                        check("orange", t.orange)
                        check("green", t.green)
                    }
                }
            }
        }
    }

    // MARK: [portal] The Hermes Look as the redesigned desktop app: its real colours, measured

    /// Nous and Hermes Portal in the Hermes Look, light and dark, with High Contrast off and on: eight states.
    private static let portalLooks: [(name: String, tokens: ThemeTokens, dark: Bool, strong: Bool)] = ["nous", "portal"].flatMap { id in
        [false, true].flatMap { strong in
            let set = ThemeResolver.resolve(ThemeState(skinID: id, desktopLook: true, highContrast: strong, uiScalePercent: 100))
            return [false, true].map { dark in
                ("\(id) \(dark ? "dark" : "light")\(strong ? " high contrast" : "")", set.tokens(dark: dark), dark, strong)
            }
        }
    }

    private static func reads(_ ink: RGBA, on ground: RGBA) -> Double { ink.over(ground).contrast(with: ground) }

    /// The surfaces words are written on, each as it shows (a card on its own page).
    private static func surfaces(_ t: ThemeTokens, dark: Bool) -> [(name: String, colour: RGBA)] {
        let page = t.page.over(.white), grouped = t.grouped.over(.white)
        return [("the stage", page), ("a page", grouped), ("a page's card", t.groupedCard.over(grouped)),
                ("a chat card", t.promptCard.over(page)), ("an ask card", t.decisionCard.over(page)), ("a boxed reply", t.botBubble.over(page)),
                ("the message bar", t.editor.over(page)), ("a menu", t.elevated.over(page)), ("the sidebar", t.sidebar.over(page)),
                ("the window canvas", ThemeResolver.portalCanvas(dark: dark))]
    }

    /// Every word colour at 4.5:1 on every surface it is written on, including the light pending orange.
    @Test func portalWordsReadOnEverySurfaceTheyAreWrittenOn() {
        #expect(Self.portalLooks.count == 8)
        for look in Self.portalLooks {
            let t = look.tokens, page = t.page.over(.white)
            let words: [(String, RGBA)] = [("label", t.label), ("label2", t.label2), ("label3", t.label3), ("muted", t.muted),
                                           ("tintText", t.tintText), ("statusWorking", t.statusWorking),
                                           ("red", t.red), ("orange", t.orange), ("green", t.green)]
            for surface in Self.surfaces(t, dark: look.dark) {
                for (name, ink) in words {
                    let ratio = Self.reads(ink, on: surface.colour)
                    #expect(ratio >= 4.5, "\(look.name): \(name) on \(surface.name) is \(ratio)")
                }
            }
            // Your message's words and its time, on its box; a chosen row's title and its lines.
            let box = t.meBubble.over(page), pressed = t.cellPressed.over(page)
            for (name, ink) in [("label", t.label), ("label2", t.label2), ("label3", t.label3), ("muted", t.muted), ("tintText", t.tintText)] {
                #expect(Self.reads(ink, on: box) >= 4.5, "\(look.name): \(name) on your message")
            }
            #expect(Self.reads(t.meText, on: box) >= 4.5 && Self.reads(t.meTime, on: box) >= 4.5, "\(look.name): your message")
            for (name, ink) in [("label", t.label), ("label2", t.label2), ("label3", t.label3)] {
                #expect(Self.reads(ink, on: pressed) >= 4.5, "\(look.name): \(name) on a chosen row")
            }
            // Plain code on its card, the Recommended tag on its chip, the ink on a filled control.
            let code = t.codeFillOnBubble.over(t.botBubble.over(page))
            #expect(Self.reads(t.codeText, on: code) >= 4.5 && Self.reads(t.codeText, on: t.codeFill.over(page)) >= 4.5, "\(look.name): code")
            let chip = t.decisionTagBg.over(t.decisionCard.over(page))
            #expect(Self.reads(t.decisionTagFg, on: chip) >= 4.5, "\(look.name): the tag on its chip")
            #expect(Self.reads(t.onTint, on: t.tint.over(page)) >= 4.5, "\(look.name): the ink on the tint")
            #expect(Self.reads(t.onTintFill, on: t.tintFill.over(page)) >= 4.5, "\(look.name): the ink on a filled control")
        }
    }

    /// Glyphs and tabs at 3:1, and the lines that carry meaning: the message bar's typing line is never the fainter of
    /// its two, and High Contrast's box rim and bar lines reach 3:1.
    @Test func portalGlyphsTabsAndLinesKeepTheirFloors() throws {
        for look in Self.portalLooks {
            let t = look.tokens, page = t.page.over(.white), bar = t.editor.over(page)
            #expect(Self.reads(t.composerGlyph, on: bar) >= 3, "\(look.name): the bar's glyphs")
            #expect(Self.reads(t.caret, on: bar) >= 3, "\(look.name): the caret")
            for ground in [t.sidebar.over(page), t.elevated.over(page), ThemeResolver.portalCanvas(dark: look.dark)] {
                #expect(Self.reads(t.tabIdle, on: ground) >= 3 && Self.reads(t.tabSelected, on: ground) >= 4.5, "\(look.name): tabs")
                #expect(t.tabSelected.over(ground).labDistance(to: t.tabIdle.over(ground)) >= 18, "\(look.name): the picked tab stands out")
            }
            let rest = try #require(t.composerRest, "\(look.name): Portal names the bar's resting line")
            #expect(Self.reads(t.composerBorder, on: bar) >= Self.reads(rest, on: bar), "\(look.name): typing is never fainter than rest")
            #expect(Self.reads(t.composerBorder, on: page) >= Self.reads(rest, on: page), "\(look.name): nor against the stage")
            if look.strong {
                #expect(Self.reads(t.meBorder, on: page) >= 3, "\(look.name): your message's rim")
                #expect(Self.reads(rest, on: bar) >= 3 && Self.reads(t.composerBorder, on: bar) >= 3, "\(look.name): the bar's lines")
                #expect(Self.reads(t.composerBorder, on: bar) > Self.reads(t.strokePrimary, on: bar), "\(look.name): typing leads every line")
            }
        }
    }

    /// Code is highlighted in GitHub's colours, as the desktop's is (components/chat/shiki-config.ts:9: github-light-default
    /// with its comment swap, :20, and github-dark-dimmed through the filter of styles.css:2567-2569). Nous and Hermes
    /// Portal get the same ones, each at 4.5:1 on the code card; only the dark comment (3.8:1 on the desktop) is moved.
    @MainActor @Test func portalCodeColoursAreTheDesktopsAndReadOnTheCodeCard() {
        let desktops: [(name: String, colour: UIColor, light: UInt32, dark: UInt32)] = [
            ("comment", SyntaxPalette.comment, 0x57606A, 0x6E7882), ("keyword", SyntaxPalette.keyword, 0xCF222E, 0xCF6C65),
            ("string", SyntaxPalette.string, 0x0A3069, 0x92BEE1), ("constant", SyntaxPalette.constant, 0x0550AE, 0x6EA6DD),
            ("entity", SyntaxPalette.entity, 0x953800, 0xD69359), ("function", SyntaxPalette.function, 0x8250DF, 0xC7B0DE),
            ("tag", SyntaxPalette.tag, 0x116329, 0x8BC68A), ("invalid", SyntaxPalette.invalid, 0x82071E, 0xDC8B84),
        ]
        func rgba(_ colour: UIColor, _ traits: UITraitCollection) -> RGBA {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
        }
        var painted: [String: [RGBA]] = [:]
        for id in ["nous", "portal"] {
            for strong in [false, true] {
                let set = ThemeResolver.resolve(ThemeState(skinID: id, desktopLook: true, highContrast: strong, uiScalePercent: 100))
                ThemeTable.$testSet.withValue(set) {
                    for dark in [false, true] {
                        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
                        let t = set.tokens(dark: dark)
                        let card = t.codeFillOnBubble.over(t.botBubble.over(t.page.over(.white)))
                        for kind in desktops {
                            let got = rgba(kind.colour, traits), name = "\(id) \(dark ? "dark" : "light")\(strong ? " high contrast" : "") \(kind.name)"
                            #expect(got.contrast(with: card) >= 4.5 - 0.01, "\(name) is \(got.contrast(with: card)) on the code card")
                            painted["\(dark) \(strong) \(kind.name)", default: []].append(got)
                            guard !strong, !(dark && kind.name == "comment") else { continue }
                            let own = RGBA(hex: dark ? kind.dark : kind.light)
                            #expect(abs(got.r - own.r) < 1 / 255 && abs(got.g - own.g) < 1 / 255 && abs(got.b - own.b) < 1 / 255, "\(name) is the desktop's own")
                        }
                    }
                }
            }
        }
        #expect(painted.count == 32 && painted.values.allSatisfy { $0.count == 2 && $0[0] == $0[1] }, "Nous and Hermes Portal paint the same code")
    }

    #if targetEnvironment(macCatalyst)
    /// On the Mac, Portal's frame is the desktop's window canvas and its card the stage, the same under Nous and Hermes
    /// Portal, and never the half-clear card. Every other look keeps the shell it had: the default skin its neutral
    /// frame and reply frost, a picked skin its own reply at 80 % / 92 % and its secondary stroke round the card.
    @MainActor @Test func theMacShellIsPortalsCanvasAndStageAndOtherLooksKeepTheirs() {
        func rgba(_ colour: UIColor, _ traits: UITraitCollection) -> RGBA {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
            return RGBA(unit: Double(r), Double(g), Double(b), Double(a))
        }
        func same(_ a: RGBA, _ b: RGBA) -> Bool {
            abs(a.r - b.r) < 0.5 / 255 && abs(a.g - b.g) < 0.5 / 255 && abs(a.b - b.b) < 0.5 / 255 && abs(a.a - b.a) < 0.002
        }
        func grey(_ level: Double, _ alpha: Double) -> RGBA { RGBA(level, level, level, alpha) }
        for id in ["nous", "portal"] {
            let set = ThemeResolver.resolve(ThemeState(skinID: id, desktopLook: true, highContrast: false, uiScalePercent: 100))
            ThemeTable.$testSet.withValue(set) {
                for dark in [false, true] {
                    let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
                    let canvas = ThemeResolver.portalCanvas(dark: dark), tokens = set.tokens(dark: dark), name = "\(id) dark \(dark)"
                    #expect(same(rgba(MacGlassShell.fallbackShellColor, traits), canvas), "\(name): the frame is the window canvas")
                    // Window Transparency lets the desktop show softly through Portal's navy/light frame veil.
                    #expect(same(rgba(MacGlassShell.glassVeilColor, traits), canvas.alpha(PortalChrome.frameVeil(dark: dark))), "\(name): the veil")
                    #expect(same(rgba(MacGlassShell.canvasBaseColor, traits), tokens.page), "\(name): the card is the stage")
                    #expect(same(rgba(MacGlassShell.canvasPageBarVeilColor, traits), canvas), "\(name): a page's band is the canvas")
                    #expect(same(rgba(MacGlassShell.canvasBorderColor, traits), tokens.strokeTertiary), "\(name): the frame's hairline")
                    #expect(!MacGlassShell.clearCanvas(traits), "\(name): never the half-clear card")
                }
            }
        }
        let lightTraits = UITraitCollection(userInterfaceStyle: .light), darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        ThemeTable.$testSet.withValue(ThemeResolver.resolve(.default)) {
            #expect(same(rgba(MacGlassShell.fallbackShellColor, lightTraits), grey(245, 1)) && same(rgba(MacGlassShell.fallbackShellColor, darkTraits), grey(14, 1)))
            #expect(same(rgba(MacGlassShell.glassVeilColor, lightTraits), grey(245, 0.92)) && same(rgba(MacGlassShell.glassVeilColor, darkTraits), grey(14, 0.8)))
            #expect(same(rgba(MacGlassShell.replyFrostColor, lightTraits), grey(247, 0.92)) && same(rgba(MacGlassShell.replyFrostColor, darkTraits), grey(27, 0.80)))
            #expect(rgba(MacGlassShell.replyFrostEdge, lightTraits).a == 0 && rgba(MacGlassShell.replyFrostEdge, darkTraits).a == 0)
        }
        let midnight = ThemeResolver.resolve(ThemeState(skinID: "midnight", desktopLook: false, highContrast: false, uiScalePercent: 100))
        ThemeTable.$testSet.withValue(midnight) {
            for (traits, share) in [(lightTraits, 0.92), (darkTraits, 0.80)] {
                let tokens = midnight.tokens(dark: traits.userInterfaceStyle == .dark)
                #expect(same(rgba(MacGlassShell.replyFrostColor, traits), tokens.botBubble.alpha(share)), "a picked skin's reply frost")
                #expect(same(rgba(MacGlassShell.replyFrostEdge, traits), tokens.strokeTertiary), "its whisper hairline")
                #expect(same(rgba(MacGlassShell.canvasBorderColor, traits), tokens.strokeSecondary), "its card's seam")
            }
        }
    }

    @Test func macGlassShellClearsWindowAppearanceInSystemMode() {
        #expect(MacGlassShell.nsAppearanceName(for: .unspecified) == nil)
        #expect(MacGlassShell.nsAppearanceName(for: .light) == "NSAppearanceNameAqua")
        #expect(MacGlassShell.nsAppearanceName(for: .dark) == "NSAppearanceNameDarkAqua")
    }

    @MainActor @Test func macNavigationBarPinFollowsAppearanceChanges() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        window.rootViewController = nav
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        window.updateTraitsIfNeeded()
        nav.view.layoutIfNeeded()
        nav.navigationBar.hqPinOwnStyle()
        #expect(nav.navigationBar.overrideUserInterfaceStyle == .dark)

        window.overrideUserInterfaceStyle = .light
        window.updateTraitsIfNeeded()
        UINavigationBar.hqSyncPinnedStyles(in: window)
        #expect(nav.navigationBar.overrideUserInterfaceStyle == .light)

        window.overrideUserInterfaceStyle = .dark
        window.updateTraitsIfNeeded()
        UINavigationBar.hqSyncPinnedStyles(in: window)
        #expect(nav.navigationBar.overrideUserInterfaceStyle == .dark)
    }
    #endif
}
