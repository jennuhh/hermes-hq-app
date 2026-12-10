// [portal] The redesigned desktop app's corners and composer edge are Portal's alone: every other Hermes Look skin, the
// OpenClaw Look and the Native Look keep the corners they had, and a person's own Corners always win.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

private func defaults() -> UserDefaults {
    let name = "hqn.theme.tests.portal-shape.\(UUID().uuidString)"
    let suite = UserDefaults(suiteName: name)!
    suite.removePersistentDomain(forName: name)
    return suite
}

/// The look's proportional scale as it has always been (phone-ui-desktop.css:59-66 at 4 pt), written out again here so
/// a change to `HQShape.desktopRadius` cannot move both sides of a comparison.
private func scale(_ role: HQShape.Role, _ base: CGFloat) -> CGFloat {
    switch role {
    case .inline: (base * 0.5).rounded()
    case .control, .tile: (base * 0.75).rounded()
    case .sheet: base == 0 ? 0 : (base <= 4 ? base * 2 : min(28, base + 4))
    case .card, .bubble, .field, .capsule, .pill, .tag, .group, .surface, .toolCard: base
    }
}

private func portal(_ skin: String = SkinCatalog.defaultID) -> ThemeState { ThemeState(skinID: skin, desktopLook: true) }

/// Every state that is not Portal: each other Hermes skin in the look, Portal's two skins in the Native Look, and the
/// OpenClaw side with its look on.
private let otherStates: [(name: String, state: ThemeState)] = {
    let portalIDs = [SkinCatalog.defaultID, SkinCatalog.portalID]
    let skins = SkinCatalog.all.filter { !portalIDs.contains($0.id) }.map { ("\($0.id) in the look", ThemeState(skinID: $0.id, desktopLook: true)) }
    let native = portalIDs.map { ("\($0) in the Native Look", ThemeState(skinID: $0)) }
    let openClaw = portalIDs.map { ("\($0) on the OpenClaw side", ThemeState(skinID: $0, desktopLook: true, side: .openClaw)) }
        + [("OpenClaw's own skin in its look", ThemeState(skinID: SkinCatalog.openClawDefaultID, desktopLook: true, side: .openClaw))]
    return skins + native + openClaw
}()

@MainActor @Suite struct PortalShapeTests {
    @Test func theLooksDefaultCornersAreFourPoints() {
        #expect(ThemeState.defaultDesktopRadius == 4 && ThemeState.defaultDesktopCorners == 4)
        #expect(ThemeState.desktopRadiusRange == 0...20)
    }

    @Test func everyStateThatIsNotPortalKeepsTheLooksScaleAtEveryRadius() {
        for (name, plain) in otherStates {
            for radius in [0, 4, 10, 20] {
                var state = plain
                state.desktopRadius = radius
                let tag = "\(name) at \(radius)"
                #expect(!state.isPortalDesktop && !state.portalOwnShape && !state.portalOwnCorners, "\(tag)")
                #expect(state.desktopCornersStandard == radius && state.appliedDesktopCorners == radius, "\(tag)")
                #expect(state.appliedBubbleCorners == (state.desktopLook ? radius : ThemeState.defaultBubbleCorners), "\(tag)")
                #expect(state.appliedComposerCorners == state.appliedBubbleCorners, "\(tag): the text box rounds as the messages do")
                ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
                    for role in HQShape.Role.allCases {
                        #expect(HQShape.desktopRadius(role) == dp(scale(role, CGFloat(radius))), "\(tag) \(role)")
                    }
                    #expect(ChatMetrics.composerRadius == ChatMetrics.bubbleRadius, "\(tag)")
                    #expect(ChatMetrics.talkBarRadius == HQShape.desktopRadius(.field), "\(tag)")
                    // The roles Portal tells apart are one step here: a grouped page's card is a row's card, the
                    // model pill and a badge are the pill, and a form field has the 1 pt it always had.
                    #expect(DesktopRows.groupRadius == DesktopRows.radius, "\(tag)")
                    #expect(HQShape.desktopRadius(.pill) == HQShape.desktopRadius(.capsule) && HQShape.desktopRadius(.tag) == HQShape.desktopRadius(.capsule), "\(tag)")
                    if state.desktopLook { #expect(MacField.radius == (radius == 0 ? 0 : min(14, dp(CGFloat(radius)) + 1)), "\(tag)") }
                }
            }
        }
    }

    @Test func aChatBubblesPickOutsidePortalIsDrawnOnMessagesAndTheTextBoxAlike() {
        var state = ThemeState(skinID: "github", desktopLook: true)
        state.desktopCorners = 14
        state.desktopCornersOverridden = true
        #expect(state.appliedBubbleCorners == 14 && state.appliedComposerCorners == 14)
    }

    @Test func portalDrawsTheDesktopAppsOwnCornersWhileCornersIsLeftAlone() {
        for id in [SkinCatalog.defaultID, SkinCatalog.portalID] {
            let state = portal(id)
            #expect(state.isPortalDesktop && state.portalOwnShape && state.portalOwnCorners, "\(id)")
            #expect(state.appliedBubbleCorners == 6 && state.appliedComposerCorners == 12 && state.desktopCornersStandard == 6, "\(id)")
            #expect(state.appliedDesktopRadius == 4, "\(id): the stored radius does not move")
            ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
                // app/redesign/tokens/shape.css: chip 2 (:6), control 3 (:8), card 4 (:10), surface 6 (:17), floating 8
                // (:19), tile 12 (:13), settings card 15 (:29-30). A field is an input, a control (:7-8); a tag is a
                // badge, a chip (portal-controls.css:638-640); the model pill is floating (portal-composer.css:1127-1131).
                let own: [(HQShape.Role, CGFloat)] = [(.inline, 2), (.tag, 2), (.control, 3), (.field, 3), (.capsule, 3), (.card, 4),
                                                      (.bubble, 6), (.surface, 6), (.sheet, 8), (.pill, 8), (.tile, 12),
                                                      (.toolCard, 12), (.group, 15)]
                #expect(own.count == HQShape.Role.allCases.count, "every role has a Portal corner")
                for (role, points) in own { #expect(HQShape.desktopRadius(role) == dp(points), "\(id) \(role)") }
                #expect(ChatMetrics.bubbleRadius == dp(6) && ChatMetrics.composerRadius == dp(12) && ChatMetrics.talkBarRadius == dp(12), "\(id)")
                #expect(ChatMetrics.codeRadius == dp(6) && ChatMetrics.insetCardRadius == dp(6), "\(id): chat surfaces")
                #expect(HQShape.radius(18, .toolCard) == dp(12) && HQShape.radius(8, .tile) == 8, "\(id): never rounder than the standard")
                #expect(DesktopRows.radius == dp(4), "\(id): a row's box and its press are the desktop's card step")
                #expect(DesktopRows.groupRadius == dp(15), "\(id): a grouped page's card is the desktop's settings card")
                #expect(MacField.radius == dp(3), "\(id): a form field is the desktop's input, with nothing added")
                #expect(ChatMetrics.fieldRadius == dp(3), "\(id): the input inside the text box; the box itself is the 12 above")
                #expect(HQShape.radius(14, .pill) == dp(8) && HQShape.radius(11, .tag) == dp(2), "\(id): the model pill and a badge")
            }
        }
    }

    @Test func movingCornersPutsPortalBackOnTheLooksScale() {
        for radius in [0, 3, 5, 8, 20] {
            var state = portal()
            state.desktopRadius = radius
            #expect(state.isPortalDesktop && state.radiusChosen && !state.portalOwnShape && !state.portalOwnCorners, "\(radius)")
            #expect(state.appliedBubbleCorners == radius && state.appliedComposerCorners == radius, "\(radius)")
            #expect(state.layoutSignature != portal().layoutSignature, "\(radius): laid out again")
            ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
                for role in HQShape.Role.allCases {
                    #expect(HQShape.desktopRadius(role) == dp(scale(role, CGFloat(radius))), "\(radius) \(role)")
                }
                #expect(ChatMetrics.composerRadius == ChatMetrics.bubbleRadius && ChatMetrics.talkBarRadius == HQShape.desktopRadius(.field))
                #expect(DesktopRows.groupRadius == DesktopRows.radius && MacField.radius == (radius == 0 ? 0 : min(14, dp(CGFloat(radius)) + 1)), "\(radius)")
            }
        }
    }

    @Test func aChatBubblesPickInPortalRoundsMessagesAndTheTextBoxAndLeavesTheRest() {
        var state = portal()
        state.desktopCorners = 10
        state.desktopCornersOverridden = true
        #expect(state.portalOwnShape && !state.portalOwnCorners)
        #expect(state.appliedBubbleCorners == 10 && state.appliedComposerCorners == 10)
        #expect(state.layoutSignature != portal().layoutSignature)
        ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
            #expect(ChatMetrics.bubbleRadius == dp(10) && ChatMetrics.composerRadius == dp(10) && ChatMetrics.talkBarRadius == dp(10))
            #expect(HQShape.desktopRadius(.tile) == dp(12) && HQShape.desktopRadius(.card) == dp(4), "other surfaces keep the desktop's")
        }
    }

    @Test func aPortalBubblePickOfFourIsStoredAndPickingTheDesktopsSixClearsIt() {
        let suite = defaults()
        let store = ThemeStore(defaults: suite)
        var resting = store.load()
        resting.desktopLook = true
        #expect(resting.portalOwnShape && resting.desktopCornersStandard == 6)

        store.setBubbleCorners(4, desktop: true, desktopStandard: resting.desktopCornersStandard)
        #expect(suite.integer(forKey: ThemeStore.Key.desktopCorners) == 4, "4 is a pick in Portal, not \"follow\"")
        var picked = store.load()
        picked.desktopLook = true
        #expect(picked.cornersChosen && picked.appliedBubbleCorners == 4 && picked.appliedComposerCorners == 4)

        store.setBubbleCorners(6, desktop: true, desktopStandard: picked.desktopCornersStandard)
        #expect(suite.object(forKey: ThemeStore.Key.desktopCorners) == nil, "the desktop's own corner is stored as nothing")
        var cleared = store.load()
        cleared.desktopLook = true
        #expect(cleared.appliedBubbleCorners == 6 && cleared.appliedComposerCorners == 12)

        // With no standard given the store compares against the stored radius, as it always has.
        store.setBubbleCorners(6, desktop: true)
        #expect(suite.integer(forKey: ThemeStore.Key.desktopCorners) == 6)
        store.setBubbleCorners(4, desktop: true)
        #expect(suite.object(forKey: ThemeStore.Key.desktopCorners) == nil)
    }

    /// A person who picked 6 pt for Chat Bubbles › Corners before Portal (or whose older build synced it over) has
    /// that pick stored. It is drawn as a pick, so the page shows it as one: the same corner in the preview as in the
    /// chat, the note that says so, and Reset to go back to the desktop app's own pair.
    @Test func aStoredPickOfTheDesktopsOwnSixIsDrawnPreviewedAndResetAsAPick() {
        let suite = defaults()
        suite.set(6, forKey: ThemeStore.Key.desktopCorners)
        let store = ThemeStore(defaults: suite)
        var kept = store.load()
        kept.desktopLook = true
        #expect(kept.isPortalDesktop && kept.portalOwnShape && kept.cornersChosen && !kept.portalOwnCorners)
        #expect(kept.appliedBubbleCorners == 6 && kept.appliedComposerCorners == 6, "the corners they had")
        let shown = ThemeSettingsView.chatCorners(kept, points: kept.appliedDesktopCorners)
        #expect(shown.composer == kept.appliedComposerCorners, "the preview's text box is the chat's")
        #expect(shown.reset, "a stored pick can be cleared, though it equals the standard")
        let note = ThemeSettingsView.desktopChatsNote(kept)
        #expect(note.contains("Set here to 6 pt for messages and the text box alike.") && !note.contains("unless changed here"))
        #expect(note.contains("Reset goes back to the Hermes desktop app’s own 6 pt for messages and 12 pt for the text box."))

        // Reset is a pick of the standard, which the store clears: the desktop app's own pair again.
        store.setBubbleCorners(kept.desktopCornersStandard, desktop: true, desktopStandard: kept.desktopCornersStandard)
        var cleared = store.load()
        cleared.desktopLook = true
        #expect(cleared.portalOwnCorners && cleared.appliedBubbleCorners == 6 && cleared.appliedComposerCorners == 12)
        let rest = ThemeSettingsView.chatCorners(cleared, points: cleared.appliedDesktopCorners)
        #expect(rest.composer == 12 && !rest.reset)
        #expect(ThemeSettingsView.desktopChatsNote(cleared).contains("own 6 pt for messages and 12 pt for the text box unless changed here."))
    }

    @Test func theChatBubblesPreviewDrawsTheTextBoxAsTheChatDoesInEveryState() {
        // Portal, any stored pick: the page at rest shows what is drawn.
        for pick in [0, 4, 6, 10, 24] {
            var state = portal()
            state.desktopCorners = pick
            state.desktopCornersOverridden = true
            let shown = ThemeSettingsView.chatCorners(state, points: state.appliedDesktopCorners)
            #expect(shown.composer == state.appliedComposerCorners && shown.composer == pick && shown.reset, "\(pick)")
            #expect(ThemeSettingsView.desktopChatsNote(state).contains("Set here to \(pick) pt"), "\(pick)")
        }
        // A drag from a pick of 10 that lands on the desktop's 6 is let go as "nothing picked": it shows the 12 pt
        // it will draw. Any other value shows itself.
        var ten = portal()
        ten.desktopCorners = 10
        ten.desktopCornersOverridden = true
        #expect(ThemeSettingsView.chatCorners(ten, points: 6).composer == 12 && !ThemeSettingsView.chatCorners(ten, points: 6).reset)
        #expect(ThemeSettingsView.chatCorners(ten, points: 14).composer == 14 && ThemeSettingsView.chatCorners(ten, points: 14).reset)
        #expect(ThemeSettingsView.chatCorners(portal(), points: 9).composer == 9 && ThemeSettingsView.chatCorners(portal(), points: 9).reset)
        // Portal with Corners moved, and every state that is not Portal: the text box rounds as the messages do, and
        // Reset is offered exactly when the slider is off the standard.
        var moved = portal()
        moved.desktopRadius = 8
        for (name, state) in otherStates + [("Portal with Corners moved", moved)] where state.desktopLook {
            let standard = state.desktopCornersStandard
            for points in [0, standard, 14] {
                let shown = ThemeSettingsView.chatCorners(state, points: points)
                #expect(shown.composer == points && shown.reset == (points != standard), "\(name) at \(points)")
            }
            var picked = state
            picked.desktopCorners = standard
            picked.desktopCornersOverridden = true
            #expect(ThemeSettingsView.chatCorners(picked, points: standard).reset == false, "\(name): as before Portal")
            #expect(ThemeSettingsView.desktopChatsNote(picked).contains("unless changed here."), "\(name)")
        }
    }

    @Test func theRoleScaleHasAValueForEveryRoleAndNeverShrinksAsCornersGrows() {
        // In Portal too: a `base` given is always the scale (the Corners slider's own preview).
        for set in [ThemeResolver.resolve(ThemeState(skinID: "github", desktopLook: true)), ThemeResolver.resolve(portal())] {
            ThemeTable.$testSet.withValue(set) {
                for role in HQShape.Role.allCases {
                    #expect(HQShape.desktopRadius(role, base: 0) == 0, "\(role) is square at 0")
                    #expect(HQShape.desktopRadius(role, base: -3) == 0, "\(role) below the range")
                    var last: CGFloat = 0
                    for base in ThemeState.desktopRadiusRange {
                        let value = HQShape.desktopRadius(role, base: CGFloat(base))
                        #expect(value == dp(scale(role, CGFloat(base))), "\(role) at \(base)")
                        #expect(value >= last, "\(role) at \(base) is no squarer than at \(base - 1)")
                        last = value
                    }
                }
                #expect(HQShape.desktopRadius(.inline, base: 4) == dp(2) && HQShape.desktopRadius(.control, base: 4) == dp(3))
                #expect(HQShape.desktopRadius(.card, base: 4) == dp(4) && HQShape.desktopRadius(.sheet, base: 4) == dp(8))
            }
        }
    }

    @Test func theOpenClawLooksCornersAreItsOwnAtTheDefaultAndFollowCorners() {
        var state = ThemeState(skinID: SkinCatalog.openClawDefaultID, desktopLook: true, side: .openClaw)
        ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
            #expect(OCLook.radius(.small) == dp(6) && OCLook.radius(.control) == dp(10) && OCLook.radius(.card) == dp(14))
        }
        state.desktopRadius = 8
        ThemeTable.$testSet.withValue(ThemeResolver.resolve(state)) {
            #expect(OCLook.radius(.small) == dp(10) && OCLook.radius(.control) == dp(16) && OCLook.radius(.card) == dp(22))
        }
    }

    @Test func theCornersNotesSayWhatEachStateDraws() {
        #expect(ThemeSettingsView.cornersNote(ThemeState(skinID: "github", desktopLook: true))
            == "Corners sets the border radius across Hermes Look (4 pt is the default).")
        let own = ThemeSettingsView.cornersNote(portal())
        #expect(own.contains("At 4 pt, the default, each part keeps the Hermes desktop app’s own corner"))
        #expect(!ThemeSettingsView.cornersNote(ThemeState(skinID: SkinCatalog.openClawDefaultID, desktopLook: true, side: .openClaw)).contains("Hermes desktop app"))

        #expect(ThemeSettingsView.desktopChatsNote(portal()).contains("own 6 pt for messages and 12 pt for the text box unless changed here."))
        var moved = portal()
        moved.desktopRadius = 8
        #expect(ThemeSettingsView.desktopChatsNote(moved).contains("Follows Hermes Look’s Corners (8 pt) unless changed here."))
        #expect(ThemeSettingsView.desktopChatsNote(ThemeState(skinID: "github", desktopLook: true))
            .contains("Follows Hermes Look’s Corners (4 pt) unless changed here."))
    }
}

@Suite struct PortalComposerTests {
    @Test func theSpectrumEdgeIsDrawnOnlyAsPortal() {
        for id in [SkinCatalog.defaultID, SkinCatalog.portalID] {
            #expect(PortalComposer.showsEdge(portal(id)), "\(id)")
            // The person's own Corners and High Contrast do not take the edge away.
            var moved = portal(id)
            moved.desktopRadius = 12
            moved.highContrast = true
            #expect(PortalComposer.showsEdge(moved), "\(id)")
        }
        for (name, state) in otherStates { #expect(!PortalComposer.showsEdge(state), "\(name)") }
    }

    /// portal-composer.css:127-158; tokens/raw.css:6, :89-90.
    @Test func theSpectrumEdgeHasTheDesktopsStopsHeightAndOpacities() {
        #expect(PortalComposer.edgeColours == [RGBA(hex: 0x0000F2), RGBA(hex: 0xAA1515), RGBA(hex: 0xDDD61C)])
        #expect(PortalComposer.edgeStops == [0, 0.84135, 1])
        #expect(PortalComposer.edgeHeight == 2)
        #expect(PortalComposer.edgeOpacity(focused: false) == 0.4 && PortalComposer.edgeOpacity(focused: true) == 0.8)
        #expect(PortalComposer.edgeFade == 0.12)
        #expect(PortalComposer.edgeEase.x1 == 0.2 && PortalComposer.edgeEase.y1 == 0.8 && PortalComposer.edgeEase.x2 == 0.2 && PortalComposer.edgeEase.y2 == 1)
    }

    @Test func theSpectrumEdgeSitsOnTheBoxsFootInsideItsLineAtAnyHeight() {
        for height in [54, 120, 300] as [CGFloat] {
            let frame = PortalComposer.edgeFrame(box: CGSize(width: 320, height: height), border: 0.5, height: 2)
            #expect(frame == CGRect(x: 0.5, y: height - 2.5, width: 319, height: 2), "\(height)")
        }
        let cramped = PortalComposer.edgeFrame(box: CGSize(width: 1, height: 2), border: 0.5, height: 2)
        #expect(cramped == CGRect(x: 0.5, y: 0.5, width: 0, height: 1), "never outside the line")
        #expect(PortalComposer.edgeFrame(box: .zero, border: 1, height: 2).size == .zero)
    }

    /// portal-composer.css:823 (`0 1px 2px` of black at 4 %), :828 (`none`).
    @Test func theCardsShadowIsTheDesktopsFaintOneInLightAndNoneInDark() {
        let light = PortalComposer.shadow(dark: false), dark = PortalComposer.shadow(dark: true)
        #expect(light.opacity == 0.04 && light.radius == 1 && light.offset == CGSize(width: 0, height: 1))
        #expect(dark.opacity == 0)
    }

    @Test func theBarsRestingLineIsTheLooksOwnOnlyWhereItNamesOne() {
        for dark in [false, true] {
            let own = ThemeResolver.resolve(portal()).tokens(dark: dark)
            #expect(own.composerRest != nil && own.composerRestLine == own.composerRest, "Portal names its card's border")
            let other = ThemeResolver.resolve(ThemeState(skinID: "github", desktopLook: true)).tokens(dark: dark)
            #expect(other.composerRest == nil && other.composerRestLine == other.strokeSecondary)
        }
    }
}

@MainActor @Suite struct PortalSpectrumEdgeViewTests {
    @Test func theEdgeViewStartsHiddenAtRestAndTakesTheFocusedStrengthAtOnceOffAWindow() {
        let edge = PortalSpectrumEdgeView()
        #expect(edge.isHidden && !edge.isUserInteractionEnabled)
        #expect(edge.strength == PortalComposer.edgeRest)
        #expect(edge.autoresizingMask == [.flexibleWidth, .flexibleTopMargin], "it rides the box's foot")
        let gradient = edge.subviews.first
        #expect(gradient?.layer is CAGradientLayer)
        #expect(abs(Double(gradient?.alpha ?? 0) - PortalComposer.edgeRest) < 0.001)
        edge.setStrength(PortalComposer.edgeFocused)
        #expect(edge.strength == 0.8 && abs(Double(gradient?.alpha ?? 0) - 0.8) < 0.001)
        let layer = gradient?.layer as? CAGradientLayer
        #expect(layer?.locations?.map(\.doubleValue) == PortalComposer.edgeStops)
        #expect(layer?.startPoint == CGPoint(x: 0, y: 0.5) && layer?.endPoint == CGPoint(x: 1, y: 0.5), "left to right")
    }

    @Test func theEdgeStaysOnTheBoxsFootWhenTheBoxGrows() {
        let box = UIView(frame: CGRect(x: 0, y: 0, width: 300, height: 54))
        let edge = PortalSpectrumEdgeView()
        box.addSubview(edge)
        edge.frame = PortalComposer.edgeFrame(box: box.bounds.size, border: 1, height: 2)
        box.frame.size = CGSize(width: 340, height: 180)
        #expect(edge.frame == PortalComposer.edgeFrame(box: box.bounds.size, border: 1, height: 2))
    }
}
