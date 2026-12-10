// [portal] What Portal takes from the running desktop app beyond its surfaces (comparison of 2026-12-10): the brand
// fill for filled controls in both modes, the display and mono faces, the grain, and a theme picker that shows the
// look once. Every other Hermes Look skin, the OpenClaw side and the Native Look keep what they had.

import CoreText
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
    + SkinCatalog.openClaw.map { ("\($0.id) in the OpenClaw Look", state($0.id, side: .openClaw)) }

/// The message box's placeholder under `view`: the one label that holds its hint.
@MainActor private func find(placeholderIn view: UIView) -> UILabel? {
    if let label = view as? UILabel, label.text?.hasPrefix("Message") == true { return label }
    return view.subviews.lazy.compactMap { find(placeholderIn: $0) }.first
}

@MainActor @Suite struct PortalMatchTests {
    // MARK: The accent as a fill

    /// Outside Portal a fill is the tint, its ink the ink on the tint, and a picked card's ring the readable accent.
    @Test func everyOtherStateFillsWithItsTint() {
        for (name, state) in otherStates {
            let set = ThemeResolver.resolve(state)
            for t in [set.light, set.dark] {
                #expect(t.brandFill == nil && t.onBrandFill == nil, "\(name)")
                #expect(t.tintFill == t.tint && t.onTintFill == t.onTint && t.selectionRing == t.tintText, "\(name)")
            }
        }
    }

    /// Portal dark: fills are the desktop's brand fill under its white, words stay in the lightened brand ink, and
    /// High Contrast moves neither; it does give a picked card's ring the readable accent (3:1 on the card).
    /// The palette's dynamic colours resolve to the same.
    @Test func portalDarkFillsAreTheBrandFillAndWordsTheBrandInk() {
        let blue = RGBA(hex: 0x0000F2), ink = RGBA(hex: 0x8585FF)
        for id in portalIDs {
            for strong in [false, true] {
                var picked = state(id)
                picked.highContrast = strong
                let dark = ThemeResolver.resolve(picked).dark
                #expect(dark.tintFill == blue && dark.onTintFill == RGBA(hex: 0xF2F2F2), "\(id)")
                #expect(dark.selectionRing == (strong ? ink : blue), "\(id): the ring, High Contrast \(strong)")
                if strong { #expect(dark.selectionRing.contrast(with: dark.groupedCard.over(dark.grouped)) >= 3, "\(id): the ring reads") }
                #expect(dark.tint == ink && dark.tintText == ink && dark.statusWorking == ink, "\(id): words")
            }
            themed(state(id)) {
                let traits = UITraitCollection(userInterfaceStyle: .dark)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                HQPalette.tintFill.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
                #expect(r < 0.002 && g < 0.002 && abs(b - 242.0 / 255) < 0.002 && a == 1, "\(id): the palette's fill")
                ChatPalette.onTintFill.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
                #expect(abs(r - 242.0 / 255) < 0.002 && abs(g - 242.0 / 255) < 0.002 && abs(b - 242.0 / 255) < 0.002, "\(id): its ink")
                #expect(HQSegmentStyle.brandThumb, "\(id): the chosen segment is the brand fill")
            }
        }
        for (name, state) in otherStates {
            themed(state) { #expect(!HQSegmentStyle.brandThumb, "\(name)") }
        }
    }

    // MARK: Oswald and JetBrains Mono

    /// A display title is Oswald at the desktop's 400, sized by the look's own factor, in Portal alone.
    @Test func displayTitlesAreOswaldInPortalAlone() throws {
        for id in portalIDs {
            try themed(state(id)) {
                let small = try #require(HQFont.displayTitle(HQFont.portalDisplaySmall), "\(id)")
                let large = try #require(HQFont.displayTitle(HQFont.portalDisplayPanel), "\(id)")
                #expect(small.familyName == "Oswald" && large.familyName == "Oswald", "\(id)")
                #expect(large.pointSize > small.pointSize && abs(large.pointSize / small.pointSize - 1.6) < 0.1, "\(id): the measured 32 over 20")
                #expect(MacType.pageTitle.familyName == "Oswald" && ThemeChrome.barTitleFont.familyName == "Oswald", "\(id): a bar's title")
                #expect(MacType.titleWords.familyName != "Oswald", "\(id): Done is a word, not a title")
                // The weight axis is on the desktop's 400, the file's default: CoreText reports a default axis as
                // absent, and names the instance Oswald-Regular (Light is _Light, Medium _Medium).
                let axis = (CTFontCopyVariation(large as CTFont) as? [NSNumber: NSNumber])?[NSNumber(value: 0x7767_6874)]
                #expect(axis == nil || axis?.doubleValue == 400, "\(id): wght 400")
                #expect(CTFontCopyPostScriptName(large as CTFont) as String == "Oswald-Regular", "\(id)")
                // A bar's title is the panel heading and never past the page title, whatever the text size. On the
                // iPhone and iPad it is that heading as the desktop's 400 px window draws it, 24, and never past 32.
                let bar = try #require(HQFont.barDisplayTitle(), "\(id)")
                let heading = PortalTranscript.onMac ? HQFont.portalDisplayPanel : HQFont.portalDisplayNarrow
                let most = PortalTranscript.onMac ? HQFont.portalDisplayPage : HQFont.portalDisplayPanel
                let own = try #require(HQFont.displayTitle(heading), "\(id)")
                #expect(bar.pointSize == own.pointSize && MacType.pageTitle.pointSize == bar.pointSize, "\(id): a bar's title is the panel heading")
                #expect(PortalTranscript.onMac || bar.pointSize < large.pointSize, "\(id): a phone's bar is under the wide window's 32")
                let huge = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
                let capped = try #require(HQFont.barDisplayTitle(compatibleWith: huge), "\(id)")
                #expect(capped.pointSize * PortalTranscript.screen <= most + 0.5, "\(id): never past its cap")
                #expect(ThemeChrome.titleAttributes(small)[.kern] as? CGFloat == -1 / PortalTranscript.screen, "\(id): -1 px on the screen")
            }
        }
        for (name, state) in otherStates {
            themed(state) {
                #expect(HQFont.displayTitle(HQFont.portalDisplaySmall) == nil && HQFont.displayTitle(HQFont.portalDisplayPanel) == nil, "\(name)")
                #expect(MacType.pageTitle.familyName != "Oswald" && ThemeChrome.barTitleFont.familyName != "Oswald", "\(name)")
                #expect(ThemeChrome.titleAttributes(MacType.pageTitle)[.kern] == nil, "\(name): no tracking of the look's own")
            }
        }
    }

    /// Code, keys and ids are JetBrains Mono in Portal (regular, and bold from semibold up) and the system monospace
    /// everywhere else, at the size they always had.
    @Test func monoIsJetBrainsMonoInPortalAlone() {
        for id in portalIDs {
            themed(state(id)) {
                #expect(HQFont.monoBase(ofSize: 13, weight: .regular).fontName == "JetBrainsMono-Regular", "\(id)")
                #expect(HQFont.monoBase(ofSize: 13, weight: .medium).fontName == "JetBrainsMono-Regular", "\(id)")
                #expect(HQFont.monoBase(ofSize: 13, weight: .semibold).fontName == "JetBrainsMono-Bold", "\(id)")
                #expect(HQFont.monoBase(ofSize: 13, weight: .bold).fontName == "JetBrainsMono-Bold", "\(id)")
                #expect(HQFont.mono(ofSize: 13).familyName == "JetBrains Mono" && HQFont.monoFace(ofSize: 13).familyName == "JetBrains Mono", "\(id)")
                #expect(HQFont.mono(13, like: .body).familyName == "JetBrains Mono", "\(id): the scaled mono")
                #expect(HQFont.monoFace(ofSize: 13).pointSize == MacTypeSteps.whole(13), "\(id): the size it was given")
            }
        }
        for (name, state) in otherStates {
            themed(state) {
                let system = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)   // a11y-font-ok: what the factory must return
                #expect(HQFont.monoBase(ofSize: 13, weight: .regular) == system, "\(name)")
                #expect(HQFont.monoFace(ofSize: 13).familyName != "JetBrains Mono" && HQFont.mono(ofSize: 13).familyName != "JetBrains Mono", "\(name)")
            }
        }
    }

    // MARK: Grain

    /// The desktop's tiles: a panel's in both modes, the stage's in light only, and none outside Portal.
    @Test func grainIsTheDesktopsTilesInPortalAlone() {
        #expect(PortalGrain.tile == 128)
        #expect(PortalGrain.asset(.panel, dark: true) == "portal-noise-dark" && PortalGrain.asset(.panel, dark: false) == "portal-noise-light")
        #expect(PortalGrain.asset(.stage, dark: false) == "portal-noise-light-stage" && PortalGrain.asset(.stage, dark: true) == nil)
        for id in portalIDs {
            #expect(PortalGrain.asset(.panel, dark: true, state: state(id)) == "portal-noise-dark", "\(id)")
            #expect(PortalGrain.asset(.stage, dark: false, state: state(id)) == "portal-noise-light-stage", "\(id)")
        }
        for (name, state) in otherStates {
            for dark in [false, true] {
                #expect(PortalGrain.asset(.panel, dark: dark, state: state) == nil && PortalGrain.asset(.stage, dark: dark, state: state) == nil, "\(name)")
            }
        }
    }

    /// Each tile is in the bundle at the desktop's 256 px, drawn two pixels a point; the view shows only in Portal.
    @Test func grainTilesAreBundledAndTheViewHidesOutsidePortal() throws {
        for name in ["portal-noise-dark", "portal-noise-light", "portal-noise-light-stage"] {
            let url = try #require(Bundle(for: AppDelegate.self).url(forResource: name, withExtension: "png"), "\(name)")
            let image = try #require(UIImage(data: try Data(contentsOf: url), scale: 2), "\(name)")
            #expect(image.size == CGSize(width: PortalGrain.tile, height: PortalGrain.tile), "\(name)")
            #expect(PortalGrain.pattern(name) != nil, "\(name)")
        }
        themed(state("nous")) { #expect(!PortalGrainView(.panel).isHidden) }
        themed(state("github")) { #expect(PortalGrainView(.panel).isHidden && PortalGrainView(.stage).isHidden) }
        themed(state("nous", look: false)) { #expect(PortalGrainView(.panel).isHidden) }
    }

    // MARK: The theme picker

    /// In the Hermes Look on the Hermes side Nous and Hermes Portal draw the same, so the picker shows one card: Nous,
    /// or both while Hermes Portal is the one picked. Everywhere else the side's whole list.
    @Test func thePickerShowsTheDesktopLookOnce() {
        let all = SkinCatalog.all.map(\.id)
        #expect(SkinCatalog.offered(in: state("nous")).map(\.id) == all.filter { $0 != "portal" })
        #expect(SkinCatalog.offered(in: state("github")).map(\.id) == all.filter { $0 != "portal" })
        #expect(SkinCatalog.offered(in: state("portal")).map(\.id) == all, "the picked card never vanishes")
        for id in ["nous", "portal", "github"] {
            #expect(SkinCatalog.offered(in: state(id, look: false)).map(\.id) == all, "\(id): two different themes in the Native Look")
        }
        let claw = state(SkinCatalog.openClawDefaultID, side: .openClaw)
        #expect(SkinCatalog.offered(in: claw).map(\.id) == SkinCatalog.openClaw.map(\.id))
        // No two cards on a page say the same thing.
        for picked in [state("nous"), state("portal"), state("nous", look: false), state("portal", look: false)] {
            let lines = SkinCatalog.offered(in: picked).map { $0.description(in: picked) }
            #expect(Set(lines).count == lines.count, "\(picked.skinID) look \(picked.desktopLook)")
        }
    }

    /// Appearance › Look says which pair is the desktop app's look, for the two themes that draw it.
    @Test func theLookRowNamesTheDesktopAppsLook() {
        #expect(state("nous").portalLookNote == "The Hermes Look with the Nous theme is the Hermes desktop app’s look.")
        #expect(state("portal").portalLookNote == "The Hermes Look with the Hermes Portal theme is the Hermes desktop app’s look.")
        #expect(state("nous", look: false).portalLookNote == nil && state("portal", look: false).portalLookNote == nil, "the Native Look's page is main's")
        #expect(state("github").portalLookNote == nil && state("github", look: false).portalLookNote == nil)
        #expect(state("nous", side: .openClaw).portalLookNote == nil && state(SkinCatalog.openClawDefaultID, side: .openClaw).portalLookNote == nil)
    }

    // MARK: The message box (desktop-02a/02c pictures, desktop-measurements.txt)

    /// The desktop's card is drawn by Portal's box composer alone; the round button only while its own corners are.
    @Test func theCardIsPortalsBoxComposerOnly() {
        for id in portalIDs {
            #expect(PortalComposer.drawsCard(state(id)) && PortalComposer.roundPrimary(state(id)), "\(id)")
            // The landing state is the focused card; it answers focus once focus has left it.
            #expect(PortalComposer.drawsFocused(state(id), focused: false, leftFocus: false), "\(id)")
            #expect(!PortalComposer.drawsFocused(state(id), focused: false, leftFocus: true), "\(id)")
            #expect(PortalComposer.drawsFocused(state(id), focused: true, leftFocus: true), "\(id)")
            var moved = state(id)
            moved.desktopRadius = 8
            #expect(PortalComposer.drawsCard(moved) && !PortalComposer.roundPrimary(moved), "\(id): Corners wins over the round button")
            var glass = state(id)
            glass.desktopComposer = .glass
            #expect(PortalComposer.drawsCard(glass) == ThemeState.textBoxIsFixed, "\(id): the glass bar is not the card")
        }
        for (name, state) in otherStates {
            #expect(!PortalComposer.drawsCard(state) && !PortalComposer.roundPrimary(state), "\(name)")
            #expect(!PortalComposer.drawsFocused(state, focused: false, leftFocus: false), "\(name): focus alone")
        }
    }

    /// The card's column in a stage (tokens/space.css:124-129): 960 inside a 16 pt gutter, 640 on the empty chat.
    @Test func theCardKeepsTheDesktopsColumns() {
        #expect(PortalComposer.cardWidth(pane: 732, landing: false) == 700, "the measured stage")
        #expect(PortalComposer.cardWidth(pane: 1210, landing: false) == 960 && PortalComposer.cardWidth(pane: 1210, landing: true) == 640)
        #expect(PortalComposer.cardWidth(pane: 402, landing: false) == 370 && PortalComposer.cardWidth(pane: 402, landing: true) == 370)
        #expect(PortalComposer.cardWidth(pane: 20, landing: false) == 0)
    }

    /// The row is the 54 pt card less the 6 pt the box reaches past it; every other state keeps its own row and corner.
    @Test func theRowIsTheCardsHeightInPortalAlone() {
        for id in portalIDs {
            themed(state(id)) {
                #expect(abs(ChatMetrics.control + dp(6) - ChatMetrics.portalPoints(54)) < 0.01, "\(id)")
                #expect(ChatMetrics.composerRadius == ChatMetrics.portalPoints(12), "\(id)")
            }
            var moved = state(id)
            moved.desktopRadius = 8
            themed(moved) { #expect(ChatMetrics.composerRadius == dp(8), "\(id): Corners moved") }
        }
        for (name, other) in otherStates {
            themed(other) {
                let own: CGFloat = DeviceWord.isMac ? MacIdiom.pt(other.boxComposer ? 51 : 54) : other.boxComposer ? 40 : 44
                #expect(ChatMetrics.control == own, "\(name)")
                #expect(ChatMetrics.composerRadius == dp(CGFloat(other.appliedComposerCorners)), "\(name)")
            }
        }
    }

    /// The box laid out: 54 pt tall, as wide as the desktop's card in the pane, its words 48 pt in and the placeholder
    /// 4 pt past them (clear of the caret), the 36 pt circle 8 pt from its end, and the text in the desktop's 15 pt.
    @Test func theBoxIsLaidOutAsTheDesktopsCard() throws {
        guard !DeviceWord.isMac else { return }   // the phone's numbers; the Mac's column is the chat screen's
        try themed(state(SkinCatalog.defaultID)) {
            let composer = ComposerView(frame: CGRect(x: 0, y: 0, width: 402, height: 120))
            composer.leadingAccessories = [ComposerPlusButton()]
            composer.layoutIfNeeded()
            let height = composer.intrinsicContentSize.height
            #expect(abs(height - ChatMetrics.control) < 0.6)
            composer.frame = CGRect(x: 0, y: 0, width: 402, height: height)
            composer.layoutIfNeeded()
            let box = try #require(composer.macBoxFrame)
            #expect(abs(box.height - 54) < 0.6 && abs(box.width - PortalComposer.cardWidth(pane: 402, landing: false)) < 0.6)
            #expect(abs(box.maxX - composer.primaryView.frame.midX - 18 - 8) < 0.6, "the circle's edge 8 pt in")
            #expect(composer.primaryView.frame.width >= 44, "the touch keeps 44 pt")
            let words = composer.textView.convert(composer.textView.bounds, to: composer)
            #expect(abs(words.minX - box.minX - 48) < 0.6, "the editor: measured 605 against the card's 557")
            let hint = try #require(composer.subviews.lazy.compactMap { find(placeholderIn: $0) }.first)
            #expect(abs(hint.convert(hint.bounds, to: composer).minX - box.minX - 52) < 0.6, "the placeholder: measured 609")
            #expect(abs((composer.textView.font?.pointSize ?? 0) - 15 * HQFont.factor(composer.traitCollection)) < 0.6)
            #expect(composer.textView.font?.familyName == Skin.portalSansFamily)
        }
    }

    /// The model's pill: 14 pt semibold, the effort beside the name only where the card has the room.
    @Test func theModelPillShowsItsEffortInPortal() {
        themed(state(SkinCatalog.defaultID)) {
            let chip = ModelChip(frame: CGRect(x: 0, y: 0, width: 320, height: 32))
            chip.plain = true
            chip.title = ModelChip.Title(name: "Mock Model", effort: "Medium")
            chip.layoutIfNeeded()
            #expect(chip.debugLabel.attributedText?.string == "Mock Model", "every other look: the name alone")
            chip.portalPill = true
            chip.showsEffort = true
            chip.layoutIfNeeded()
            // The lane's one caret stands after its last word: a no-break space and the chevron's attachment.
            let caret = "\u{00A0}\u{FFFC}"
            #expect(chip.debugLabel.attributedText?.string == "Mock Model Medium" + caret)
            let font = chip.debugLabel.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
            #expect(abs((font?.pointSize ?? 0) - 14 * HQFont.scale) < 0.6)
            #expect(chip.accessibilityValue == "Mock Model, Medium")
            chip.showsEffort = false
            chip.layoutIfNeeded()
            #expect(chip.debugLabel.attributedText?.string == "Mock Model" + caret, "a card under 520 pt: the model's own caret")
            let mark = chip.debugLabel.attributedText?.attribute(.attachment, at: ("Mock Model" + caret).utf16.count - 1, effectiveRange: nil) as? NSTextAttachment
            #expect((mark?.image?.size.width ?? 0) > 0, "the caret is drawn")
            // Too narrow for both: the effort goes first, the name stays whole.
            chip.showsEffort = true
            chip.frame.size.width = chip.fullSizeWidth() + 4
            chip.layoutIfNeeded()
            #expect(chip.debugLabel.attributedText?.string == "Mock Model" + caret)
        }
    }

    // MARK: The start page (desktop-06b pictures)

    /// first-time-copy.ts:233, with the bot's name where the desktop says "your agent".
    @Test func theGreetingLineNamesTheBot() {
        #expect(PortalComposer.greetingLine(bot: " Otto ") == "What would you like Otto to work on?")
        #expect(PortalComposer.greetingLine(bot: "  ") == "What would you like your bot to work on?")
    }

    /// Portal's start page: the greeting and its line, left-aligned on the card's column and 16 pt over the card, no
    /// face; the line opens the bots' menu. Every other look keeps the face and the name in the middle.
    @Test func theStartPageIsTheDesktopsGreetingInPortalAlone() throws {
        func find(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.lazy.compactMap { find(id, in: $0) }.first
        }
        func page() -> ChatPlaceholderView {
            let view = ChatPlaceholderView(frame: CGRect(x: 0, y: 0, width: 900, height: 400))
            view.botMenu = { UIMenu(children: [UIAction(title: "Otto") { _ in }, UIAction(title: "Ivy") { _ in }]) }
            view.mode = .empty(name: "Otto", head: nil, profile: "otto", intro: .init(about: "Keeps the details in order.", start: true))
            view.layoutIfNeeded()
            return view
        }
        try themed(state(SkinCatalog.defaultID)) {
            let view = page()
            let stack = try #require(view.subviews.compactMap { $0 as? UIStackView }.first)
            let shown = stack.arrangedSubviews.filter { !$0.isHidden }
            #expect(stack.alignment == .leading && shown.count == 2 && shown.allSatisfy { $0 is UILabel }, "the headline and its line, no face")
            let title = try #require(find("chat.intro.title", in: view) as? UILabel)
            #expect(title.text == "Welcome back.")
            #expect((shown.last as? UILabel)?.text?.hasPrefix("What would you like Otto to work on?") == true)
            let screen = ChatMetrics.portalScreen
            let column = PortalComposer.cardWidth(pane: 900 * screen, landing: true) / screen
            #expect(abs(stack.frame.minX - (900 - column) / 2) < 1 && abs(stack.frame.width - column) < 1, "the card's column")
            #expect(abs(view.bounds.height - stack.frame.maxY - ChatMetrics.portalPoints(16) - dp(3)) < 1.5, "16 pt over the card")
            let button = try #require(find("chat.start.bot", in: view))
            #expect(!button.isHidden && button.accessibilityLabel == "Otto")
            #expect(view.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY), with: nil) === button, "the bots' menu stays reachable")
            #expect(button.frame.contains(stack.convert(try #require(shown.last).frame, to: view)))
        }
        try themed(state("github")) {
            let view = page()
            let stack = try #require(view.subviews.compactMap { $0 as? UIStackView }.first)
            #expect(stack.alignment == .center)
            let title = try #require(find("chat.intro.title", in: view) as? UILabel)
            #expect(title.text?.hasPrefix("Otto") == true && title.textAlignment == .center)
            #expect(abs(view.bounds.height - stack.frame.maxY - dp(ChatPlaceholderView.startGap)) < 1.5)
        }
    }
}
