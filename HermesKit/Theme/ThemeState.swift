// desktoplook: what the person chose (spec 3x-desktoplook §4.4, §5.6, §6, §7). Kept on this device
// (`UserDefaults`), with cross-device choices listed in SyncedSettingKeys.

import Foundation

nonisolated struct ThemeState: Sendable, Hashable {
    /// The stored skin id resolved against the catalog.
    var skinID: String = SkinCatalog.defaultID
    var desktopLook = false
    /// The stored choice; it only draws while the Desktop Look is on.
    var highContrast = false
    /// The stored choice (percent), in both looks ([density] on the iPhone and iPad too since 2026-11-09; the Mac's
    /// iOS look had it already).
    var uiScalePercent = 100
    /// The stored choice (points); it only applies with the Desktop Look off (the look has `desktopCorners`).
    var bubbleCorners = ThemeState.defaultBubbleCorners
    /// [desktop-corners] The Desktop Look's own corner for your messages and its text box (owner 2026-11-08: "I want to
    /// be able to still control the radius of the chat bubbles"). Follows `desktopRadius` unless customized in Chat Bubbles.
    var desktopCorners = ThemeState.defaultDesktopCorners
    /// True when Chat Bubbles › Corners was explicitly overridden for the Desktop Look instead of following `desktopRadius`.
    var desktopCornersOverridden = false
    /// [desktop-radius] Base corner radius (points) for all surfaces in the Hermes Look (cards, lists, buttons, pills,
    /// sheets, and chats unless Chat Bubbles overrides them). 4 pt is the default, the desktop app's card corner; [portal] left
    /// there, Portal draws the redesigned desktop app's own corners (`portalOwnShape`).
    var desktopRadius = ThemeState.defaultDesktopRadius
    /// [desktop-composer] The Desktop Look's text box: the desktop's flat bordered box by default for chrome cohesion,
    /// with an option in Chat Bubbles › Text Box to switch to the iOS look's Liquid Glass bar.
    var desktopComposer = DesktopComposer.box
    /// [glass-bubbles] [tinted-bubbles] The stored choice: Liquid Glass tinted with the skin's own bubble colour (owner
    /// 2026-11-01: "the tinted glass kind of wins everywhere"), the solid fill, or the bubble's colour over a soft copy
    /// of the Chat Background (owner 2026-11-01, Telegram's bubbles). Only with the Desktop Look off; Solid unless
    /// another was picked (owner 2026-11-02: "Make the solid chat bubble type the default").
    var bubbleStyle = BubbleStyle.solid
    /// [top-edge] How rows meet the top bar where they scroll under it (Theme › Look › Top Edge): the soft fade, or a
    /// frosted band with a straight bottom (owner 2026-11-03, Claude's app: "straight across in a rectangle"). Hard
    /// unless Soft was picked (owner 2026-11-04, after build 732: "I like the hard top edge", then Hard as the default).
    var topEdge = TopEdge.hard
    /// [density] Theme › Density: Standard, or Compact's smaller faces and shorter rows on the Bots and Sessions pages
    /// (a tester 2026-11-08: "everything a lot more compact", who used the Desktop Look at 90 % for it; owner: the same
    /// choice in the iOS look). Only with the Desktop Look off: the look keeps its own rows.
    var density = ListDensity.standard
    /// [desktop-density] The Desktop Look's own Density (owner 2026-11-22): Compact, the look's rows as they were,
    /// unless Standard was picked there, so nobody's Desktop Look changes until they choose. Each look keeps its own.
    var desktopDensity = ListDensity.compact
    /// [message-colour] Chat Bubbles › Colour: the colour of your own messages. The theme's own unless another was
    /// picked (owner 2026-11-11: "keep the blue but make an option for Mac and iOS where you can change the color").
    /// Only with the Desktop Look off: the look keeps its own boxes.
    var messageColour = MessageColour.theme
    /// [plain-replies] Chat Bubbles › Reply Bubbles off: a bot's reply has no bubble, its words full width straight on
    /// the page, as in Claude's app (owner 2026-11-15: "turn off the bot's chat bubbles so that their responses show
    /// full width just plain in the chat"). Your own messages keep theirs. Off unless picked; in the Desktop Look,
    /// replies are plain already unless High Contrast is on, where turning Reply Bubbles off keeps them plain too
    /// (`appliedPlainReplies`).
    var plainReplies = false
    /// [openclaw-themes] The side the app is on: OpenClaw's themes and look name on an OpenClaw gateway. `skinID` is
    /// the skin in use on this side (each side keeps its own pick), so an OpenClaw skin is never the standard Nous.
    var side = ThemeSide.hermes

    static let `default` = ThemeState()
    static let scalePresets = [90, 100, 110, 125, 150]
    /// The chat bubbles' corner in the standard look (Sand 18 pt pill bubbles), and how far the slider on the Theme page goes.
    static let defaultBubbleCorners = 18
    static let bubbleCornerRange = 0...24
    /// [desktop-corners] The desktop's own box corner (phone-ui-desktop.css:59-66), on the same slider.
    static let defaultDesktopCorners = 4
    /// [desktop-radius] The Hermes Look's default base border radius and slider range (points).
    static let defaultDesktopRadius = 4
    static let desktopRadiusRange = 0...20
    /// [portal] The redesigned desktop app's chat surface: your message's box, a code card, a card in the transcript
    /// (`--portal-radius-surface`, app/redesign/tokens/shape.css:17; redesign.css:666, :845).
    static let portalSurfaceRadius = 6
    /// [portal] The redesigned desktop app's composer card, 0.75rem at its 16px root (`--portal-radius-composer`,
    /// app/redesign/tokens/shape.css:23; portal-composer.css:822).
    static let portalComposerRadius = 12

    var skin: Skin { SkinCatalog.resolved(skinID, side: side) }
    var contrastApplies: Bool { desktopLook && highContrast }
    /// [density] Compact draws only in the iOS look.
    var compact: Bool { !desktopLook && density == .compact }
    /// [desktop-density] The Desktop Look at Standard: larger faces, taller rows, two lines of preview. Its Compact
    /// is the look as it was.
    var desktopRoomy: Bool { desktopLook && desktopDensity == .standard }
    /// [desktop-density] The Density of the look in use (what Appearance's control shows).
    var appliedDensity: ListDensity { desktopLook ? desktopDensity : density }

    /// [mac] What 100 % is on the Mac, per look. × 1.3 and × 1.15 are Grok Bot's Mac app's sizes (owner 2026-10-27:
    /// "mimic that closely while sticking to our brand"): the Mac draws the iPad layout at 77 %, so the Desktop Look's
    /// 15 pt body came out at 11.5 pt on the screen and the iOS look's 17 at 13, and those put both on 15 pt. Then
    /// `macBody` is 1: the app's body text is 15 pt, as chat text (13 pt from Mac 1002 to 1009 read too small).
    static func macBase(desktopLook: Bool) -> Double {
        #if targetEnvironment(macCatalyst)
        // [mac-idiom] Under the Mac idiom the window is drawn at 100 %, not 77 %: the same sizes on the screen
        // take 0.77 of the app's points.
        (desktopLook ? 1.3 : 1.15) * macBody * (macIdiom ? 0.77 : 1)
        #else
        1
        #endif
    }

    /// [mac-idiom] The Mac build draws with the Mac idiom (Info.plist UIDeviceFamily includes 6, "Optimize
    /// Interface for Mac"): 100 % instead of the iPad layout at 77 %. Read from the bundle so it is safe off the main
    /// actor. Always false on the iPhone and iPad.
    static let macIdiom: Bool = {
        #if targetEnvironment(macCatalyst)
        let families = Bundle.main.object(forInfoDictionaryKey: "UIDeviceFamily") as? [Any] ?? []
        return families.contains { ($0 as? NSNumber)?.intValue == 6 || ($0 as? String) == "6" }
        #else
        return false
        #endif
    }()

    /// [type-body] The Mac's body text size on the screen over 15 pt. 1 again (15 pt body, Grok Bot's sizes): Mac 1002
    /// drew the app at 13 pt (owner 2026-11-14, from pictures), and in use it was too small (owner 2026-11-16: "I don't
    /// know why we're making everything so tiny so that it's hard to see"). 1 on the iPhone and iPad. A Debug build
    /// launched with `-HQTypeBody <points>` (10 to 20) draws that size instead, to compare: `-HQTypeBody 13` is Mac
    /// 1002 to 1009. The launch's own arguments, read once a launch, never saved. UI Scale multiplies on top.
    static let macBody: Double = {
        #if targetEnvironment(macCatalyst) && DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let at = arguments.firstIndex(of: "-HQTypeBody"), at + 1 < arguments.count,
           let body = Double(arguments[at + 1]), (10...20).contains(body) { return body / 15 }
        #endif
        return 1
    }()

    /// [type-body] The chat's own factor over the app's text (owner 2026-11-14: chat messages stay 15 pt while the
    /// rest of the Mac goes to 13): the text in your and the bot's bubbles, the Markdown inside replies (headings,
    /// lists, code, tables keep their relation to the body) and what you type in the message box. 15 / 13 on the Mac
    /// (whatever `-HQTypeBody` says, chat stays on 15 pt at UI Scale 100 %), 1 on the iPhone and iPad. Applied once,
    /// where the chat's fonts are made (`ChatStyle`).
    static var chatText: Double { 1 / macBody }

    /// UI Scale × the look's own 100 % on the Mac. [density] Both looks, everywhere: the web's `appliedUIScale`
    /// (ui-scale.ts:21) kept the iOS look at 100 %, and so did the iPhone until 2026-11-09 (the Mac stopped in October,
    /// as its text size).
    var scale: Double { Double(uiScalePercent) / 100 * Self.macBase(desktopLook: desktopLook) }
    /// [desktop-radius] The Hermes Look's base border radius in effect (4 pt while the look is off).
    var appliedDesktopRadius: Int { desktopLook ? desktopRadius : Self.defaultDesktopRadius }
    /// [portal] The state is drawn as the redesigned Mac Hermes Agent desktop app (`ThemeResolver.paintsPortal`, the
    /// one rule; `ThemeSet.isPortalDesktop` reads the same).
    var isPortalDesktop: Bool { ThemeResolver.paintsPortal(skinID: skinID, desktopLook: desktopLook, side: side) }
    /// The typeface text is drawn in (`HQFont`, `Font.hq`): [portal] the desktop app's Mona Sans in Portal, under Nous
    /// and Hermes Portal alike, else the skin's own (nil is the system font). The desktop's redesigned shell draws
    /// every one of its themes in Mona Sans (app/redesign/portal-typography.css:2-18); the app's other Hermes Look
    /// skins are its classic shell's, where none does, so they keep the fonts they had.
    var effectiveSansFamily: String? { isPortalDesktop ? Skin.portalSansFamily : skin.sansFamily }
    /// [portal] Appearance › Corners was moved off its default. A value is stored only then (`setDesktopRadius` removes
    /// the key at the default), so the default and "never chosen" are one state.
    var radiusChosen: Bool { desktopRadius != Self.defaultDesktopRadius }
    /// [portal] Chat Bubbles › Corners was set for the look (its key is stored, or a state was built with a value).
    var cornersChosen: Bool { desktopCornersOverridden || desktopCorners != Self.defaultDesktopCorners }
    /// [portal] The desktop app's own corners are drawn (`HQShape.desktopRadius`): Portal, with Corners left alone.
    /// Moving Corners puts every surface back on the look's proportional scale at the value picked.
    var portalOwnShape: Bool { isPortalDesktop && !radiusChosen }
    /// [portal] Appearance › Look's line saying the desktop app's look is on: only while it is drawn. nil in the
    /// Native Look (its page reads as on main), for every other theme and on OpenClaw.
    var portalLookNote: String? {
        isPortalDesktop ? "\(side.lookName) with \(skin.label) matches the Hermes desktop app." : nil
    }
    /// [portal] The desktop app's own text-box corner is drawn: as above, with Chat Bubbles › Corners left alone too.
    var portalOwnCorners: Bool { portalOwnShape && !cornersChosen }
    /// [desktop-corners] What Chat Bubbles › Corners follows while nothing is stored for it: the look's `desktopRadius`,
    /// [portal] or the desktop app's own chat surface where its corners are drawn.
    var desktopCornersStandard: Int { portalOwnShape ? Self.portalSurfaceRadius : desktopRadius }
    /// [desktop-corners] Chat bubble & text-box corner in the Hermes Look: follows `desktopCornersStandard` unless overridden.
    var appliedDesktopCorners: Int { cornersChosen ? desktopCorners : desktopCornersStandard }
    /// The corner bubbles are drawn with: the look in use's own (`bubbleCorners`, `appliedDesktopCorners`).
    var appliedBubbleCorners: Int { desktopLook ? appliedDesktopCorners : bubbleCorners }
    /// The text box's corner: the bubbles', [portal] except the desktop app's own composer card where its corners are
    /// drawn and Chat Bubbles › Corners was left alone.
    var appliedComposerCorners: Int { portalOwnCorners ? Self.portalComposerRadius : appliedBubbleCorners }
    /// [desktop-composer] The desktop's one flat box draws the text box (and Talk's bar in its place); otherwise the
    /// iOS look's glass bar does, in both looks. [mac] The Mac's Desktop Look always has the box (its own message box
    /// in either look, owner 2026-11-08), so Text Box isn't offered there.
    var boxComposer: Bool { desktopLook && (desktopComposer == .box || Self.textBoxIsFixed) }
    /// [mac] No Text Box choice: the Mac keeps its own message box.
    static var textBoxIsFixed: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }
    /// [glass-bubbles] The Glass style (the switch the Theme page had before Tinted joined it).
    var glassBubbles: Bool {
        get { bubbleStyle == .glass }
        set { bubbleStyle = newValue ? .glass : .solid }
    }
    /// [glass-bubbles] [bubble-card] The Desktop Look keeps its own boxes. Colours only: a glass, tinted or card bubble
    /// has the solid one's frame.
    var appliedBubbleStyle: BubbleStyle { desktopLook ? .solid : bubbleStyle }
    var appliedGlassBubbles: Bool { appliedBubbleStyle == .glass }
    var appliedTintedBubbles: Bool { appliedBubbleStyle == .tinted }
    var appliedCardBubbles: Bool { appliedBubbleStyle == .card }
    /// [message-colour] The Desktop Look keeps its skin's own box for your messages.
    var appliedMessageColour: MessageColour {
        #if DEBUG
        // [Mac glass 2026-11-17] `-HQDebugHostile YES`: the chosen colour in the Desktop Look too, so its bars can be
        // photographed with a black (light) or white (dark) message under them (App/Debug/HostileContent.swift).
        if ThemeState.debugHostile { return messageColour }
        #endif
        return desktopLook ? .theme : messageColour
    }
    #if DEBUG
    private static let debugHostile = UserDefaults.standard.bool(forKey: "HQDebugHostile")
    #endif
    /// [plain-replies] Replies drawn with no bubble: in the Desktop Look unless High Contrast boxes them while Reply
    /// Bubbles is on, and in the iOS look when Reply Bubbles is off.
    var appliedPlainReplies: Bool { desktopLook ? (!contrastApplies || plainReplies) : plainReplies }
    /// Everything a layout depends on (the mode is colours only; High Contrast boxes the look's replies, which then
    /// keep a bubble's padding).
    var layoutSignature: Int {
        var hasher = Hasher()
        hasher.combine(desktopLook)
        hasher.combine(contrastApplies)
        hasher.combine(uiScalePercent)
        hasher.combine(compact)
        hasher.combine(desktopRoomy)
        // [portal] The face drawn, not the skin's own: Portal's comes and goes with the look and the account's side.
        hasher.combine(effectiveSansFamily)
        hasher.combine(skin.accentReadsAsText)   // [paper-links] its replies' links are underlined
        // Photo albums and voice memos inside a bubble keep its corner in their layouts.
        hasher.combine(appliedBubbleCorners)
        // [portal] The text box's own corner, and the desktop app's corners in place of the look's scale.
        hasher.combine(appliedComposerCorners)
        hasher.combine(portalOwnShape)
        // [desktop-radius] Hermes Look cards, buttons, lists, segments and sheets follow this radius.
        hasher.combine(appliedDesktopRadius)
        // [plain-replies] A plain reply keeps no bubble padding.
        hasher.combine(appliedPlainReplies)
        return hasher.finalize()
    }
}

/// [density] How much a list fits on a screen in the iOS look (Theme › Density).
nonisolated enum ListDensity: String, Sendable, Hashable, CaseIterable {
    /// The iOS look's own rows: 50 pt faces, two-line bot rows.
    case standard
    /// Smaller faces and type, shorter rows, one line of preview.
    case compact
}

/// [message-colour] The colour of your own messages in the iOS look (Chat Bubbles › Colour): the theme's, one of nine
/// named ones, or any colour picked from the system's colour panel. Stored as nothing, the name, or `#RRGGBB`.
nonisolated enum MessageColour: Sendable, Hashable {
    case theme
    /// [bot-colour] Each bot's chat in the colour of its face (owner 2026-11-11). The theme's own where there is no
    /// one bot (a group chat, the page's preview): the chat itself asks for the face's colour (`BotMessageColour`).
    case botFace
    case preset(Preset)
    case custom(UInt32)
    /// [face-colour] A bot face's own colour, painted exactly as the face is drawn, light and dark, with white words
    /// (owner 2026-11-17: "We shouldn't have any allowed bot face colors that require us to change the color of the text
    /// bubble. They should always match"). Every face colour reads white at 4.5:1 (`HeadTones`). Never stored: a bot's
    /// pick stores "face", and the face gives this.
    case face(UInt32)

    enum Preset: String, Sendable, Hashable, CaseIterable {
        case blue, indigo, purple, pink, red, orange, green, teal, graphite

        /// The bubble in light and in dark: each already deep enough for white text. Graphite has none: it is the
        /// page's own grey (`ThemeResolver.paintMessage`).
        func seed(dark: Bool) -> RGBA? {
            func pick(_ light: UInt32, _ darkValue: UInt32) -> RGBA { RGBA(hex: dark ? darkValue : light) }
            return switch self {
            case .blue: pick(0x126FD4, 0x116DD2)      // the app's own blue (`ThemeResolver.base`)
            case .indigo: pick(0x5856D6, 0x625BBF)
            case .purple: pick(0x9A45D6, 0x8A49B8)
            case .pink: pick(0xCE3F71, 0xAF3A62)
            case .red: pick(0xD9342B, 0xB5392D)
            case .orange: pick(0xBF5509, 0xA54B0A)
            case .green: pick(0x1D883C, 0x257538)
            case .teal: pick(0x0D8282, 0x1E7272)
            case .graphite: nil
            }
        }
    }

    /// A stored value that is not a known name or a six-digit `#RRGGBB` is the theme's own.
    init(stored: Any?) {
        guard let text = stored as? String else { self = .theme; return }
        if text == "botFace" {
            self = .botFace
        } else if let preset = Preset(rawValue: text) {
            self = .preset(preset)
        } else if text.hasPrefix("#"), text.count == 7, let hex = UInt32(text.dropFirst(), radix: 16) {
            self = .custom(hex)
        } else {
            self = .theme
        }
    }

    /// What is stored: nothing for the theme's own.
    var stored: String? {
        switch self {
        case .theme: nil
        case .botFace: "botFace"
        case .preset(let preset): preset.rawValue
        case .custom(let hex), .face(let hex): String(format: "#%06X", hex & 0xFFFFFF)
        }
    }
}

/// [glass-bubbles] [tinted-bubbles] How chat bubbles are filled in the iOS look (Theme › Chats › Chat Bubbles › Style).
nonisolated enum BubbleStyle: String, Sendable, Hashable, CaseIterable {
    /// The skin's bubble colour.
    case solid
    /// Liquid Glass tinted with it (`GlassBubbles`; not on the Mac).
    case glass
    /// It over a soft copy of the Chat Background lined up with the screen (`TintedBubbles`).
    case tinted
    /// [bubble-card] A reply is Soft Cards' own surface (`SoftCardSurface`), as the lists' cards over the App
    /// Background; yours is Tinted's. Not on the Mac.
    case card
}

/// [desktop-composer] How the Desktop Look draws the text box at the foot of a chat (Theme › Text Box).
nonisolated enum DesktopComposer: String, Sendable, Hashable, CaseIterable {
    /// The iOS look's Liquid Glass bar, its corners following the look's Corners.
    case glass
    /// The desktop's one bordered box on the editor surface.
    case box
}

/// [top-edge] The system's scroll edge effect at the top of tabs and chats (`UIScrollEdgeEffect.Style`).
nonisolated enum TopEdge: String, Sendable, Hashable, CaseIterable {
    /// The blur fades out going down, so the bar has no visible bottom.
    case soft
    /// A frosted band the height of the bar, cut off on a straight line.
    case hard
}

/// Reads and writes the fifteen `hqn.theme.*` keys.
nonisolated struct ThemeStore: @unchecked Sendable {
    enum Key {
        /// The Hermes side's pick.
        static let skin = "hqn.theme.skin"
        /// [openclaw-themes] The OpenClaw side's pick (owner 2026-12-07), so nobody's Hermes theme moves.
        static let openClawSkin = "hqn.theme.openClawSkin"
        /// [openclaw-themes] `ThemeSide`'s raw value, stored only for OpenClaw. Follows the active account, so not in
        /// `all` (Reset keeps it) and not synced between devices.
        static let side = "hqn.theme.side"
        static let chosen = "hqn.theme.chosen"
        static let desktopLook = "hqn.theme.desktopLook"
        static let skinBeforeLook = "hqn.theme.skinBeforeLook"
        static let highContrast = "hqn.theme.highContrast"
        static let uiScale = "hqn.theme.uiScale"
        static let bubbleCorners = "hqn.theme.bubbleCorners"
        /// [glass-bubbles] Stored only when off (`false`): kept beside `bubbleStyle`, so a build from before Tinted
        /// draws solid bubbles rather than glass for Solid and Tinted. No longer read.
        static let glassBubbles = "hqn.theme.glassBubbles"
        /// [tinted-bubbles] `BubbleStyle`'s raw value, stored only when it isn't Solid.
        static let bubbleStyle = "hqn.theme.bubbleStyle"
        /// [top-edge] `TopEdge`'s raw value, stored only when it isn't Hard (the default since build 734; 732 and 733
        /// stored Hard and nothing for Soft).
        static let topEdge = "hqn.theme.topEdge"
        /// [desktop-corners] Stored only when it differs from the Hermes Look's base radius.
        static let desktopCorners = "hqn.theme.desktopCorners"
        /// [desktop-radius] Stored only when it isn't the Hermes Look's 4 pt default.
        static let desktopRadius = "hqn.theme.desktopRadius"
        /// [desktop-composer] `DesktopComposer`'s raw value, stored only when it isn't Glass.
        static let desktopComposer = "hqn.theme.desktopComposer"
        /// [density] `ListDensity`'s raw value, stored only when it isn't Standard.
        static let density = "hqn.theme.density"
        /// [desktop-density] `ListDensity`'s raw value for the Desktop Look, stored only when it isn't Compact.
        static let desktopDensity = "hqn.theme.desktopDensity"
        /// [message-colour] `MessageColour.stored`, stored only when it isn't the theme's own.
        static let messageColour = "hqn.theme.messageColour"
        /// [plain-replies] Stored only when on (`true`).
        static let plainReplies = "hqn.theme.plainReplies"
        static let all = [skin, openClawSkin, chosen, desktopLook, skinBeforeLook, highContrast, uiScale, bubbleCorners, glassBubbles, bubbleStyle, topEdge,
                          desktopCorners, desktopRadius, desktopComposer, density, desktopDensity, messageColour, plainReplies]
    }

    var defaults: UserDefaults = .standard
    /// False where the Desktop Look is not offered (`ThemeFeature`): a stored switch then reads as off and cannot be set.
    var lookAllowed = true

    /// A stored value that is not a real Bool (a string, a number other than 0/1 written by hand) reads as off.
    private func flag(_ key: String) -> Bool {
        guard let value = defaults.object(forKey: key) else { return false }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    /// `DispatchUIScale.clamped`: outside 0.8…1.6 or not a number is 100 %. Inside the range a non-preset is kept.
    static func clampedScale(_ value: Any?) -> Int {
        guard let number = value as? NSNumber, !(value is String) else { return 100 }
        let percent = number.doubleValue
        guard percent.isFinite, percent >= 80, percent <= 160 else { return 100 }
        return Int(percent.rounded())
    }

    /// Valid bubble corner value inside `bubbleCornerRange`, or nil if missing / invalid.
    static func validBubbleCorners(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !(value is String) else { return nil }
        let points = number.doubleValue.rounded()
        let range = ThemeState.bubbleCornerRange
        guard points.isFinite, points >= Double(range.lowerBound), points <= Double(range.upperBound) else { return nil }
        return Int(points)
    }

    /// Outside `bubbleCornerRange` or not a number is the standard (12 pt, or the Desktop Look's 4).
    static func clampedBubbleCorners(_ value: Any?, standard: Int = ThemeState.defaultBubbleCorners) -> Int {
        validBubbleCorners(value) ?? standard
    }

    /// Outside `desktopRadiusRange` or not a number is the Hermes Look default (4 pt).
    static func clampedDesktopRadius(_ value: Any?) -> Int {
        guard let number = value as? NSNumber, !(value is String) else { return ThemeState.defaultDesktopRadius }
        let points = number.doubleValue.rounded()
        let range = ThemeState.desktopRadiusRange
        guard points.isFinite, points >= Double(range.lowerBound), points <= Double(range.upperBound) else { return ThemeState.defaultDesktopRadius }
        return Int(points)
    }

    /// [openclaw-themes] The side saved last; anything but OpenClaw's raw value is Hermes.
    var side: ThemeSide { defaults.string(forKey: Key.side) == ThemeSide.openClaw.rawValue ? .openClaw : .hermes }

    /// [openclaw-themes] Hermes is stored as nothing.
    func setSide(_ side: ThemeSide) {
        if side == .hermes { defaults.removeObject(forKey: Key.side) } else { defaults.set(side.rawValue, forKey: Key.side) }
    }

    static func skinKey(for side: ThemeSide) -> String { side == .openClaw ? Key.openClawSkin : Key.skin }

    func load() -> ThemeState {
        var state = ThemeState()
        state.side = side
        // A skin stored as anything but a known id (a number, a retired name) draws as the default, not overwritten.
        // [openclaw-themes] Each side reads its own key; an id of the other side there draws as this side's default.
        state.skinID = SkinCatalog.resolved(stored: defaults.object(forKey: Self.skinKey(for: state.side)) as? String, on: state.side).id
        state.desktopLook = lookAllowed && flag(Key.desktopLook)
        state.highContrast = flag(Key.highContrast)
        let stored = defaults.object(forKey: Key.uiScale)
        state.uiScalePercent = stored == nil ? Self.defaultScale : ThemeStore.clampedScale(stored)
        state.bubbleCorners = ThemeStore.clampedBubbleCorners(defaults.object(forKey: Key.bubbleCorners))
        state.desktopRadius = ThemeStore.clampedDesktopRadius(defaults.object(forKey: Key.desktopRadius))
        if let customDesktopCorners = ThemeStore.validBubbleCorners(defaults.object(forKey: Key.desktopCorners)) {
            state.desktopCorners = customDesktopCorners
            state.desktopCornersOverridden = true
        } else {
            state.desktopCorners = ThemeState.defaultDesktopCorners
            state.desktopCornersOverridden = false
        }
        if let composer = (defaults.object(forKey: Key.desktopComposer) as? String).flatMap(DesktopComposer.init(rawValue:)) {
            state.desktopComposer = composer
        }
        // [tinted-bubbles] A style stored as anything but a known name is Solid. Glass used to be stored as nothing,
        // so whoever had it without picking it again now has Solid, the new default (owner 2026-11-02).
        if let style = (defaults.object(forKey: Key.bubbleStyle) as? String).flatMap(BubbleStyle.init(rawValue:)) {
            state.bubbleStyle = style
        }
        if let edge = (defaults.object(forKey: Key.topEdge) as? String).flatMap(TopEdge.init(rawValue:)) { state.topEdge = edge }
        if let density = (defaults.object(forKey: Key.density) as? String).flatMap(ListDensity.init(rawValue:)) { state.density = density }
        if let density = (defaults.object(forKey: Key.desktopDensity) as? String).flatMap(ListDensity.init(rawValue:)) { state.desktopDensity = density }
        state.messageColour = MessageColour(stored: defaults.object(forKey: Key.messageColour))
        state.plainReplies = flag(Key.plainReplies)
        return state
    }

    /// Port of `migrateUnchosenSkin` (ios-theme.ts:46-62): someone who never picked a skin and sits on the old default
    /// follows a new default; an explicit pick is left alone. With `defaultID == oldDefaultID` nothing visible changes.
    func migrate(defaultID: String = SkinCatalog.defaultID, oldDefaultID: String = SkinCatalog.oldDefaultID) {
        guard defaults.object(forKey: Key.chosen) == nil else { return }
        let stored = defaults.object(forKey: Key.skin) as? String
        if stored == nil || stored == oldDefaultID {
            if defaultID != oldDefaultID { defaults.removeObject(forKey: Key.skin) }
            defaults.set("migrated", forKey: Key.chosen)
        }
    }

    /// The person picked a skin (`markSkinChosen`). [openclaw-themes] Saved as the current side's pick; a skin of the
    /// other side is refused, so neither key ever holds the other's id. `chosen` is the Hermes migration's marker only.
    func pick(skin id: String) {
        let side = side
        guard SkinCatalog.skin(id, on: side) != nil else { return }
        defaults.set(id, forKey: Self.skinKey(for: side))
        if side == .hermes {
            defaults.set("picked", forKey: Key.chosen)
            // An explicit Hermes choice (including returning to Nous) supersedes an automatic hand-off.
            defaults.removeObject(forKey: Key.skinBeforeLook)
        }
    }

    /// The Look cards and the switch itself must agree, including the return to Apple System.
    static func previewLook(_ on: Bool, from state: ThemeState, skinBeforeLook: String?) -> ThemeState {
        guard state.desktopLook != on else { return state }
        var next = state
        next.desktopLook = on
        if state.side == .hermes {
            next.skinID = hermesSkin(state.skinID, desktopLook: on, skinBeforeLook: skinBeforeLook)
        }
        return next
    }

    private static func hermesSkin(_ id: String, desktopLook: Bool, skinBeforeLook: String?) -> String {
        if desktopLook, id == SkinCatalog.iosID { return SkinCatalog.desktopDefaultID }
        if !desktopLook, id == SkinCatalog.desktopDefaultID,
           skinBeforeLook == SkinCatalog.iosID { return SkinCatalog.iosID }
        return id
    }

    /// The Nous hand-off (desktop-look-row.tsx:10-25): iOS System has no desktop counterpart, so turning the look on
    /// moves it to Nous, and back when the look goes off if nothing else was picked meanwhile. [openclaw-themes] The
    /// look is one switch for both sides; the hand-off is the Hermes pick's on either (OpenClaw's skins all have it).
    func setDesktopLook(_ on: Bool) {
        guard lookAllowed || !on else { return }
        let skin = SkinCatalog.resolved(stored: defaults.object(forKey: Key.skin) as? String, on: .hermes).id
        let next = Self.hermesSkin(skin, desktopLook: on, skinBeforeLook: defaults.string(forKey: Key.skinBeforeLook))
        if next != skin { defaults.set(next, forKey: Key.skin) }
        if on {
            if skin == SkinCatalog.iosID { defaults.set(skin, forKey: Key.skinBeforeLook) }
            defaults.set(true, forKey: Key.desktopLook)
        } else {
            defaults.removeObject(forKey: Key.skinBeforeLook)
            defaults.removeObject(forKey: Key.desktopLook)
        }
    }

    func setHighContrast(_ on: Bool) {
        if on { defaults.set(true, forKey: Key.highContrast) } else { defaults.removeObject(forKey: Key.highContrast) }
    }

    /// [mac] 100 % on the Mac too: `ThemeState.macBase` makes it Grok Bot's sizes (2026-10-27). Before, the Mac started
    /// at 110 % (body 14.5 pt on the screen) after the owner found 100 % "too small" (2026-10-25).
    static var defaultScale: Int { 100 }

    /// Stored only when it is not the default (ui-scale.ts:31-33).
    func setUIScale(_ percent: Int) {
        if percent == Self.defaultScale { defaults.removeObject(forKey: Key.uiScale) } else { defaults.set(percent, forKey: Key.uiScale) }
    }

    /// Stored only when it is not the standard 12 pt. [desktop-corners] `desktop`: the Desktop Look's own corner,
    /// stored only when it differs from the Hermes Look's base radius (`desktopRadius`). [portal] `desktopStandard`:
    /// what the look's corner follows where that is not the stored radius (`ThemeState.desktopCornersStandard`: the
    /// desktop app's 6 pt, so a pick of 4 pt there is kept and not read as "follow").
    func setBubbleCorners(_ points: Int, desktop: Bool = false, desktopStandard: Int? = nil) {
        let points = min(max(points, ThemeState.bubbleCornerRange.lowerBound), ThemeState.bubbleCornerRange.upperBound)
        let key = desktop ? Key.desktopCorners : Key.bubbleCorners
        let standard = desktop
            ? desktopStandard ?? ThemeStore.clampedDesktopRadius(defaults.object(forKey: Key.desktopRadius))
            : ThemeState.defaultBubbleCorners
        if points == standard { defaults.removeObject(forKey: key) } else { defaults.set(points, forKey: key) }
    }

    /// [desktop-radius] Stored only when it is not the Hermes Look's 4 pt default.
    func setDesktopRadius(_ points: Int) {
        let points = min(max(points, ThemeState.desktopRadiusRange.lowerBound), ThemeState.desktopRadiusRange.upperBound)
        if points == ThemeState.defaultDesktopRadius {
            defaults.removeObject(forKey: Key.desktopRadius)
        } else {
            defaults.set(points, forKey: Key.desktopRadius)
        }
    }

    /// [desktop-composer] Desktop (`box`), the default, is stored as nothing.
    func setDesktopComposer(_ composer: DesktopComposer) {
        if composer == .box { defaults.removeObject(forKey: Key.desktopComposer) } else { defaults.set(composer.rawValue, forKey: Key.desktopComposer) }
    }

    /// [glass-bubbles] Stored only when off.
    func setGlassBubbles(_ on: Bool) { setBubbleStyle(on ? .glass : .solid) }

    /// [tinted-bubbles] Solid is stored as nothing, the others as their name. The Glass switch stays off except for
    /// Glass, so a build from before this default (which read nothing as Glass) draws what was picked.
    func setBubbleStyle(_ style: BubbleStyle) {
        if style == .solid { defaults.removeObject(forKey: Key.bubbleStyle) } else { defaults.set(style.rawValue, forKey: Key.bubbleStyle) }
        if style == .glass { defaults.removeObject(forKey: Key.glassBubbles) } else { defaults.set(false, forKey: Key.glassBubbles) }
    }

    /// [top-edge] Hard, the default, is stored as nothing.
    func setTopEdge(_ edge: TopEdge) {
        if edge == .hard { defaults.removeObject(forKey: Key.topEdge) } else { defaults.set(edge.rawValue, forKey: Key.topEdge) }
    }

    /// [density] Standard, the default, is stored as nothing. [desktop-density] The Desktop Look's own, whose default
    /// is Compact.
    func setDensity(_ density: ListDensity, desktop: Bool = false) {
        let key = desktop ? Key.desktopDensity : Key.density
        if density == (desktop ? .compact : .standard) { defaults.removeObject(forKey: key) } else { defaults.set(density.rawValue, forKey: key) }
    }

    /// [message-colour] The theme's own, the default, is stored as nothing.
    func setMessageColour(_ colour: MessageColour) {
        if let stored = colour.stored { defaults.set(stored, forKey: Key.messageColour) } else { defaults.removeObject(forKey: Key.messageColour) }
    }

    /// [plain-replies] Bubbles on, the default, is stored as nothing.
    func setPlainReplies(_ on: Bool) {
        if on { defaults.set(true, forKey: Key.plainReplies) } else { defaults.removeObject(forKey: Key.plainReplies) }
    }

    func reset() { Key.all.forEach(defaults.removeObject(forKey:)) }
}

/// What of the theme layer people can reach. DECISION: on 2026-10-13 the owner asked to see the Desktop Look (with
/// High Contrast and UI Scale) in TestFlight now, as an early version, while its layout pass is built.
nonisolated enum ThemeFeature {
    static var desktopLook: Bool { true }
}

