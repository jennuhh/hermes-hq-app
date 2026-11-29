// desktop-frost: the Desktop Look's bars and bands are see-through again (owner, build 321), without Liquid Glass. With
// the soft scroll edges hidden in the look (DesktopEdges), a bar must carry its own background: one with neither ran
// the How Kanban Works text under its title.

import Testing
import UIKit
@testable import HermesHQNative

private func set(look: Bool) -> ThemeSet {
    ThemeResolver.resolve(ThemeState(skinID: "slate", desktopLook: look, highContrast: false, uiScalePercent: 100))
}

/// A background that softens what runs under it: a non-glass blur under a part-alpha colour.
private func isFrosted(_ appearance: UINavigationBarAppearance?) -> Bool {
    guard let appearance, let effect = appearance.backgroundEffect else { return false }
    guard effect is UIBlurEffect, !(effect is UIGlassEffect) else { return false }
    let alpha = appearance.backgroundColor?.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).cgColor.alpha ?? 0
    return alpha > 0 && alpha < 1
}

/// What the bar draws behind its title in each state.
private func appearances(_ bar: UINavigationBar) -> [UINavigationBarAppearance?] {
    [bar.standardAppearance, bar.scrollEdgeAppearance, bar.compactAppearance, bar.compactScrollEdgeAppearance]
}

@MainActor @Suite(.serialized) struct DesktopFrostTests {
    @Test func aBarThatJoinsInTheLookIsNeverBare() {
        DesktopBars.install()
        ThemeTable.$testSet.withValue(set(look: true)) {
            // A sheet's stack made after the last theme change: only the bar's own layout reaches it.
            let page = UIViewController()
            let navigation = UINavigationController(rootViewController: page)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))
            window.rootViewController = navigation
            window.isHidden = false
            navigation.navigationBar.setNeedsLayout()
            navigation.navigationBar.layoutIfNeeded()
            let bar = navigation.navigationBar
            for appearance in appearances(bar) {
                // Every state (at rest and scrolled) keeps the frosted chrome bar surface + bottom hairline so the top
                // bar mirrors the docked bottom bar instead of blending into the page.
                #expect(isFrosted(appearance), "a bar in the look is frosted at rest and while scrolling")
                #expect(appearance?.shadowColor != nil && appearance?.shadowColor != .clear, "top bar draws a bottom hairline")
            }
            window.isHidden = true
        }
    }

    /// Crisp Frosted Chrome: the look's bars carry a translucent skin-tinted veil over a plain blur (Mac 94 %, iPhone
    /// and iPad 72 % top bar / 76 % docked bottom tab bar) with a whisper hairline. Selections keep the 30 % tint.
    @Test func theBarsHaveTheirOwnBacking() {
        #if targetEnvironment(macCatalyst)
        #expect(DesktopFrost.barTintAlpha == 0.55)
        #else
        #expect(DesktopFrost.barTintAlpha == 0.35)
        #endif
        #expect(DesktopFrost.tabBarTintAlpha == 0.76)
        #expect(DesktopFrost.tintAlpha == 0.3)
        let appearance = UINavigationBarAppearance()
        DesktopFrost.barAppearance(appearance, color: ChatPalette.page)
        let alpha = appearance.backgroundColor?.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).cgColor.alpha ?? 0
        #expect(abs(alpha - DesktopFrost.barTintAlpha) < 0.001)
        #expect(appearance.backgroundEffect != nil, "the frost stays under the veil")
        let lightWhisper = DesktopFrost.whisperLine.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).cgColor.alpha
        let darkWhisper = DesktopFrost.whisperLine.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark)).cgColor.alpha
        #expect(lightWhisper > 0.04 && lightWhisper < 0.12)
        #expect(darkWhisper > 0.05 && darkWhisper < 0.14)
    }

    @Test func theFrostIsABlurNotGlassAndStaysThroughTheGlassSweep() {
        ThemeTable.$testSet.withValue(set(look: true)) {
            let band = DesktopFrostView(frame: CGRect(x: 0, y: 0, width: 400, height: 120))
            band.color = ChatPalette.page
            band.fade = .bottom
            band.layoutIfNeeded()
            #expect(band.effectView.effect is UIBlurEffect)
            #expect(!(band.effectView.effect is UIGlassEffect))
            ThemeChrome.restyleGlass(in: band)
            #expect(band.effectView.effect is UIBlurEffect, "the glass sweep leaves a plain blur alone")
            let tint = band.subviews.first { $0 !== band.effectView }?.backgroundColor?
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).cgColor.alpha ?? 1
            #expect(tint > 0 && tint < 1, "translucent: the content shows through")
            #expect(band.layer.mask != nil, "fades toward the content")
        }
    }

    @Test func theJumpIsAFlatRoundButtonInTheLookAndTheGlassCircleOffIt() {
        let jump = JumpButton(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
        ThemeTable.$testSet.withValue(set(look: true)) {
            jump.applyLook()
            #expect(jump.preferredWidth == ChatMetrics.jumpSize && jump.preferredHeight == ChatMetrics.jumpSize, "44 pt tap area")
            jump.layoutIfNeeded()
            let circle = jump.flatCircleFrame
            #expect(circle.width == JumpButton.desktopDiameter && circle.height == JumpButton.desktopDiameter)
            #expect(abs(circle.midX - 22) < 0.5 && abs(circle.midY - 22) < 0.5, "centred in the tap area")
            #expect(!Self.hasGlass(jump), "no Liquid Glass showing in the look")
            jump.setApproval(true)
            #expect(jump.accessibilityLabel == "Approval needed")
            #expect(jump.preferredWidth > ChatMetrics.jumpSize, "a flat capsule around \"Approval needed\"")
            jump.frame.size.width = jump.preferredWidth
            jump.layoutIfNeeded()
            #expect(jump.flatCircleFrame.width > JumpButton.desktopDiameter && jump.flatCircleFrame.height == JumpButton.desktopDiameter)
            #expect(!Self.hasGlass(jump), "still no Liquid Glass")
            jump.setApproval(false)
            #expect(jump.preferredWidth == ChatMetrics.jumpSize, "the plain jump is the round button again")
        }
        ThemeTable.$testSet.withValue(set(look: false)) {
            jump.applyLook()
            #expect(jump.preferredWidth == ChatMetrics.jumpSize)
            #expect(Self.hasGlass(jump), "the glass circle off the look")
        }
    }

    @Test func groupedPanesFillWithEditorAndTopBarMatchesBarSurface() {
        ThemeTable.$testSet.withValue(set(look: true)) {
            let filled = DesktopLayout.rowBackground(UICellConfigurationState(traitCollection: .current), filled: true)
            let plain = DesktopLayout.rowBackground(UICellConfigurationState(traitCollection: .current), filled: false)
            #expect(filled.backgroundColor === ChatPalette.editor)
            #expect(plain.backgroundColor == .clear)
            let light = UITraitCollection(userInterfaceStyle: .light)
            let dark = UITraitCollection(userInterfaceStyle: .dark)
            #expect(HQPalette.barSurface.resolvedColor(with: light) == ChatPalette.sidebar.resolvedColor(with: light))
            #expect(HQPalette.barSurface.resolvedColor(with: dark) == ChatPalette.elevated.resolvedColor(with: dark))
            let bar = ThemeChrome.solidBar(frosted: true)
            #expect(bar.shadowColor === ChatPalette.strokeSecondary)
        }
    }

    /// A shown glass panel inside the view.
    private static func hasGlass(_ view: UIView) -> Bool {
        if let fx = view as? UIVisualEffectView, fx.effect is UIGlassEffect, !fx.isHidden { return true }
        return view.subviews.contains { !$0.isHidden && hasGlass($0) }
    }
}
