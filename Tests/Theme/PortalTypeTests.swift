// [portal] Portal is one look under two skins: Nous (the Hermes Look's default) and Hermes Portal resolve the same
// tokens, draw in the desktop app's Mona Sans at the desktop's weights, and take Portal's values where the default
// skin used to paint literals of its own. Every other Hermes Look skin, the OpenClaw Look and the Native Look keep the
// fonts and colours they had.

import CoreText
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

private let portalIDs = [SkinCatalog.defaultID, SkinCatalog.portalID]

private func state(_ skin: String, look: Bool = true, side: ThemeSide = .hermes, contrast: Bool = false) -> ThemeState {
    var state = ThemeState(skinID: skin, desktopLook: look, side: side)
    state.highContrast = contrast
    return state
}

private func themed<T>(_ state: ThemeState, _ body: () throws -> T) rethrows -> T {
    try ThemeTable.$testSet.withValue(ThemeResolver.resolve(state), operation: body)
}

/// Every state that is not Portal: each other Hermes skin in the look, Portal's two skins in the Native Look, and the
/// OpenClaw side with its look on.
private let otherStates: [(name: String, state: ThemeState)] = {
    let skins = SkinCatalog.all.filter { !portalIDs.contains($0.id) }.map { ("\($0.id) in the look", state($0.id)) }
    let native = portalIDs.map { ("\($0) in the Native Look", state($0, look: false)) }
    let openClaw = portalIDs.map { ("\($0) on the OpenClaw side", state($0, side: .openClaw)) }
        + [("OpenClaw's own skin in its look", state(SkinCatalog.openClawDefaultID, side: .openClaw))]
    return skins + native + openClaw
}()

private func width(_ text: String, _ font: UIFont) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: font]).width
}

/// The PostScript names of the fonts CoreText really draws `text` with, set in `font`.
private func drawnFonts(_ text: String, _ font: UIFont) -> [String] {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
    return (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).compactMap { run in
        let attributes = CTRunGetAttributes(run) as NSDictionary
        guard let drawn = attributes[kCTFontAttributeName as String] else { return nil }
        return CTFontCopyPostScriptName(drawn as! CTFont) as String
    }
}

private func components(_ colour: UIColor) -> [CGFloat] {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    colour.getRed(&r, green: &g, blue: &b, alpha: &a)
    return [r, g, b, a].map { ($0 * 1000).rounded() / 1000 }
}

@MainActor @Suite struct PortalOneLookTests {
    /// Field by field, so a failure names the token that differs.
    @Test func nousAndHermesPortalResolveEveryTokenFieldAlikeInTheHermesLook() {
        func fields(_ tokens: ThemeTokens?) -> [(String, String)] {
            guard let tokens else { return [] }
            return Mirror(reflecting: tokens).children.map { ($0.label ?? "?", String(describing: $0.value)) }
        }
        for contrast in [false, true] {
            let nous = ThemeResolver.resolve(state(SkinCatalog.defaultID, contrast: contrast))
            let portal = ThemeResolver.resolve(state(SkinCatalog.portalID, contrast: contrast))
            let pairs: [(String, ThemeTokens?, ThemeTokens?)] = [
                ("light", nous.light, portal.light), ("dark", nous.dark, portal.dark),
                ("Increase Contrast light", nous.systemContrastLight, portal.systemContrastLight),
                ("Increase Contrast dark", nous.systemContrastDark, portal.systemContrastDark),
            ]
            for (mode, a, b) in pairs {
                let left = fields(a), right = fields(b)
                #expect(left.count == right.count, "\(mode), high contrast \(contrast)")
                if a != nil { #expect(left.count > 40, "the token set is read field by field") }
                for (one, other) in zip(left, right) {
                    #expect(one.1 == other.1, "\(one.0), \(mode), high contrast \(contrast)")
                }
            }
            #expect(nous.forcedDark == portal.forcedDark)
            // What is drawn beside the tokens: the face, the corners, and the key every layout cache carries.
            #expect(nous.state.effectiveSansFamily == portal.state.effectiveSansFamily)
            #expect(nous.state.appliedBubbleCorners == portal.state.appliedBubbleCorners)
            #expect(nous.state.appliedComposerCorners == portal.state.appliedComposerCorners)
            #expect(nous.state.portalOwnShape == portal.state.portalOwnShape)
            #expect(nous.state.layoutSignature == portal.state.layoutSignature)
            #expect(nous.isPortalDesktop && portal.isPortalDesktop)
        }
    }

    /// The default skin's literal neutrals are drawn where they always were, and never in Portal.
    @Test func theDefaultSkinsLiteralNeutralsYieldToPortalAndNothingElse() {
        for id in portalIDs { #expect(!ThemeResolver.resolve(state(id)).usesDefaultNeutrals, "\(id) in the look") }
        for (name, other) in otherStates {
            let set = ThemeResolver.resolve(other)
            #expect(set.usesDefaultNeutrals == set.isDefaultSkin, "\(name)")
        }
        #expect(ThemeResolver.resolve(state(SkinCatalog.defaultID, look: false)).usesDefaultNeutrals)
        #expect(ThemeResolver.resolve(state(SkinCatalog.iosID, look: false)).usesDefaultNeutrals)
        #expect(!ThemeResolver.resolve(state("github", look: false)).usesDefaultNeutrals)
    }

    /// A reply's words are Portal's primary ink (`--portal-text-primary`, tokens/color.css:48; the desktop's reply
    /// prose sets no colour of its own, redesign.css:745-756) and a boxed reply its own `botBubble`, under either skin;
    /// the Native Look's default skin keeps its softened greys.
    @Test func replyInkAndTheBoxedReplyArePortalsTokensUnderEitherSkin() {
        for dark in [false, true] {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            for id in portalIDs {
                themed(state(id)) {
                    let tokens = ThemeTable.current.tokens(dark: dark)
                    #expect(components(ChatPalette.replyText.resolvedColor(with: traits)) == components(tokens.label.uiColor), "\(id) dark \(dark)")
                    #expect(components(ChatPalette.whisperBotBubble.resolvedColor(with: traits)) == components(tokens.botBubble.uiColor), "\(id) dark \(dark)")
                }
            }
            themed(state(SkinCatalog.defaultID, look: false)) {
                #expect(components(ChatPalette.replyText.resolvedColor(with: traits)) == components(UIColor(hex: dark ? 0xE3E3E3 : 0x262626)))
                #expect(components(ChatPalette.whisperBotBubble.resolvedColor(with: traits)) == components(UIColor(hex: dark ? 0x1B1B1B : 0xF7F7F7)))
            }
            // A skin that is not the default never had the greys.
            themed(state("github")) {
                let tokens = ThemeTable.current.tokens(dark: dark)
                #expect(components(ChatPalette.replyText.resolvedColor(with: traits)) == components(tokens.label.uiColor))
            }
        }
    }

    /// tokens/color.css:201, :230-236, :354-358; portal-floating.css:98; tokens/shape.css:52, :63.
    @Test func theMacsChromeSharesAreTheDesktopsInkSteps() {
        #expect(PortalChrome.railInk == 0.60 && PortalChrome.railHover == 0.07 && PortalChrome.railSelected == 0.10)
        // A bar button's glyph (portal-shell.css:694-707, :235-238; tokens/color.css:49, :369): the secondary ink
        // under the pointer, never the full ink; the full ink only selected or held.
        for dark in [false, true] {
            let secondary: CGFloat = dark ? 0.70 : 0.80
            #expect(PortalChrome.railGlyph(hovered: false, selected: false, pressed: false, dark: dark) == 0.60)
            #expect(PortalChrome.railGlyph(hovered: true, selected: false, pressed: false, dark: dark) == secondary)
            #expect(PortalChrome.railGlyph(hovered: false, selected: true, pressed: false, dark: dark) == 1)
            #expect(PortalChrome.railGlyph(hovered: true, selected: true, pressed: false, dark: dark) == 1)
            #expect(PortalChrome.railGlyph(hovered: false, selected: false, pressed: true, dark: dark) == 1, "held without the pointer over it")
            #expect(PortalChrome.railGlyph(hovered: true, selected: false, pressed: true, dark: dark) == 1)
        }
        #expect(PortalChrome.pressed(dark: true) == 0.10 && PortalChrome.pressed(dark: false) == 0.08)
        #expect(PortalChrome.tabInk == 0.72 && PortalChrome.tabInkActive == 0.90)
        #expect(PortalChrome.tabHover == 0.05 && PortalChrome.tabSelected == 0.10)
        #expect(PortalChrome.rowSelected == 0.10)
        let set = ThemeResolver.resolve(state(SkinCatalog.portalID))
        // A popover's line: ink 14 % in dark, ink 10 % in light.
        #expect(PortalChrome.popoverEdge(set.dark, dark: true) == set.dark.label.faded(14))
        #expect(PortalChrome.popoverEdge(set.light, dark: false) == set.light.label.faded(10))
        let dark = PortalChrome.popoverShadow(dark: true), light = PortalChrome.popoverShadow(dark: false)
        #expect(dark.opacity == 0.5 && light.opacity == 0.08)
        #expect(dark.offset == CGSize(width: 0, height: 8) && dark.radius == 12 && light.radius == 12)
    }

    #if targetEnvironment(macCatalyst)
    /// A chosen row is the desktop's neutral tenth of the ink under either skin, not the default skin's wash nor a
    /// skin's accent tint.
    @Test func aChosenRowOnTheMacIsPortalsNeutralSelectionUnderEitherSkin() {
        for dark in [false, true] {
            let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
            for id in portalIDs {
                themed(state(id)) {
                    let ink = ThemeTable.current.tokens(dark: dark).label.uiColor.withAlphaComponent(PortalChrome.rowSelected)
                    #expect(components(MacSelection.accent.resolvedColor(with: traits)) == components(ink), "\(id) dark \(dark)")
                }
            }
        }
    }
    #endif
}

@MainActor @Suite struct PortalTypeTests {
    private static func faces() -> [(String, UIFont)] {
        let style = ChatStyle.make(category: .large)
        return [("preferred body", HQFont.preferred(.body)), ("preferred headline", HQFont.preferred(.headline)),
                ("system", HQFont.system(ofSize: 15)), ("system semibold", HQFont.system(ofSize: 15, weight: .semibold)),
                ("face", HQFont.face(ofSize: 15)), ("monoDigit", HQFont.monoDigit(ofSize: 13)),
                ("monoDigitFace", HQFont.monoDigitFace(ofSize: 13)), ("chat body", style.body), ("chat bold", style.bodyBold),
                ("chat italic", style.bodyItalic), ("chat table", style.table), ("chat time", style.time),
                ("chat heading", style.headings[0]),
                // The accessibility font factory (App/Kit/Accessibility/HQFont.swift).
                ("scaled", HQFont.scaled(13, like: .footnote)), ("scaled medium, capped", HQFont.scaled(15, weight: .medium, like: .body, cap: 22)),
                ("digits", HQFont.digits(13, like: .footnote)), ("style", HQFont.style(.caption1)),
                ("style headline", HQFont.style(.headline)), ("style semibold, capped", HQFont.style(.subheadline, weight: .semibold, cap: 22))]
    }

    /// The Mona Sans weight SwiftUI really resolves a font to (nil: not Mona Sans).
    private static func axis(_ font: Font) -> CGFloat? {
        HQFont.portalWeight(of: font.resolve(in: EnvironmentValues().fontResolutionContext).ctFont as UIFont)
    }

    private static func resolved(_ font: Font) -> UIFont {
        font.resolve(in: EnvironmentValues().fontResolutionContext).ctFont as UIFont
    }

    @Test func monaSansIsPortalsFaceInEveryFontTheLookMakes() {
        #expect(Skin.portalSansFamily == "Mona Sans")
        for id in portalIDs {
            #expect(state(id).effectiveSansFamily == Skin.portalSansFamily)
            // No skin names the face: it comes with Portal, so the two skins cannot differ by it.
            #expect(SkinCatalog.skin(id)?.sansFamily == nil)
            themed(state(id)) {
                for (name, font) in Self.faces() { #expect(font.familyName == Skin.portalSansFamily, "\(id): \(name) is \(font.fontName)") }
                // Code stays the system monospace.
                #expect(HQFont.mono(ofSize: 13).familyName != Skin.portalSansFamily)
            }
        }
    }

    /// The fonts every other state had before Portal: the system's (the system monospace in a monospaced skin), and
    /// the system's fixed-width digits.
    @Test func everyStateThatIsNotPortalDrawsTheFontsItAlwaysDid() {
        for (name, other) in otherStates {
            #expect(other.effectiveSansFamily == other.skin.sansFamily, "\(name)")
            themed(other) {
                for (label, font) in Self.faces() { #expect(font.familyName != Skin.portalSansFamily, "\(name): \(label)") }
                // The accessibility factory makes the system fonts it always did, written out again here.
                let scale = HQFont.scale
                let scaled = HQFont.scaled(15, weight: .medium, like: .body)
                #expect(scaled == MacTypeSteps.font(UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: HQFont.legible(15) * scale, weight: .medium))), "\(name)")
                let counted = HQFont.digits(13, weight: .semibold, like: .footnote)
                #expect(counted == MacTypeSteps.font(UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedDigitSystemFont(ofSize: HQFont.legible(13) * scale, weight: .semibold))), "\(name)")
                let own = UIFont.preferredFont(forTextStyle: HQFont.legibleStyle(.subheadline))
                #expect(HQFont.style(.subheadline, weight: .semibold) == MacTypeSteps.font(.systemFont(ofSize: own.pointSize * scale, weight: .semibold)), "\(name)")
                #expect(HQFont.style(.subheadline) == (scale == 1 ? own : MacTypeSteps.font(own.withSize(own.pointSize * scale))), "\(name)")
                // Bold Text is iOS's to draw outside Portal: nothing the app makes changes with it.
                let plain = HQFont.$testBoldText.withValue(false) { [HQFont.preferred(.body), HQFont.system(ofSize: 15, weight: .semibold), HQFont.scaled(13, like: .footnote)] }
                let bolded = HQFont.$testBoldText.withValue(true) { [HQFont.preferred(.body), HQFont.system(ofSize: 15, weight: .semibold), HQFont.scaled(13, like: .footnote)] }
                #expect(plain == bolded, "\(name)")
                #expect(!HQFont.sansStepsItself && HQFont.drawnSans(.regular, bold: true) == .semibold, "\(name): the app still steps what it draws")
                #expect(HQAccessibility.boldProbeFont == HQFont.system(ofSize: 17), "\(name): the probe is the app's own text, as before")
                // SwiftUI: a weight asked of the factory is the chained modifier it replaced, the very same font.
                #expect(Font.hq(.footnote, weight: .semibold) == Font.hq(.footnote).weight(.semibold), "\(name)")
                #expect(Font.hq(.body, weight: .regular) == Font.hq(.body).weight(.regular), "\(name)")
                #expect(Font.hqMono(.caption) == Font.hq(.caption).monospaced(), "\(name)")
                #expect(Font.hqMono(.body, weight: .medium) == Font.hq(.body).monospaced().weight(.medium), "\(name)")
                let made = HQFont.preferred(.subheadline)
                #expect(Font.hqWeighted(made, .medium) == Font(made as CTFont).weight(.medium), "\(name)")
                #expect(!Font.hqPortalSans && Self.axis(.hq(.body, weight: .semibold)) == nil, "\(name)")
                let mono = other.skin.usesMonospacedUI
                let system = HQFont.system(ofSize: 15, weight: .semibold)
                #expect(system == (mono ? UIFont.monospacedSystemFont(ofSize: system.pointSize, weight: .semibold)
                                        : UIFont.systemFont(ofSize: system.pointSize, weight: .semibold)), "\(name)")
                let face = HQFont.face(ofSize: 15)
                #expect(face == (mono ? UIFont.monospacedSystemFont(ofSize: face.pointSize, weight: .regular)
                                      : UIFont.systemFont(ofSize: face.pointSize, weight: .regular)), "\(name)")
                let digits = HQFont.monoDigit(ofSize: 13)
                #expect(digits == (mono ? UIFont.monospacedSystemFont(ofSize: digits.pointSize, weight: .regular)
                                        : UIFont.monospacedDigitSystemFont(ofSize: digits.pointSize, weight: .regular)), "\(name)")
                let digitFace = HQFont.monoDigitFace(ofSize: 13)
                #expect(digitFace == (mono ? UIFont.monospacedSystemFont(ofSize: digitFace.pointSize, weight: .regular)
                                           : UIFont.monospacedDigitSystemFont(ofSize: digitFace.pointSize, weight: .regular)), "\(name)")
            }
        }
    }

    /// app/redesign/tokens/type.css:81-89: light 300, regular 500, medium and semibold 600, bold 700.
    @Test func monaSansIsDrawnAtTheDesktopsWeights() {
        let steps: [(UIFont.Weight, CGFloat)] = [(.ultraLight, 300), (.thin, 300), (.light, 300), (.regular, 500), (.medium, 600),
                                                 (.semibold, 600), (.bold, 700), (.heavy, 700), (.black, 700)]
        for (weight, axis) in steps {
            #expect(HQFont.portalWeight(weight) == axis)
            #expect(HQFont.portalWeight(of: HQFont.portalSans(size: 15, weight: weight)) == axis, "weight \(weight.rawValue)")
        }
        #expect(HQFont.portalWeight(of: UIFont.systemFont(ofSize: 15)) == nil)
        themed(state(SkinCatalog.defaultID)) {
            let style = ChatStyle.make(category: .large, bold: false)
            #expect(HQFont.portalWeight(of: style.body) == 500)
            #expect(HQFont.portalWeight(of: style.bodyBold) == 600)
            #expect(HQFont.portalWeight(of: style.headings[0]) == 600)
            #expect(HQFont.portalWeight(of: HQFont.preferred(.headline)) == 600)
            #expect(HQFont.portalWeight(of: ChatStyle.weighted(style.body, .medium)) == 600)
            #expect(HQFont.portalWeight(of: ChatStyle.weighted(style.body, .bold)) == 700)
        }
    }

    /// SwiftUI: `.weight`, `.bold()` and `.fontWeight` do not move the axis of a font made from Mona Sans, so a weight
    /// is asked of the factory, which makes the face at the desktop's step for it, the step UIKit text gets.
    @Test func swiftUIWeightsReachMonaSansAxis() {
        for id in portalIDs {
            themed(state(id)) {
                HQFont.$testBoldText.withValue(false) {
                    #expect(Font.hqPortalSans)
                    #expect(Self.axis(.hq(.body)) == 500 && Self.axis(.hq(.headline)) == 600, "\(id)")
                    let steps: [(Font.Weight, CGFloat)] = [(.ultraLight, 300), (.light, 300), (.regular, 500), (.medium, 600),
                                                           (.semibold, 600), (.bold, 700), (.heavy, 700), (.black, 700)]
                    for (weight, want) in steps {
                        #expect(Self.axis(.hq(.subheadline, weight: weight)) == want, "\(id): hq \(weight)")
                        #expect(Self.axis(.hqSystem(size: 13, weight: weight)) == want, "\(id): hqSystem(size:) \(weight)")
                        #expect(Self.axis(.hqSystem(.footnote, weight: weight)) == want, "\(id): hqSystem(style) \(weight)")
                        #expect(Self.axis(.hqWeighted(HQFont.preferred(.subheadline), weight)) == want, "\(id): hqWeighted \(weight)")
                    }
                    // The same step UIKit draws for the same role, at the same size.
                    #expect(Self.axis(.hq(.subheadline, weight: .semibold)) == HQFont.portalWeight(of: HQFont.face(ofSize: 13, weight: .semibold)))
                    #expect(Self.resolved(.hq(.subheadline, weight: .semibold)).pointSize == Self.resolved(.hq(.subheadline)).pointSize)
                    #expect(Self.resolved(.hq(.subheadline, weight: .semibold)).pointSize == HQFont.preferred(.subheadline).pointSize)
                    // A font kept with its figures and slant keeps them at the new weight.
                    let slanted = HQFont.portalSans(size: 13, weight: .regular, tabular: true, italic: true)
                    let heavier = Self.resolved(.hqWeighted(slanted, .semibold))
                    #expect(HQFont.portalWeight(of: heavier) == 600 && HQFont.hasFixedFigures(heavier) && HQFont.isItalic(heavier))
                }
            }
        }
    }

    /// Keys, commands and ids: `.monospaced()` on Mona Sans fell out of the family (to Menlo, in bold on the Mac).
    /// Portal asks its mono by name, as UIKit's code does: the desktop's JetBrains Mono (`HQFont.monoBase`).
    @Test func swiftUIMonospaceIsTheDesktopsMonoInPortal() {
        for id in portalIDs {
            themed(state(id)) {
                for font in [Font.hqMono(.footnote), Font.hqMono(.body, weight: .semibold)] {
                    let drawn = Self.resolved(font)
                    #expect(drawn.fontDescriptor.symbolicTraits.contains(.traitMonoSpace), "\(id): \(drawn.fontName)")
                    #expect(drawn.familyName == HQFont.portalMonoFamily, "\(id): \(drawn.fontName)")
                }
                #expect(Font.hqMono(.footnote) == Font.hqSystem(.footnote, design: .monospaced))
                #expect(Font.hqMono(.body, weight: .semibold) == Font.hqSystem(.body, design: .monospaced, weight: .semibold))
                #expect(Self.resolved(.hqMono(.footnote)).pointSize == HQFont.preferred(.footnote).pointSize, "\(id): the look's size")
            }
        }
    }

    /// iOS makes its own fonts heavier under Bold Text and leaves a bundled face alone, so Portal steps Mona Sans one
    /// step up the desktop's ladder itself (app/redesign/tokens/type.css:81-89), once, for UIKit and SwiftUI alike.
    @Test func boldTextStepsMonaSansOneDesktopStepAndNeverTwo() {
        let ladder: [(UIFont.Weight, CGFloat, CGFloat)] = [(.light, 300, 500), (.regular, 500, 600), (.medium, 600, 700),
                                                           (.semibold, 600, 700), (.bold, 700, 800), (.black, 700, 800)]
        for (weight, plain, bold) in ladder {
            #expect(HQFont.portalWeight(weight, bold: false) == plain && HQFont.portalWeight(weight, bold: true) == bold, "\(weight.rawValue)")
            #expect(HQFont.$testBoldText.withValue(true) { HQFont.portalWeight(of: HQFont.portalSans(size: 15, weight: weight)) } == bold)
        }
        for id in portalIDs {
            themed(state(id)) {
                // `bold: true` is the launch override (`-HQA11yBoldText`): the app steps the weights it draws itself.
                // Mona Sans is not among them: it takes its own step and no second one. On a real phone the system
                // has bolded its own fonts, so the app steps nothing (`bold: false`): Mona Sans comes out the same.
                let off = HQFont.$testBoldText.withValue(false) { ChatStyle.make(category: .large, bold: false) }
                let on = HQFont.$testBoldText.withValue(true) { ChatStyle.make(category: .large, bold: true) }
                let real = HQFont.$testBoldText.withValue(true) { ChatStyle.make(category: .large, bold: false) }
                #expect(HQFont.portalWeight(of: off.body) == 500 && HQFont.portalWeight(of: off.bodyBold) == 600)
                #expect(HQFont.portalWeight(of: off.headings[0]) == 600 && HQFont.portalWeight(of: off.errorTitle) == 600)
                #expect(HQFont.portalWeight(of: off.time) == 500 && HQFont.portalWeight(of: off.tableBold) == 600)
                for (name, style) in [("override", on), ("real setting", real)] {
                    #expect(HQFont.portalWeight(of: style.body) == 600, "\(id) \(name)")
                    #expect(HQFont.portalWeight(of: style.bodyBold) == 700, "\(id) \(name)")
                    #expect(HQFont.portalWeight(of: style.bodyBoldItalic) == 700 && HQFont.isItalic(style.bodyBoldItalic), "\(id) \(name)")
                    #expect(HQFont.portalWeight(of: style.headings[0]) == 700 && HQFont.portalWeight(of: style.errorTitle) == 700, "\(id) \(name)")
                    #expect(HQFont.portalWeight(of: style.time) == 600 && HQFont.portalWeight(of: style.tableBold) == 700, "\(id) \(name)")
                    let slash = HQFont.$testBoldText.withValue(true) { style.forSlashMarkdown() }
                    #expect(HQFont.portalWeight(of: slash.bodyBold) == 800 && HQFont.portalWeight(of: slash.headings[0]) == 700, "\(id) \(name)")
                    #expect(width("Hamburgefonstiv", style.body) > width("Hamburgefonstiv", off.body), "\(id) \(name): heavier is wider")
                    #expect(style.body.pointSize == off.body.pointSize, "\(id) \(name)")
                }
                // Code is the system monospace: the app's own step for it is kept under the override.
                func trait(_ font: UIFont) -> CGFloat { ((font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat) ?? 0 }
                #expect(trait(on.code) > trait(off.code) && trait(real.code) == trait(off.code))
                HQFont.$testBoldText.withValue(true) {
                    #expect(HQFont.portalWeight(of: HQFont.preferred(.body)) == 600 && HQFont.portalWeight(of: HQFont.preferred(.headline)) == 700)
                    #expect(HQFont.portalWeight(of: HQFont.system(ofSize: 15)) == 600 && HQFont.portalWeight(of: HQFont.monoDigit(ofSize: 13)) == 600)
                    #expect(HQFont.portalWeight(of: HQFont.scaled(13, like: .footnote)) == 600 && HQFont.portalWeight(of: HQFont.style(.headline)) == 700)
                    #expect(HQFont.portalWeight(of: ChatStyle.weighted(HQFont.preferred(.body), .bold)) == 800)
                    // The cards that step their own drawn weights hand Mona Sans the weight as it is.
                    #expect(HQFont.sansStepsItself && HQFont.drawnSans(.regular, bold: true) == .regular && HQFont.drawnSans(.semibold, bold: true) == .semibold)
                    // SwiftUI text takes the same step, through the same maker.
                    #expect(Self.axis(.hq(.body)) == 600 && Self.axis(.hq(.body, weight: .semibold)) == 700 && Self.axis(.hq(.headline)) == 700)
                    #expect(Self.axis(.hqSystem(size: 13)) == 600 && Self.axis(.hqWeighted(HQFont.preferred(.body), .medium)) == 700)
                    // A heading's emphasis is still "no lighter than the target": both sides of that test are stepped.
                    let rendered = MarkdownRenderer.render("# A **strong** word", style: ChatStyle.make(category: .large, bold: false))
                    if case .text(let text) = rendered.blocks.first {
                        let at = (text.string as NSString).range(of: "strong").location
                        #expect((text.attribute(.font, at: at, effectiveRange: nil) as? UIFont).flatMap(HQFont.portalWeight(of:)) == 700)
                    } else { Issue.record("expected a heading") }
                }
            }
        }
    }

    /// Whether the system has already bolded its fonts is asked of the system's own font. Mona Sans's regular (axis
    /// 500) reads as heavier than regular by its trait, which read as "already bold" and switched Bold Text off.
    @Test func theBoldTextProbeIsTheSystemsFontInPortal() {
        for id in portalIDs {
            themed(state(id)) {
                HQFont.$testBoldText.withValue(false) {
                    #expect(HQAccessibility.fontIsAlreadyBold(HQFont.system(ofSize: 17)), "\(id): why the look's own face cannot be asked")
                    let probe = HQAccessibility.boldProbeFont
                    #expect(probe.familyName != Skin.portalSansFamily && probe == UIFont.systemFont(ofSize: 17), "\(id)")
                    // So the flag is the system's answer, and with the system's font regular Bold Text has its effect.
                    let bolded = HQAccessibility.fontIsAlreadyBold(UIFont.systemFont(ofSize: 17))
                    #expect(HQAccessibility.fontIsAlreadyBold(probe) == bolded, "\(id)")
                    #expect(HQAccessibility.stepsDrawnWeights(boldText: true, systemBoldsFonts: HQAccessibility.fontIsAlreadyBold(probe)) == !bolded, "\(id)")
                }
            }
        }
    }

    /// The accessibility font factory in Portal: Mona Sans at the desktop's weight, the sizes it always made, figures
    /// of one width for `digits`, and the system's own face for a design asked by name.
    @Test func theAccessibilityFontFactoryIsMonaSansInPortalAtTheSizesItAlwaysMade() {
        let other = state("github")
        for id in portalIDs {
            themed(state(id)) {
                HQFont.$testBoldText.withValue(false) {
                    #expect(HQFont.portalWeight(of: HQFont.scaled(13, like: .footnote)) == 500)
                    #expect(HQFont.portalWeight(of: HQFont.scaled(13, weight: .medium, like: .footnote, cap: 20)) == 600)
                    #expect(HQFont.portalWeight(of: HQFont.scaled(13, weight: .bold, like: .footnote)) == 700)
                    #expect(HQFont.portalWeight(of: HQFont.style(.body)) == 500 && HQFont.portalWeight(of: HQFont.style(.headline)) == 600)
                    #expect(HQFont.portalWeight(of: HQFont.style(.caption1, weight: .semibold, cap: 17)) == 600)
                    let digits = HQFont.digits(13, weight: .semibold, like: .footnote)
                    #expect(HQFont.portalWeight(of: digits) == 600 && HQFont.hasFixedFigures(digits))
                    #expect(abs(width("1111", digits) - width("0000", digits)) < 0.01 && abs(width("11:11", digits) - width("00:00", digits)) < 0.01)
                    // A design asked by name is the system's; code is the desktop's mono at the size any skin draws.
                    for design in [UIFontDescriptor.SystemDesign.rounded, .serif] {
                        #expect(HQFont.scaled(13, like: .footnote, design: design).familyName != Skin.portalSansFamily, "\(id): \(design.rawValue)")
                        #expect(HQFont.scaled(13, like: .footnote, design: design) == themed(other) { HQFont.scaled(13, like: .footnote, design: design) })
                    }
                    for mono in [HQFont.scaled(13, like: .footnote, design: .monospaced), HQFont.mono(13, like: .footnote)] {
                        #expect(mono.familyName == HQFont.portalMonoFamily, "\(id): \(mono.fontName)")
                    }
                    #expect(HQFont.mono(13, like: .footnote).pointSize == themed(other) { HQFont.mono(13, like: .footnote) }.pointSize)
                    #expect(HQFont.scaled(13, like: .footnote, design: .monospaced).pointSize
                            == themed(other) { HQFont.scaled(13, like: .footnote, design: .monospaced) }.pointSize)
                    // The same sizes as any other skin in the look, at every text size: only the face is swapped.
                    for category in [UIContentSizeCategory.extraSmall, .large, .extraExtraExtraLarge, .accessibilityExtraLarge] {
                        let sizes = [HQFont.scaled(13, like: .footnote, category: category).pointSize, HQFont.scaled(15, like: .body, cap: 22, category: category).pointSize,
                                     HQFont.digits(11, like: .caption2, cap: 16, category: category).pointSize, HQFont.style(.subheadline, category: category).pointSize,
                                     HQFont.style(.caption1, weight: .medium, cap: 17, category: category).pointSize]
                        let were = themed(other) {
                            [HQFont.scaled(13, like: .footnote, category: category).pointSize, HQFont.scaled(15, like: .body, cap: 22, category: category).pointSize,
                             HQFont.digits(11, like: .caption2, cap: 16, category: category).pointSize, HQFont.style(.subheadline, category: category).pointSize,
                             HQFont.style(.caption1, weight: .medium, cap: 17, category: category).pointSize]
                        }
                        #expect(sizes == were, "\(id): \(category.rawValue)")
                        #expect(HQFont.scaled(13, weight: .medium, like: .footnote, category: category).familyName == Skin.portalSansFamily)
                        #expect(HQFont.portalWeight(of: HQFont.scaled(13, weight: .medium, like: .footnote, category: category)) == 600, "\(category.rawValue): the weight is kept through the scaling")
                    }
                }
            }
        }
    }

    /// The face's own figures are proportional; the desktop asks for `tabular-nums` where numbers line up
    /// (redesign.css:967, portal-composer.css:1418, portal-shell.css:528).
    @Test func portalDigitFontsHaveFiguresOfOneWidth() {
        for id in portalIDs {
            themed(state(id)) {
                let style = ChatStyle.make(category: .large, bold: false)
                let fixed: [(String, UIFont)] = [("monoDigit", HQFont.monoDigit(ofSize: 13)), ("monoDigit semibold", HQFont.monoDigit(ofSize: 13, weight: .semibold)),
                                                 ("monoDigitFace", HQFont.monoDigitFace(ofSize: 13)), ("table", style.table), ("table bold", style.tableBold),
                                                 ("time", style.time), ("day", style.day), ("tool meta", style.toolMeta)]
                for (name, font) in fixed {
                    #expect(font.familyName == Skin.portalSansFamily, "\(id): \(name)")
                    #expect(abs(width("1111", font) - width("0000", font)) < 0.01, "\(id): \(name) 1111 \(width("1111", font)) 0000 \(width("0000", font))")
                    #expect(abs(width("11:11", font) - width("00:00", font)) < 0.01, "\(id): \(name)")
                }
                // The measure can tell: the same face without the feature sets a 1 narrower than a 0.
                #expect(width("0000", style.body) - width("1111", style.body) > 1)
                // Its weight is kept through the feature.
                #expect(HQFont.portalWeight(of: style.time) == 500 && HQFont.portalWeight(of: style.tableBold) == 600)
                // Emphasis in a table cell keeps the cell's figures in line, slanted or not.
                let strong = ChatStyle.weighted(style.table, .semibold)
                #expect(HQFont.hasFixedFigures(strong) && abs(width("1111", strong) - width("0000", strong)) < 0.01)
                #expect(HQFont.portalWeight(of: strong) == 600 && !HQFont.hasFixedFigures(style.body))
                let slanted = HQFont.portalItalic(style.table)
                #expect(slanted.map(HQFont.hasFixedFigures) == true && slanted.map(HQFont.isItalic) == true)
            }
        }
    }

    /// Mona Sans has no italic face: an italic is the face slanted, at the weight it had.
    @Test func portalItalicsAreSlantedAndKeepTheirWeight() {
        #expect(abs(HQFont.portalObliqueSkew - 0.2493) < 0.0001)   // tan 14°, CSS's synthesized oblique
        #expect(HQFont.portalItalic(UIFont.systemFont(ofSize: 15)) == nil)
        for id in portalIDs {
            themed(state(id)) {
                let style = ChatStyle.make(category: .large, bold: false)
                #expect(!HQFont.isItalic(style.body) && !HQFont.isItalic(style.bodyBold))
                let italics: [(String, UIFont, CGFloat)] = [
                    ("italic", style.bodyItalic, 500), ("bold italic", style.bodyBoldItalic, 600),
                    ("weighted italic", ChatStyle.weighted(style.bodyItalic, .medium), 600),
                    ("a prompt's italic", PromptFonts.italic(.body, .large), 500),
                    ("a slash command's italic", style.forSlashMarkdown().bodyItalic, 500),
                    ("built italic", HQFont.portalSans(size: 15, weight: .regular, italic: true), 500),
                ]
                for (name, font, axis) in italics {
                    #expect(HQFont.isItalic(font), "\(id): \(name)")
                    #expect(abs(CTFontGetMatrix(font as CTFont).c - HQFont.portalObliqueSkew) < 0.0001, "\(id): \(name)")
                    #expect(font.familyName == Skin.portalSansFamily && HQFont.portalWeight(of: font) == axis, "\(id): \(name)")
                }
                #expect(style.bodyItalic != style.body && style.bodyItalic.pointSize == style.body.pointSize)
                // Slanting twice is slanting once.
                #expect(HQFont.portalItalic(style.bodyItalic) == style.bodyItalic)
                // A slanted font resized (the Mac's chat text size) is still slanted, at its weight.
                let resized = style.bodyItalic.withSize(20)
                #expect(HQFont.isItalic(resized) && HQFont.portalWeight(of: resized) == 500)
                // Emphasis inside an italic table cell or heading stays italic.
                let rendered = MarkdownRenderer.render("# A *slanted* word", style: style)
                guard case .text(let text) = rendered.blocks.first else { Issue.record("expected a heading"); return }
                let at = (text.string as NSString).range(of: "slanted").location
                let font = text.attribute(.font, at: at, effectiveRange: nil) as? UIFont
                #expect(font.map(HQFont.isItalic) == true && font?.familyName == Skin.portalSansFamily)
            }
        }
        // Any other state's italic is the system's own, by its trait.
        themed(state("github")) {
            let style = ChatStyle.make(category: .large, bold: false)
            #expect(style.bodyItalic.fontDescriptor.symbolicTraits.contains(.traitItalic))
            #expect(CTFontGetMatrix(style.bodyItalic as CTFont).c == 0)
        }
    }

    /// components/assistant-ui/thread/redesign.css:820-826: `font-style: normal` behind the quote's bar.
    @Test func aQuoteIsUprightInPortalAndItalicEverywhereElse() {
        func quoteFont(_ state: ThemeState) -> UIFont? {
            themed(state) {
                let rendered = MarkdownRenderer.render("> quoted words", style: ChatStyle.make(category: .large, bold: false))
                guard case .quote(let text, nil) = rendered.blocks.last, text.length > 0 else { return nil }
                return text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            }
        }
        for id in portalIDs { #expect(quoteFont(state(id)).map(HQFont.isItalic) == false, "\(id)") }
        // A monospaced skin's quotes were never slanted (the renderer leaves monospace upright).
        for (name, other) in otherStates where !other.skin.usesMonospacedUI {
            #expect(quoteFont(other).map(HQFont.isItalic) == true, "\(name)")
        }
    }

    /// Mona Sans has no Cyrillic or Greek: those words are drawn by the system font, as before Portal, and Latin by
    /// Mona Sans. (Of Greek the file has only the two signs μ and π, so the Greek word here has neither.)
    @Test func scriptsMonaSansLacksFallToTheSystemFont() {
        themed(state(SkinCatalog.defaultID)) {
            for font in [HQFont.preferred(.body), HQFont.monoDigit(ofSize: 13), ChatStyle.make(category: .large).bodyItalic] {
                #expect(drawnFonts("Hermes", font).allSatisfy { $0.contains("Mona") }, "\(drawnFonts("Hermes", font))")
                for words in ["Привет", "Ελλάδα"] {
                    let drawn = drawnFonts(words, font)
                    #expect(!drawn.isEmpty && drawn.allSatisfy { $0.hasPrefix(".SF") }, "\(words): \(drawn)")
                }
            }
        }
    }

    /// The desktop's transcript leading (redesign.css:19, :86, :564), and no line pitch under the taller face's own.
    @Test func portalTextStandsOnTheDesktopsLeading() {
        for id in portalIDs {
            themed(state(id)) {
                let style = ChatStyle.make(category: .large, bold: false)
                #expect(style.bodyLineHeight == (style.body.pointSize * 1.6).rounded(.up))
                #expect(style.bodyLineHeight >= style.body.lineHeight.rounded(.up))
                #expect(style.timeLineHeight >= style.time.lineHeight.rounded(.up))
                #expect(style.tableLineHeight >= style.table.lineHeight.rounded(.up))
                let slash = style.forSlashMarkdown()
                #expect(slash.bodyLineHeight >= slash.body.lineHeight.rounded(.up))
            }
        }
        for (name, other) in otherStates {
            themed(other) {
                let style = ChatStyle.make(category: .large, bold: false)
                #expect(style.bodyLineHeight == (style.body.pointSize * (DeviceWord.isMac ? 1.45 : 1.36)).rounded(.up), "\(name)")
                #expect(style.timeLineHeight == (style.time.pointSize * 1.15).rounded(.up), "\(name)")
            }
        }
    }

    /// The face changes with the look, the skin and the account's side, so the key of every layout and chat-style
    /// cache changes with it and no font made for one outlives a switch to another.
    @Test func layoutAndChatStyleCachesAreKeyedByTheFaceDrawn() {
        // Corners moved to 8 pt on both, so the corners are the same and the face alone tells the two apart.
        func moved(_ state: ThemeState) -> ThemeState { var state = state; state.desktopRadius = 8; return state }
        let hermes = moved(state(SkinCatalog.defaultID)), openClaw = moved(state(SkinCatalog.defaultID, side: .openClaw))
        #expect(hermes.appliedBubbleCorners == openClaw.appliedBubbleCorners && hermes.portalOwnShape == openClaw.portalOwnShape)
        #expect(hermes.skin.accentReadsAsText == openClaw.skin.accentReadsAsText)
        #expect(hermes.layoutSignature != openClaw.layoutSignature)
        #expect(moved(state(SkinCatalog.portalID)).layoutSignature != moved(state("github")).layoutSignature)
        #expect(moved(state(SkinCatalog.portalID)).layoutSignature == hermes.layoutSignature)

        let portalBody = themed(hermes) { ChatStyleCache.shared.style(for: .large).body }
        let openClawBody = themed(openClaw) { ChatStyleCache.shared.style(for: .large).body }
        let githubBody = themed(moved(state("github"))) { ChatStyleCache.shared.style(for: .large).body }
        let backBody = themed(hermes) { ChatStyleCache.shared.style(for: .large).body }
        #expect(portalBody.familyName == Skin.portalSansFamily && backBody.familyName == Skin.portalSansFamily)
        #expect(openClawBody.familyName != Skin.portalSansFamily && githubBody.familyName != Skin.portalSansFamily)
    }

    /// A slash command's title in the message bar's drawer is built from the same family as the rows beside it.
    @Test func theOneFamilyFunctionServesEveryBuilder() {
        for id in portalIDs {
            themed(state(id)) {
                let family = ThemeTable.current.state.effectiveSansFamily
                #expect(HQFont.face(size: 15, weight: .semibold, family: family).familyName == Skin.portalSansFamily)
                #expect(HQFont.face(size: 15, weight: .semibold, family: family) == HQFont.face(ofSize: 15, weight: .semibold))
            }
        }
        // Outside Portal the family is the skin's: nil is the system font, the monospaced one the system monospace.
        #expect(HQFont.face(size: 15, weight: .regular, family: nil) == UIFont.systemFont(ofSize: 15))
        #expect(HQFont.face(size: 15, weight: .regular, family: Skin.monospacedFamily) == UIFont.monospacedSystemFont(ofSize: 15, weight: .regular))
    }
}
