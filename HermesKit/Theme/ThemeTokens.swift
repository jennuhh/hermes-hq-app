// desktoplook: one resolved colour set per mode, and the resolver that makes it from the theme state
// (spec 3x-desktoplook §4.3, §5.1, §5.5, §6). Pure and nonisolated; unit tested.

import Foundation

nonisolated struct ThemeTokens: Sendable, Hashable {
    var page: RGBA
    var label: RGBA
    var label2: RGBA
    var label3: RGBA
    var tint: RGBA
    var tintText: RGBA
    var onTint: RGBA
    var separator: RGBA
    var fill1: RGBA
    var fill2: RGBA
    var fill2OnPage: RGBA
    var fill3: RGBA
    var fill4: RGBA
    var cellPressed: RGBA
    var groupedCard: RGBA
    var lifted: RGBA
    var searchFill: RGBA
    var orange: RGBA
    var red: RGBA
    var alertRed: RGBA
    var green: RGBA
    var muted: RGBA
    var botBubble: RGBA
    /// [cards] A standalone card in the chat (a draft, approval, ask, question, order, product, offer, error, expanded
    /// tool or phone card): always lifted off `page` with a crisp border (`promptEdge`) so it stands out as its own
    /// actionable entity in every skin, look and mode.
    var promptCard: RGBA
    var promptEdge: RGBA
    /// [asks] Elevated decision-card surface (ask cards and draft cards): crisp white + soft shadow in light mode,
    /// distinct deep elevated tone in dark mode, with a fine hairline edge and a WCAG-checked `Recommended` badge pair.
    var decisionCard: RGBA
    var decisionEdge: RGBA
    var decisionTagBg: RGBA
    var decisionTagFg: RGBA
    var meBubble: RGBA
    var meText: RGBA
    var meTime: RGBA
    var codeFill: RGBA
    var codeFillOnBubble: RGBA
    var codeText: RGBA
    var grouped: RGBA
    var statusWorking: RGBA
    // Only drawn in the Desktop Look (the iOS look gives them sensible values so nothing reads an unset colour).
    /// Cards, the message bar, code: the desktop's editor surface.
    var editor: RGBA
    /// Floating panels and the docked tab bar in dark.
    var elevated: RGBA
    /// Sheets' page and the docked tab bar in light.
    var sidebar: RGBA
    var strokePrimary: RGBA
    var strokeSecondary: RGBA
    var strokeTertiary: RGBA
    /// Outline of your message box.
    var meBorder: RGBA
    /// Outline of the message bar (the Desktop Look's, while you type; at rest it takes strokeSecondary, or
    /// `composerRest` where a look names its own resting line).
    var composerBorder: RGBA
    /// The message bar's ☰, + and mic glyphs: label-2, the desktop's tertiary text in the Desktop Look.
    var composerGlyph: RGBA
    /// The message field's caret: the tint, the text colour in the Desktop Look (a desktop textarea's own caret).
    var caret: RGBA
    /// The active tab's icon and label colour (bottom tab bar): vivid accent at 3:1+ non-text contrast, guaranteed distinct from `tabIdle`.
    var tabSelected: RGBA
    /// A tab that is not picked.
    var tabIdle: RGBA
    /// A skin's own code colours, readable on its code card (nil: the GitHub colours, `SyntaxPalette`).
    var syntax: SyntaxColours? = nil
    /// A skin's own iOS look (`SkinOwnLook`), nil for the general rules and in the Desktop Look.
    var ownLook: SkinOwnLook? = nil
    /// [paper-icons] A row icon's tile in a skin that draws its icons in ink (`SkinOwnLook.iconTile`); clear otherwise.
    var iconTile: RGBA { ownLook?.iconTile ?? RGBA(unit: 0, 0, 0, 0) }
    /// [message-colour] The colour of the Mac's chosen row while a message colour is picked (owner 2026-11-11: the
    /// chosen row follows it); nil: the tint, as ever.
    var rowAccent: RGBA? = nil

    /// [message-colour] What the Mac's chosen row is tinted with (`MacSelection.accent`).
    var chosenRow: RGBA { rowAccent ?? tint }

    /// On near-white chat pages, lift asks and their receipts with neutral ink without changing draft cards,
    /// notification cards or the dividers inside an ask.
    struct AskSurface: Sendable, Hashable {
        let fill, edge, detail: RGBA
    }
    private(set) var lightAsk: AskSurface?
    var ask: AskSurface { lightAsk ?? AskSurface(fill: decisionCard, edge: decisionEdge, detail: label2) }

    /// Most skins can keep the question dock's ring. System tertiary labels can disappear on the card.
    var askMark: RGBA {
        ThemeMath.readable(label3, text: label, on: [ask.fill.over(page.over(.white))], ratio: 3)
    }

    mutating func resolveAskSurface(increasedContrast: Bool = false) {
        let ground = page.over(.white)
        guard ground.labL > 96, decisionCard.over(ground).labDistance(to: ground) < 5 else { return }
        let fill = label.alpha(0.08).over(ground)
        let edge = ThemeMath.readable(strokePrimary, text: label, on: [fill, ground], ratio: increasedContrast ? 4.5 : 3)
        lightAsk = AskSurface(fill: fill, edge: edge, detail: ThemeMath.readable(label2, text: label, on: [fill]))
        decisionTagFg = ThemeMath.readable(decisionTagFg, text: label, on: [decisionTagBg.over(fill), fill])
    }

    /// [portal] The accent as a FILL where the look keeps one colour for fills and another for words (Portal dark: the
    /// desktop's switch track, primary button, selected segment and send button are its brand fill, raw.css:6, and
    /// `tint` is the brand ink lightened for text on navy, raw.css:8); nil: `tint`, as ever.
    var brandFill: RGBA? = nil
    /// [portal] The ink on `brandFill` (--portal-text-on-brand); nil: `onTint`.
    var onBrandFill: RGBA? = nil
    /// What a filled control is painted with (a switch that is on, a primary button, a picked segment, Send, a
    /// selection's ring and tick), and the ink on it. Words and glyphs on the page keep `tint` / `tintText`.
    var tintFill: RGBA { brandFill ?? tint }
    var onTintFill: RGBA { onBrandFill ?? onTint }
    /// A picked card's ring (a theme, a look, a background). Portal always uses its readable accent here.
    /// Its blue brand fill is only 2.1:1 on a dark card.
    var selectionRing: RGBA { tintText }

    /// [portal] The message bar's outline at rest where the look gives it a line of its own (Portal: the desktop's
    /// card border, `portalDesktop`); nil: `strokeSecondary`, as ever.
    var composerRest: RGBA? = nil

    /// [portal] A row's line under its title, and a section's name, where the look gives each an ink of its own
    /// (Portal: `--portal-page-description-ink` and `--portal-settings-section-ink`); nil: `label2`, as ever.
    var detailInk: RGBA? = nil
    var sectionInk: RGBA? = nil
    var detail: RGBA { detailInk ?? label2 }
    var section: RGBA { sectionInk ?? label2 }

    /// A table card: Fill 4, with its header row Fill 4 again over it, unless a skin or High Contrast shades the header alone.
    var desktopTableHead: RGBA? = nil
    /// [portal] A table's own fill where the look draws a table as lines alone (Portal); nil: Fill 4.
    var desktopTableBody: RGBA? = nil
    var tableBody: RGBA { ownLook == nil ? (desktopTableBody ?? fill4) : RGBA(unit: 0, 0, 0, 0) }
    var tableHead: RGBA { ownLook?.tableHead ?? desktopTableHead ?? fill4 }
    /// The line round a reply's bubble in the iOS look: none unless a skin draws one.
    var replyEdge: RGBA { ownLook?.replyEdge ?? RGBA(unit: 0, 0, 0, 0) }

    // MARK: Interactive control & semantic wash tokens

    /// Resting surface of a secondary/neutral control (consistent across every skin and look).
    var control: RGBA { fill3 }
    /// Hovered control surface (a subtle lift over `control`, used on pointer-capable devices).
    var controlHover: RGBA { fill2 }
    /// Pressed/active control surface.
    var controlActive: RGBA { cellPressed }
    /// Soft tinted washes for semantic badges, banners, and status pills.
    var accentSoft: RGBA { tint.alpha(page.labL < 50 ? 0.18 : 0.12) }
    var successSoft: RGBA { green.alpha(page.labL < 50 ? 0.18 : 0.12) }
    var warningSoft: RGBA { orange.alpha(page.labL < 50 ? 0.18 : 0.12) }
    var dangerSoft: RGBA { red.alpha(page.labL < 50 ? 0.18 : 0.12) }
}

/// Light and dark tokens plus what is not colour.
nonisolated struct ThemeSet: Sendable, Hashable {
    var state: ThemeState
    var light: ThemeTokens
    var dark: ThemeTokens
    /// The skin has one look, drawn in both modes; `forcedDark` says which iOS appearance matches it.
    var forcedDark: Bool?
    /// [a11y] The Desktop Look's High Contrast mixes, for iOS Increase Contrast while the switch is off (nil otherwise:
    /// the switch already draws them, or the look is off).
    var systemContrastLight: ThemeTokens?
    var systemContrastDark: ThemeTokens?

    func tokens(dark wantsDark: Bool) -> ThemeTokens { wantsDark ? dark : light }

    /// Haze pairs a darker window frame with a lavender selection in both looks.
    /// Other skins keep the Mac's standard frame shading and selection rules.
    func macSidebarPalette(dark: Bool) -> (frame: RGBA, selection: RGBA)? {
        guard state.skinID == "factory-dark" else { return nil }
        let palette = state.skin.seeds(dark: dark)
        return (palette.sidebarBackground ?? palette.background, palette.accent)
    }

    /// The tokens to draw with: iOS Increase Contrast turns the Desktop Look's High Contrast on.
    func tokens(dark wantsDark: Bool, increaseContrast: Bool) -> ThemeTokens {
        guard increaseContrast, let strong = wantsDark ? systemContrastDark : systemContrastLight else { return tokens(dark: wantsDark) }
        return strong
    }

    /// The page behind grouped lists (More, Settings, forms, sheets) is iOS's own grouped grey: true for the app's
    /// standard look and the iOS System skin, which are exactly iOS there. Any other skin, and the Desktop Look,
    /// paint it themselves (`ThemeTokens.grouped`; the web's --ios-bg-grouped, phone-ios-tokens.css:18).
    /// The app's standard look: no skin picked and the Desktop Look off (the Nous values of `ThemeResolver.base`).
    var isStandardLook: Bool { !state.desktopLook && state.skinID == SkinCatalog.defaultID }

    var groupedPageIsSystem: Bool {
        !state.desktopLook && (state.skinID == SkinCatalog.defaultID || state.skinID == SkinCatalog.iosID)
    }

    /// True when the user is on the default system/Nous skin (regardless of Native vs. Hermes Look) so
    /// MacGlassShell keeps consistent outer-shell vibrancy and canvas tones across both looks. [portal] A call site
    /// that paints literals for it asks `usesDefaultNeutrals`: in Portal the default skin has tokens of its own.
    var isDefaultSkin: Bool {
        state.skinID == SkinCatalog.defaultID || state.skinID == SkinCatalog.iosID
    }

    /// [portal] The app is drawn as the redesigned Mac Hermes Agent desktop app ("Portal"): the Hermes Look is on, the
    /// account is on the Hermes side, and the skin is Nous (the look's default) or Hermes Portal. Both skins paint the
    /// same tokens there (`ThemeResolver.portalDesktop`). False in the Native Look, where Hermes Portal is a skin like
    /// any other (`SkinCatalog.ownLooks`), on the OpenClaw side, and for every other skin.
    var isPortalDesktop: Bool { ThemeResolver.paintsPortal(skinID: state.skinID, desktopLook: state.desktopLook, side: state.side) }

    /// The default skin's own literals are drawn (the neutral greys and whites kept at the call sites that have them):
    /// `isDefaultSkin`, [portal] except in Portal, where Nous takes Portal's tokens exactly as Hermes Portal does.
    var usesDefaultNeutrals: Bool { isDefaultSkin && !isPortalDesktop }
}

nonisolated enum ThemeResolver {
    /// [mac-polish-1209] Owner, choice A (Mac only): on the default skins (Nous, iOS System), the Desktop Look's lines
    /// and neutral fills are built from plain grey ink, as the iOS look's `base` does, instead of mixing in the accent;
    /// your message box loses its accent outline; the Desktop bar takes the page colour and a neutral hairline,
    /// still see-through (`HQPalette.barSurface`, `ListBarAppearance`; owner after 1630: keep the frost). Named skins keep their tint.
    /// It changes the Desktop Look's tokens (`desktop(...)`) only; the iOS look draws from `base`, which it leaves alone.
    #if targetEnvironment(macCatalyst)
    static let neutralStrokes = true
    #else
    static let neutralStrokes = false
    #endif

    static func resolve(_ state: ThemeState) -> ThemeSet {
        let skin = state.skin
        func tokens(_ wantsDark: Bool, contrast: Bool) -> ThemeTokens {
            let seeds = skin.seeds(dark: wantsDark)
            // A palette is painted in the mode its own background says (`renderedModeFor`): a dark-only skin stays
            // dark when Light is asked for.
            let dark = skin.id == SkinCatalog.defaultID && !state.desktopLook ? wantsDark : seeds.rendersDark
            var t = state.desktopLook ? desktop(seeds, dark: dark, contrast: contrast, skinID: skin.id, side: state.side) : ios(skin, seeds, dark: dark)
            if !state.desktopLook && !dark { t.resolveAskSurface() }
            paintMessage(&t, state.appliedMessageColour, dark: dark)
            if let own = skin.syntax?.pick(dark) { t.syntax = syntax(own, on: t.codeFillOnBubble.over(t.botBubble.over(t.page.over(.white))), dark: dark) }
            return t
        }
        let forced: Bool? = skin.hasOneLook ? skin.light.rendersDark : nil
        var set = ThemeSet(state: state, light: tokens(false, contrast: state.highContrast), dark: tokens(true, contrast: state.highContrast),
                           forcedDark: forced)
        if ThemeContrast.followsSystem(state) {
            set.systemContrastLight = tokens(false, contrast: true)
            set.systemContrastDark = tokens(true, contrast: true)
        }
        return set
    }

    // MARK: The iOS look

    /// The default neutral palette (Sand-inspired 4-step achromatic surface ladder and 4-tier ink/hairline ramp).
    static func base(dark: Bool) -> ThemeTokens {
        func pick(_ light: RGBA, _ darkValue: RGBA) -> RGBA { dark ? darkValue : light }
        // Pure neutral base ink (#1C1C1C light, #F5F5F5 dark — never harsh #000/#FFF or cool blue-grey).
        let ink = pick(RGBA(hex: 0x1C1C1C), RGBA(hex: 0xF5F5F5))
        // 4-step pure neutral surface ladder:
        //   Light: sidebar #F5F5F5 -> pane #FFFFFF -> elevated #FFFFFF (hairline-separated)
        //   Dark:  sidebar #0E0E0E -> chrome #121212 -> pane #161616 -> elevated #1F1F1F
        let page = pick(RGBA(hex: 0xFFFFFF), RGBA(hex: 0x161616))
        let sidebar = pick(RGBA(hex: 0xF5F5F5), RGBA(hex: 0x0E0E0E))
        let elevated = pick(RGBA(hex: 0xF4F4F4), RGBA(hex: 0x1F1F1F))
        let groupedCard = pick(RGBA(hex: 0xF5F5F5), RGBA(hex: 0x1F1F1F))
        // 3-tier translucent hairline border ramp (Light 24/12/8%, Dark 22/10/6%).
        let strokePrimary = ink.alpha(dark ? 0.22 : 0.24)
        let strokeSecondary = ink.alpha(dark ? 0.10 : 0.12)
        let strokeTertiary = ink.alpha(dark ? 0.06 : 0.08)
        let separator = strokeSecondary
        // Calibrated blue accent family (Sand blue/2 light #126FD4: 5.0:1 white contrast; dark #4D9BFF).
        let tint = pick(RGBA(hex: 0x126FD4), RGBA(hex: 0x4D9BFF))
        let tintText = pick(RGBA(hex: 0x0B6DD3), RGBA(hex: 0x4D9BFF))
        let decisionCard = pick(RGBA(hex: 0xFFFFFF), RGBA(hex: 0x1F1F1F))
        let decisionEdge = strokeSecondary
        let decisionTagBg = tint.alpha(dark ? 0.16 : 0.10)
        let decisionGround = decisionCard.over(page)
        let decisionTagFg = ThemeMath.readable(tintText,
                                               text: dark ? .white : .black,
                                               on: [decisionTagBg.over(decisionGround), decisionGround], ratio: 4.5)
        let fill1 = ink.alpha(dark ? 0.16 : 0.14)
        let fill2 = ink.alpha(dark ? 0.12 : 0.10)
        let fill3 = ink.alpha(dark ? 0.08 : 0.07)
        let fill4 = ink.alpha(0.04)
        let botBubble = pick(RGBA(hex: 0xF2F2F2), RGBA(hex: 0x1F1F1F))
        let codeFill = pick(ink.alpha(0.04), RGBA(hex: 0x1A1A1A))
        return ThemeTokens(
            page: page, label: ink, label2: ink.alpha(dark ? 0.66 : 0.68), label3: ink.alpha(dark ? 0.48 : 0.50),
            tint: tint, tintText: tintText, onTint: .white,
            separator: separator,
            fill1: fill1,
            fill2: fill2,
            fill2OnPage: fill2.over(page),
            fill3: fill3,
            fill4: fill4,
            cellPressed: pick(RGBA(hex: 0xE5E5E5), RGBA(hex: 0x292929)),
            groupedCard: groupedCard, lifted: pick(RGBA(hex: 0xFFFFFF), RGBA(hex: 0x1F1F1F)),
            searchFill: ink.alpha(0.06),
            orange: pick(RGBA(hex: 0xAA6300), RGBA(hex: 0xE28600)), red: pick(RGBA(hex: 0xCD2834), RGBA(hex: 0xFF6463)),
            alertRed: pick(RGBA(hex: 0xE72E3B), RGBA(hex: 0xFF6463)),
            green: pick(RGBA(hex: 0x00854A), RGBA(hex: 0x00BA69)), muted: pick(RGBA(hex: 0x7A7A7A), RGBA(hex: 0x8C8C8C)),
            botBubble: botBubble,
            promptCard: botBubble,
            promptEdge: strokeSecondary,
            decisionCard: decisionCard,
            decisionEdge: decisionEdge,
            decisionTagBg: decisionTagBg,
            decisionTagFg: decisionTagFg,
            meBubble: pick(RGBA(hex: 0x126FD4), RGBA(hex: 0x116DD2)), meText: .white,
            meTime: pick(RGBA.white.alpha(0.85), RGBA.white.alpha(0.88)),
            codeFill: codeFill,
            codeFillOnBubble: dark ? codeFill : codeFill.over(botBubble),
            codeText: pick(RGBA(hex: 0x1C1C1C), RGBA(hex: 0xC8C8C8)),
            grouped: sidebar,
            statusWorking: pick(tintText, ink),
            editor: elevated, elevated: elevated, sidebar: sidebar,
            strokePrimary: strokePrimary, strokeSecondary: strokeSecondary, strokeTertiary: strokeTertiary,
            meBorder: RGBA(unit: 0, 0, 0, 0), composerBorder: strokePrimary, composerGlyph: ink.alpha(dark ? 0.64 : 0.66), caret: tint,
            tabSelected: tint, tabIdle: ink.alpha(dark ? 0.54 : 0.56))
    }

    /// The desktop's chat surface (`--ui-bg-chrome`): the skin's background pulled toward a neutral
    /// (styles.css:297-301, context.tsx:210-216).
    static func chrome(_ seeds: SkinSeeds, dark: Bool) -> RGBA {
        seeds.background.mix(dark ? 74 : 92, dark ? RGBA(hex: 0x0D0D0E) : RGBA(hex: 0xF3F3F3))
    }

    /// Best black/white ink for controls filled with `tint`, preserving Apple/Nous white-on-blue where requested.
    private static func bestOnTint(for tint: RGBA, page: RGBA, keepWhite: Bool = false) -> RGBA {
        if keepWhite { return .white }
        let ground = tint.over(page.over(.white))
        return RGBA.white.contrast(with: ground) >= RGBA.black.contrast(with: ground) ? .white : .black
    }

    /// A skin in the iOS look: it gives the page, the text and the accent; cells, fills, separators and the bot
    /// bubble stay the phone's own palette (phone-ui-desktop.css:3-4).
    static func ios(_ skin: Skin, _ seeds: SkinSeeds, dark: Bool) -> ThemeTokens {
        var t = base(dark: dark)
        if skin.id == SkinCatalog.defaultID {
            let pageGround = t.page.over(.white)
            let decisionGround = t.decisionCard.over(pageGround)
            let statusGrounds = [pageGround, t.groupedCard.over(pageGround), t.botBubble.over(pageGround), decisionGround]
            let anchor: RGBA = dark ? .white : .black
            t.red = ThemeMath.readable(t.red, text: anchor, on: statusGrounds, ratio: 4.5)
            t.orange = ThemeMath.readable(t.orange, text: anchor, on: statusGrounds, ratio: 4.5)
            t.green = ThemeMath.readable(t.green, text: anchor, on: statusGrounds, ratio: 4.5)
            return t
        }
        let ink = seeds.foreground
        if skin.id == SkinCatalog.iosID {
            // The iOS System skin: exact iOS values (phone-ios-tokens.css:137-153).
            t.page = dark ? .black : .white
            t.label = dark ? .white : .black
            t.label2 = dark ? RGBA(235, 235, 245, 0.6) : RGBA(60, 60, 67, 0.6)
            t.label3 = dark ? RGBA(235, 235, 245, 0.3) : RGBA(60, 60, 67, 0.3)
            t.tint = dark ? RGBA(hex: 0x0A84FF) : RGBA(hex: 0x007AFF)
            t.tintText = dark ? RGBA(hex: 0x0A84FF) : RGBA(hex: 0x0040DD)
            t.cellPressed = dark ? RGBA(hex: 0x3A3A3C) : RGBA(hex: 0xD1D1D6)
            t.grouped = dark ? .black : RGBA(hex: 0xF2F2F7)
            t.codeFill = dark ? RGBA(hex: 0x1C1C1E) : RGBA(hex: 0xF2F2F7)
            t.decisionCard = dark ? RGBA(hex: 0x1C1C1E) : .white
            t.decisionEdge = dark ? RGBA(255, 255, 255, 0.13) : RGBA(60, 60, 67, 0.12)
            let pageGround = t.page.over(.white)
            let decisionGround = t.decisionCard.over(pageGround)
            t.decisionTagBg = t.tint.alpha(dark ? 0.18 : 0.12)
            let anchor: RGBA = dark ? .white : .black
            t.decisionTagFg = ThemeMath.readable(t.tintText, text: anchor, on: [t.decisionTagBg.over(decisionGround), decisionGround], ratio: 4.5)
            let statusGrounds = [pageGround, t.groupedCard.over(pageGround), t.botBubble.over(pageGround), decisionGround]
            t.red = ThemeMath.readable(t.red, text: anchor, on: statusGrounds, ratio: 4.5)
            t.orange = ThemeMath.readable(t.orange, text: anchor, on: statusGrounds, ratio: 4.5)
            t.green = ThemeMath.readable(t.green, text: anchor, on: statusGrounds, ratio: 4.5)
        } else {
            let own = skin.ownLook?.pick(dark)
            let neutral = seeds.mutedForeground
            t.page = own?.page ?? chrome(seeds, dark: dark)
            t.label = ink.alpha(0.94)
            t.label2 = ThemeMath.readable(own?.subtle ?? ink.alpha(0.74), text: ink.alpha(0.94), on: t.page)
            t.label3 = own?.muted ?? ink.alpha(0.36)
            // In dark an accent is brightened to CIELAB L 57, as iOS brightens its tints (phone-ios-tokens.css:109).
            t.tint = dark ? seeds.brand.raisingL(to: 57) : seeds.brand
            let rawGrouped = seeds.sidebarBackground ?? seeds.background
            if !dark && rawGrouped == seeds.background {
                t.grouped = t.page.mix(94, neutral)
            } else if dark && own == nil && rawGrouped.over(.white).labDistance(to: t.page.over(.white)) < 2.8 {
                t.grouped = steppedGroupedDark(page: t.page, ink: ink, minDelta: 3.0)
            } else {
                t.grouped = rawGrouped
            }
            t.codeText = dark ? ink.mix(72, t.page) : ink
            // Hue-matched neutrals for every custom skin so search fields, chips, separators, and tables sit inside
            // the skin's palette instead of falling back to cold iOS (120, 120, 128) grey.
            t.fill1 = neutral.alpha(dark ? 0.32 : 0.18)
            t.fill2 = neutral.alpha(dark ? 0.26 : 0.14)
            t.fill3 = neutral.alpha(dark ? 0.20 : 0.11)
            t.fill4 = neutral.alpha(dark ? 0.14 : 0.08)
            t.separator = neutral.alpha(dark ? 0.36 : 0.28)
            t.strokePrimary = t.separator
            t.strokeSecondary = t.separator
            t.strokeTertiary = t.separator
            t.searchFill = neutral.alpha(dark ? 0.18 : 0.12)
            t.muted = neutral
            // Cards lift gently off the grouped canvas in light mode (toward white) and rise a step in ink in dark mode.
            let card = dark ? t.page.mix(91, ink) : (t.page.labL > 96 ? .white : t.page.mix(32, .white))
            t.groupedCard = card
            t.lifted = dark ? card : t.page.mix(24, .white)
            t.editor = card
            t.elevated = steppedMenuSurface(candidate: card, page: t.page, ink: ink, dark: dark, minDelta: 3.8)
            t.cellPressed = t.page.mix(dark ? 83 : 88, ink)
            // The bot's bubble and code card stay inside the skin's hue.
            t.botBubble = t.page.mix(dark ? 87 : 91, ink)
            // [cards] Standalone cards keep the bubble's elevation when primary text reads at 4.5:1 on it; otherwise
            // they lift cleanly off the page (e.g. Everforest light, Solarized dark) with a border in the skin's hue.
            t.promptCard = t.label.over(t.botBubble).contrast(with: t.botBubble) >= 4.5
                ? t.botBubble
                : liftedCard(page: t.page, ink: ink, label: t.label, dark: dark, contrast: false)
            t.promptEdge = ink.alpha(dark ? 0.16 : 0.14)
            // [asks] Decision cards: lifted toward white in light mode, calm distinct step above page in dark mode.
            t.decisionCard = dark ? t.page.mix(92, ink) : (t.page.labL > 96 ? .white : t.page.mix(24, .white))
            t.decisionEdge = ink.alpha(dark ? 0.14 : 0.12)
            if dark {
                t.codeFill = t.page.mix(95, ink)
                t.codeFillOnBubble = t.codeFill
            } else {
                t.codeFill = t.page.mix(94, ink)
                t.codeFillOnBubble = t.codeFill.over(t.botBubble)
            }
            if let own {
                paint(&t, own, ink: ink)
                t.ownLook = own
                t.elevated = steppedMenuSurface(candidate: t.elevated, page: t.page, ink: ink, dark: dark, minDelta: 3.8)
                // [Mac AAA 2026-11-16] Paper's chosen row is its own warm grey, not its ink (a message colour still wins).
                if let row = own.chosenRow { t.rowAccent = row }
            }
            let pageGround = t.page.over(.white)
            let groupedGround = t.grouped.over(.white)
            let cardGround = t.groupedCard.over(groupedGround)
            let bubbleGround = t.botBubble.over(pageGround)
            let promptGround = t.promptCard.over(pageGround)
            let decisionGround = t.decisionCard.over(pageGround)
            let pressedGround = t.cellPressed.over(pageGround)
            let anchor: RGBA = dark ? .white : .black
            let surfaces = [pageGround, groupedGround, cardGround, bubbleGround, promptGround, decisionGround,
                            t.elevated.over(pageGround), pressedGround]
            t.label = ThemeMath.readable(t.label, text: anchor, on: surfaces)
            t.label2 = ThemeMath.readable(t.label2, text: t.label, on: surfaces)
            // The quiet glyphs in menus and Settings need 3:1. The attachment menu uses muted for actual subtitles.
            t.label3 = ThemeMath.readable(t.label3, text: t.label, on: surfaces, ratio: 3)
            t.muted = ThemeMath.readable(t.muted, text: t.label, on: surfaces)
            t.tintText = ThemeMath.readable(t.tint, text: t.label, on: surfaces)
            t.decisionTagBg = t.tint.alpha(dark ? 0.18 : 0.12)
            t.decisionTagFg = ThemeMath.readable(t.tintText, text: anchor, on: [t.decisionTagBg.over(decisionGround), decisionGround], ratio: 4.5)
            let codeGrounds = [t.codeFill.over(pageGround), t.codeFillOnBubble.over(bubbleGround)]
            t.codeText = ThemeMath.readable(t.codeText, text: anchor, on: codeGrounds, ratio: 4.5)
            t.red = ThemeMath.readable(t.red, text: anchor, on: surfaces)
            t.orange = ThemeMath.readable(t.orange, text: anchor, on: surfaces)
            t.green = ThemeMath.readable(t.green, text: anchor, on: surfaces)
        }
        t.onTint = bestOnTint(for: t.tint, page: t.page, keepWhite: skin.id == SkinCatalog.iosID)
        if let own = skin.ownLook?.pick(dark) {
            // Your message is the theme's own soft box with its explicit ink or the theme's text.
            let meInk = own.meText ?? t.label
            let meTimeSeed = own.meText != nil ? meInk.alpha(dark ? 0.88 : 0.85) : own.subtle
            t.meBubble = own.meBubble
            t.meText = meInk
            t.meTime = ThemeMath.readable(meTimeSeed, text: meInk, on: own.meBubble.over(t.page), ratio: 3)
        } else {
            t.meBubble = dark ? t.tint.mix(75, .black) : t.tint
            // White, as iOS writes on its own blue; black only where a skin's accent is too light for white to read.
            // An accent white nearly reads on (3:1 or better) is deepened just enough for white to reach 4.5:1, instead
            // of turning the text black (owner 2026-10-17: a mid blue bubble had dark text; it should be white).
            if skin.id != SkinCatalog.iosID, RGBA.white.contrast(with: t.meBubble.over(t.page)) >= 3 {
                let accent = t.meBubble
                var keep = 100.0
                while keep > 60, RGBA.white.contrast(with: t.meBubble.over(t.page)) < 4.5 {
                    keep -= 2
                    t.meBubble = accent.mix(keep, .black)
                }
            }
            let meGround = t.meBubble.over(t.page)
            let whiteReads = RGBA.white.contrast(with: meGround) >= 4.5 || skin.id == SkinCatalog.iosID
            let meInk: RGBA = whiteReads || RGBA.white.contrast(with: meGround) >= RGBA.black.contrast(with: meGround) ? .white : .black
            t.meText = meInk
            t.meTime = meInk.alpha(dark ? 0.88 : 0.85)
        }
        t.statusWorking = dark ? t.label : t.tintText
        t.fill2OnPage = t.fill2.over(t.page)
        t.sidebar = t.grouped
        let pageGround = t.page.over(.white)
        if skin.id == SkinCatalog.iosID {
            t.tabSelected = t.tint
            t.tabIdle = ThemeMath.readable(t.label.alpha(dark ? 0.56 : 0.54), text: t.label, on: [pageGround], ratio: 3.0)
        } else {
            let idleSeed = skin.ownLook?.pick(dark).muted ?? t.label.alpha(dark ? 0.56 : 0.52)
            t.tabIdle = resolveTabIdle(seed: idleSeed, label: t.label, on: pageGround)
            let accentSeed = skin.id == "nous-alt" && dark ? seeds.ring : t.tint
            t.tabSelected = resolveTabSelected(accent: accentSeed, label: t.label, idle: t.tabIdle,
                                               grounds: [pageGround, t.elevated.over(pageGround)], dark: dark)
        }
        return t
    }

    /// [bubble-ink] How far a picked or bot colour is deepened for its white words: a little past 4.5:1, so a mid colour
    /// (sky, green, slate, orange, measured 4.52 on screen) is not on the line once drawn, and Glass and Tinted, which let
    /// some of the picture through, start with room (owner 2026-11-17: "The bot colors and text colors must always work
    /// well to be legible", then "Yes" to darkening them a touch).
    static let messageInk = 4.7

    /// [message-colour] Your messages in the colour picked on Chat Bubbles, over what the skin gave them. A named
    /// colour has its own light and dark shade; any other goes through the rule a skin's accent does (`ios`: brightened
    /// then deepened in dark). Either is deepened until white reads on it (`messageInk`), however light it starts.
    /// Graphite is the page's own grey with the page's text: a quiet pill, a step from the
    /// reply's bubble.
    static func paintMessage(_ t: inout ThemeTokens, _ colour: MessageColour, dark: Bool) {
        let start: RGBA
        switch colour {
        case .theme, .botFace:
            return
        case .face(let hex):
            // [face-colour] Exactly the face, light and dark, with white words (every face colour reads white at
            // 4.5:1). A colour that somehow doesn't (a face colour from a newer build's palette) goes through the
            // custom rule below instead, so the words always read.
            let face = RGBA(hex: hex)
            guard RGBA.white.contrast(with: face) >= 4.5 else {
                paintMessage(&t, .custom(hex), dark: dark)
                return
            }
            t.meBubble = face
            t.meText = .white
            t.meTime = RGBA.white.alpha(dark ? 0.88 : 0.85)
            t.rowAccent = face
            return
        case .custom(let hex):
            let seed = RGBA(hex: hex)
            if dark, seed.labL < 10 {
                // [bot-colour] Black (an ink face's chat) in dark: a deep charcoal in the skin's own hue (#363B44 in
                // Nous dark) rather than neutral #5C5C5C, which read warm and washed out against cool dark surfaces
                // and voice memo cards (the owner, 2026-11-26).
                start = darkInkBubble(t)
                t.rowAccent = start.raisingL(to: 57)
            } else {
                start = dark ? seed.raisingL(to: 57).mix(75, .black) : seed
                t.rowAccent = dark ? seed.raisingL(to: 57) : seed
            }
        case .preset(let preset):
            guard let seed = preset.seed(dark: dark) else {
                // On a skin whose text is soft, the text goes toward plain black or white until it reads (as the
                // Desktop Look's box does).
                let ground = t.label.over(t.page).mix(dark ? 22 : 17, t.page)
                let strongest: RGBA = RGBA.white.contrast(with: ground) >= RGBA.black.contrast(with: ground) ? .white : .black
                var ink = t.label
                for keep in stride(from: 90.0, through: 0, by: -10) where ink.over(ground).contrast(with: ground) < 4.5 {
                    ink = t.label.mixOklab(keep, strongest)
                }
                t.meBubble = ground
                t.meText = ink
                t.meTime = ThemeMath.readable(t.label2, text: ink, on: ground, ratio: 3)
                // The chosen row is drawn see-through: a share of the text's colour comes out as the same soft grey.
                t.rowAccent = t.label.over(t.page).mix(38, t.page)
                return
            }
            start = seed
            // As a skin's accent in dark: the light shade brightened (the row is drawn see-through over the sidebar).
            // Blue is the app's own tint, so its row is exactly the row as it was.
            if preset == .blue {
                t.rowAccent = base(dark: dark).tint
            } else if let light = preset.seed(dark: false) {
                t.rowAccent = dark ? light.raisingL(to: 57) : light
            }
        }
        // [white-text] White words on every colour (owner 2026-11-17, picking from three drawn ways: "White text on every
        // face"): a light one (butter, rose, mint, a light custom pick) is deepened as far as white needs, where it used
        // to keep its colour with black words.
        var bubble = start
        var keep = 100.0
        while keep > 0, RGBA.white.contrast(with: bubble) < messageInk {
            keep -= 1
            bubble = start.mix(keep, .black)
        }
        t.meBubble = bubble
        t.meText = .white
        t.meTime = RGBA.white.alpha(dark ? 0.88 : 0.85)
    }

    /// [bot-colour] A near-black message colour (an ink face) in dark mode: `#3E3E3E` pure neutral charcoal on default
    /// dark (matching Sand's 18% ink over `#161616`), and a hue-matched step above the reply bubble on every other skin.
    static func darkInkBubble(_ t: ThemeTokens) -> RGBA {
        if t.page == RGBA(hex: 0x161616), t.botBubble == RGBA(hex: 0x1F1F1F) {
            return RGBA(hex: 0x3E3E3E)
        }
        let page = t.page.over(.white)
        let reply = t.botBubble.over(page)
        let ink = t.label.over(page)
        let base = reply.luminance > page.luminance ? reply : page.mix(90, ink)
        var keep = 88.0
        var bubble = base.mix(keep, ink)
        while keep > 50, bubble.labDistance(to: reply) < 8 {
            keep -= 2
            let next = base.mix(keep, ink)
            if RGBA.white.contrast(with: next) < messageInk { break }
            bubble = next
        }
        return bubble
    }

    /// A skin's own iOS look (`SkinOwnLook`) over what the general rule made: its surfaces, its greys, its code card.
    private static func paint(_ t: inout ThemeTokens, _ own: SkinOwnLook, ink: RGBA) {
        // When `own.card` matches `own.page` (e.g. Vercel light: #FFFFFF cards on #EFEFF1 grouped pages and #FFFFFF chat
        // page), keep `groupedCard` white while chat-page surfaces (`promptCard`, `lifted`, `editor`, `elevated`) take
        // `own.reply` (#F4F4F5) so they still lift cleanly off the white chat page.
        let chatCard = own.card == own.page ? (own.reply ?? own.card) : own.card
        t.groupedCard = own.card
        t.lifted = chatCard; t.editor = chatCard; t.elevated = chatCard
        if let grouped = own.grouped { t.grouped = grouped }
        t.botBubble = own.reply ?? own.card
        t.promptCard = chatCard
        t.promptEdge = own.separator
        let isDarkOwn = own.page.labL < 50
        t.decisionCard = isDarkOwn ? (own.card == own.page ? (own.reply ?? own.page.mix(92, ink)) : own.card) : own.card
        t.decisionEdge = ink.alpha(isDarkOwn ? 0.14 : 0.12)
        t.cellPressed = own.pressed
        t.codeFill = own.codeFill; t.codeFillOnBubble = own.codeFill
        t.codeText = ink
        let fills = own.fillAlphas.map { own.grey.alpha($0) }
        t.fill1 = fills[0]; t.fill2 = fills[1]; t.fill3 = fills[2]; t.fill4 = fills[3]
        t.searchFill = own.grey.alpha(0.12)
        t.separator = own.separator
        t.strokePrimary = own.separator
        t.strokeSecondary = own.separator
        t.strokeTertiary = own.separator
        t.muted = own.muted
    }

    /// A skin's code colours, each taken toward black (light) or white (dark) until it reads at 4.5:1 on the code card:
    /// Rosé Pine Dawn's gold is 1.9:1 there as published.
    static func syntax(_ colours: SyntaxColours, on ground: RGBA, dark: Bool) -> SyntaxColours {
        colours.map { ThemeMath.readable($0, text: dark ? .white : .black, on: ground) }
    }

    // MARK: The Desktop Look

    /// [portal] The one rule for "this state is drawn as Portal" (`ThemeSet.isPortalDesktop`, `desktop`).
    static func paintsPortal(skinID: String, desktopLook: Bool, side: ThemeSide) -> Bool {
        desktopLook && side == .hermes && (skinID == SkinCatalog.defaultID || skinID == SkinCatalog.portalID)
    }

    /// The desktop's own mixes (styles.css:297-399) mapped to the app's tokens (phone-ui-desktop.css:16-58), then
    /// High Contrast on top (phone-ui-contrast.css:10-49). [portal] Nous and Hermes Portal on the Hermes side are the
    /// redesigned desktop app instead, whose shell no longer reads those mixes (`portalDesktop`).
    static func desktop(_ seeds: SkinSeeds, dark: Bool, contrast: Bool, skinID: String = "", side: ThemeSide = .hermes) -> ThemeTokens {
        if paintsPortal(skinID: skinID, desktopLook: true, side: side) {
            return portalDesktop(dark: dark, contrast: contrast)
        }
        var t = base(dark: dark)
        let ink = seeds.foreground, accent = seeds.brand
        let neutralCard = dark ? RGBA(hex: 0x161618) : RGBA(hex: 0xFCFCFC)
        let page = chrome(seeds, dark: dark)
        let pageGround = page.over(.white)
        let lightTintTarget = seeds.sidebarBorder ?? seeds.border
        let darkLiftTarget = seeds.card.over(pageGround).labL > pageGround.labL ? seeds.card.mix(65, ink) : ink.mix(86, accent)
        let sidebar = steppedDesktopSidebar(seeds: seeds, page: page, ink: ink, dark: dark, skinID: skinID, minDelta: 3.2)
        var editor = seeds.card.mix(dark ? 38 : 22, neutralCard)
        if !contrast, editor.over(pageGround).labDistance(to: pageGround) < 2.8
            || (dark && editor.over(pageGround).labL <= pageGround.labL) {
            editor = steppedMenuSurface(candidate: editor, page: page, ink: ink, dark: dark, minDelta: 3.2,
                                        tintTarget: dark ? darkLiftTarget : lightTintTarget)
        }
        let rawElevated = seeds.popover.mix(dark ? 46 : 28, neutralCard)
        let elevated = steppedMenuSurface(candidate: rawElevated, page: page, ink: ink, dark: dark, minDelta: 4.0,
                                          tintTarget: dark ? darkLiftTarget : lightTintTarget)
        let textPrimary = ink.alpha(0.94), textSecondary = ink.alpha(0.74), textTertiary = ink.alpha(0.54)
        let textQuaternary = ink.alpha(0.36)
        func tinted(_ accentShare: Double, _ inkShare: Double) -> RGBA { accent.mix(accentShare, ink.faded(inkShare)) }
        // [mac-polish-1209] Choice A (Mac, `neutralStrokes`): the default skins' lines and neutral fills in plain
        // grey ink (`base`'s ramp), so no navy or periwinkle cast sits on the grey page. High Contrast keeps its own.
        let neutralGrey = neutralStrokes && !contrast
            && (skinID == SkinCatalog.defaultID || skinID == SkinCatalog.iosID)
        let neutralInk = dark ? RGBA(hex: 0xF5F5F5) : RGBA(hex: 0x1C1C1C)
        func neutral(_ darkAlpha: Double, _ lightAlpha: Double) -> RGBA { neutralInk.alpha(dark ? darkAlpha : lightAlpha) }
        // [mac-polish-1209] Choice A's code cards, message box and reply cards (`editor`): grey ink over the chat's own
        // neutral canvas (22 dark, white light), opaque so a folded code card's fade still covers its last line, not the
        // skin's navy card (25,28,34 on that 22 in dark).
        if neutralGrey { editor = neutral(0.06, 0.04).over(dark ? RGBA(hex: 0x161616) : .white) }
        var strokePrimary = tinted(24, 10), strokeSecondary = tinted(16, 7), strokeTertiary = tinted(10, 5)
        if neutralGrey {
            strokePrimary = neutral(0.22, 0.24); strokeSecondary = neutral(0.10, 0.12); strokeTertiary = neutral(0.06, 0.08)
        }
        if !contrast, strokeSecondary.over(pageGround).contrast(with: pageGround) < 1.24 {
            strokeSecondary = boostStroke(strokeSecondary, on: pageGround, targetContrast: 1.26)
            if strokePrimary.over(pageGround).contrast(with: pageGround) < 1.38 {
                strokePrimary = boostStroke(strokePrimary, on: pageGround, targetContrast: 1.40)
            }
        }
        let bgTertiary = neutralGrey ? neutral(0.08, 0.07) : tinted(8, 5)
        let bgQuaternary = neutralGrey ? neutral(0.05, 0.05) : tinted(5, 4)
        var bgCard = neutralGrey ? neutral(0.04, 0.04) : tinted(4, 4)
        var rowActive = neutralGrey ? neutral(0.08, 0.07) : tinted(8, 5)
        var meBubble = dark ? (seeds.userBubble ?? seeds.popover).mix(46, neutralCard) : (seeds.userBubble ?? seeds.popover)
        var meBorder = seeds.userBubbleBorder ?? seeds.border
        // On default Dark Hermes Look, give user messages a subtle tinted fill matching Hermes Light's visual weight
        // instead of a hollow near-black box.
        if dark, !contrast, (skinID == SkinCatalog.defaultID || skinID == SkinCatalog.iosID) {
            meBubble = accent.mixOklab(16, page)
            meBorder = accent.mixOklab(46, page)
        }
        // Repair skins (such as Everforest) whose seed border equals the page background so the message box keeps an edge.
        let bubbleGround = meBubble.over(pageGround)
        if meBorder.over(pageGround).contrast(with: pageGround) < 1.15 &&
           meBorder.over(bubbleGround).contrast(with: bubbleGround) < 1.15 {
            meBorder = strokePrimary
        }
        // [mac-polish-1209] Choice A: your messages are fill only (no accent outline: they read as buttons).
        // In dark the fill is the filled blue bubble the iOS look draws (`base`), with white words, not the 16 % accent
        // tint, which without its outline read as a dim navy slab on the grey page. Light keeps its pale blue.
        if neutralGrey {
            meBorder = RGBA(unit: 0, 0, 0, 0)
            if dark { meBubble = RGBA(hex: 0x116DD2) }
        }
        var separator = strokeSecondary
        var fill1 = bgQuaternary
        var composerBorder = strokePrimary
        var desktopTableHead: RGBA? = nil
        var primaryLabel = textPrimary
        let label2Seed = textSecondary
        var label3 = textTertiary
        var tabIdle = textTertiary
        if contrast {
            strokePrimary = textPrimary.faded(18); strokeSecondary = textPrimary.faded(13); strokeTertiary = textPrimary.faded(10)
            separator = strokeTertiary
            let solidInk = textPrimary.over(page)
            editor = solidInk.mixOklab(dark ? 10 : 5, page)
            bgCard = editor
            // Keep High Contrast table headers distinct from reply bubbles (`editor`).
            desktopTableHead = solidInk.mixOklab(dark ? 18 : 11, page)
            fill1 = solidInk.mixOklab(12, page)
            rowActive = accent.mixOklab(dark ? 22 : 14, page)
            meBubble = accent.mixOklab(dark ? 28 : 13, page)
            meBorder = accent.mixOklab(dark ? 75 : 65, page)
            composerBorder = textPrimary.faded(50)
        }
        let editorGround = editor.over(pageGround)
        let elevatedGround = elevated.over(pageGround)
        let sidebarGround = sidebar.over(pageGround)
        // [sharp-hermes] Light grouped pages use the softly tinted `sidebar` canvas with crisp bright white/lifted
        // panes (`groupedCard`), reversing the dull grey-on-white look. Dark grouped pages keep `page` with lifted
        // skin-true `editor` panes.
        let grouped = dark ? page : sidebar
        let groupedGround = grouped.over(.white)
        let groupedCard: RGBA = dark
            ? editor
            : (pageGround.labL > 96.5 ? .white : RGBA.white.mix(78, pageGround))
        let groupedCardGround = groupedCard.over(groupedGround)
        let pressedGround = rowActive.over(pageGround)
        let anchor: RGBA = dark ? .white : .black
        primaryLabel = ThemeMath.readable(primaryLabel, text: anchor,
                                          on: [pageGround, groupedGround, groupedCardGround, editorGround, pressedGround], ratio: 4.5)
        let promptCard = liftedCard(page: page, ink: ink, label: primaryLabel, dark: dark, contrast: contrast)
        let promptGround = promptCard.over(pageGround)
        // Legible colours (desktop-look.ts:64-128): check against page, grouped, cards/replies, prompt cards, and tab bars.
        let surfaces = [pageGround, groupedGround, groupedCardGround, editorGround, promptGround, elevatedGround, sidebarGround, pressedGround]
        let accentText = ThemeMath.readable(ThemeMath.legible(source: accent, text: primaryLabel, page: page),
                                            text: primaryLabel, on: surfaces)
        var label2 = ThemeMath.legible(source: label2Seed, text: primaryLabel, page: page)
        if contrast {
            label2 = label2.mixOklab(65, primaryLabel)
            label3 = textTertiary.mixOklab(70, primaryLabel)
        }
        label2 = ThemeMath.readable(label2, text: primaryLabel, on: surfaces)
        label3 = ThemeMath.readable(label3, text: primaryLabel, on: surfaces, ratio: contrast ? 4.5 : 3)
        if contrast { tabIdle = label2 }
        t.page = page
        t.label = primaryLabel; t.label2 = label2; t.label3 = label3
        t.tint = accentText; t.tintText = accentText
        t.onTint = bestOnTint(for: accentText, page: page, keepWhite: skinID == SkinCatalog.defaultID && dark)
        t.separator = separator
        t.fill1 = fill1; t.fill2 = bgTertiary; t.fill3 = bgTertiary; t.fill4 = bgCard
        t.desktopTableHead = desktopTableHead
        t.fill2OnPage = bgTertiary.over(page)
        t.cellPressed = pressedGround
        t.groupedCard = groupedCard; t.lifted = editor
        t.searchFill = bgTertiary
        t.muted = ThemeMath.readable(textQuaternary.over(page), text: primaryLabel.over(page), on: surfaces)
        t.botBubble = editor
        t.promptCard = promptCard
        t.promptEdge = contrast ? strokePrimary : strokeSecondary
        t.decisionCard = editor
        t.decisionEdge = contrast ? strokePrimary : strokeSecondary
        t.decisionTagBg = accentText.alpha(dark ? 0.18 : 0.12)
        t.decisionTagFg = ThemeMath.readable(accentText, text: anchor, on: [t.decisionTagBg.over(editorGround), editorGround], ratio: 4.5)
        // Your message is text on a box. Where a skin's box is too close to its text, the text goes toward plain
        // black or white until it reads (the web leaves it; Solarized dark is 4.4:1 there).
        let meGround = meBubble.over(pageGround)
        let strongest: RGBA = RGBA.white.contrast(with: meGround) >= RGBA.black.contrast(with: meGround) ? .white : .black
        var meInk = primaryLabel
        for keep in stride(from: 100.0, through: 0, by: -10) {
            meInk = primaryLabel.mixOklab(keep, strongest)
            if meInk.over(meGround).contrast(with: meGround) >= 4.5 { break }
        }
        t.meBubble = meBubble; t.meText = meInk
        // The same ink appears on timestamps and attachment details. The box can be much darker than the page.
        t.meTime = ThemeMath.readable(textTertiary, text: meInk, on: [meGround])
        t.codeFill = editor; t.codeFillOnBubble = editor
        t.codeText = ThemeMath.readable(ink.alpha(0.86).over(editor), text: anchor, on: [editorGround], ratio: 4.5)
        t.grouped = grouped
        t.statusWorking = dark ? primaryLabel : accentText
        t.editor = editor; t.elevated = elevated; t.sidebar = sidebar
        t.strokePrimary = strokePrimary; t.strokeSecondary = strokeSecondary; t.strokeTertiary = strokeTertiary
        t.meBorder = meBorder; t.composerBorder = composerBorder
        t.tabIdle = ThemeMath.readable(tabIdle, text: primaryLabel, on: [sidebarGround, elevatedGround, groupedCardGround], ratio: 3.0)
        let barGround = dark ? elevatedGround : groupedCardGround
        let tabSeed = skinID == "nous-alt" && dark ? seeds.ring : (dark ? accent.raisingL(to: 57) : accent)
        t.tabSelected = resolveTabSelected(accent: tabSeed, label: contrast ? anchor : primaryLabel,
                                           idle: t.tabIdle, grounds: [barGround, sidebarGround, pageGround], dark: dark)
        t.composerGlyph = label3    // editorGround is included in surfaces
        t.caret = primaryLabel
        // Status colours keep iOS's own (a Failed job, an error), in the shade that reads on page, cards and bubbles.
        t.red = ThemeMath.readable(t.red, text: anchor, on: surfaces)
        t.orange = ThemeMath.readable(t.orange, text: anchor, on: surfaces)
        t.green = ThemeMath.readable(t.green, text: anchor, on: surfaces)
        return t
    }

    /// [portal] The redesigned Mac Hermes Agent desktop app ("Portal") as its shell paints it with no artwork and the
    /// blue accent, its out-of-the-box state. Every value is the desktop's own: a literal, an ink step, or one of its
    /// `color-mix(in srgb, …)` chains evaluated here with the same maths (`RGBA.mix`), so nothing is rounded before it
    /// is painted. Paths are under the desktop's `apps/desktop/src`: `color.css`, `raw.css` and `bridge.css` are in
    /// `app/redesign/tokens`, `portal-composer.css` and `portal-artwork.css` in `app/redesign`, `redesign.css` in
    /// `components/assistant-ui/thread`. `themes/portal.ts` is the classic shell's palette; the redesigned shell
    /// re-points every surface, so only its ink and its dark primary pair are read here.
    ///
    /// The app's High Contrast uses stronger ink steps from the desktop for words, lines and edges. The stage,
    /// panels, cards and brand colours stay the same, including the darker waiting ink used in light mode.
    /// Your message's box, a code card and a table's head take the selected-row step (color.css:201).
    /// The pressed control fill takes ink 14 (raw.css:117).
    static func portalDesktop(dark: Bool, contrast: Bool) -> ThemeTokens {
        let white = RGBA.white, black = RGBA.black, clear = RGBA(unit: 0, 0, 0, 0)
        let blue = RGBA(hex: 0x0000F2)                             // raw.css:6, the tint of every panel (color.css:10)
        let ink = dark ? RGBA(hex: 0xF2F2F2) : RGBA(hex: 0x171719)   // --ui-base: themes/portal.ts:37, :12
        /// `--portal-raw-ink-N` (raw.css:110-127) and the role tokens that spell the same mix out.
        func step(_ light: Double, _ darkShare: Double, strong: Double? = nil) -> RGBA {
            ink.faded(contrast ? (strong ?? (dark ? darkShare : light)) : (dark ? darkShare : light))
        }

        // Surfaces: veils the desktop flattens onto its window canvas.
        let canvas = portalCanvas(dark: dark)
        // --portal-surface-stage, a conversation's ground (bridge.css:26): #0D0D23 (color.css:114-122), #F9F9F9 (:383-387).
        let stage = dark ? white.mix(5, black.mix(85, blue.mix(60, canvas))) : black.mix(2, white.mix(96, canvas))
        // --portal-sidebar-background: #06061F (color.css:125-133), #FFFFFF (:388).
        let sidebar = dark ? white.mix(2, black.mix(85, blue.mix(70, canvas))) : white.mix(98, canvas)
        // --portal-page-background, a page's body (bridge.css:54-58): #0E0E22 (color.css:137-145), #FCFCFC (:389),
        // as it is painted (`portalPagePainted`: light carries the grain).
        let pageBody = portalPagePainted(dark: dark, page: dark ? white.mix(5, black.mix(80, blue.mix(40, canvas))) : white.mix(80, canvas))
        // --portal-surface-card, see-through on the desktop (color.css:160-164, :406); the app's cards are opaque, so
        // it is laid on the stage: #0A0A1B, #EDEDED.
        let card = (dark ? white.mix(2, black.mix(60, blue.faded(10))) : black.faded(5)).over(stage)
        // --portal-settings-card on a page's body (color.css:167-171, :407): #090918, and black 5 % over the painted
        // light page, #EAEAEB (measured #E9E9E9, desktop-measurements.txt:419; on the bare #FCFCFC it was #F0F0F0).
        let settingsCard = (dark ? white.mix(2, black.mix(65, blue.faded(10))) : black.faded(5)).over(pageBody)
        // --portal-composer-fill, opaque: #171730 (color.css:24-32), #FFFFFF (:419).
        let composer = dark ? white.mix(8, blue.mix(10, black.mix(80, stage))) : white.mix(98, stage)
        // --portal-surface-floating, menus and popovers: raw.css:48 (color.css:158), raw.css:46 (color.css:432-433).
        // The app has one floating token; the desktop's dialogs are #0D0D1E (color.css:156).
        let floating = dark ? RGBA(hex: 0x202033) : RGBA(hex: 0xFFFFFF)
        // --portal-conversation-fill, your message's box and a code card: ink 5 % / 2 % (redesign.css:23, :49).
        let conversationFill = step(2, 5, strong: 10)   // High Contrast: --portal-surface-selected (color.css:201)

        // Text (color.css:48-51, :369-371). High Contrast borrows --portal-tab-ink-active (color.css:348),
        // --portal-settings-section-ink (:197) and --portal-page-description-ink (:57).
        let secondary = step(80, 70, strong: 90)
        let tertiary = step(72, 64, strong: 80)
        let quaternary = step(64, 60, strong: 72)
        // --portal-text-brand: raw.css:37 (color.css:366), raw.css:8 (color.css:19).
        let brandInk = dark ? RGBA(hex: 0x8585FF) : blue

        // Lines. --ui-stroke-primary is --portal-stroke-strong (bridge.css:19, color.css:275), --ui-stroke-secondary
        // ink 14 (bridge.css:21), --ui-stroke-tertiary the hairline (bridge.css:22, color.css:266, :431). High
        // Contrast: raw.css:121, :120, :118.
        let strokePrimary = step(28, 28, strong: 40)
        let strokeSecondary = step(14, 14, strong: 28)
        let hairline = step(10, 10, strong: 20)

        var t = ThemeTokens(
            page: stage,
            label: ink,                                           // --portal-text-primary (color.css:48)
            label2: secondary, label3: tertiary,
            // The app draws glyphs and words in `tint`, and the brand fill (#0000F2) is 2.07:1 on the dark stage, so
            // dark takes the brand ink with the classic palette's own ink for it (themes/portal.ts:44-45). Fills do
            // not: they are `brandFill`, below. Light is --portal-surface-brand with --portal-text-on-brand
            // (color.css:15-16; raw.css:36, :40).
            tint: brandInk, tintText: brandInk,
            onTint: dark ? RGBA(hex: 0x0E0E10) : RGBA(hex: 0xF2F2F2),
            separator: hairline,                                  // --portal-stroke-divider (color.css:269, :430)
            // The desktop has no four-step fill set: its control steps, strongest first. Pressed (color.css:244, :425;
            // High Contrast raw.css:117), hover (:243, :424), rest (:242, :423) and the field (:246, :426).
            fill1: step(8, 10, strong: 14),
            fill2: step(5, 8),
            fill2OnPage: step(5, 8).over(stage),
            fill3: step(3, 5),
            fill4: step(2, 4),
            cellPressed: ink.faded(10).over(stage),              // --portal-surface-selected (color.css:201)
            groupedCard: settingsCard,
            lifted: card,
            searchFill: step(2, 4),                               // --portal-surface-field (color.css:246, :426)
            // --portal-status-pending in dark (#F27900), and the desktop's waiting ink (#8A4B00,
            // --portal-badge-waiting-ink) in light so status text clears 4.5:1 on the painted Settings card (#EAEAEB)
            // at rest as well as under High Contrast (5.66:1 vs. 4.37:1 for #A95500).
            orange: dark ? RGBA(hex: 0xF27900) : RGBA(hex: 0x8A4B00),
            // --portal-text-danger: raw.css:87 (color.css:263), raw.css:84 (color.css:367).
            red: dark ? RGBA(hex: 0xFF7373) : RGBA(hex: 0xA22A20),
            // Derived: the desktop draws no recording dot, so it is the same danger pair.
            alertRed: dark ? RGBA(hex: 0xFF7373) : RGBA(hex: 0xA22A20),
            // --portal-status-online: green at 60 %, see-through as the desktop's (raw.css:51-52, color.css:284);
            // raw.css:54 (color.css:436).
            green: dark ? RGBA(hex: 0x00F279).faded(60) : RGBA(hex: 0x0F6D4A),
            muted: quaternary.over(stage),                        // the floor of the text ladder, opaque on the stage
            // Derived: a reply has no surface on the desktop (redesign.css:745-756). The app boxes one where Reply
            // Bubbles or High Contrast asks, and draws its chips in this colour, so it is the desktop's inline card
            // in a transcript, --portal-surface-card-inline (color.css:327, :456): #19192D, #F5F5F5.
            botBubble: ink.mix(dark ? 5 : 2, stage),
            promptCard: card,                                     // the pending-action card (redesign.css:431-437)
            promptEdge: contrast ? strokeSecondary : hairline,    // --portal-stroke-hairline (color.css:266, :431)
            decisionCard: card,                                   // derived: the desktop has no ask card; the same card
            decisionEdge: contrast ? strokeSecondary : hairline,
            // --portal-surface-brand-selected (color.css:40, :368; raw.css:135-136) under the brand ink.
            decisionTagBg: blue.faded(dark ? 25 : 12),
            decisionTagFg: brandInk,
            // Laid on the stage as it is painted (`portalStagePainted`), so in light the box is darker than the page
            // as the desktop's is (measured #EFEFEF on #F3F3F4); on the bare #F9F9F9 token it came out #F5F5F5, paler
            // than the grained stage round it. Opaque: the app reads this colour for more than the box.
            meBubble: conversationFill.over(portalStagePainted(dark: dark, stage: stage)),   // redesign.css:668-672
            meText: ink,                                          // --ui-text-primary (redesign.css:673)
            meTime: tertiary,                                     // --ui-text-tertiary (redesign.css:716-721)
            codeFill: conversationFill,                           // redesign.css:843-847
            codeFillOnBubble: conversationFill.over(stage),
            // The code themes' own foreground (components/chat/shiki-config.ts:9): github-light-default's #1F2328, and
            // github-dark-dimmed's #ADBAC7 through the dark filter (styles.css:2567-2569), #A1ABB5.
            codeText: dark ? RGBA(hex: 0xA1ABB5) : RGBA(hex: 0x1F2328),
            grouped: pageBody,
            statusWorking: brandInk,                              // the "working" chip (redesign.css:301-304)
            editor: composer, elevated: floating, sidebar: sidebar,
            strokePrimary: strokePrimary, strokeSecondary: strokeSecondary, strokeTertiary: hairline,
            // No rim at rest (redesign.css:659-665; on hover it is ink 28 %, :677-679). High Contrast: raw.css:122.
            meBorder: contrast ? ink.faded(50) : clear,
            // --portal-stroke-field while you type (portal-composer.css:831-834; color.css:273, :435). High Contrast
            // is the desktop's own boundary ink for the light card, raw.css:123 (portal-composer.css:116-120).
            composerBorder: step(32, 24, strong: 60),
            composerGlyph: tertiary,                              // the voice chevron's ink (portal-composer.css:1117-1123)
            caret: ink,                                           // the shell sets no caret-color: the text's own
            // The global rail's pair (color.css:235-236, :395). High Contrast idles on --portal-tab-ink (color.css:347).
            tabSelected: ink,
            tabIdle: step(60, 60, strong: 72))
        // --portal-surface-brand under --portal-text-on-brand, the same in both modes (color.css:15-16; raw.css:6,
        // :40): the running app's switch track, selected segment and "SELECTED" tag measure #0000F2 in dark.
        t.brandFill = blue
        t.onBrandFill = RGBA(hex: 0xF2F2F2)
        // The card's border at rest: --portal-stroke-control in light, the hairline in dark (portal-composer.css:821,
        // :826-829; color.css:434, :266). High Contrast: raw.css:122, always under the typing line's 60 %.
        t.composerRest = step(26, 10, strong: 50)
        // A row's description, ink 72 % in both modes (color.css:57; measured :601), and a section's name, ink 80 %
        // (color.css:197; measured :599). High Contrast keeps the look's secondary ink for both.
        if !contrast {
            t.detailInk = ink.faded(72)
            t.sectionInk = ink.faded(80)
        }
        // A table's body is lines alone (redesign.css:849-863); its head is shaded, `bg-muted/35`
        // (components/assistant-ui/markdown-text.tsx:803; `PortalTranscript.tableHead`: #131322 on the dark stage,
        // and #F3F3F3 over the bare light token where the desktop's grained stage makes it #F0F0F0). High Contrast
        // shades it more (color.css:201).
        t.desktopTableBody = clear
        t.desktopTableHead = contrast ? ink.faded(10) : PortalTranscript.tableHead(dark: dark)
        return t
    }

    /// [portal] The desktop's window canvas, which its rails and title band show: the ground of "no artwork"
    /// (portal-artwork.css:98-100, :227-229), #0D0D1B in dark (white 5 % over black 94 % over the brand blue,
    /// color.css:74-78) and #F2F2F2 in light (raw.css:40, color.css:94). The Mac's frame is drawn in it (`MacGlassShell`).
    static func portalCanvas(dark: Bool) -> RGBA {
        dark ? RGBA.white.mix(5, RGBA.black.mix(94, RGBA(hex: 0x0000F2))) : RGBA(hex: 0xF2F2F2)
    }

    /// [portal] The stage as the desktop paints it: its token in dark (#0D0D23; the dark stage carries no grain), and
    /// in light the token under the stage's grain (portal-artwork.css:346-367), measured #F3F3F4
    /// (desktop-measurements.txt:409).
    static func portalStagePainted(dark: Bool, stage: RGBA) -> RGBA { dark ? stage : RGBA(hex: 0xF3F3F4) }

    /// [portal] A page's body as the desktop paints it: its token in dark (measured #0D0D22, :127), and in light the
    /// token under the page's grain, measured #F6F6F7 (desktop-measurements.txt:418; the bare token is #FCFCFC).
    static func portalPagePainted(dark: Bool, page: RGBA) -> RGBA { dark ? page : RGBA(hex: 0xF6F6F7) }

    /// [portal] The veil a conversation's stage is before the desktop flattens it onto the canvas
    /// (--portal-surface-stage-veil-conversation): #0E0E23 at 94.3 % in dark (color.css:107-111), #FAFAFA at 96.1 % in
    /// light (:378-382). Over `portalCanvas` it is the `page` token exactly; the Mac's see-through card is drawn in it.
    static func portalStageVeil(dark: Bool) -> RGBA {
        dark ? RGBA.white.mix(5, RGBA.black.mix(85, RGBA(hex: 0x0000F2).faded(60))) : RGBA.black.mix(2, RGBA.white.faded(96))
    }

    /// [theme-refine] Deepens a dark grouped canvas away from `page` when the seed sidebar equals or sits within
    /// `minDelta` of `page`, so Settings, More, and sheets stay visually distinct from the chat canvas.
    static func steppedGroupedDark(page: RGBA, ink: RGBA, minDelta: Double) -> RGBA {
        let ground = page.over(.white)
        // If page is already near-black, lift slightly toward ink; otherwise recess gently toward black.
        if ground.labL < 6 {
            var keep = 96.0
            var candidate = ground.mix(keep, ink)
            while keep > 82, candidate.labDistance(to: ground) < minDelta {
                keep -= 1
                candidate = ground.mix(keep, ink)
            }
            return candidate
        }
        var keep = 92.0
        var candidate = ground.mix(keep, .black)
        while keep > 40, candidate.labDistance(to: ground) < minDelta {
            keep -= 4
            candidate = ground.mix(keep, .black)
        }
        if candidate.labDistance(to: ground) >= minDelta { return candidate }
        // Page is too close to black to recess further: lift gently toward ink instead.
        var liftKeep = 96.0
        var lifted = ground.mix(liftKeep, ink)
        while liftKeep > 82, lifted.labDistance(to: ground) < minDelta {
            liftKeep -= 1
            lifted = ground.mix(liftKeep, ink)
        }
        return lifted
    }

    /// [theme-refine] Ensures floating menus, popovers, and elevated panels cleanly separate from `page` while
    /// preserving each skin's hue (`tintTarget`) instead of desaturating toward flat charcoal grey.
    static func steppedMenuSurface(candidate: RGBA, page: RGBA, ink: RGBA, dark: Bool, minDelta: Double, tintTarget: RGBA? = nil) -> RGBA {
        let ground = page.over(.white)
        let resolved = candidate.over(ground)
        let stepTarget = (tintTarget ?? ink).over(ground)
        if dark {
            if resolved.labL > ground.labL && resolved.labDistance(to: ground) >= minDelta { return resolved }
            let target = stepTarget.labL > ground.labL ? stepTarget : ink.over(ground)
            var keep = 94.0
            var lifted = ground.mix(keep, target)
            while keep > 64, lifted.labDistance(to: ground) < minDelta {
                keep -= 1
                lifted = ground.mix(keep, target)
            }
            if lifted.labDistance(to: ground) >= minDelta { return lifted }
            keep = 94.0
            lifted = ground.mix(keep, ink)
            while keep > 76, lifted.labDistance(to: ground) < minDelta {
                keep -= 1
                lifted = ground.mix(keep, ink)
            }
            return lifted
        }
        if resolved.labDistance(to: ground) >= minDelta { return resolved }
        if ground.labL < 96.5 {
            let light = RGBA.white.mix(88, ground)
            if light.labDistance(to: ground) >= minDelta { return light }
        }
        // Step along the skin's own cool/warm border tint first so light surfaces keep their native hue.
        if stepTarget.labDistance(to: ground) >= minDelta {
            var keep = 90.0
            var stepped = ground.mix(keep, stepTarget)
            while keep > 40, stepped.labDistance(to: ground) < minDelta {
                keep -= 3
                stepped = ground.mix(keep, stepTarget)
            }
            if stepped.labDistance(to: ground) >= minDelta { return stepped }
        }
        var keep = 96.0
        var stepped = ground.mix(keep, ink)
        while keep > 84, stepped.labDistance(to: ground) < minDelta {
            keep -= 1
            stepped = ground.mix(keep, ink)
        }
        return stepped
    }

    /// [theme-refine] Ensures the Desktop Look sidebar and light grouped canvas visibly separate from `page`
    /// while preserving each skin's native tint (never greying cool/warm skins toward neutral charcoal).
    static func steppedDesktopSidebar(seeds: SkinSeeds, page: RGBA, ink: RGBA, dark: Bool, skinID: String, minDelta: Double) -> RGBA {
        let ground = page.over(.white)
        let seedSidebar: RGBA
        if let explicit = seeds.sidebarBackground, explicit != seeds.background {
            seedSidebar = explicit
        } else if let ownGrouped = SkinCatalog.ownLooks[skinID]?.pick(dark).grouped {
            seedSidebar = ownGrouped
        } else {
            seedSidebar = dark ? ground.mix(76, .black) : ground.mix(93, seeds.mutedForeground)
        }
        let resolved = seedSidebar.over(ground)
        if resolved.labDistance(to: ground) >= minDelta { return resolved }
        if dark {
            return steppedGroupedDark(page: ground, ink: ink, minDelta: minDelta)
        }
        // Preserve the skin's cool/warm sidebar hue by deepening `resolved` toward `sidebarBorder` / `border` first.
        let borderTarget = (seeds.sidebarBorder ?? seeds.border).over(ground)
        if borderTarget.labDistance(to: ground) >= minDelta {
            var keep = 92.0
            var stepped = resolved.mix(keep, borderTarget)
            while keep > 40, stepped.labDistance(to: ground) < minDelta {
                keep -= 3
                stepped = resolved.mix(keep, borderTarget)
            }
            if stepped.labDistance(to: ground) >= minDelta { return stepped }
        }
        var keep = 94.0
        var stepped = resolved.mix(keep, seeds.mutedForeground)
        while keep > 76, stepped.labDistance(to: ground) < minDelta {
            keep -= 2
            stepped = resolved.mix(keep, seeds.mutedForeground)
        }
        if stepped.labDistance(to: ground) < minDelta {
            keep = 95.0
            stepped = resolved.mix(keep, ink)
            while keep > 84, stepped.labDistance(to: ground) < minDelta {
                keep -= 1
                stepped = resolved.mix(keep, ink)
            }
        }
        return stepped
    }

    /// [theme-refine] Raises a faint translucent border's alpha in place until it reaches `targetContrast` on `ground`.
    private static func boostStroke(_ stroke: RGBA, on ground: RGBA, targetContrast: Double) -> RGBA {
        var alpha = stroke.a
        var result = stroke
        while alpha < 0.30, result.over(ground).contrast(with: ground) < targetContrast {
            alpha = min(0.30, alpha + 0.02)
            result = stroke.alpha(alpha)
        }
        return result
    }

    /// [theme-refine] Idle tab icon/label colour: legible (>= 3.0:1) yet quiet (capped around ~4.6:1 when possible)
    /// so the active tab always reads clearly ahead of inactive tabs.
    static func resolveTabIdle(seed: RGBA, label: RGBA, on ground: RGBA) -> RGBA {
        let readable = ThemeMath.readable(seed, text: label, on: [ground], ratio: 3.1)
        let solid = readable.over(ground)
        if solid.contrast(with: ground) <= 5.2 { return solid }
        // Pull overly bright idle seeds gently toward the background without dropping below 3.5:1.
        var current = solid
        for keep in stride(from: 95.0, through: 40.0, by: -5.0) {
            let softer = solid.mixOklab(keep, ground)
            if softer.contrast(with: ground) < 3.6 { break }
            current = softer
            if current.contrast(with: ground) <= 4.6 { break }
        }
        return current
    }

    /// [theme-refine] Active tab icon/label colour: starts from the skin's vivid brand accent at 3.2:1 non-text
    /// contrast (preserving hue instead of desaturating to 4.5:1 body-text rules), and guarantees perceptual
    /// separation from `idle` (promoting to strong ink on achromatic/ink skins like Paper and Mono).
    static func resolveTabSelected(accent: RGBA, label: RGBA, idle: RGBA, grounds: [RGBA], dark: Bool) -> RGBA {
        let solidGrounds = grounds.map { $0.over(.white) }
        guard let bar = solidGrounds.first else { return accent }
        let idleOnBar = idle.over(bar)
        let candidate = ThemeMath.readable(accent, text: label, on: solidGrounds, ratio: 3.2).over(bar)
        let chroma = (max(candidate.r, max(candidate.g, candidate.b)) - min(candidate.r, min(candidate.g, candidate.b))) * 100.0
        let delta = candidate.labDistance(to: idleOnBar)
        let lumRatio = candidate.contrast(with: idleOnBar)
        // Vivid accents clearly separated from idle keep their exact hue.
        if delta >= 24 && (chroma >= 20 || lumRatio >= 1.65) { return candidate }
        // Muted accents (e.g. Rosé Pine Dawn iris) whose lightness sits right on top of idle: deepen/brighten
        // toward pure black/white while keeping hue before falling back to full label.
        if chroma >= 12 {
            let pole: RGBA = dark ? .white : .black
            for keep in stride(from: 90.0, through: 55.0, by: -5.0) {
                let shifted = candidate.mixOklab(keep, pole)
                let passesGrounds = solidGrounds.allSatisfy { shifted.over($0).contrast(with: $0) >= 3.2 }
                if passesGrounds, shifted.labDistance(to: idleOnBar) >= 24, shifted.contrast(with: idleOnBar) >= 1.55 {
                    return shifted
                }
            }
        }
        // Achromatic or ink-accent skins (Paper, Mono): use full primary ink/anchor so active clearly outshines idle.
        let anchor: RGBA = dark ? .white : .black
        let strongLabel = label.over(bar)
        if strongLabel.labDistance(to: idleOnBar) >= 24 && strongLabel.contrast(with: idleOnBar) >= 1.65 {
            return strongLabel
        }
        return anchor
    }

    /// [cards] A standalone chat card's surface: clearly separated from `page` in the skin's own hue while keeping
    /// `label` at 4.5:1 or better. On tinted light pages, lifts toward white (increasing contrast); on near-white
    /// light pages and all dark pages, steps toward `ink` without crossing below 4.5:1.
    static func liftedCard(page: RGBA, ink: RGBA, label: RGBA, dark: Bool, contrast: Bool) -> RGBA {
        let ground = page.over(.white)
        if dark {
            var keep = contrast ? 89.0 : 92.0
            var card = ground.mix(keep, ink)
            while keep < 98, label.over(card).contrast(with: card) < 4.5 {
                keep += 1
                card = ground.mix(keep, ink)
            }
            return card
        }
        if ground.labL < 97.5 {
            let light = RGBA.white.mix(85, ground)
            if light.labDistance(to: ground) >= 2.2 { return light }
        }
        var keep = contrast ? 93.0 : 95.0
        var card = ground.mix(keep, ink)
        while keep < 99, label.over(card).contrast(with: card) < 4.5 {
            keep += 1
            card = ground.mix(keep, ink)
        }
        return card
    }
}
