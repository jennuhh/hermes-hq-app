// [portal] The chat's content and the controls as the running desktop app draws them (comparison of 2026-12-10, rows
// 11 to 15 and 18): the reading column, a code card, a table, the switch, a button's and a field's line, and the
// iPhone's bars. Every other Hermes Look skin, the OpenClaw side and the Native Look keep what they had.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

private func state(_ skin: String, look: Bool = true, side: ThemeSide = .hermes) -> ThemeState {
    ThemeState(skinID: skin, desktopLook: look, side: side)
}

private func themed<T>(_ state: ThemeState, _ body: () throws -> T) rethrows -> T {
    try ThemeTable.$testSet.withValue(ThemeResolver.resolve(state), operation: body)
}

private let portalIDs = [SkinCatalog.defaultID, SkinCatalog.portalID]

/// The first code card of a reply laid out 402 pt wide in the theme in use.
@MainActor private func codeBlock(_ text: String) -> PlacedBlock? {
    let row = ChatRow(id: "c|b0", messageId: "c", scope: "portal", fingerprint: ChatRowBuilder.bubbleFingerprint(text, mine: false, speaker: nil),
                      kind: .bubble(BubbleRow(mine: false, text: text, markdown: true, partIndex: 0, joinsAbove: false, joinsBelow: false,
                                              tail: true, time: nil, pending: false, streaming: false, expanded: false, openCode: [])),
                      gapAbove: 6, variant: 2)
    guard case .bubble(let bubble) = TextLayout.make(row, width: 402, style: ChatStyle.make(category: .large)).content else { return nil }
    return bubble.blocks.first { if case .code = $0.block { true } else { false } }
}

/// Every state that is not Portal.
private let otherStates: [(name: String, state: ThemeState)] =
    SkinCatalog.all.filter { !portalIDs.contains($0.id) }.map { ("\($0.id) in the look", state($0.id)) }
    + SkinCatalog.all.map { ("\($0.id) in the Native Look", state($0.id, look: false)) }
    + portalIDs.map { ("\($0) on the OpenClaw side", state($0, side: .openClaw)) }

private func alpha(_ colour: UIColor, dark: Bool) -> CGFloat {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    colour.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
    return a
}

@MainActor @Suite struct PortalContentTests {
    // MARK: The reading column (measured: a 700 pt column in a 732 pt stage, its words 660 wide)

    @Test func theColumnIsTheDesktopsOnTheMacInPortalAlone() {
        for id in portalIDs {
            #expect(PortalTranscript.fillsColumn(state(id), mac: true), "\(id)")
            #expect(!PortalTranscript.fillsColumn(state(id), mac: false), "\(id): the iPhone and iPad keep their column")
            #expect(PortalTranscript.textFactor(state(id), mac: true) == 14.0 / 15.0 && PortalTranscript.textFactor(state(id), mac: false) == 1)
        }
        for (name, other) in otherStates {
            #expect(!PortalTranscript.fillsColumn(other, mac: true) && PortalTranscript.textFactor(other, mac: true) == 1, "\(name)")
        }
        #expect(PortalTranscript.column(pane: 732) == 700 && PortalTranscript.column(pane: 2000) == 960)
        #expect(PortalTranscript.column(pane: 732) - 2 * PortalTranscript.textInset == 660, "the measured paragraph")
        let fit = ReadableColumn.portalFit(pane: 732, screen: 1)
        #expect(fit.width == 700 && fit.margin == 16)
        // In a window drawn at 77 % the same column on the screen.
        #expect(abs(ReadableColumn.portalFit(pane: 2000, screen: 0.77).width * 0.77 - 960) < 1)
    }

    /// redesign.css:634: 60 % of the words' column, 380 at least, never past the column.
    @Test func yourMessageIsSixtyPercentOfTheColumn() {
        #expect(PortalTranscript.userMaxWidth(column: 920) == 552)
        #expect(PortalTranscript.userMaxWidth(column: 600) == 380)
        #expect(PortalTranscript.userMaxWidth(column: 300) == 300)
    }

    // MARK: Type

    /// A code card's text is 0.8 of the reply's on a 1.625 line, a table's cells the reply's size and its head the
    /// caption step, in Portal; every other state keeps one footnote size for all three.
    @Test func codeAndTablesTakeTheDesktopsStepsInPortalAlone() {
        for id in portalIDs {
            themed(state(id)) {
                let style = ChatStyle.make(category: .large)
                let body = style.body.pointSize
                #expect(abs(style.code.pointSize - (body * 0.8).rounded()) <= 0.5, "\(id): code")
                #expect(style.codeLineHeight == (style.code.pointSize * 1.625).rounded(.up), "\(id): code line")
                #expect(style.code.familyName == HQFont.portalMonoFamily || style.code.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
                if PortalTranscript.onMac {
                    #expect(abs(style.table.pointSize - body) <= 0.5, "\(id): cells")
                    #expect(abs(style.tableBold.pointSize - (body * 12 / 14).rounded()) <= 0.5, "\(id): head")
                } else {
                    // The iPhone and iPad keep the footnote cell, under the body's size.
                    #expect(style.table.pointSize < body && style.tableBold.pointSize == style.table.pointSize, "\(id): cells")
                }
                // The line follows the cell's own size (the body's on the Mac).
                #expect(style.tableLineHeight >= (style.table.pointSize * 1.375).rounded(.up) && style.tableLineHeight >= style.table.lineHeight.rounded(.up))
            }
        }
        for (name, other) in otherStates {
            themed(other) {
                let style = ChatStyle.make(category: .large)
                #expect(style.table.pointSize == style.code.pointSize && style.tableBold.pointSize == style.code.pointSize, "\(name)")
                #expect(style.codeLineHeight == (style.code.pointSize * 1.5).rounded(.up), "\(name)")
            }
        }
    }

    // MARK: A code card and a table

    /// Measured: `<pre>` padding 10px 12px, cells 10 × 6, both as screen points; High Contrast and every other state
    /// keep the app's cards.
    @Test func theBlocksMeasuresAreTheDesktopsInPortalAlone() throws {
        for id in portalIDs {
            try themed(state(id)) {
                #expect(ChatMetrics.portalBlocks, "\(id)")
                #expect(ChatMetrics.codePadH == ChatMetrics.portalPoints(12) && ChatMetrics.codePadV == ChatMetrics.portalPoints(10))
                #expect(ChatMetrics.tableCellPadH == ChatMetrics.portalPoints(10) && ChatMetrics.tableCellPadV == ChatMetrics.portalPoints(6))
                #expect(ChatMetrics.codeRadius == ChatMetrics.portalPoints(6), "\(id): 6 pt on the screen")
                #expect(ChatMetrics.codeClamp == ChatMetrics.portalPoints(120), "\(id): the desktop's 7.5rem clamp, on the screen")
                // A fence that names its language: no header row over the code, and the code clear of Copy's corner.
                let code = try #require(codeBlock("```swift\nlet a = 1\nlet b = 2\nlet c = 3\nlet d = 4\n```"))
                #expect(code.textFrame.minY == 0, "\(id): no header")
                #expect(code.frame.height == code.textFrame.height && code.codeOpen == nil, "\(id): four lines are not clamped")
                // Copy's room is kept only where it is always drawn over a short card: a touch screen's one- and
                // two-line cards. Four lines run to the card's own pad, and on the Mac a short card does too. Lines
                // longer than the card, so the code's width is the room it was given.
                let line = String(repeating: "let value = compute(input) + ", count: 12)
                func room(_ block: PlacedBlock) -> CGFloat { block.frame.width - ChatMetrics.codePadH - (block.layoutWidth ?? block.textFrame.width) }
                let tall = try #require(codeBlock("```swift\n" + Array(repeating: line, count: 4).joined(separator: "\n") + "\n```"))
                #expect(abs(room(tall) - ChatMetrics.codePadH) < 0.5, "\(id): four lines keep no room for Copy")
                let short = try #require(codeBlock("```swift\n" + line + "\n```"))
                #expect(abs(room(short) - (PortalTranscript.onMac ? ChatMetrics.codePadH : ChatMetrics.codeCompactTrailing)) < 0.5,
                        "\(id): a one-line card keeps Copy's room on a touch screen alone")
                let long = try #require(codeBlock("```swift\n" + (0..<40).map { "let x\($0) = \($0)" }.joined(separator: "\n") + "\n```"))
                #expect(long.codeOpen == false && long.textFrame.height == ChatMetrics.codeClamp, "\(id): a long one clamps, as on main")
            }
            var strong = state(id)
            strong.highContrast = true
            themed(strong) { #expect(!ChatMetrics.portalBlocks && ChatMetrics.codePadH == MacIdiom.pt(12), "\(id): High Contrast") }
        }
        for (name, other) in otherStates {
            try themed(other) {
                #expect(ChatMetrics.codeClamp == MacIdiom.pt(120), "\(name)")
                let code = try #require(codeBlock("```swift\nlet a = 1\nlet b = 2\nlet c = 3\nlet d = 4\n```"))
                #expect(code.textFrame.minY == ChatMetrics.codeStrip, "\(name): the language keeps its strip")
                #expect(!ChatMetrics.portalBlocks, "\(name)")
                #expect(ChatMetrics.codePadH == MacIdiom.pt(12) && ChatMetrics.codePadV == MacIdiom.pt(10), "\(name)")
                #expect(ChatMetrics.tableCellPadH == MacIdiom.pt(10) && ChatMetrics.tableCellPadV == MacIdiom.pt(6), "\(name)")
            }
        }
    }

    /// Measured on the desktop's code card (desktop-01-main-*.png): a shell command's name is the themes' entity colour
    /// and its bare words their string colour. Every other state keeps the function colour and the text's own ink.
    @Test func aShellLineTakesTheDesktopsColoursInPortalAlone() throws {
        let code = "curl -fsS staging"
        func inks() throws -> (command: UIColor?, word: UIColor?) {
            let tokens = try #require(SyntaxHighlighter.tokens(code, language: "bash"))
            let text = NSMutableAttributedString(string: code, attributes: [.foregroundColor: UIColor.black])
            SyntaxHighlighter.apply(tokens, to: text)
            return (text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor,
                    text.attribute(.foregroundColor, at: 10, effectiveRange: nil) as? UIColor)
        }
        let traits = UITraitCollection(userInterfaceStyle: .light)
        for id in portalIDs {
            try themed(state(id)) {
                let drawn = try inks()
                #expect(drawn.command?.resolvedColor(with: traits) == SyntaxPalette.entity.resolvedColor(with: traits), "\(id)")
                #expect(drawn.word === SyntaxPalette.string, "\(id)")
            }
        }
        for (name, other) in otherStates {
            try themed(other) {
                let drawn = try inks()
                #expect(drawn.command?.resolvedColor(with: traits) == SyntaxPalette.function.resolvedColor(with: traits), "\(name)")
                #expect(drawn.word == UIColor.black, "\(name): the word keeps the text's ink")
            }
        }
    }

    /// A table is as wide as the words in Portal (`w-full`); its columns share the room left over by their own width.
    @Test func aTableFillsTheColumnInPortal() {
        #expect(PortalTranscript.spread([100, 50], padding: 20, fill: 380) == [220, 120])
        #expect(PortalTranscript.spread([100, 50], padding: 20, fill: 190) == [100, 50], "already as wide")
        #expect(PortalTranscript.spread([100, 50], padding: 20, fill: 150) == [100, 50], "a wider table is left to wrap or scroll")
        themed(state(SkinCatalog.defaultID)) {
            let style = ChatStyle.make(category: .large)
            func cell(_ text: String) -> NSAttributedString { NSAttributedString(string: text, attributes: [.font: style.table]) }
            let table = MarkdownTable(header: [cell("Step"), cell("Owner")], rows: [[cell("Tag build"), cell("otto")]],
                                      alignments: [.natural, .natural], plain: "", flat: NSAttributedString())
            let own = TextLayout.tableGrid(table, style: style, keep: false).grid.size.width
            #expect(own < 600)
            #expect(abs(TextLayout.tableGrid(table, style: style, keep: false, fill: 600).grid.size.width - 600) < 0.5)
        }
    }

    /// A table that shows whole has no footer in Portal (the desktop's ends at its last row); one whose columns were
    /// narrowed keeps Expand. Every other state keeps the footer under every table.
    @Test func aTablesFooterStaysOnlyWhereItDoesNotShowWholeInPortal() throws {
        let small = "| Step | Owner |\n| --- | --- |\n| Tag build | otto |"
        let words = Array(repeating: "a long cell of many words that cannot fit beside its neighbours", count: 2).joined(separator: " ")
        let wide = "| A | B | C |\n| --- | --- | --- |\n| \(words) | \(words) | \(words) |"
        func table(_ text: String) -> PlacedBlock? {
            let row = ChatRow(id: "t|b0", messageId: "t", scope: "portal", fingerprint: ChatRowBuilder.bubbleFingerprint(text, mine: false, speaker: nil),
                              kind: .bubble(BubbleRow(mine: false, text: text, markdown: true, partIndex: 0, joinsAbove: false, joinsBelow: false,
                                                      tail: true, time: nil, pending: false, streaming: false, expanded: false, openCode: [])),
                              gapAbove: 6, variant: 2)
            guard case .bubble(let bubble) = TextLayout.make(row, width: 402, style: ChatStyle.make(category: .large)).content else { return nil }
            return bubble.blocks.first { $0.grid != nil }
        }
        try themed(state(SkinCatalog.defaultID)) {
            let whole = try #require(table(small)), cut = try #require(table(wide))
            #expect(whole.frame.height == whole.textFrame.height, "no footer under a table that shows whole")
            #expect(cut.frame.height > cut.textFrame.height, "Expand stays under a wrapped table")
            // A last column that reads to the right: on a touch screen the corner control would stand on its head.
            let figures = try #require(table("| Step | Cost |\n| --- | ---: |\n| Tag build | 12 |"))
            #expect((figures.frame.height > figures.textFrame.height) == !PortalTranscript.onMac, "the footer stays where the corner is taken")
        }
        try themed(state("github")) {
            let whole = try #require(table(small))
            #expect(whole.frame.height > whole.textFrame.height, "every other look keeps the footer")
        }
    }

    /// `bg-muted/35` over the stage (measured #131322 in dark); the body stays lines alone.
    @Test func aTablesHeadIsShadedInPortal() {
        for id in portalIDs {
            let set = ThemeResolver.resolve(state(id))
            #expect(set.dark.tableHead == RGBA(hex: 0x1C1C20).faded(35) && set.light.tableHead == RGBA(hex: 0xE8E8E8).faded(35), "\(id)")
            #expect(set.dark.tableBody.a == 0 && set.light.tableBody.a == 0, "\(id)")
        }
    }

    /// Between a list's items on the Mac: what the desktop's 22.4 px line and 2 px margin leave over the app's whole line.
    @Test func aListKeepsTheDesktopsPitch() {
        #expect(PortalTranscript.listPitchGap(bodySize: 14, lineHeight: 23) == 1, "24 beside the desktop's 24.4")
        #expect(PortalTranscript.listPitchGap(bodySize: 15, lineHeight: 24) == 2)
        #expect(PortalTranscript.listPitchGap(bodySize: 14, lineHeight: 30) == 0, "never under none")
    }

    /// The gates the chat reads per row answer as the rules they stand for, in every state.
    @Test func theTablesGatesMatchTheirRules() {
        for candidate in portalIDs.map({ state($0) }) + otherStates.map(\.state) {
            themed(candidate) {
                #expect(ThemeTable.portalDesktop == candidate.isPortalDesktop)
                #expect(ThemeTable.portalPlainBlocks == PortalTranscript.plainBlocks(candidate))
                #expect(ThemeTable.portalFillsColumn == PortalTranscript.fillsColumn(candidate))
                #expect(ThemeTable.portalCard == PortalComposer.drawsCard(candidate))
                #expect(ThemeTable.portalOwnCorners == candidate.portalOwnCorners)
            }
        }
    }

    // MARK: Corners

    /// Your message's corner is the desktop's 6 pt on the screen (measured user bubble radius 6px), not 77 % of it;
    /// Corners moved puts the look's scale back.
    @Test func aMessagesCornerIsAScreenPointsInPortal() {
        for id in portalIDs {
            themed(state(id)) { #expect(ChatMetrics.bubbleRadius == ChatMetrics.portalPoints(6), "\(id)") }
            var chosen = state(id)
            chosen.desktopRadius = 8
            themed(chosen) { #expect(ChatMetrics.bubbleRadius == dp(8), "\(id): Corners wins") }
        }
        for (name, other) in otherStates {
            themed(other) { #expect(ChatMetrics.bubbleRadius == dp(CGFloat(other.appliedBubbleCorners)), "\(name)") }
        }
    }

    /// The desktop's corners are lengths on its screen: drawn as screen points, not at the Mac's 77 %. A stored
    /// Corners value puts the look's scale back, for a button's and a field's corner too.
    @Test func portalCornersAreScreenPointsUnlessCornersWasChosen() {
        for id in portalIDs {
            themed(state(id)) {
                for role in HQShape.Role.allCases {
                    #expect(HQShape.desktopRadius(role) == ChatMetrics.portalPoints(HQShape.portalRadius(role)), "\(id) \(role)")
                }
                #expect(DesktopRows.controlRadius == ChatMetrics.portalPoints(3) && DesktopRows.groupRadius == ChatMetrics.portalPoints(15))
            }
            var chosen = state(id)
            chosen.desktopRadius = 8
            themed(chosen) {
                #expect(DesktopRows.controlRadius == DesktopRows.radius && DesktopRows.radius == dp(8), "\(id): Corners wins")
            }
        }
        for (name, other) in otherStates {
            themed(other) { #expect(DesktopRows.controlRadius == DesktopRows.radius, "\(name)") }
        }
    }

    // MARK: Controls

    @Test func aButtonsAndAFieldsLineAreTheDesktopsInPortalAlone() {
        for id in portalIDs {
            #expect(PortalChrome.drawsControls(state(id)), "\(id)")
            themed(state(id)) {
                for dark in [false, true] {
                    #expect(abs(alpha(HQPalette.controlStroke, dark: dark) - PortalChrome.controlStroke(dark: dark)) < 0.005, "\(id)")
                    #expect(abs(alpha(HQPalette.fieldStroke, dark: dark) - PortalChrome.fieldStroke(dark: dark)) < 0.005, "\(id)")
                }
            }
            var strong = state(id)
            strong.highContrast = true
            #expect(!PortalChrome.drawsControls(strong), "\(id): High Contrast keeps the look's stronger line")
        }
        for (name, other) in otherStates {
            #expect(!PortalChrome.drawsControls(other), "\(name)")
            themed(other) {
                let traits = UITraitCollection(userInterfaceStyle: .dark)
                #expect(HQPalette.controlStroke.resolvedColor(with: traits) == HQPalette.stroke.resolvedColor(with: traits), "\(name)")
                #expect(HQPalette.fieldStroke.resolvedColor(with: traits) == HQPalette.stroke.resolvedColor(with: traits), "\(name)")
            }
        }
    }

    // MARK: The iPhone's bars

    #if !targetEnvironment(macCatalyst)
    /// The bars are the desktop's window canvas in Portal (measured #0D0D1B, #F2F2F2), not the floating menu's slate.
    @Test func theBarsAreTheCanvasInPortalAlone() {
        func hex(_ colour: UIColor, dark: Bool) -> String {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            colour.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)).getRed(&r, green: &g, blue: &b, alpha: &a)
            return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
        }
        for id in portalIDs {
            themed(state(id)) {
                #expect(hex(HQPalette.barSurface, dark: true) == "#0D0D1B" && hex(HQPalette.barSurface, dark: false) == "#F2F2F2", "\(id)")
            }
        }
        for (name, other) in otherStates {
            themed(other) {
                #expect(hex(HQPalette.barSurface, dark: true) == hex(ChatPalette.elevated, dark: true), "\(name)")
                #expect(hex(HQPalette.barSurface, dark: false) == hex(HQPalette.card, dark: false), "\(name)")
            }
        }
    }

    /// A Portal bar lays its colour over the frost at the desktop's stage veil, so the canvas reads navy, not slate;
    /// every other state keeps the look's own share.
    @Test func aPortalBarIsItsCanvasNearWhole() {
        for id in portalIDs {
            themed(state(id)) {
                for dark in [false, true] {
                    let veil = CGFloat(ThemeResolver.portalStageVeil(dark: dark).a)
                    #expect(abs(alpha(DesktopFrost.barVeil(HQPalette.barSurface, alpha: DesktopFrost.barTintAlpha), dark: dark) - veil) < 0.005, "\(id)")
                    #expect(abs(alpha(DesktopFrost.barVeil(HQPalette.barSurface, alpha: DesktopFrost.tabBarTintAlpha), dark: dark) - veil) < 0.005, "\(id): the tab bar")
                }
            }
        }
        for (name, other) in otherStates {
            themed(other) {
                #expect(abs(alpha(DesktopFrost.barVeil(HQPalette.barSurface, alpha: DesktopFrost.barTintAlpha), dark: true) - DesktopFrost.barTintAlpha) < 0.005, "\(name)")
            }
        }
    }
    #endif

    // MARK: A page of grouped rows

    /// A Portal card is its fill with no line round it; High Contrast, and every other state, keep the look's outline.
    @Test func aGroupedCardHasNoLineInPortalAlone() {
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        for id in portalIDs {
            themed(state(id)) { #expect(alpha(HQPalette.groupStroke, dark: true) == 0 && alpha(HQPalette.groupStroke, dark: false) == 0, "\(id)") }
            var strong = state(id)
            strong.highContrast = true
            #expect(!PortalChrome.plainCards(strong), "\(id)")
            themed(strong) { #expect(HQPalette.groupStroke.resolvedColor(with: dark) == HQPalette.stroke.resolvedColor(with: dark), "\(id): High Contrast") }
        }
        for (name, other) in otherStates {
            #expect(!PortalChrome.plainCards(other), "\(name)")
            themed(other) { #expect(HQPalette.groupStroke.resolvedColor(with: dark) == HQPalette.stroke.resolvedColor(with: dark), "\(name)") }
        }
    }

    /// A section's name is words as typed in Portal, 14 pt semibold with no tracking; the look's tracked capitals
    /// everywhere else. A row's own room on the Mac's Settings is the desktop's 12 there.
    @Test func aLabelIsWordsAsTypedInPortalAlone() throws {
        for id in portalIDs {
            try themed(state(id)) {
                #expect(DesktopLayout.labelText("Earlier Today") == "Earlier Today", "\(id)")
                let attributes = DesktopLayout.labelAttributes()
                let font = try #require(attributes[.font] as? UIFont, "\(id)")
                #expect(attributes[.kern] == nil, "\(id): no tracking")
                #expect(font.pointSize == DesktopLayout.labelFont().pointSize, "\(id)")
                #expect(font.pointSize > HQFont.system(ofSize: DesktopRows.labelSize * HQFont.dynamicRatio(nil), weight: .semibold).pointSize, "\(id): 14 over the look's 11")
                #expect(HQFont.portalWeight(of: font) == HQFont.portalWeight(.semibold), "\(id): weight 600")
                #expect(MacForm.settingsRowInset == ChatMetrics.portalPoints(PortalChrome.rowPad), "\(id)")
            }
        }
        for (name, other) in otherStates where other.desktopLook {
            themed(other) {
                #expect(DesktopLayout.labelText("Earlier Today") == "EARLIER TODAY", "\(name)")
                let attributes = DesktopLayout.labelAttributes()
                let size = (attributes[.font] as? UIFont)?.pointSize ?? 0
                #expect(abs((attributes[.kern] as? CGFloat ?? 0) - size * DesktopRows.labelTracking) < 0.001, "\(name)")
                #expect(MacForm.settingsRowInset == (MacIdiom.on ? 6.5 : 8), "\(name)")
            }
        }
    }

    // MARK: The rail and a panel

    /// The desktop's panel is painted beside the Mac's chat alone; a row's name takes the rail's two inks, and the
    /// full ink under High Contrast.
    @Test func thePanelAndTheRailsInksAreTheDesktops() {
        for id in portalIDs {
            #expect(PortalChrome.paintsPanel(state(id), mac: true) && !PortalChrome.paintsPanel(state(id), mac: false), "\(id)")
        }
        for (name, other) in otherStates { #expect(!PortalChrome.paintsPanel(other, mac: true), "\(name)") }
        #expect(PortalChrome.navInk(active: true, contrast: false) > PortalChrome.navInk(active: false, contrast: false))
        #expect(PortalChrome.navInk(active: false, contrast: true) == 1 && PortalChrome.navInk(active: true, contrast: true) == 1)
    }
}
