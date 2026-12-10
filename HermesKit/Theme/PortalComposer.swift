// [portal] The redesigned Mac Hermes Agent desktop app's composer card, as far as the app's text box copies it: the
// spectrum edge along its foot, the card's shadow, and which line it draws at rest. Values are the desktop's own
// (paths under its `app/redesign`); only `ThemeState.isPortalDesktop` states draw them.

import CoreGraphics
import Foundation

nonisolated enum PortalComposer {
    // MARK: The spectrum edge (portal-composer.css:127-158)

    /// The edge's height in the desktop's pixels (`height: 2px`, portal-composer.css:135).
    static let edgeHeight: CGFloat = 2
    /// The gradient, left to right (portal-composer.css:138-143): `--portal-surface-brand` (the brand blue,
    /// tokens/color.css:15, tokens/raw.css:6, :35), `--portal-spectrum-red` (tokens/raw.css:89) and
    /// `--portal-spectrum-yellow` (tokens/raw.css:90).
    static let edgeColours = [RGBA(hex: 0x0000F2), RGBA(hex: 0xAA1515), RGBA(hex: 0xDDD61C)]
    /// Where each colour sits: the first and last stops carry no position, the red is at 84.135 %
    /// (portal-composer.css:141).
    static let edgeStops: [Double] = [0, 0.84135, 1]
    /// The edge at rest (`opacity: 0.4`, portal-composer.css:137).
    static let edgeRest: Double = 0.4
    /// While the composer holds focus (`:focus-within`, portal-composer.css:152-154).
    static let edgeFocused: Double = 0.8
    /// The change of opacity: `--portal-motion-fast` on `--portal-ease` (portal-composer.css:146-150;
    /// tokens/motion.css:6, :32), and none under Reduce Motion (the rule sits inside `prefers-reduced-motion:
    /// no-preference`).
    static let edgeFade: TimeInterval = 0.12
    static let edgeEase: (x1: Double, y1: Double, x2: Double, y2: Double) = (0.2, 0.8, 0.2, 1)

    /// Whether the edge is drawn at all: only as Portal. Every other Hermes Look skin, the OpenClaw side and the Native
    /// Look have no edge.
    static func showsEdge(_ state: ThemeState) -> Bool { state.isPortalDesktop }

    /// The card is drawn as the desktop's focused one while it holds focus, and from the start until it first gives
    /// focus up. The desktop's editor takes focus as its chat opens ("its resting landing state",
    /// portal-composer.css:127-130), so its rest capture is the focused card (desktop-02a and 02c paint the same edge
    /// over the #171730 card, and the line at ink 24 % in dark, 32 % in light); once focus
    /// leaves, the edge drops to `edgeRest` and the line to the hairline (:137, :826-834). The app's box opens
    /// without focus (on the iPhone that would raise the keys), so it starts in the landing state and steps down
    /// the first time focus leaves it, and lights again each time its chat is shown (`relights`). Every other look
    /// answers focus alone.
    static func drawsFocused(_ state: ThemeState, focused: Bool, leftFocus: Bool) -> Bool {
        focused || (state.isPortalDesktop && !leftFocus)
    }

    /// Whether a card whose chat comes back on screen forgets that focus once left it: the desktop relights the card
    /// on each chat open (portal-composer.css:127-130). Not while the words hold focus, which light it anyway.
    static func relights(leftFocus: Bool, focused: Bool) -> Bool { leftFocus && !focused }

    /// The edge's opacity for the composer's state. The pointer over the composer is not one of the desktop's states
    /// (it has no `:hover` rule for the edge), so it is not a parameter here. The desktop's third state, 1 while a file
    /// is dragged over the composer (`[data-drag-active]`, portal-composer.css:156-158), has no counterpart: the app's
    /// text box has no drop-over state.
    static func edgeOpacity(focused: Bool) -> Double { focused ? edgeFocused : edgeRest }

    /// The edge's frame in a box of `box` with a line `border` wide all round: the foot of the box's padding box,
    /// inside the line (`position: absolute; inset: auto 0 0`, portal-composer.css:131-135), `height` tall. Never
    /// taller or wider than the room inside the line.
    static func edgeFrame(box: CGSize, border: CGFloat, height: CGFloat) -> CGRect {
        let width = max(0, box.width - 2 * border)
        let tall = min(height, max(0, box.height - 2 * border))
        return CGRect(x: border, y: box.height - border - tall, width: width, height: tall)
    }

    // MARK: The card's shadow (portal-composer.css:823, :828)

    /// The card's drop shadow as a layer's: `0 1px 2px` of `--portal-raw-shadow-4` (black at 4 %, tokens/raw.css:98)
    /// in light, where a layer's `shadowRadius` is half the CSS blur; none in dark (`box-shadow: none`).
    static func shadow(dark: Bool) -> (opacity: Float, radius: CGFloat, offset: CGSize) {
        dark ? (0, 0, .zero) : (0.04, 1, CGSize(width: 0, height: 1))
    }
}

// MARK: The one-line card (portal-composer.css:781-826; rects measured on the running app)

nonisolated extension PortalComposer {
    /// The card drawn as the desktop's: Portal with the box composer (always on the Mac; Text Box › Desktop on the
    /// iPhone and iPad). The glass bar, every other skin, OpenClaw and the Native Look keep their own.
    static func drawsCard(_ state: ThemeState) -> Bool { state.isPortalDesktop && state.boxComposer }
    /// The model's name stands in the Mac's card whichever Message Bar is chosen: the desktop's card always names its
    /// model beside the mic (desktop-02a; measurements :100). The Compact bar otherwise keeps the model inside +.
    static func namesModel(card: Bool, mac: Bool, compactBar: Bool) -> Bool { !compactBar || (card && mac) }
    /// The round primary button. A corner, so Appearance › Corners moved off its default puts the look's own back.
    static func roundPrimary(_ state: ThemeState) -> Bool { drawsCard(state) && state.portalOwnShape }

    /// The card with one line of text: 36 + 7 + 9 + the 2 px of border (portal-composer.css:819-820; measured
    /// composer-surface 700 × 54).
    static let cardHeight: CGFloat = 54
    /// `--composer-control-size`, 2.25rem: +, the mic and the primary circle (portal-composer.css:799; measured
    /// send/voice button 36 × 36).
    static let controlSide: CGFloat = 36
    /// The primary circle from the card's trailing edge: 7 px of padding inside the 1 px border
    /// (portal-composer.css:820-821; measured 1249 against 1257).
    static let controlInset: CGFloat = 8
    /// Between the trailing controls (`.portal-composer-tools`, gap 2px, portal-composer.css:1089).
    static let controlGap: CGFloat = 2
    /// Where typed words start from the card's leading edge (measured: editor at 605, card at 557), and the
    /// placeholder 4 px after them, clear of the caret (`left: 4px`, portal-composer.css:1231; measured 609).
    static let textLead: CGFloat = 48
    static let placeholderLead: CGFloat = 4
    /// `--portal-type-composer-size`, 0.9375rem (tokens/type.css:60; measured editor and placeholder 15px, weight 500).
    static let textSize: CGFloat = 15
    /// The model and effort pills: 2rem tall, 14 px semibold (portal-composer.css:1127-1138; measured label
    /// 14px/20px w600 in a 32 px button), the model at ink 90 % and the effort at 72 % (:1141-1146).
    static let pillHeight: CGFloat = 32
    static let pillSize: CGFloat = 14
    static let modelInk: Double = 0.9
    static let effortInk: Double = 0.72
    /// Under this card width the effort steps out of the lane and the name stays (portal-composer.css:1607-1611).
    static let effortMinCard: CGFloat = 520
    // MARK: The card's glyphs (read from desktop-02a/02c-composer-*.png at 2x, beside round3/hq-mac-03 and -11)

    /// The mic is a 14 px glyph (portal-composer.css:1111-1113; its ink is 10 × 12 px in desktop-02a), where the
    /// app's 16 pt symbol drew 11 × 17: the app's size times this.
    static let micShare: CGFloat = 14.0 / 16.0
    /// Send's arrow is the desktop's `arrow-up` at 1rem (app/chat/composer/portal/portal-actions.tsx:123): 10 × 11 px
    /// in desktop-02c, a solid head 5 px tall over a 1.25 px stem. The app's stroked arrow drew 7 × 8.
    static let arrowSize = CGSize(width: 10, height: 11)
    static let arrowHead: CGFloat = 5
    static let arrowStem: CGFloat = 1.25
    /// The arrow in a square `side` wide, `unit` window points to a desktop pixel: the head's apex, its two base
    /// corners, and the stem's rectangle under it.
    static func arrow(side: CGFloat, unit: CGFloat) -> (apex: CGPoint, left: CGPoint, right: CGPoint, stem: CGRect) {
        let w = arrowSize.width * unit, h = arrowSize.height * unit, head = arrowHead * unit, stem = arrowStem * unit
        let x = (side - w) / 2, y = (side - h) / 2
        return (CGPoint(x: side / 2, y: y), CGPoint(x: x, y: y + head), CGPoint(x: x + w, y: y + head),
                CGRect(x: (side - stem) / 2, y: y + head, width: stem, height: h - head))
    }
    /// One caret a lane, after its last word and 6 px from it (`gap: 6px`, portal-composer.css:1130, :1192-1196):
    /// the effort's, a 10 px glyph at half its word's ink (app/chat/composer/reasoning-pill.tsx:86; measured ink
    /// 36 %), or the model's own where no effort shows, 14 px at 70 % of its word's (model-pill.tsx:275).
    static let caretGap: CGFloat = 6
    static func caret(effort: Bool) -> (box: CGFloat, ink: Double) {
        effort ? (10, effortInk * 0.5) : (14, modelInk * 0.7)
    }
    /// The mic stays in the card while words are typed, as the desktop's does (desktop-02c): there it dictates into
    /// them, so it shows only where the chat can (`canDictate`) and nothing else has the mic's place.
    static func keepsMic(card: Bool, canDictate: Bool, micShown: Bool, busy: Bool) -> Bool {
        card && canDictate && !micShown && !busy
    }

    /// Talk and Stop: `--portal-composer-cta-fill`, the ink at 90 % (tokens/color.css:36; portal-composer.css:1224;
    /// measured #f2f2f2 @0.9 in dark, #171719 @0.9 in light), under the card's own fill as the glyph (color.css:37).
    static let ctaFill: Double = 0.9
    /// Send with nothing to send (`--portal-opacity-disabled`, tokens/shape.css:49; portal-composer.css:1210-1214).
    static let disabledOpacity: Double = 0.4

    /// The card's width in a stage `pane` wide: `--portal-column-conversation`, 60rem, inside a 1rem gutter each
    /// side (tokens/space.css:124-125; app/chat/stage.css:11; measured 700 in a 732 stage). On the empty chat it is
    /// `--portal-column-landing`, 40rem (space.css:129; stage.css:12, :53-57).
    static let conversationColumn: CGFloat = 960
    static let landingColumn: CGFloat = 640
    static let columnGutter: CGFloat = 16
    static func cardWidth(pane: CGFloat, landing: Bool) -> CGFloat {
        max(0, min(landing ? landingColumn : conversationColumn, pane - 2 * columnGutter))
    }
    /// What stands over the docked card keeps 16 px clear of it: the run the stage gives way over
    /// (`--portal-composer-dock-fade`, 1rem, app/chat/stage.css:26-34; measurements :201).
    static let dockClear: CGFloat = 16
    /// On the empty chat the card's middle stands this far above the stage's (`top: calc(50% - 0.9375rem)`,
    /// app/chat/stage.css:65), in a stage at least 34rem tall (:62).
    static let landingRise: CGFloat = 15

    // MARK: The empty chat (app/discovery/discovery.css:909-1024; starter-ideas.tsx:24-59)

    /// The greeting over the card: "Welcome back." (first-time-copy.ts:232), the page's display title at 40 px, 30
    /// under 640 px (discovery.css:936-940, :956-962; tokens/type.css:37, :39), 16 px over its line and 16 px over
    /// the card (discovery.css:1008-1017).
    static let greeting = "Welcome back."
    static let greetingSize: CGFloat = 40
    static let greetingCompactSize: CGFloat = 30
    static let greetingCompactBelow: CGFloat = 640
    static let greetingGap: CGFloat = 16
    /// The line under it, 14 px (`--portal-type-body-size`, type.css:48; discovery.css:944-951). The desktop asks
    /// "What would you like your agent to work on?" (first-time-copy.ts:233); the app has many bots, so it names
    /// the one this chat is with.
    static let greetingLineSize: CGFloat = 14
    static func greetingLine(bot name: String) -> String {
        let shown = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return "What would you like \(shown.isEmpty ? "your bot" : shown) to work on?"
    }
}

nonisolated extension ThemeTokens {
    /// The message bar's outline at rest: the look's own where it names one (`composerRest`, Portal's card border),
    /// `strokeSecondary` everywhere else, as ever.
    var composerRestLine: RGBA { composerRest ?? strokeSecondary }
}
