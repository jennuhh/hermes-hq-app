// desktoplook: the bundled theme skins (spec 3x-desktoplook §4.2). Labels, descriptions and order are the desktop's
// (`themes/presets.ts:66-415`), plus Rosé Pine, the app's own; the palettes live in SkinSeeds.generated.swift.

import Foundation

/// One palette of a skin: the slots of `ThemePresetColors` the phone uses.
nonisolated struct SkinSeeds: Sendable, Hashable {
    var background: RGBA
    var foreground: RGBA
    var card: RGBA
    var muted: RGBA
    var mutedForeground: RGBA
    var popover: RGBA
    var primary: RGBA
    var secondary: RGBA
    var accent: RGBA
    var border: RGBA
    var input: RGBA
    var ring: RGBA
    var midground: RGBA?
    var composerRing: RGBA?
    var destructive: RGBA
    var sidebarBackground: RGBA?
    var sidebarBorder: RGBA?
    var userBubble: RGBA?
    var userBubbleBorder: RGBA?

    /// The brand accent (`c.midground ?? c.ring`, context.tsx).
    var brand: RGBA { midground ?? ring }
    /// What the desktop paints for this palette whatever mode was asked (`renderedModeFor`, context.tsx:185-201).
    var rendersDark: Bool { 0.2126 * background.r + 0.7152 * background.g + 0.0722 * background.b <= 0.5 }
}

nonisolated struct Skin: Sendable, Hashable, Identifiable {
    var id: String
    var label: String
    var description: String
    /// The skin's own typeface (`monospacedFamily` for Cyberpunk), or nil for the system font. What text is drawn in
    /// is `ThemeState.effectiveSansFamily`.
    var sansFamily: String?
    var light: SkinSeeds
    var dark: SkinSeeds?
    /// Its own iOS look and code colours (SkinOwnLooks.swift), nil for the general rules.
    var ownLook: SkinOwnLook.Pair? = nil
    var syntax: SyntaxColours.Pair? = nil

    /// Sentinel family name requesting the system monospace typeface (`SF Mono`) instead of a named font family.
    static let monospacedFamily = "SF Mono"
    /// [portal] The redesigned desktop app's UI face, bundled as MonaSans.ttf (`--portal-font-body`,
    /// app/redesign/tokens/type.css:27). No skin names it: Portal draws in it (`ThemeState.effectiveSansFamily`).
    static let portalSansFamily = "Mona Sans"

    /// Whether this skin uses the system monospace typeface (`SF Mono`) for UI text in both looks.
    var usesMonospacedUI: Bool { sansFamily == Self.monospacedFamily }

    /// One palette only (Midnight, Ember, Mono, Slate, Cyberpunk, Lobster): Light and Dark draw the same.
    var hasOneLook: Bool { dark == nil }
    /// The theme card's tag for a one-palette skin: "Dark Only" / "Light Only" (stress test 2026-10-28 #88), nil otherwise.
    var onlyModeTag: String? { hasOneLook ? (light.rendersDark ? "Dark Only" : "Light Only") : nil }

    func seeds(dark wantsDark: Bool) -> SkinSeeds { wantsDark ? (dark ?? light) : light }

    /// [portal] The line under the skin's name on its card. Nous is "neutral greys" in the Native Look only: in the
    /// Hermes Look it draws as the Hermes desktop app (`ThemeSet.isPortalDesktop`), and its card says so. Hermes Portal
    /// draws the same there, so its card (shown only while it is the one picked, `SkinCatalog.offered`) says that
    /// instead of repeating Nous's line.
    func description(in state: ThemeState) -> String {
        guard ThemeResolver.paintsPortal(skinID: id, desktopLook: state.desktopLook, side: state.side) else { return description }
        return id == SkinCatalog.defaultID ? Skin.portalLookLine : Skin.portalTwinLine
    }
    static let portalLookLine = "The Hermes desktop app’s look: navy, soft white, electric blue"
    static let portalTwinLine = "The same as Nous in the Hermes Look. A navy theme of its own in the Native Look"

    /// [paper-links] The accent can't be told from the text in either palette (ΔE76 under 15): Paper's ink and
    /// Cyberpunk's green. A link in a reply is drawn in the accent, so in these skins it is underlined as well.
    var accentReadsAsText: Bool {
        [light, dark].compactMap { $0 }.contains { $0.brand.labDistance(to: $0.foreground) < 15 }
    }
}

nonisolated enum SkinCatalog {
    static let defaultID = "nous"
    /// The default before this layer existed (the migration compares against it, §4.4).
    static let oldDefaultID = "nous"
    /// [portal] The redesigned desktop app's skin (`themes/portal.ts`); see `ThemeSet.isPortalDesktop`.
    static let portalID = "portal"
    static let iosID = "ios"
    /// The desktop's default skin: what the Desktop Look hands iOS System over to (§5.6).
    static let desktopDefaultID = "nous"

    private static let meta: [(String, String, String, String?)] = [
        ("nous", "Nous", "Neutral greys with Nous blue", nil),   // UX study #70: was "GitHub chrome, Nous blue accent"
        // [portal] The redesigned desktop app's own skin. In the Hermes Look, Nous (that look's default) draws as it does.
        // Its typeface comes with Portal (`ThemeState.effectiveSansFamily`), so in the Native Look it is the system's.
        ("portal", "Hermes Portal", "Hermes Desktop’s midnight navy and soft white with electric blue", nil),
        // Not a desktop skin (owner 2026-11-16): Claude's warm ivory page; its palettes are desktop-tokens.py's APP_ONLY.
        ("paper", "Paper", "Warm ivory and ink, easy on the eyes", nil),
        ("github", "GitHub", "GitHub Light Default and Dark Default", nil),
        ("catppuccin", "Catppuccin", "Soothing pastels — Latte and Mocha", nil),
        ("everforest", "Everforest", "Warm, low-contrast forest greens", nil),
        ("solarized", "Solarized", "Fixed-contrast light and dark", nil),
        // Not a desktop skin (owner 2026-11-01): its palettes are desktop-tokens.py's APP_ONLY table.
        ("rose-pine", "Rosé Pine", "Muted pine, rosé and iris — Dawn and Main", nil),
        ("nous-alt", "Nous Alt", "Glass neutrals, cream on mission-blue", nil),
        // App-only skins from Synara's palette catalog (owner 2026-11-26): desktop-tokens.py's APP_ONLY table.
        ("codex", "Codex", "Clean white and deep graphite with crisp Codex blue", nil),
        ("notion", "Notion", "Warm editorial ink in light and calm charcoal in dark", nil),
        ("vercel", "Vercel", "Pure white and true OLED black with electric blue", nil),
        // Light Owl in light (owner 2026-12-02, "a light mode version"), Night Owl in dark.
        ("night-owl", "Night Owl", "Light Owl paper by day, deep midnight navy by night", nil),
        ("midnight", "Midnight", "Deep blue-violet with cool accents", nil),
        ("ember", "Ember", "Warm crimson and bronze — forge vibes", nil),
        ("mono", "Mono", "Clean grayscale — minimal and focused", nil),
        ("slate", "Slate", "Cool slate blue — focused developer theme", nil),
        ("cyberpunk", "Cyberpunk", "Neon green on black — matrix terminal", Skin.monospacedFamily),
        ("lobster", "Lobster", "Deep slate navy with crisp zinc text and coral red", nil),
        // [mac] Stress test 2026-10-28 #27: on a Mac the same colours are the Mac's own system colours too.
        ("ios", DeviceWord.isMac ? "Apple System" : "iOS System",
         DeviceWord.isMac ? "Apple’s system colors, true black in dark, system blue" : "iOS colors, true black in dark, system blue", nil),
    ]

    static let all: [Skin] = meta.compactMap { id, label, description, sans in
        guard let pair = seeds[id] else { return nil }
        return Skin(id: id, label: label, description: description, sansFamily: sans, light: pair.light, dark: pair.dark,
                    ownLook: ownLooks[id], syntax: syntaxColours[id])
    }

    /// [openclaw-themes] OpenClaw's own themes, shown instead of `all` on an OpenClaw gateway (owner 2026-12-07: "open
    /// claw themes, not the same themes that are on the Hermes agent side"). Palettes: OpenClawSkinSeeds.generated.swift.
    static let openClawDefaultID = "oc-claw"
    static let openClaw: [Skin] = openClawMeta.compactMap { item in
        guard let pair = openClawSeeds[item.id] else { return nil }
        return Skin(id: item.id, label: item.label, description: item.description, sansFamily: item.sans,
                    light: pair.light, dark: pair.dark)
    }

    /// [openclaw-themes] The skins the theme picker offers on that side.
    static func list(for side: ThemeSide) -> [Skin] { side == .openClaw ? openClaw : all }
    /// [portal] The cards the picker shows for a state: the side's list, less Hermes Portal where it draws exactly as
    /// Nous does (the Hermes Look on the Hermes side), unless it is the one picked. Nothing stored changes.
    static func offered(in state: ThemeState) -> [Skin] {
        let twin = ThemeResolver.paintsPortal(skinID: portalID, desktopLook: state.desktopLook, side: state.side)
        return list(for: state.side).filter { !(twin && $0.id == portalID && state.skinID != portalID) }
    }
    static func defaultID(for side: ThemeSide) -> String { side == .openClaw ? openClawDefaultID : defaultID }
    /// The side whose list holds this id, nil for an id in neither.
    static func side(of id: String) -> ThemeSide? {
        if all.contains(where: { $0.id == id }) { return .hermes }
        return openClaw.contains { $0.id == id } ? .openClaw : nil
    }

    /// Either side's skin, so a preview of any card resolves.
    static func skin(_ id: String) -> Skin? { all.first { $0.id == id } ?? openClaw.first { $0.id == id } }
    /// That side's skin only.
    static func skin(_ id: String, on side: ThemeSide) -> Skin? { list(for: side).first { $0.id == id } }
    /// A stored id that is not in the catalog (retired, corrupt) draws as the default (the side's own).
    static func resolved(_ id: String?, side: ThemeSide = .hermes) -> Skin {
        id.flatMap(skin) ?? skin(defaultID(for: side)) ?? all[0]
    }
    /// [openclaw-themes] A stored pick read for one side: an id of the other side (or none) is that side's default.
    static func resolved(stored id: String?, on side: ThemeSide) -> Skin {
        id.flatMap { skin($0, on: side) } ?? skin(defaultID(for: side)) ?? all[0]
    }
}

/// [openclaw-themes] Which app the themes and the look's name follow: Hermes, or OpenClaw while the active account is
/// an OpenClaw gateway (owner 2026-12-07: "even, like, the toggle between the native and the other type of theming is
/// gonna need different names"). The Desktop Look keeps its internal name on both.
nonisolated enum ThemeSide: String, Sendable, Hashable, CaseIterable {
    case hermes, openClaw

    init(openClaw: Bool) { self = openClaw ? .openClaw : .hermes }

    /// The look's short name: the Look switch's card and the Text Box segment.
    var lookShortName: String { self == .openClaw ? "OpenClaw" : "Hermes" }
    /// The look's name in sentences, search and labels.
    var lookName: String { "\(lookShortName) Look" }
    var skins: [Skin] { SkinCatalog.list(for: self) }

    /// The side saved last (the active account's), for code off the main actor. Views read `Theme.shared.state.side`.
    static var current: ThemeSide { ThemeStore().side }
}
