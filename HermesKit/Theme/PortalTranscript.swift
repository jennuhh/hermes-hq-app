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

    // MARK: Inline code, a list and a quote (redesign.css:758-776, :820-840; desktop-measurements.txt:75-76, :83, :91)

    /// Inline code is 0.9 of the words round it (`font-size: 0.9em`, redesign.css:839; measured 12.6px beside 14px),
    /// not a whole point.
    static let inlineCodeShare: CGFloat = 0.9
    static func inlineCodeSize(bodySize: CGFloat) -> CGFloat { (bodySize * inlineCodeShare * 10).rounded() / 10 }
    /// Its chip: 4 px each side of the code and a 3 px corner at the measured 12.6 px (`padding 1px 4px`,
    /// `radius 3px`, :76), the same share of any other size, so the iPhone's larger code keeps the shape.
    static func chipPad(codeSize: CGFloat) -> CGFloat { codeSize * 4 / 12.6 }
    static func chipRadius(codeSize: CGFloat) -> CGFloat { codeSize * 3 / 12.6 }
    /// What a pad character `advance` wide is tightened by so that it takes the chip's pad and no more: the full
    /// advance of a monospaced space stood the next word's full stop 3 pt off the chip.
    static func chipKern(advance: CGFloat, codeSize: CGFloat) -> CGFloat { chipPad(codeSize: codeSize) - advance }
    /// The code's ink: white at 88 % in dark, #141414 at 88 % in light (measured, :75, :366).
    static func inlineCodeInk(dark: Bool) -> RGBA { (dark ? RGBA.white : RGBA(hex: 0x141414)).faded(88) }

    /// A list's words start 20 px in at 14 px text: the list's 1.125rem and the item's 0.125rem (redesign.css:761-768;
    /// measured item at 595 beside the paragraph's 577, :83, its words at 597 in desktop-01-main-dark.png).
    static func listLead(bodySize: CGFloat) -> CGFloat { (bodySize * 20 / 14).rounded() }
    /// Its bullets and numbers are 0.85 of the words (`li::marker`, redesign.css:774-776) and end 5.5 px short of
    /// them (read from desktop-01-main-dark.png: "1." ends at 591.5, the words start at 597).
    static let listMarkerShare: CGFloat = 0.85
    static func listMarkerGap(bodySize: CGFloat) -> CGFloat { (bodySize * 5.5 / 14).rounded() }

    /// A quote's rule is 2 px of `--ui-stroke-secondary` (ink 14 %, tokens/bridge.css:21), square and as tall as its
    /// lines, and its words start 12 px after it (`padding-inline-start: 0.75rem`, redesign.css:820-826).
    static func quoteRule(bodySize: CGFloat) -> CGFloat { max(1, (bodySize * 2 / 14).rounded()) }
    static func quoteLead(bodySize: CGFloat) -> CGFloat { quoteRule(bodySize: bodySize) + (bodySize * 12 / 14).rounded() }
    /// The marks round a quote: the desktop's are drawn, not written (Tailwind Typography's `open-quote` and
    /// `close-quote` on `.prose blockquote p`, markdown-text.tsx:534; desktop-01-main-*.png).
    static let quoteOpen = "\u{201C}"
    static let quoteClose = "\u{201D}"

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

    /// Where a table's Expand stands. The desktop's table ends at its last row, so a table that shows whole has no
    /// footer; the way to its page stays, as the control alone in the head's trailing corner (a code card's Copy
    /// stands so). The footer is kept where the table does not show whole, and on a touch screen where the last
    /// column's head reads to the right: the corner control is always drawn there and would stand on its words.
    enum TableExpand: Equatable, Sendable { case footer, corner }
    static func tableExpand(whole: Bool, lastColumnTrailing: Bool, hover: Bool = onMac) -> TableExpand {
        whole && (hover || !lastColumnTrailing) ? .corner : .footer
    }
    /// A table measured before the words' width was settled stands as laid where it is already at least that wide:
    /// spreading it would change nothing (`spread`), so it is not laid a second time.
    static func reusesMeasured(width: CGFloat, fill: CGFloat?) -> Bool { fill.map { width >= $0 } ?? true }
    /// The room a code card keeps clear at its trailing end for Copy. On the Mac none: Copy shows only under the
    /// pointer and floats over the code, as the desktop's does (shiki-highlighter.tsx:258). On a touch screen, where
    /// it is always drawn, only a card of one or two lines keeps it (`compact`), as every look's short card does.
    static func codeKeepsCopyRoom(compact: Bool, hover: Bool = onMac) -> Bool { compact && !hover }

    /// Extra visual-bottom inset (`contentInset.top` on the flipped chat table) that anchors a short conversation to
    /// the top of the stage in Portal, shrinking to zero as messages grow to fill the viewport.
    static func topAnchorSlack(portal: Bool, hasLead: Bool, hasRows: Bool, contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        guard portal, !hasLead, hasRows, contentHeight > 0, viewportHeight > 0 else { return 0 }
        return max(0, (viewportHeight - contentHeight).rounded(.down))
    }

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
