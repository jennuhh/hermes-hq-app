import CoreGraphics
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
@Suite("MacTitleBarClick")
struct MacTitleBarClickTests {
    @Test func policyMatchesDesktopAndDockSettings() {
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: nil, legacyMiniaturize: false, defaultFill: false) == .zoom)
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: nil, legacyMiniaturize: false, defaultFill: true) == .fill)
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: nil, legacyMiniaturize: true, defaultFill: true) == .minimize)
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: "Fill", legacyMiniaturize: true, defaultFill: false) == .fill)
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: "Maximize", legacyMiniaturize: true, defaultFill: true) == .zoom)
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: "Minimize", legacyMiniaturize: false, defaultFill: true) == .minimize)
        #expect(MacTitleBarClickPolicy.preferredAction(actionSetting: "None", legacyMiniaturize: false, defaultFill: true) == .none)
    }

    @Test func policySkipsSystemContainersButNotInteractiveViews() {
        #expect(MacTitleBarClickPolicy.isSystemContainerClassName("UILayoutContainerView"))
        #expect(MacTitleBarClickPolicy.isSystemContainerClassName("UITransitionView"))
        #expect(MacTitleBarClickPolicy.isSystemContainerClassName("UINavigationTransitionView"))
        #expect(MacTitleBarClickPolicy.isSystemContainerClassName("UIViewControllerWrapperView"))
        #expect(MacTitleBarClickPolicy.isSystemContainerClassName("UIDropShadowView"))
        #expect(!MacTitleBarClickPolicy.isSystemContainerClassName("UIView"))
        #expect(!MacTitleBarClickPolicy.isSystemContainerClassName("UIControl"))
    }

    @Test func policyAcceptsCanvasPaneNavBarsAndRejectsLowerBars() {
        // Glass shell: topBarHeight (35) + canvasTopInset (14) = 49; pane nav bar sits at 49...95.
        let canvasBar = CGRect(x: 80, y: 49, width: 600, height: 46)
        #expect(MacTitleBarClickPolicy.isBarAtWindowTop(barFrame: canvasBar, pointY: 62, chromeTop: 49, tolerance: 9))
        #expect(MacTitleBarClickPolicy.isBarAtWindowTop(barFrame: canvasBar, pointY: 95, chromeTop: 49, tolerance: 9))
        #expect(!MacTitleBarClickPolicy.isBarAtWindowTop(barFrame: canvasBar, pointY: 100, chromeTop: 49, tolerance: 9))

        // Lower embedded or modal sheet bar (e.g. y = 110) must not zoom the window.
        let modalBar = CGRect(x: 120, y: 110, width: 500, height: 46)
        #expect(!MacTitleBarClickPolicy.isBarAtWindowTop(barFrame: modalBar, pointY: 130, chromeTop: 49, tolerance: 9))
    }

    @Test func policyAcceptsTitleStripAndCanvasLipOverScrollViewsWhileProtectingSidebarAndBody() {
        // Title strip (< 32) accepts full-bleed scroll views (e.g. Sign-In, document viewer).
        #expect(MacTitleBarClickPolicy.isBareTopHit(pointY: 16, titleStrip: 32, chromeTop: 32, gap: 42, scrolls: true, inSidebar: false))
        // Canvas lip (35..<49) accepts full-bleed list/chat scroll views sitting behind the top corner inset.
        #expect(MacTitleBarClickPolicy.isBareTopHit(pointY: 42, titleStrip: 32, chromeTop: 49, gap: 42, scrolls: true, inSidebar: false))
        // Sidebar scroll list (inSidebar == true, y >= 32) must not trigger window zoom.
        #expect(!MacTitleBarClickPolicy.isBareTopHit(pointY: 42, titleStrip: 32, chromeTop: 49, gap: 42, scrolls: true, inSidebar: true))
        // Non-scrolling top of collapsed sidebar or empty right pane / inspector header accepts up to chromeTop + gap.
        #expect(MacTitleBarClickPolicy.isBareTopHit(pointY: 42, titleStrip: 32, chromeTop: 49, gap: 42, scrolls: false, inSidebar: true))
        #expect(MacTitleBarClickPolicy.isBareTopHit(pointY: 85, titleStrip: 32, chromeTop: 49, gap: 42, scrolls: false, inSidebar: false))
        #expect(!MacTitleBarClickPolicy.isBareTopHit(pointY: 120, titleStrip: 32, chromeTop: 49, gap: 42, scrolls: false, inSidebar: false))
        // Scrolling content below chromeTop never zooms.
        #expect(!MacTitleBarClickPolicy.isBareTopHit(pointY: 70, titleStrip: 32, chromeTop: 49, gap: 42, scrolls: true, inSidebar: false))
    }

    @Test func policyDetectsFilledScreenWithOrWithoutTileMargins() {
        let visible = CGRect(x: 0, y: 75, width: 1920, height: 975)
        #expect(MacTitleBarClickPolicy.isFillingScreen(windowFrame: visible, visibleFrame: visible))
        // With 8 pt tiling margins on each side (16 pt smaller in width/height).
        let margined = CGRect(x: 8, y: 83, width: 1904, height: 959)
        #expect(MacTitleBarClickPolicy.isFillingScreen(windowFrame: margined, visibleFrame: visible))
        let normal = CGRect(x: 120, y: 180, width: 1000, height: 680)
        #expect(!MacTitleBarClickPolicy.isFillingScreen(windowFrame: normal, visibleFrame: visible))
    }

    #if targetEnvironment(macCatalyst)
    @Test func answersClicksSkipsTabControllerContainerAndFlagsControls() {
        let button = UIButton(type: .system)
        #expect(MacTitleBarClick.answersClicks(button))

        let marked = UIView()
        #expect(!MacTitleBarClick.answersClicks(marked))
        MacTitleBarClick.markInteractive(marked)
        #expect(MacTitleBarClick.answersClicks(marked))

        let tapped = UIView()
        tapped.addGestureRecognizer(UITapGestureRecognizer())
        #expect(MacTitleBarClick.answersClicks(tapped))

        let tabs = UITabBarController()
        let container = tabs.view!
        container.addGestureRecognizer(UITapGestureRecognizer())
        #expect(!MacTitleBarClick.answersClicks(container))
    }

    @Test func workspaceBarAndSidebarHeaderEmptySpaceCountAsWindowTop() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1000, height: 680))
        let header = MacSidebarHeader(frame: CGRect(x: 0, y: 0, width: 220, height: MacGlassShell.topBarHeight))
        window.addSubview(header)
        header.layoutIfNeeded()

        #expect(MacTitleBarClick.isWindowTop(header, at: CGPoint(x: 110, y: 16), in: window))
        let button = header.subviews.first { $0 is UIControl }
        #expect(button != nil)
        if let button {
            #expect(!MacTitleBarClick.isWindowTop(button, at: button.center, in: window))
        }
    }
    #endif
}
