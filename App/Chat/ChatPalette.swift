import UIKit

// Colours and metrics for the chat screen (spec 06 §1.2, §2, §4). Nous skin, light and dark.
// Every colour is a dynamic UIColor so attributed strings and views resolve it at draw time; a change of appearance
// only needs a redraw, never a new layout.

nonisolated extension UIColor {
    /// sRGB colour from a 0xRRGGBB literal.
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    static func chatDynamic(light: UIColor, dark: UIColor) -> UIColor {
        UIColor { @Sendable traits in traits.userInterfaceStyle == .dark ? dark : light }
    }

    /// [a11y] With Increase Contrast values (spec 3x-a11y §5.2, the same numbers as HQPalette).
    static func chatDynamic(light: UIColor, dark: UIColor, highLight: UIColor, highDark: UIColor) -> UIColor {
        UIColor { @Sendable traits in
            let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
            if traits.userInterfaceStyle == .dark { return high ? highDark : dark }
            return high ? highLight : light
        }
    }
}

/// [backdrop] On a chat line that stands on its pill over a chat background (`ChatBaseCell.placeBacking`):
/// `ChatPalette.lineInk` draws in the primary label there.
nonisolated struct PillInkTrait: UITraitDefinition {
    static let defaultValue = false
    static let affectsColorAppearance = true
    static let name = "hqPillInk"
}

/// The chat's colours. [desktoplook] Each reads the live theme (App/Theme); with no skin picked and the Desktop Look
/// off they are the Nous values of spec 06 §1.2, kept as literals in HermesKit/Theme/ThemeTokens.swift (`base`).
nonisolated enum ChatPalette {
    static let page = ThemedColor.make(\.page)
    static let label = ThemedColor.make(\.label)
    /// [type-mac-light] Bot reply prose ink: softens near-pure white halation on dark bubbles and heavy inkiness on
    /// light ones (default skins at normal contrast), keeping >= 14:1 contrast across iOS, iPad, and Mac. Custom skins
    /// and High Contrast keep `label`. [portal] So does Portal: the desktop app's reply prose sets no colour of its
    /// own (redesign.css:745-756), so it is its primary ink (`--portal-text-primary`, tokens/color.css:48).
    static let replyText: UIColor = UIColor { @Sendable traits in
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        guard !high, set.usesDefaultNeutrals, !set.state.highContrast else {
            return label.resolvedColor(with: traits)
        }
        return traits.userInterfaceStyle == .dark ? UIColor(hex: 0xE3E3E3) : UIColor(hex: 0x262626)
    }
    static let label2 = ThemedColor.make(\.label2)
    static let label3 = ThemedColor.make(\.label3)
    /// [backdrop] A line's grey words drawn straight on the page (a day, a notice, a caption): label 2, and the primary
    /// label while the line stands on its pill over a chat background (`PillInkTrait`), where label 2 measured 2.9:1 on
    /// the dark glass pills (owner, 2026-11-01). Resolved at draw time, so a cached layout serves both.
    static let lineInk = UIColor { @Sendable traits in (traits[PillInkTrait.self] ? label : label2).resolvedColor(with: traits) }
    static let tint = ThemedColor.make(\.tint)
    static let tintText = ThemedColor.make(\.tintText)
    static let onTint = ThemedColor.make(\.onTint)
    /// [portal] The accent as a fill and the ink on it (`ThemeTokens.tintFill`).
    static let tintFill = ThemedColor.make(\.tintFill)
    static let onTintFill = ThemedColor.make(\.onTintFill)
    static let botBubble = ThemedColor.make(\.botBubble)
    /// [type-mac-light] Whisper-light neutral reply bubble fill on default skins at normal contrast (`#1B1B1B` dark
    /// over `#161616`, `#F7F7F7` light over `#FFFFFF`), matching Mac's lightened bot bubbles without heavy grey slabs.
    /// [portal] Portal keeps its own `botBubble`, as a skin does.
    static let whisperBotBubble: UIColor = UIColor { @Sendable traits in
        let high = traits.accessibilityContrast == .high || HQAccessibility.overrides.contrast
        let set = ThemeTable.set(generation: traits[ThemeGenerationTrait.self])
        guard !high, set.usesDefaultNeutrals, !set.state.highContrast else {
            return botBubble.resolvedColor(with: traits)
        }
        return traits.userInterfaceStyle == .dark ? UIColor(hex: 0x1B1B1B) : UIColor(hex: 0xF7F7F7)
    }
    /// [paper-cards] `ThemeTokens.promptCard` / `promptEdge`.
    static let promptCard = ThemedColor.make(\.promptCard)
    static let promptEdge = ThemedColor.make(\.promptEdge)
    /// [asks] Elevated decision-card surface and badge tokens (`ThemeTokens.decisionCard` / `decisionEdge` / `decisionTag*`).
    static let decisionCard = ThemedColor.make(\.decisionCard)
    static let decisionEdge = ThemedColor.make(\.decisionEdge)
    static let askCard = ThemedColor.make(\.ask.fill)
    static let askEdge = ThemedColor.make(\.ask.edge)
    static let askDetail = ThemedColor.make(\.ask.detail)
    static let askMark = ThemedColor.make(\.askMark)
    static let decisionTagBg = ThemedColor.make(\.decisionTagBg)
    static let decisionTagFg = ThemedColor.make(\.decisionTagFg)
    static let meBubble = ThemedColor.make(\.meBubble)
    static let meText = ThemedColor.make(\.meText)
    static let meTime = ThemedColor.make(\.meTime)
    static let separator = ThemedColor.make(\.separator)
    static let fill1 = ThemedColor.make(\.fill1)
    static let fill2 = ThemedColor.make(\.fill2)
    /// Fill 2 as it shows on the page, opaque (verify round 3: the disabled Send circle let the rows under the composer
    /// show through it): 16 % / 32 % of (120,120,128) over #FEFEFE / #0D1015.
    static let fill2OnPage = ThemedColor.make(\.fill2OnPage)
    static let fill3 = ThemedColor.make(\.fill3)
    static let fill4 = ThemedColor.make(\.fill4)
    /// Code card inside a bubble: Fill 4 in light, #1F2023 in Nous dark (spec 06 §2.3).
    static let codeFill = ThemedColor.make(\.codeFill)
    /// The code card's fill as it shows on the bot bubble, opaque (Fill 4 over #E9E9EB in light): the clamp's fade
    /// must hide the code under it.
    static let codeFillOnBubble = ThemedColor.make(\.codeFillOnBubble)
    /// Tables keep Fill 4 in both modes, the header row Fill 4 again over it (a skin's own look may shade the header
    /// alone: `ThemeTokens.tableHead`).
    static let tableFill = ThemedColor.make(\.tableBody)
    static let tableHead = ThemedColor.make(\.tableHead)
    /// The faint line round a reply's bubble (clear unless the skin draws one, `SkinOwnLook.replyEdge`).
    static let replyEdge = ThemedColor.make(\.replyEdge)
    /// Plain code foreground: the GitHub themes' default foreground (spec 06 §2.6, light #1F2328 / dark ≈#A1ABB5).
    static let codeText = ThemedColor.make(\.codeText)
    static let inlineCodeFill = fill3
    /// [portal] A reply's inline code as the desktop's: its ink (`PortalTranscript.inlineCodeInk`) on the code card's
    /// own fill, ink 5 % in dark and 2 % in light (measurements :75-76, :366-367). Under High Contrast or the
    /// system's Increase Contrast, and in every other look, the reply's own ink on `inlineCodeFill`.
    static let portalInlineCode = UIColor { @Sendable traits in
        let plain = ThemeTable.withSet(generation: traits[ThemeGenerationTrait.self]) { PortalTranscript.plainBlocks($0.state) }
        guard plain, traits.accessibilityContrast != .high, !HQAccessibility.overrides.contrast else {
            return replyText.resolvedColor(with: traits)
        }
        return PortalTranscript.inlineCodeInk(dark: traits.userInterfaceStyle == .dark).uiColor
    }
    static let red = ThemedColor.make(\.red)
    static let alertRed = ThemedColor.make(\.alertRed)
    static let green = ThemedColor.make(\.green)
    static let orange = ThemedColor.make(\.orange)
    /// Grouped background (error card): Nous sidebar seed.
    static let grouped = ThemedColor.make(\.grouped)
    /// Status line words while working: tint-text in light, label in dark (spec 06 §4.1).
    static let statusWorking = ThemedColor.make(\.statusWorking)
    // [desktoplook] Surfaces and lines only the Desktop Look draws.
    static let editor = ThemedColor.make(\.editor)
    static let elevated = ThemedColor.make(\.elevated)
    /// [Mac UI check 2026-11-13] L2, L9: the backing under a pop-up's glass on the Mac (Commands, Models, the slash
    /// drawer): the elevated menu surface at 94 %, so the popover lifts cleanly off the page behind it.
    static let popupVeil = UIColor { @Sendable traits in elevated.resolvedColor(with: traits).withAlphaComponent(0.92) }
    static let sidebar = ThemedColor.make(\.sidebar)
    static let strokePrimary = ThemedColor.make(\.strokePrimary)
    static let strokeSecondary = ThemedColor.make(\.strokeSecondary)
    static let strokeTertiary = ThemedColor.make(\.strokeTertiary)
    static let meBorder = ThemedColor.make(\.meBorder)
    static let composerBorder = ThemedColor.make(\.composerBorder)
    /// [portal] The message bar's line at rest: `strokeSecondary` unless the look names its own (Portal's card border).
    static let composerRest = ThemedColor.make(\.composerRestLine)
    static let composerGlyph = ThemedColor.make(\.composerGlyph)
    static let caret = ThemedColor.make(\.caret)
    static let tabSelected = ThemedColor.make(\.tabSelected)
    static let tabIdle = ThemedColor.make(\.tabIdle)
}

/// Fixed geometry (points) from spec 06. Text sizes come from Dynamic Type (see `ChatStyle`).
nonisolated enum ChatMetrics {
    /// The transcript's side gutter. [breathing-room] 24 on the Mac (`MacCanvas.readingLeading`): 16 was 12 pt on its
    /// screen, and the messages and the message box sat nearly on the chat's edge.
    static let sideInset: CGFloat = DeviceWord.isMac ? MacCanvas.readingLeading : 16
    /// Sand 18 pt pill bubbles by default on iOS and Mac (respecting any explicit Theme › Bubble Corners pick);
    /// Desktop Look keeps its sharp 4 pt radius.
    /// [portal] The desktop's own 6 pt message corner is a length measured on its screen (`portalPoints`; measured
    /// user bubble radius 6px): through `dp` the Mac drew it at 5.
    static var bubbleRadius: CGFloat {
        let corners = CGFloat(ThemeTable.bubbleCorners)
        return ThemeTable.portalOwnCorners ? portalPoints(corners) : dp(corners)
    }
    /// The text box's corner: the bubbles', [portal] except the desktop app's own composer card
    /// (`ThemeState.appliedComposerCorners`).
    /// The desktop's own 12 pt is a length measured on its screen (`portalPoints`), not one of the app's design points.
    static var composerRadius: CGFloat {
        let corners = CGFloat(ThemeTable.composerCorners)
        return ThemeTable.portalOwnCorners ? portalPoints(corners) : dp(corners)
    }
    /// Talk's bar where it stands in for the text box in the Desktop Look: the look's field corner, [portal] or the
    /// text box's own where the desktop app's corners are drawn.
    static var talkBarRadius: CGFloat { ThemeTable.portalOwnShape ? composerRadius : HQShape.desktopRadius(.field) }
    /// Sand prose bubble padding (7×12 pt on Mac, 8×14 pt on iOS for sleek pill proportions).
    static let bubblePadV: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 7 : 9) : 8
    /// Sand horizontal bubble padding (12 pt on Mac, 14 pt on iOS).
    static let bubblePadH: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 12 : 16) : 14
    /// [mac] 560 pt max bubble width on Mac (exact Sand `min(80%, 560px)`).
    static let userMaxWidth: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 560 : 728) : 320
    /// [mac] Replies cap at 560 pt inside the centered 960 pt transcript column.
    /// [portal] On the Mac in Portal a reply's words run the whole column, as the desktop app's do (measured 660 in
    /// its 700 pt column; `PortalTranscript.fillsColumn`).
    static var replyMaxWidth: CGFloat {
        ThemeTable.portalFillsColumn ? .greatestFiniteMagnitude : standardReplyMaxWidth
    }
    private static let standardReplyMaxWidth: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 560 : 728) : .greatestFiniteMagnitude
    static let userMaxFraction: CGFloat = 0.8
    /// Bubbled replies in the iOS look stop at 88% of the column (~60 pt trailing margin / ~81% of screen width on
    /// iPhone), leaving conversational breathing room on the opposite edge while Hermes Look, plain replies, and wide
    /// tables keep the full column.
    static let replyMaxFraction: CGFloat = 0.88
    /// [type] Room between replies (owner 2026-12-07): two bubbles in a row from one side stay a group but no longer
    /// nearly touch (was 3 pt; the Mac's wider column reads them as one block at that).
    static let runGap: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 6 : 6) : 4
    static let turnGap: CGFloat = MacIdiom.on ? 6 : MacIdiom.pt(6)
    /// [calm-chat] Clear breathing room between speakers (Sand `--cursor-spacing-3`: 12–14 pt).
    static let speakerGap: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 14 : 18) : 14
    static let runSeconds: TimeInterval = 300
    static let dayGapSeconds: TimeInterval = 1800
    /// Time inside a bubble: 12 pt from the trailing edge, 7 pt from the bottom.
    static let timeTrailing: CGFloat = dp(12)
    static let timeBottom: CGFloat = dp(7)
    static let timeReserveGap: CGFloat = dp(12)
    /// The radius of a bubble's bottom-trailing corner, where its time sits (`BubbleShape`'s corners): all four corners
    /// match Theme › Bubble Corners equally (no tail).
    static func timeCorner(mine: Bool, joinsBelow: Bool, tail: Bool) -> CGFloat {
        bubbleRadius
    }
    /// How far a bubble's time moves in from that corner, left and up alike. A corner rounder than 12 pt (Theme ›
    /// Bubble Corners) curves in closer to the time, so the time moves in until its gap to the curve is the one it has
    /// at 12 (owner 2026-10-29, at 24 pt: "the time is too close to the edge. That can't happen no matter what radius
    /// you pick."). `trailing`/`bottom`: the time's distance from the bubble's edges; `round`: its own corner (the
    /// photo time's capsule; 0 for plain text).
    static func timeShift(corner r: CGFloat, trailing a: CGFloat = timeTrailing, bottom b: CGFloat = timeBottom,
                          round q: CGFloat = 0) -> CGFloat {
        // The gap between the time's bottom-trailing corner and the bubble's outline.
        func gap(_ r: CGFloat) -> CGFloat {
            let u = r - a - q, v = r - b - q
            return u > 0 && v > 0 ? r - q - (u * u + v * v).squareRoot() : min(a, b)
        }
        let standard: CGFloat = 12
        let want = gap(standard)
        guard r > standard, gap(r) < want else { return 0 }
        // Moving in by d leaves (u - d, v - d) to the curve's centre, which may be at most `reach` away.
        let u = r - a - q, v = r - b - q, reach = r - q - want
        let room = 2 * reach * reach - (u - v) * (u - v)
        guard room > 0 else { return ceil(max(u, v)) }
        return ceil((u + v - room.squareRoot()) / 2)
    }
    static func timeShift(mine: Bool, joinsBelow: Bool, tail: Bool) -> CGFloat {
        timeShift(corner: timeCorner(mine: mine, joinsBelow: joinsBelow, tail: tail))
    }
    static var codeRadius: CGFloat { HQShape.radius(10, .surface) }   // [desktoplook] [portal] a code card is a chat surface
    static let codeStrip: CGFloat = MacIdiom.pt(40)
    /// [portal] The desktop's blocks (`PortalTranscript.plainBlocks`): its code card and table, as measured.
    static var portalBlocks: Bool { ThemeTable.portalPlainBlocks }
    /// [portal] 12 × 10 pt on the screen in Portal (measured `<pre>` padding 10px 12px).
    static var codePadH: CGFloat { portalBlocks ? portalPoints(PortalTranscript.codePadH) : MacIdiom.pt(12) }
    static var codePadV: CGFloat { portalBlocks ? portalPoints(PortalTranscript.codePadV) : MacIdiom.pt(10) }
    /// [Mac UI check 2026-11-13] V9: 52 left a long one-line box's faded end against the copy glyph; 64 clears it.
    static let codeCompactTrailing: CGFloat = MacIdiom.pt(64)
    static let codeCompactMinHeight: CGFloat = MacIdiom.pt(44)
    /// [portal] 10 × 6 pt on the screen in Portal (`PortalTranscript.cellPadH`, `cellPadV`).
    static var tableCellPadH: CGFloat { portalBlocks ? portalPoints(PortalTranscript.cellPadH) : MacIdiom.pt(10) }
    /// [transcript] A narrow table's card is at least this wide (its footer's Expand at the largest text).
    static let tableStripMinWidth: CGFloat = MacIdiom.pt(132)
    /// [transcript] The table card's footer (row count and Expand) under the grid: a caption line and 8 pt above and
    /// below it, at least 36 pt.
    static func tableFooter(_ style: ChatStyle) -> CGFloat { max(MacIdiom.pt(36), ceil(style.codeLabel.lineHeight) + MacIdiom.pt(16)) }
    static var tableCellPadV: CGFloat { portalBlocks ? portalPoints(PortalTranscript.cellPadV) : MacIdiom.pt(6) }
    /// [tables] A narrowed column keeps at least four of its letters' heights, and its longest word unless that word
    /// takes more than this share of the card (`TextLayout.tableGrid`).
    static func tableWrapMinColumn(_ style: ChatStyle) -> CGFloat { (style.table.pointSize * 4).rounded() }
    static let tableWrapWordShare: CGFloat = 0.4
    /// [transcript] The widest column a table card still lays right or centred: 14 of its letters' heights, room for
    /// any figure at any text size. A wider one is prose (`TextLayout.tableGrid`).
    static func tableAlignedMaxWidth(_ style: ChatStyle) -> CGFloat { style.table.pointSize * 14 }
    static let ruleSpace: CGFloat = MacIdiom.pt(12)
    /// A code card's code area clamps at 120 pt; a 28 pt fade and a toggle cover its bottom (spec 06 §2.6).
    /// [portal] The desktop clamps a code card over 7.5rem to that height, under a 28 px fade and a chevron
    /// (components/chat/expandable-block.tsx:28, :64, :88): the app's own rule and height, so in Portal it is 120 pt
    /// on the screen, where the Mac's 77 % drew 92 (four lines of the desktop's 18.2 px code, not its five and a half).
    static var codeClamp: CGFloat { portalBlocks ? portalPoints(120) : MacIdiom.pt(120) }
    static let codeFade: CGFloat = dp(28)
    /// Your long message clamps at 10 lines, then "Show More" (spec 06 §2.1).
    static let userClampLines = 10
    // Tool rows (spec 06 §3.1)
    static let toolGlyph: CGFloat = MacIdiom.pt(18)
    static let toolChevron: CGFloat = MacIdiom.pt(14)
    static let toolRowMin: CGFloat = MacIdiom.pt(40)
    static let toolRowPadV: CGFloat = MacIdiom.pt(8)
    static let toolRowPadH: CGFloat = MacIdiom.half(2)
    static let toolGap: CGFloat = MacIdiom.pt(8)
    static var insetCardRadius: CGFloat { HQShape.radius(14, .surface) }   // [desktoplook] [portal] as a card in the transcript
    static let stepMinHeight: CGFloat = MacIdiom.pt(44)
    static let stepPadV: CGFloat = MacIdiom.pt(10)
    // Composer (spec 06 §4.3)
    /// [mac] Grok Bot's 44 pt composer on the screen at 77 %: 51 in the Desktop Look (its box adds 3 above and below),
    /// 54 in the iOS look (its glass reaches 1 pt further).
    /// [composer-bar] The iPhone's iOS look is one 44 pt glass bar holding ☰, +, the field, the mic and a 36 pt circle
    /// 4 pt in from its end (the web's voice circle, `inset: 4px`); the Desktop Look's box keeps its 40.
    /// [desktop-composer] The composer's metrics follow the bar it draws (`ThemeState.boxComposer`), not the look: the
    /// Desktop Look's glass bar is the iOS look's.
    /// [portal] The desktop's card is 54 pt on the screen (`PortalComposer.cardHeight`), on the Mac and the iPhone
    /// alike: its row is that less the 6 pt the box reaches past it (`ComposerView.applySurfaces`).
    static var control: CGFloat {
        if ThemeTable.portalCard { return portalPoints(PortalComposer.cardHeight) - dp(6) }
        let state = ThemeTable.current.state
        guard DeviceWord.isMac else { return state.boxComposer ? 40 : 44 }
        return MacIdiom.pt(state.boxComposer ? 51 : 54)
    }
    /// [portal] A length measured on the desktop app, in this window's points: itself, and in a Mac window still drawn
    /// at 77 % (the iPad idiom) the points that land on it.
    static func portalPoints(_ value: CGFloat) -> CGFloat {
        DeviceWord.isMac ? (value / portalScreen).rounded() : value
    }
    /// [portal] Screen points per window point: 1, but 0.77 in a Mac window drawn in the iPad idiom.
    static var portalScreen: CGFloat { DeviceWord.isMac ? MacTypeSteps.catalyst : 1 }
    // [desktoplook] UX study #200: keyboard down, the Desktop Look's box (drawn 4 pt outside the row) meets the
    // message column's 16 pt gutter; the standard look keeps 26 (owner 2026-11-16 tried 16 and kept 26).
    // [mac] Stress test 2026-10-28 #53: in the iOS look on the Mac the composer (and the Talk card and docked cards on
    // its edges) starts at the bubbles' 16 pt, so the three line up; the Desktop Look's box already does (20 − 4).
    // [breathing-room] On the Mac both follow the column. Each look draws its field about 4 pt outside the row (the
    // Desktop Look's one box, the iOS look's capsule), so the row sits 4 pt inside the column and the edge lands on it.
    @MainActor static var composerSideDown: CGFloat {
        DeviceWord.isMac ? sideInset + MacIdiom.pt(4) : Theme.boxComposer ? 20 : 26
    }
    // [desktoplook] Over the keys the Desktop Look's box (drawn 4 pt outside the row, 3 pt below it) lines up with the
    // keyboard's keys, 7 pt in, and keeps 11 pt clear of the keyboard's round top (owner 2026-10-20: the box sat on the
    // curve and its corners clashed with the keyboard's).
    /// [portal] The desktop's card keeps its column's 16 px gutter whatever holds focus (`PortalComposer.columnGutter`;
    /// measurements :197), so over the keys it stays as wide as at rest: from 20 to 11 it grew 18 pt as the keys rose.
    @MainActor static var composerSideUp: CGFloat { ThemeTable.portalCard ? composerSideDown : Theme.boxComposer ? 11 : 8 }
    /// [mac] Exact Sand 16 pt margin above the window's foot.
    static let composerBottomDown: CGFloat = DeviceWord.isMac ? (MacIdiom.on ? 16 : 21) : 29
    @MainActor static var composerBottomUp: CGFloat { Theme.boxComposer ? 14 : 8 }
    static let composerGap: CGFloat = MacIdiom.on ? 6 : MacIdiom.pt(6)
    /// [mac] Exact Sand 18 pt composer radius.
    static var fieldRadius: CGFloat { HQShape.radius(DeviceWord.isMac ? (MacIdiom.on ? 18 : 24) : 18, .field) }   // [desktoplook]
    static let fieldPadH: CGFloat = MacIdiom.pt(14)
    static let fieldMaxLines = 6
    static let glassSpacing: CGFloat = MacIdiom.pt(6)
    // Jump button (spec 06 §4.4)
    static let jumpSize: CGFloat = MacIdiom.pt(44)
    static let jumpTrailing: CGFloat = MacIdiom.pt(16)
    static let jumpAboveComposer: CGFloat = MacIdiom.pt(16)
    /// Visual horizontal gap between a centred floating bubble and the jump button beside it.
    static let jumpBubbleGap: CGFloat = MacIdiom.pt(8)
    /// [Mac AAA 2026-11-17] On the Mac, what floats over the message box (the activity pill or its card, the arrow, a
    /// reply or edit banner) stands this far clear of the box's line, as the Commands panel and the / list do.
    static let macFloatGap: CGFloat = MacIdiom.pt(8)
    /// Space between the newest row and the composer's top when the chat is at rest.
    static let composerContentGap: CGFloat = DeviceWord.isMac ? MacIdiom.pt(32) : 8
    /// Transcript top: 12 pt below the bar plus the status line's reserved height.
    static let transcriptTopGap: CGFloat = MacIdiom.pt(12)
    /// Extra room between a shown status pill and an empty chat's intro (24 pt in all with `transcriptTopGap`).
    static let introBelowStatus: CGFloat = MacIdiom.pt(12)
    /// [Mac AAA 2026-11-17] 34 on the Mac: the status capsule is the activity pill's sibling there (its glass height),
    /// and the transcript starts under it, so no line of the conversation rests behind it (owner: "sized weird").
    static let statusLineHeight: CGFloat = DeviceWord.isMac ? MacIdiom.pt(34) : 22
    /// The status pill's top from the bar's foot: tucked 4 pt under the iOS look's glass bar; [desktoplook] 4 pt below
    /// the Desktop Look's solid bar (Mac polish #78: tucked under it, "Waking up…" lost its top outline).
    /// [Mac AAA 2026-11-17] On the Mac in both looks: the iOS look's bar there is a band ending on a line, and a notice
    /// tucked under it ("Model changed to …") lost its top under the band's foot.
    /// [Mac AAA 2026-11-17] The owner: "too high", its top through the title's "Working…" line. On the Mac it stands
    /// the floats' even gap (`macFloatGap`) under the bar, and under the title where the title reaches lower
    /// (`ChatViewController.macTitleOverhang`).
    @MainActor static var statusPillTop: CGFloat { DeviceWord.isMac ? macFloatGap : Theme.isDesktop ? 4 : -4 }
    /// [Mac AAA 2026-11-17] Between two things stacked under the bar (the status capsule, a notice, the Find bar).
    static var underBarGap: CGFloat { DeviceWord.isMac ? macFloatGap : 6 }
}
