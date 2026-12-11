// [design-system] Unit tests for semantic tones (`HQTone`), interactive/semantic `ThemeTokens`,
// motion hysteresis & spring presets (`HQMotion`), occluded/away decorative-still pausing via `AppVisibility`,
// deterministic error reference codes (`HQErrorReference`), and `HQButtonRole` semantic haptics.

import Foundation
import SwiftUI
import Testing
@testable import HermesHQNative

@Suite struct DesignSystemTests {
    @Test func overlayLayersAscendStrictly() {
        let layers = [HQLayer.base, HQLayer.sticky, HQLayer.dropdown, HQLayer.popover, HQLayer.dialog, HQLayer.toast, HQLayer.tooltip]
        for pair in zip(layers, layers.dropFirst()) {
            #expect(pair.0 < pair.1)
        }
    }

    @Test func controlAndSemanticWashTokensResolveForEverySkinAndMode() {
        for skin in SkinCatalog.all {
            for desktop in [false, true] {
                let set = ThemeResolver.resolve(ThemeState(skinID: skin.id, desktopLook: desktop, highContrast: false, uiScalePercent: 100))
                for tokens in [set.light, set.dark] {
                    #expect(tokens.control.a > 0)
                    #expect(tokens.controlHover.a > 0)
                    #expect(tokens.controlActive.a > 0)
                    #expect(tokens.accentSoft.a > 0 && tokens.accentSoft.a < 0.5)
                    #expect(tokens.successSoft.a > 0 && tokens.successSoft.a < 0.5)
                    #expect(tokens.warningSoft.a > 0 && tokens.warningSoft.a < 0.5)
                    #expect(tokens.dangerSoft.a > 0 && tokens.dangerSoft.a < 0.5)
                }
            }
        }
    }

    @Test func motionHysteresisAndSpringPresetsAreValid() {
        #expect(HQMotion.loadingRevealDelay >= 0.25 && HQMotion.loadingRevealDelay <= 0.5)
        #expect(HQMotion.activityShowDelay >= HQMotion.activityExitDelay)
        for preset in HQMotion.Spring.allCases {
            #expect(preset.response > 0 && preset.response < 1)
            #expect(preset.dampingFraction > 0.5 && preset.dampingFraction <= 1)
            if !HQMotion.reduced {
                #expect(preset.animation() != nil)
            }
        }
    }

    @MainActor @Test func decorativeStillHonorsAppVisibilityOcclusion() {
        let visibility = AppVisibility.shared
        let prior = visibility.visibleOverride
        defer { visibility.visibleOverride = prior }

        visibility.visibleOverride = false
        #expect(visibility.isOccludedOrAway)
        #expect(HQMotion.decorativeStill)

        visibility.visibleOverride = true
        #expect(!visibility.isOccludedOrAway)
    }

    @Test func errorReferenceCodesAreDeterministicAndHandleEmptyInput() {
        #expect(HQErrorReference.code(for: "") == nil)
        #expect(HQErrorReference.code(for: "   \n\t  ") == nil)
        let a = HQErrorReference.code(for: "HTTP 504 on /api/settings")
        let b = HQErrorReference.code(for: "  HTTP 504 on /api/settings  ")
        let c = HQErrorReference.code(for: "HTTP 500 on /api/settings")
        #expect(a != nil)
        #expect(a == b)
        #expect(a != c)
        #expect(a?.hasPrefix("ERR-") == true)
        #expect(a?.count == 10)
    }

    @Test func buttonRolesMapToExpectedSemanticHaptics() {
        #expect(HQButtonRole.primary.defaultHaptic == .light)
        #expect(HQButtonRole.destructive.defaultHaptic == .warning)
        #expect(HQButtonRole.secondary.defaultHaptic == .selection)
        #expect(HQButtonRole.plain.defaultHaptic == .selection)
        #expect(HQButtonRole.icon.defaultHaptic == .selection)
    }
}
