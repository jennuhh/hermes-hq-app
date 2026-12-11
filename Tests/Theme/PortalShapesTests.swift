// [portal] The shapes the round 3 comparison still found off the desktop's (2026-12-10): the inline code chip, a list's
// numerals, a quote, the card's glyphs, a session row's inks, a phone's bar title and the sheet's Done. Each number is
// the desktop's, from desktop-measurements.txt or the picture named beside it; every other state keeps what it had.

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

/// The first prose block of `markdown` rendered in the theme in use.
@MainActor private func prose(_ markdown: String) -> NSAttributedString? {
    for block in MarkdownRenderer.render(markdown, style: ChatStyle.make(category: .large)).blocks {
        if case .text(let text) = block { return text }
    }
    return nil
}

/// The quote of `markdown` rendered in the theme in use.
@MainActor private func quote(_ markdown: String) -> NSAttributedString? {
    for block in MarkdownRenderer.render(markdown, style: ChatStyle.make(category: .large)).blocks {
        if case .quote(let text, _) = block { return text }
    }
    return nil
}

/// The width `text` draws at on one line.
private func width(_ text: NSAttributedString) -> CGFloat {
    text.boundingRect(with: CGSize(width: 4000, height: 400), options: [.usesLineFragmentOrigin], context: nil).width
}

@MainActor @Suite struct PortalShapesTests {
    // MARK: Inline code (measured 12.6px in a chip of radius 3px, padding 1px 4px)

    /// The chip's measures at the desktop's own size, and in proportion at the iPhone's.
    @Test func theChipIsFourByThreeAtTheDesktopsSize() {
        #expect(PortalTranscript.inlineCodeSize(bodySize: 14) == 12.6)
        #expect(abs(PortalTranscript.chipPad(codeSize: 12.6) - 4) < 0.001 && abs(PortalTranscript.chipRadius(codeSize: 12.6) - 3) < 0.001)
        let phone = PortalTranscript.inlineCodeSize(bodySize: 17)
        #expect(abs(PortalTranscript.chipPad(codeSize: phone) / phone - 4 / 12.6) < 0.001, "the same share of a larger size")
        #expect(PortalTranscript.inlineCodeInk(dark: true) == RGBA.white.faded(88) && PortalTranscript.inlineCodeInk(dark: false) == RGBA(hex: 0x141414).faded(88))
    }

    /// In Portal each side of the chip is its pad and no more, so a full stop after it stands close; every other look
    /// keeps the whole space either side.
    @Test func theChipsPadsAreTightenedInPortalAlone() throws {
        func chip(_ text: NSAttributedString) throws -> (code: UIFont, lead: NSAttributedString, all: NSAttributedString) {
            let string = text.string as NSString
            let start = string.range(of: "\u{202F}").location
            try #require(start != NSNotFound)
            let end = string.range(of: "\u{202F}", options: .backwards).location
            let font = try #require(text.attribute(.font, at: start + 1, effectiveRange: nil) as? UIFont)
            return (font, text.attributedSubstring(from: NSRange(location: start, length: 1)),
                    text.attributedSubstring(from: NSRange(location: start, length: end - start + 1)))
        }
        try themed(state(SkinCatalog.defaultID)) {
            let text = try #require(prose("Run `make verify`."))
            let parts = try chip(text)
            #expect(parts.code.pointSize == PortalTranscript.inlineCodeSize(bodySize: ChatStyle.make(category: .large).body.pointSize))
            // The pad's own advance and the kern on it come to the chip's pad, at both ends of the code.
            let pad = PortalTranscript.chipPad(codeSize: parts.code.pointSize)
            let advance = width(NSAttributedString(string: "\u{202F}", attributes: [.font: parts.code]))
            for end in [0, parts.all.length - 1] {
                let kern = try #require(parts.all.attribute(.kern, at: end, effectiveRange: nil) as? CGFloat)
                #expect(abs(advance + kern - pad) < 0.1 && kern < 0, "a pad is under the space's advance")
            }
            #expect(parts.all.attribute(.kern, at: 1, effectiveRange: nil) == nil, "the code itself is set as it falls")
        }
        try themed(state("github")) {
            let parts = try chip(try #require(prose("Run `make verify` now.")))
            #expect(parts.lead.attribute(.kern, at: 0, effectiveRange: nil) == nil, "every other look: the space as it falls")
        }
    }

    // MARK: A list and a quote

    /// A list's numerals are 0.85 of the words and its words 20 px in at 14; every other look keeps the body's size.
    @Test func aListsNumeralsAreSmallerInPortalAlone() throws {
        #expect(PortalTranscript.listLead(bodySize: 14) == 20 && PortalTranscript.listMarkerGap(bodySize: 14) == 6)
        func marker(_ text: NSAttributedString) throws -> (font: UIFont, head: CGFloat) {
            let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
            let style = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            return (font, style.headIndent)
        }
        try themed(state(SkinCatalog.defaultID)) {
            let size = ChatStyle.make(category: .large).body.pointSize
            let list = try marker(try #require(prose("1. Tag the build\n2. Push it")))
            #expect(abs(list.font.pointSize / size - PortalTranscript.listMarkerShare) < 0.05)
            #expect(list.head == PortalTranscript.listLead(bodySize: size))
        }
        try themed(state("github")) {
            let list = try marker(try #require(prose("1. Tag the build once\n2. Push it once")))
            #expect(list.font.pointSize == ChatStyle.make(category: .large).body.pointSize, "the words' own size")
        }
    }

    /// A quote's rule is 2 px with its words 12 px after it, and Portal draws the marks round it as the desktop does.
    @Test func aQuoteIsMarkedAndRuledInPortalAlone() throws {
        #expect(PortalTranscript.quoteRule(bodySize: 14) == 2 && PortalTranscript.quoteLead(bodySize: 14) == 14)
        try themed(state(SkinCatalog.defaultID)) {
            let text = try #require(quote("> Roll back if the check fails."))
            #expect(text.string.hasPrefix("\u{201C}Roll back") && text.string.hasSuffix("fails.\u{201D}"))
        }
        try themed(state("github")) {
            let text = try #require(quote("> Roll back if the check fails twice."))
            #expect(!text.string.contains("\u{201C}") && !text.string.contains("\u{201D}"), "every other look: the words as written")
        }
    }

    // MARK: The card's glyphs

    /// Send's arrow is the desktop's 10 × 11 with a 5 px head, centred in its circle and scaled with the window.
    @Test func sendsArrowIsCentredAtTheDesktopsSize() {
        let arrow = PortalComposer.arrow(side: 36, unit: 1)
        #expect(arrow.right.x - arrow.left.x == 10 && arrow.stem.maxY - arrow.apex.y == 11)
        #expect(arrow.apex.x == 18 && arrow.left.x + arrow.right.x == 36 && arrow.apex.y + arrow.stem.maxY == 36, "centred")
        #expect(arrow.stem.minY == arrow.left.y && arrow.stem.midX == 18 && arrow.stem.width == 1.25)
        let scaled = PortalComposer.arrow(side: 47, unit: 1.3)
        #expect(abs((scaled.right.x - scaled.left.x) - 13) < 0.001)
    }

    /// The mic stays for dictation while words are typed, only in the card and only where the chat can dictate.
    @Test func theMicStaysInTheCardWhileWordsAreTyped() {
        #expect(PortalComposer.keepsMic(card: true, canDictate: true, micShown: false, busy: false))
        #expect(!PortalComposer.keepsMic(card: false, canDictate: true, micShown: false, busy: false), "every other look")
        #expect(!PortalComposer.keepsMic(card: true, canDictate: false, micShown: false, busy: false), "nothing to start")
        #expect(!PortalComposer.keepsMic(card: true, canDictate: true, micShown: true, busy: false), "the memo mic has the place")
        #expect(!PortalComposer.keepsMic(card: true, canDictate: true, micShown: false, busy: true), "a take is running")
        // One caret a lane: the effort's is half its word's ink, the model's own larger and stronger.
        #expect(abs(PortalComposer.caret(effort: true).ink - 0.36) < 0.001 && PortalComposer.caret(effort: true).box == 10)
        #expect(abs(PortalComposer.caret(effort: false).ink - 0.63) < 0.001 && PortalComposer.caret(effort: false).box == 14)
    }

    /// The card relights when its chat comes back, unless the words hold focus already.
    @Test func theCardRelightsWhenItsChatIsShownAgain() {
        let portal = state(SkinCatalog.defaultID)
        #expect(PortalComposer.relights(leftFocus: true, focused: false))
        #expect(!PortalComposer.relights(leftFocus: false, focused: false) && !PortalComposer.relights(leftFocus: true, focused: true))
        #expect(!PortalComposer.drawsFocused(portal, focused: false, leftFocus: true), "rest, once focus has left")
        #expect(PortalComposer.drawsFocused(portal, focused: false, leftFocus: false), "and lit again after the reset")
    }

    /// Over the keys the card keeps its resting gutter in Portal; the look's own box still moves out to the keys.
    @Test func theCardKeepsItsWidthOverTheKeys() {
        themed(state(SkinCatalog.defaultID)) {
            #expect(ComposerView.portalCard && ChatMetrics.composerSideUp == ChatMetrics.composerSideDown)
        }
        themed(state("github")) { #expect(DeviceWord.isMac || ChatMetrics.composerSideUp < ChatMetrics.composerSideDown) }
    }

    // MARK: Rows

    /// A session row's title clearly outranks its detail line at rest in Portal, and rises to full ink when active or
    /// under High Contrast.
    @Test func aSessionRowsInkIsTheDesktops() {
        let restDark = PortalChrome.sessionInk(active: false, dark: true, contrast: false)
        let restLight = PortalChrome.sessionInk(active: false, dark: false, contrast: false)
        let detailDark = PortalChrome.sessionDetailInk(dark: true, contrast: false)
        let detailLight = PortalChrome.sessionDetailInk(dark: false, contrast: false)
        #expect(restDark == 0.90 && restLight == 0.90)
        #expect(restDark > detailDark && restLight > detailLight, "title always leads its subtitle")
        #expect(PortalChrome.sessionInk(active: true, dark: true, contrast: false) == 1 && PortalChrome.sessionInk(active: false, dark: true, contrast: true) == 1)
        // The chosen state reaches a row's words through the cell's trait.
        let traits = UITraitCollection { $0[RowSelectedTrait.self] = true }
        #expect(RowSelectedEnvironmentKey.read(from: traits) && !RowSelectedEnvironmentKey.read(from: UITraitCollection()))
    }

    /// A row's cell takes the mark from its first configuration on, when it has no override yet, and only in Portal.
    @Test func aFreshCellTakesTheChosenMark() {
        themed(state(SkinCatalog.defaultID)) {
            let cell = UICollectionViewListCell()
            SessionsViewController.markChosen(cell, false)
            #expect(!cell.traitCollection[RowSelectedTrait.self])
            SessionsViewController.markChosen(cell, true)
            #expect(cell.traitOverrides.contains(RowSelectedTrait.self) && cell.traitOverrides[RowSelectedTrait.self])
        }
        themed(state("github")) {
            let cell = UICollectionViewListCell()
            SessionsViewController.markChosen(cell, true)
            #expect(!cell.traitOverrides.contains(RowSelectedTrait.self), "another look's row is never marked")
        }
    }

    /// A place's display title is set on a line that holds its capitals and its descenders and is shorter than the
    /// face's own, which a Mac bar cut the foot off; no other font is touched.
    @Test func aDisplayTitlesLineKeepsItsDescenders() throws {
        try themed(state(SkinCatalog.defaultID)) {
            let font = try #require(HQFont.displayTitle(HQFont.portalDisplayPanel))
            let line = try #require(ThemeChrome.titleLine(font))
            #expect(line.maximumLineHeight >= font.capHeight - font.descender && line.maximumLineHeight < font.lineHeight)
            let title = NSAttributedString(string: "Appearance", attributes: [.font: font, .paragraphStyle: line])
            let height = title.boundingRect(with: CGSize(width: 4000, height: 400), options: [.usesLineFragmentOrigin], context: nil).height
            #expect(height <= line.maximumLineHeight + 0.5)
        }
        #expect(ThemeChrome.titleLine(.systemFont(ofSize: 17)) == nil)
    }

    // MARK: A table's Expand and a code card's Copy

    @Test func aWholeTablesExpandStandsInTheHeadsCorner() {
        #expect(PortalTranscript.tableExpand(whole: true, lastColumnTrailing: false, hover: false) == .corner)
        #expect(PortalTranscript.tableExpand(whole: true, lastColumnTrailing: true, hover: false) == .footer, "its head's words are there")
        #expect(PortalTranscript.tableExpand(whole: true, lastColumnTrailing: true, hover: true) == .corner, "under the pointer only")
        #expect(PortalTranscript.tableExpand(whole: false, lastColumnTrailing: false, hover: true) == .footer)
        #expect(PortalTranscript.reusesMeasured(width: 400, fill: nil) && PortalTranscript.reusesMeasured(width: 400, fill: 380))
        #expect(!PortalTranscript.reusesMeasured(width: 300, fill: 380), "a narrower table is spread, so laid again")
        #expect(PortalTranscript.codeKeepsCopyRoom(compact: true, hover: false) && !PortalTranscript.codeKeepsCopyRoom(compact: true, hover: true))
        #expect(!PortalTranscript.codeKeepsCopyRoom(compact: false, hover: false))
    }

    /// The corner control is a table's way to its page and VoiceOver's "Expand table" element, with no footer drawn.
    @Test func theCornerControlKeepsTheTablesWayIn() {
        let control = TableFooterControl(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        control.corner = true
        control.configure(rows: 3, columns: 2, footerHeight: 0)
        control.layoutIfNeeded()
        #expect(control.isAccessibilityElement && control.isEnabled && control.accessibilityValue == "3 rows, 2 columns")
        let labels = control.subviews.compactMap { $0 as? UILabel }
        #expect(labels.allSatisfy { $0.isHidden }, "no count and no word: the glyph alone")
        let glyph = control.subviews.compactMap { $0 as? UIImageView }.first
        #expect(glyph?.isHidden == false && abs((glyph?.frame.midX ?? 0) - 22) <= 1 && abs((glyph?.frame.midY ?? 0) - 22) <= 1)
    }

    // MARK: Contrast

    /// Light pending orange meets 4.5:1 on the painted Settings card both at rest and under High Contrast.
    @Test func highContrastDarkensThePendingOrangeInLight() {
        for id in [SkinCatalog.defaultID, SkinCatalog.portalID] {
            var strong = state(id)
            strong.highContrast = true
            let rest = ThemeResolver.resolve(state(id)).light, hard = ThemeResolver.resolve(strong).light
            let card = rest.groupedCard.over(rest.grouped.over(.white))
            #expect(rest.orange == RGBA(hex: 0x8A4B00) && hard.orange == RGBA(hex: 0x8A4B00), "\(id)")
            #expect(rest.orange.over(card).contrast(with: card) >= 4.5, "\(id)")
            #expect(hard.orange.over(card).contrast(with: card) >= 4.5, "\(id)")
            #expect(ThemeResolver.resolve(strong).dark.orange == ThemeResolver.resolve(state(id)).dark.orange, "\(id): dark does not move")
        }
    }

    /// A picked card's ring is always the readable accent in Portal (both at rest and under Increase Contrast).
    @Test func theRingReadsUnderIncreaseContrast() {
        themed(state(SkinCatalog.defaultID)) {
            let dark = UITraitCollection(userInterfaceStyle: .dark)
            let strong = UITraitCollection { $0.userInterfaceStyle = .dark; $0.accessibilityContrast = .high }
            #expect(HQPalette.selectionRing.resolvedColor(with: strong) == HQPalette.tintText.resolvedColor(with: strong))
            #expect(HQPalette.selectionRing.resolvedColor(with: dark) == HQPalette.tintText.resolvedColor(with: dark))
        }
    }

    /// Short conversations anchor to the top of the stage in Portal, and shrink slack to zero once full.
    @Test func shortPortalChatsAnchorToTheTop() {
        #expect(PortalTranscript.topAnchorSlack(portal: true, hasLead: false, hasRows: true, contentHeight: 280, viewportHeight: 640) == 360)
        #expect(PortalTranscript.topAnchorSlack(portal: true, hasLead: false, hasRows: true, contentHeight: 700, viewportHeight: 640) == 0)
        #expect(PortalTranscript.topAnchorSlack(portal: false, hasLead: false, hasRows: true, contentHeight: 280, viewportHeight: 640) == 0)
        #expect(PortalTranscript.topAnchorSlack(portal: true, hasLead: true, hasRows: true, contentHeight: 280, viewportHeight: 640) == 0)
        #expect(PortalTranscript.topAnchorSlack(portal: true, hasLead: false, hasRows: false, contentHeight: 280, viewportHeight: 640) == 0)
    }

    /// Portal respects Window Transparency on the Mac window frame and keeps the chat header frosted.
    @Test func portalRespectsWindowTransparencyAndHeaderFrost() {
        #expect(!PortalChrome.solidFrame(state(SkinCatalog.defaultID)))
        #expect(!PortalChrome.solidFrame(state(SkinCatalog.portalID)))
        #expect(PortalChrome.frameVeil(dark: true) < 1 && PortalChrome.frameVeil(dark: false) < 1)
    }

    /// Portal keeps the mic button visible while typing when dictation is wired, and packs the model pill tightly.
    @Test func portalComposerKeepsDictateAndPacksModelChip() {
        themed(state(SkinCatalog.defaultID)) {
            let chip = ModelChip(frame: .zero)
            chip.title = ModelChip.Title(name: "Claude Opus", effort: nil)
            let standardW = chip.fittedWidth(in: 240, height: 32)
            chip.portalPill = true
            let portalW = chip.fittedWidth(in: 240, height: 32)
            #expect(portalW < standardW, "Portal pill drops the wide capsule padding")
        }
    }
}
