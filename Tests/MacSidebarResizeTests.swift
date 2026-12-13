#if DEBUG && targetEnvironment(macCatalyst)
import Testing
import UIKit
@testable import HermesHQNative

@MainActor
struct MacSidebarResizeTests {
    @Test func releaseKeepsTheFittedWidthAndCancellationRestoresIt() {
        let tabs = MainTabController(services: FakeAppServices()) { _ in UIViewController() }
        let sidebar = MacSidebar(tabs: tabs)
        let previousWindow = MacSidebar.windowWidth
        let previousWidth = MacSidebar.savedOpenWidth
        let defaults = UserDefaults.standard
        let previousSetting = defaults.object(forKey: MacSidebar.openWidthKey)
        defer {
            _ = MacSidebar.windowWidthChanged(previousWindow)
            MacSidebar.savedOpenWidth = previousWidth
            defaults.set(previousSetting, forKey: MacSidebar.openWidthKey)
        }

        let start = MacSidebar.narrowestOpen + 20
        let limit = start + 80
        _ = MacSidebar.windowWidthChanged(PaneLayout.minWidth + limit)
        MacSidebar.savedOpenWidth = start / MacSidebar.uiScale

        sidebar.openDragged(.began, moved: 0)
        sidebar.openDragged(.changed, moved: 40)
        #expect(MacSidebar.openWidth == start + 40)
        sidebar.openDragged(.ended, moved: 45)
        #expect(MacSidebar.openDragWidth == nil)
        #expect(MacSidebar.openWidth == start + 45)
        #expect(defaults.double(forKey: MacSidebar.openWidthKey) == Double((start + 45) / MacSidebar.uiScale))

        // A quick drag can end without a separate change event. Only save what fits.
        sidebar.openDragged(.began, moved: 0)
        sidebar.openDragged(.ended, moved: 120)
        _ = MacSidebar.windowWidthChanged(PaneLayout.minWidth + MacSidebar.widestOpen)
        #expect(MacSidebar.openWidth == limit)

        sidebar.openDragged(.began, moved: 0)
        sidebar.openDragged(.changed, moved: -30)
        #expect(MacSidebar.openWidth == limit - 30)
        sidebar.openDragged(.cancelled, moved: -30)
        #expect(MacSidebar.openDragWidth == nil)
        #expect(MacSidebar.openWidth == limit)
    }
}
#endif
