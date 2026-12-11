// [portal] The redesigned Mac Hermes Agent desktop app's chrome, where the app's Mac shell copies it: the fills and
// inks of its rail buttons, its pane tabs and a chosen row, and a popover's surface. Values are the desktop's own
// (paths under its `app/redesign`); only `ThemeState.isPortalDesktop` states draw them, under Nous and Hermes Portal
// alike. Each is a share of the one ink (`ThemeTokens.label`, the desktop's `--ui-base`).

import CoreGraphics
import Foundation

nonisolated enum PortalChrome {
    // MARK: A button on the window's bar: the global rail's (tokens/color.css:230-236; light :391-395)
    //
    // The desktop has a second rule, for the buttons on its own top band (`.portal-chrome-button`,
    // portal-shell.css:202-245): a tile at rest mixed from white, black and the brand blue for its navy band
    // (`--portal-surface-chrome`, tokens/color.css:209-223; white 20 % in light, :400-402) under a glyph at ink 40 %
    // (48 % in light; :224, :403), and the brand fill with a ring when chosen (portal-shell.css:240-245). The app's bar
    // buttons take the rail's rule instead (portal-shell.css:664-707): they stand on the window's canvas with nothing
    // drawn at rest and mark the chosen one neutrally, which is what the rail's does and the band's does not. Under
    // the pointer and held, both rules set the same ink (`railInkHover`, and the full ink).

    /// Its glyph at rest (`--portal-rail-ink`, tokens/color.css:235, :395); selected it is the full ink (:236).
    static let railInk: CGFloat = 0.60
    /// Its glyph under the pointer: the secondary ink (`--ui-text-secondary`, portal-shell.css:694-699, the band's
    /// :230-233; it is `--portal-text-secondary`, tokens/bridge.css:15, tokens/color.css:49, light :369).
    static func railInkHover(dark: Bool) -> CGFloat { dark ? 0.70 : 0.80 }
    /// The glyph's share of the ink in each state: full when selected (`--portal-rail-ink-selected`,
    /// portal-shell.css:706) or held (`--ui-text-primary`, portal-shell.css:237; tokens/bridge.css:14), the secondary
    /// ink under the pointer, `railInk` at rest.
    static func railGlyph(hovered: Bool, selected: Bool, pressed: Bool, dark: Bool) -> CGFloat {
        selected || pressed ? 1 : hovered ? railInkHover(dark: dark) : railInk
    }
    /// Under the pointer (`--portal-rail-fill-hover`, tokens/color.css:233, :393).
    static let railHover: CGFloat = 0.07
    /// Selected (`--portal-rail-fill-selected`, tokens/color.css:234, :394).
    static let railSelected: CGFloat = 0.10
    /// Held down. Derived: the rail has no pressed step, so it is a button's (`--portal-surface-control-pressed`,
    /// tokens/color.css:244; light :425).
    static func pressed(dark: Bool) -> CGFloat { dark ? 0.10 : 0.08 }

    // MARK: A tab of the window: a pane tab (portal-shell.css:1054-1110)

    /// Its words and icon at rest (`--portal-nav-ink`, tokens/color.css:354; portal-shell.css:1062).
    static let tabInk: CGFloat = 0.72
    /// Under the pointer or open (`--portal-nav-ink-active`, tokens/color.css:355; portal-shell.css:1098, :1104).
    static let tabInkActive: CGFloat = 0.90
    /// Under the pointer (`--portal-nav-fill-hover`, tokens/color.css:357; portal-shell.css:1096).
    static let tabHover: CGFloat = 0.05
    /// Open (`--portal-nav-fill-selected`, tokens/color.css:358; portal-shell.css:1102). No line round it and no
    /// shadow (`border: 0; box-shadow: none`, portal-shell.css:1058-1061, :1103).
    static let tabSelected: CGFloat = 0.10

    // MARK: A chosen row (tokens/color.css:200-201)

    /// The desktop's selection is neutral, never the accent (`--portal-surface-selected`, tokens/color.css:201).
    static let rowSelected: CGFloat = 0.10

    // MARK: A popover (portal-floating.css:78-102; tokens/shape.css:52, :63)

    /// A popover's fill is the `elevated` token (`--portal-surface-floating`). Its line: `--portal-stroke-floating-menu`
    /// in dark, ink 14 % (tokens/color.css:279; portal-floating.css:98), which is `strokeSecondary`; in light
    /// `--portal-stroke-floating`, ink 10 % (tokens/color.css:277), which is `strokeTertiary`.
    static func popoverEdge(_ tokens: ThemeTokens, dark: Bool) -> RGBA { dark ? tokens.strokeSecondary : tokens.strokeTertiary }
    /// `--portal-shadow-floating`: black at 50 %, 8 px down, 24 px of blur in dark (tokens/shape.css:52;
    /// tokens/raw.css:101). Light is two shadows (tokens/shape.css:63); a layer casts one, so it is the wide one,
    /// black at 8 % (tokens/raw.css:99), and the 1 px contact shadow at 4 % is left out. `radius` is a layer's
    /// `shadowRadius`, half the CSS blur.
    static func popoverShadow(dark: Bool) -> (opacity: Float, offset: CGSize, radius: CGFloat) {
        (dark ? 0.5 : 0.08, CGSize(width: 0, height: 8), 12)
    }
}

// MARK: The Mac window's frame

nonisolated extension PortalChrome {
    /// The Mac window's frame respects Window Transparency in Portal as in every other look (`frameVeil`),
    /// staying solid only when Window Transparency or Reduce Transparency asks for it.
    static func solidFrame(_ state: ThemeState) -> Bool { false }
    /// The veil's share over the window's material where the frame is not solid: rich enough to hold Portal's navy
    /// cast while letting the desktop softly show through when Window Transparency is on.
    static func frameVeil(dark: Bool) -> CGFloat { dark ? 0.84 : 0.92 }
}

// MARK: Controls (app/redesign/portal-controls.css; rects measured on the running app's Settings)

nonisolated extension PortalChrome {
    /// The desktop's control lines and fills are drawn: Portal, unless High Contrast asks for the look's stronger ones.
    static func drawsControls(_ state: ThemeState) -> Bool { state.isPortalDesktop && !state.contrastApplies }

    /// A switch: a 36 × 20 track under a 16 px knob 2 px inside it, no shadow (portal-controls.css:588-612;
    /// components/ui/switch.tsx:12, :24; measured track 36x20, thumb 16x16).
    static let switchSize = CGSize(width: 36, height: 20)
    static let switchKnob: CGFloat = 16
    /// Off, the track is ink 14 % (`--portal-raw-ink-14`, portal-controls.css:596; measured #171719 @0.14) under a
    /// knob in the ink (switch.tsx:22, `bg-foreground`; measured #171719). On, it is the brand fill under the ink on
    /// it (`ThemeTokens.tintFill`, `onTintFill`; portal-controls.css:604, :612).
    static let switchOffTrack: CGFloat = 0.14
    /// Disabled is 40 % for every control (`--portal-opacity-disabled`, tokens/shape.css:49; portal-controls.css:74-76).
    static let disabledOpacity: CGFloat = 0.4

    /// A secondary or outlined button: the control fill (`ThemeTokens.fill3`, color.css:242, :423) inside a 1 px
    /// `--portal-stroke-control` line, ink 18 % in dark and 26 % in light (portal-controls.css:38-46; color.css:272, :434).
    static func controlStroke(dark: Bool) -> CGFloat { dark ? 0.18 : 0.26 }
    /// A text field or search field: the field fill (`ThemeTokens.searchFill`, color.css:246, :426) inside a 1 px
    /// `--portal-stroke-field` line, ink 24 % in dark and 32 % in light (portal-controls.css:262-266; color.css:273, :435).
    static func fieldStroke(dark: Bool) -> CGFloat { dark ? 0.24 : 0.32 }
}

// MARK: A page of grouped rows (app/redesign/page-section.css:63-70; measured on the running app's Settings page)

nonisolated extension PortalChrome {
    /// A grouped card is its fill alone: `border: 0`, no shadow (page-section.css:67; desktop-measurements.txt:602).
    /// High Contrast keeps the look's outline round it.
    static func plainCards(_ state: ThemeState) -> Bool { drawsControls(state) }
    /// Above and under a row's words: 12 px. A row's title starts at y 205.1 in a card whose own 8 px pad ends at
    /// 193.1 (desktop-measurements.txt:600, :602), which makes a row with a line under its title 65 px.
    static let rowPad: CGFloat = 12
    /// From a card's side to its rows' words: 24 px (`padding 8px 24px`, :602; `--portal-settings-inset`).
    static let cardPadH: CGFloat = 24
    /// A section's name is words as typed at 14 px, weight 600 (`--portal-type-section-size`, tokens/type.css:44;
    /// measured 14px/20px w600, :599), not the look's tracked capitals: every Portal state, High Contrast too.
    static func wordedLabels(_ state: ThemeState) -> Bool { state.isPortalDesktop }
    static let labelSize: CGFloat = 14
}

// MARK: The rail and a panel's rows (tokens/color.css:354-358; measured rects, desktop-measurements.txt:33-45, :59-63)

nonisolated extension PortalChrome {
    /// A row's name at rest and chosen: ink 72 % and 90 % (`--portal-nav-ink`, `--portal-nav-ink-active`,
    /// color.css:354-355; measured :33-35). Full ink under High Contrast.
    static func navInk(active: Bool, contrast: Bool) -> CGFloat { contrast ? 1 : active ? 0.90 : 0.72 }
    /// A rail item's and a session row's name: 14 px, weight 500 at rest and 600 chosen (measured, :33-37, :59-63).
    static let rowSize: CGFloat = 14
    /// A session row's title ink in Portal: clearly primary at rest (90 %) so it always leads the two-line row's
    /// subtitle, and full ink when selected, unread, or under High Contrast. Its corner is `navRadius`.
    static func sessionInk(active: Bool, dark: Bool, contrast: Bool) -> CGFloat { contrast || active ? 1 : 0.90 }
    /// A session row's quiet detail ink (bot name, preview, and time) in Portal: clearly under `sessionInk` while
    /// staying above 4.5:1 on the panel in both modes.
    static func sessionDetailInk(dark: Bool, contrast: Bool) -> CGFloat { contrast ? 0.90 : dark ? 0.56 : 0.58 }
    /// A group's name: ink 60 % in dark and 64 % in light (measured "Agents", :44, :335).
    static func groupInk(dark: Bool) -> CGFloat { dark ? 0.60 : 0.64 }
    /// A chosen row's pill: ink 10 % (`--portal-nav-fill-selected`, color.css:358) with a 6 px corner (measured
    /// `radius 6px`, :34, :60), and ink 5 % under the pointer (`--portal-nav-fill-hover`, color.css:357).
    static let navRadius: CGFloat = 6
    static let navSelected: CGFloat = 0.10
    /// A panel beside the stage (the desktop's "Chats"): the sidebar surface (`ThemeTokens.sidebar`) at 95.6 % in
    /// dark and 98 % in light, under the panel grain (measured `#05051f @0.9559` and `#ffffff @0.98 + grain image`,
    /// desktop-measurements.txt:26, :317; painted #12122A and #FDFDFE, :114, :405). On the Mac, whose lists stand
    /// beside the chat as that panel does.
    static func paintsPanel(_ state: ThemeState, mac: Bool = PortalTranscript.onMac) -> Bool { mac && state.isPortalDesktop }
    static func panelShare(dark: Bool) -> CGFloat { dark ? 0.9559 : 0.98 }
}
