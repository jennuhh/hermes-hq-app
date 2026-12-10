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
                #expect(abs(style.table.pointSize - body) <= 0.5, "\(id): cells")
                #expect(abs(style.tableBold.pointSize - (body * 12 / 14).rounded()) <= 0.5, "\(id): head")
                #expect(style.tableLineHeight >= (body * 1.375).rounded(.up) && style.tableLineHeight >= style.table.lineHeight.rounded(.up))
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
    @Test func theBlocksMeasuresAreTheDesktopsInPortalAlone() {
        for id in portalIDs {
            themed(state(id)) {
                #expect(ChatMetrics.portalBlocks, "\(id)")
                #expect(ChatMetrics.codePadH == ChatMetrics.portalPoints(12) && ChatMetrics.codePadV == ChatMetrics.portalPoints(10))
                #expect(ChatMetrics.tableCellPadH == ChatMetrics.portalPoints(10) && ChatMetrics.tableCellPadV == ChatMetrics.portalPoints(6))
                #expect(ChatMetrics.codeRadius == ChatMetrics.portalPoints(6), "\(id): 6 pt on the screen")
                let style = ChatStyle.make(category: .large)
                #expect(ChatMetrics.portalCodeStrip(style, labelled: false) == 0, "no header with no language")
                #expect(ChatMetrics.portalCodeStrip(style, labelled: true) == ChatMetrics.codePadV + ceil(style.code.lineHeight))
            }
            var strong = state(id)
            strong.highContrast = true
            themed(strong) { #expect(!ChatMetrics.portalBlocks && ChatMetrics.codePadH == MacIdiom.pt(12), "\(id): High Contrast") }
        }
        for (name, other) in otherStates {
            themed(other) {
                #expect(!ChatMetrics.portalBlocks, "\(name)")
                #expect(ChatMetrics.codePadH == MacIdiom.pt(12) && ChatMetrics.codePadV == MacIdiom.pt(10), "\(name)")
                #expect(ChatMetrics.tableCellPadH == MacIdiom.pt(10) && ChatMetrics.tableCellPadV == MacIdiom.pt(6), "\(name)")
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

    /// `bg-muted/35` over the stage (measured #131322 in dark); the body stays lines alone.
    @Test func aTablesHeadIsShadedInPortal() {
        for id in portalIDs {
            let set = ThemeResolver.resolve(state(id))
            #expect(set.dark.tableHead == RGBA(hex: 0x1C1C20).faded(35) && set.light.tableHead == RGBA(hex: 0xE8E8E8).faded(35), "\(id)")
            #expect(set.dark.tableBody.a == 0 && set.light.tableBody.a == 0, "\(id)")
        }
    }

    // MARK: Corners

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

    /// portal-controls.css:588-612, :38-46, :262-266; measured track 36x20 and thumb 16x16.
    @Test func theControlsValuesAreTheDesktops() {
        #expect(PortalChrome.switchSize == CGSize(width: 36, height: 20) && PortalChrome.switchKnob == 16)
        #expect(PortalChrome.switchOffTrack == 0.14 && PortalChrome.disabledOpacity == 0.4)
        #expect(PortalChrome.controlStroke(dark: true) == 0.18 && PortalChrome.controlStroke(dark: false) == 0.26)
        #expect(PortalChrome.fieldStroke(dark: true) == 0.24 && PortalChrome.fieldStroke(dark: false) == 0.32)
    }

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
    #endif
}
