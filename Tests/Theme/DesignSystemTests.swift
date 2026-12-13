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

@Suite struct DesignUnificationTests {
    @Test func insetCornersFollowSmallAndSquareBubbles() {
        for outer in ThemeState.bubbleCornerRange {
            let radius = HQShape.concentric(outer: CGFloat(outer), inset: 8)
            #expect(radius == CGFloat(max(0, outer - 8)))
        }
        #expect(HQShape.concentric(outer: 7.5, inset: 2) == 5.5)
    }

    @Test func badgesMeetSmallTextContrastOnEverySupportedSurface() {
        for side in ThemeSide.allCases {
            for skin in side.skins {
                for desktop in [false, true] {
                    let set = ThemeResolver.resolve(ThemeState(skinID: skin.id, desktopLook: desktop, side: side))
                    for dark in set.forcedDark.map({ [$0] }) ?? [false, true] {
                        for high in [false, true] {
                            let t = set.isStandardLook && high
                                ? (dark ? ThemedColor.increasedDark : ThemedColor.increasedLight)
                                : set.tokens(dark: dark, increaseContrast: high)
                            let page = t.page.over(.white)
                            for tone in HQTone.allCases {
                                for style in HQBadgeStyle.allCases {
                                    for opaque in [false, true] {
                                        let badge = HQBadgeColors.resolve(tone, style: style, tokens: t,
                                                                          dark: dark, high: high, opaque: opaque)
                                        let backgrounds = opaque ? [RGBA.white, .black] :
                                            [page, t.grouped, t.groupedCard, t.lifted, t.decisionCard]
                                        let minimum = backgrounds.map { surface in
                                            let ground = badge.fill.over(surface.over(page))
                                            return badge.ink.over(ground).contrast(with: ground)
                                        }.min() ?? 0
                                        #expect(minimum >= 4.5, "\(skin.id) \(style) \(tone), dark \(dark), increased \(high)")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    @MainActor @Test func touchButtonsKeepAFullTargetOutsideTheirDrawing() {
        guard !DeviceWord.isMac else { return }
        for look in [HQButtonLook.native, .desktop] {
            for role in [HQButtonRole.icon, .secondary] {
                let button = Button(action: {}) { Image(systemName: "plus") }
                    .buttonStyle(HQButtonStyle(role, size: .small, look: look))
                let size = UIHostingController(rootView: button).sizeThatFits(in: CGSize(width: 200, height: 200))
                #expect(size.width >= 44)
                #expect(size.height >= 44)
            }
        }
    }

    @MainActor @Test func loadingSaveKeepsItsSizeWithoutAnIcon() {
        func size(_ loading: Bool) -> CGSize {
            let button = HQAsyncButton("Save", isLoading: loading, loadingTitle: "Saving…") {}
            return UIHostingController(rootView: button).sizeThatFits(in: CGSize(width: 300, height: 200))
        }
        #expect(size(false) == size(true))
    }
}
