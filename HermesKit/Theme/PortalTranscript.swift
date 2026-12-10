// [portal] The redesigned Mac Hermes Agent desktop app's transcript, as far as the app's chat copies it: the reading
// column, the type steps of a reply, a code card and a table. Values are the desktop's own, measured on the running
// app (a 1280 × 800 window, its default text size) or read from its source (paths under its `apps/desktop/src`);
// only `ThemeState.isPortalDesktop` states draw them.

import CoreGraphics
import Foundation

nonisolated enum PortalTranscript {
    /// The Mac build (the desktop's window is a Mac's; the iPhone and iPad keep their own column and text size).
    static var onMac: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }
    /// Screen points per window point: 1, but 0.77 in a Mac window still drawn in the iPad idiom.
    static var screen: CGFloat { onMac && !ThemeState.macIdiom ? 0.77 : 1 }

    // MARK: The reading column (app/chat/stage.css:8-11; components/assistant-ui/thread/redesign.css:37-38)

    /// A reply's words run the whole conversation column, and the column is the desktop's: on the Mac in Portal.
    static func fillsColumn(_ state: ThemeState, mac: Bool = onMac) -> Bool { mac && state.isPortalDesktop }
    /// The column in a stage `pane` wide, in screen points: the composer card's (`PortalComposer.cardWidth`, 960
    /// inside a 16 px gutter; measured 700 in a 732 stage). The words stand `textInset` inside it.
    static func column(pane: CGFloat) -> CGFloat { PortalComposer.cardWidth(pane: pane, landing: false) }
    /// `--portal-conversation-inset`, 1.25rem (stage.css:9; tokens/space.css:126; measured paragraph at 577 against
    /// the card's 557, and 660 wide in the 700 column).
    static let textInset: CGFloat = 20
    /// Your message's widest: `min(100%, max(23.75rem, 60%))` of the words' column (redesign.css:634).
    static let userFloor: CGFloat = 380
    static let userShare: CGFloat = 0.6
    static func userMaxWidth(column: CGFloat) -> CGFloat { min(column, max(userFloor, column * userShare)) }

    // MARK: Type (redesign.css:7, :19; measured paragraph 14px / 22.4px, weight 500)

    /// `--conversation-text-base-size`, 0.875rem (redesign.css:7).
    static let bodySize: CGFloat = 14
    /// The app's own chat text on the Mac's screen at UI Scale 100 % (`MacTypeSteps.step(.body)`).
    static let appBodySize: CGFloat = 15
    /// The chat's text over the app's on the Mac in Portal: 14 / 15, so UI Scale still multiplies it. 1 everywhere else.
    static func textFactor(_ state: ThemeState, mac: Bool = onMac) -> CGFloat {
        fillsColumn(state, mac: mac) ? bodySize / appBodySize : 1
    }
    /// A code card's text over the reply's: 0.7rem beside 0.875rem (components/chat/code-card.tsx:39; measured
    /// 11.2px), on `leading-relaxed`, 1.625 (measured 18.2px).
    static let codeShare: CGFloat = 0.8
    static let codeLeading: CGFloat = 1.625
    /// A table's cells are the reply's size on `leading-snug`, 1.375 (components/assistant-ui/markdown-text.tsx:807-811;
    /// measured 14px / 19.25px); its head is the caption step, 12 beside 14 (markdown-table.tsx:186; measured 12px,
    /// weight 600).
    static let tableLeading: CGFloat = 1.375
    static let tableHeadShare: CGFloat = 12.0 / 14.0

    /// Between a list's items: each has `margin-block: 0.125rem` and the two collapse, so 2 px stand between 1.6 em
    /// lines (redesign.css:19, :766-768; the running app's items step 24.4 px at 14 px). The app's line is a whole
    /// point (23 at 14), so the gap is what is left of that pitch, to the nearest point and never under none.
    static let listItemMargin: CGFloat = 2
    static func listPitchGap(bodySize: CGFloat, lineHeight: CGFloat) -> CGFloat {
        max(0, (bodySize * 1.6 + listItemMargin - lineHeight).rounded())
    }

    // MARK: A code card (code-card.tsx:5-10; redesign.css:843-847; measured <pre> padding 10px 12px, radius 6px)

    /// The desktop's blocks are drawn: a code card with no line round it and no header strip, a table as wide as the
    /// words with its head shaded and no lines between its rows. High Contrast keeps the app's outlined cards.
    static func plainBlocks(_ state: ThemeState) -> Bool { state.isPortalDesktop && !state.contrastApplies }
    static let codePadH: CGFloat = 12
    static let codePadV: CGFloat = 10

    // MARK: A table (markdown-table.tsx:157-160; markdown-text.tsx:802-811; styles.css:2473-2475)

    /// A cell's padding, `px-2.5 py-1.5` (markdown-table.tsx:186; markdown-text.tsx:810; measured rows 31.8 px).
    static let cellPadH: CGFloat = 10
    static let cellPadV: CGFloat = 6
    /// The head's shade, `bg-muted/35` (markdown-text.tsx:803): `--dt-muted` at 35 %, #1C1C20 in dark and #E8E8E8 in
    /// light (measured root variables). The desktop paints it #131322 on its dark stage and #F0F0F0 on its grained
    /// light one (#F3F3F4). Over the app's bare light token, #F9F9F9, it works out at #F3F3F3: the three levels
    /// between are the stage's grain, not this shade.
    static func tableHead(dark: Bool) -> RGBA { RGBA(hex: dark ? 0x1C1C20 : 0xE8E8E8).faded(35) }

    /// Columns `widths` wide (each with its cell padding) spread over `fill`: the room left over goes to each in
    /// proportion to its own width, as a browser lays out a `width: 100%` table (markdown-table.tsx:160, `w-full`).
    /// Unchanged when they already fill it.
    static func spread(_ widths: [CGFloat], padding: CGFloat, fill: CGFloat) -> [CGFloat] {
        let total = widths.reduce(0) { $0 + $1 + padding }
        guard fill.isFinite, total > 0, fill - total >= 1 else { return widths }
        let extra = fill - total
        var out = widths.map { ($0 + ($0 + padding) * extra / total).rounded(.down) }
        // The points rounding left go to the last column, so the grid meets the card's edge.
        if let last = out.indices.last { out[last] += max(0, fill - out.reduce(0) { $0 + $1 + padding }) }
        return out
    }
}
