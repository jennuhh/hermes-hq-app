// Mac build 1452 crash (2026-12-01): switching to Desktop Look while an ArtifactTextViewController was open threw
// UIViewControllerHierarchyInconsistency because `buildModes()` parented UIHostingController<ArtifactModeStrip> under
// ArtifactTextViewController while UIBarButtonItem mounted its view inside UINavigationBar / UIToolbar (owned by
// UINavigationController). `buildModes()` also overwrote `modeItem` before filtering the old bar item out.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct ArtifactTextModeStripTests {
    private static func theme(desktop: Bool, skin: String = SkinCatalog.defaultID) -> ThemeSet {
        ThemeResolver.resolve(ThemeState(skinID: skin, desktopLook: desktop))
    }

    private func makeWindow() -> UIWindow {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let window = UIWindow(windowScene: scene)
            window.frame = bounds
            return window
        }
        return UIWindow(frame: bounds)
    }

    private func mountViewer(modesUnder: Bool, theme initial: ThemeSet) async throws -> (UIWindow, UINavigationController, ArtifactTextViewController) {
        let viewer = ArtifactTextViewController(title: "notes.md", markdown: true, language: nil) {
            "# Notes\n\nSome **markdown** text."
        }
        viewer.modesUnderOverride = modesUnder
        let nav = UINavigationController(rootViewController: viewer)
        let window = makeWindow()
        ThemeTable.$testSet.withValue(initial) {
            window.rootViewController = nav
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
        }
        // Wait for `reload()`'s async Task to finish loading and install the mode switch.
        for _ in 0..<200 {
            let ready = viewer.navigationItem.rightBarButtonItems?.contains { $0.accessibilityLabel == "Share" && $0.isEnabled } ?? false
            if ready { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        ThemeTable.$testSet.withValue(initial) {
            window.layoutIfNeeded()
        }
        return (window, nav, viewer)
    }

    private func notifyThemeChange(_ next: ThemeSet, window: UIWindow) {
        ThemeTable.$testSet.withValue(next) {
            UIView.performWithoutAnimation {
                NotificationCenter.default.post(name: Theme.didChange, object: Theme.shared,
                                                userInfo: ["layout": false, "look": true])
                window.layoutIfNeeded()
            }
        }
    }

    private func modeItems(in items: [UIBarButtonItem]?) -> [UIBarButtonItem] {
        (items ?? []).filter { $0.customView?.accessibilityIdentifier == "artifact.text.mode" }
    }

    @Test func switchingLookInNavigationBarDoesNotCrashOrDuplicateModeSwitch() async throws {
        let native = Self.theme(desktop: false)
        let desktop = Self.theme(desktop: true)
        let desktopMidnight = Self.theme(desktop: true, skin: "midnight")
        let (window, _, viewer) = try await mountViewer(modesUnder: false, theme: native)
        defer { window.isHidden = true }

        let initialModes = modeItems(in: viewer.navigationItem.rightBarButtonItems)
        #expect(initialModes.count == 1)
        #expect(initialModes.first?.customView is UISegmentedControl)
        #expect(viewer.children.isEmpty)

        // Native -> Desktop Look (the exact build-1452 crash sequence).
        notifyThemeChange(desktop, window: window)
        let desktopModes = modeItems(in: viewer.navigationItem.rightBarButtonItems)
        #expect(desktopModes.count == 1, "switching to Desktop Look must replace, not duplicate, the mode switch")
        let desktopControl = try #require(desktopModes.first?.customView)
        #expect(!(desktopControl is UISegmentedControl))
        #expect(desktopControl.window === window)
        #expect(desktopControl.bounds.width > 0 && desktopControl.bounds.height > 0)
        #expect(viewer.children.isEmpty, "mode bar item hosting controller must not be a child of ArtifactTextViewController")
        #expect((viewer.navigationItem.rightBarButtonItems?.count ?? 0) == 2)

        // Skin change while staying in Desktop Look.
        notifyThemeChange(desktopMidnight, window: window)
        #expect(modeItems(in: viewer.navigationItem.rightBarButtonItems).count == 1)
        #expect(viewer.children.isEmpty)
        #expect((viewer.navigationItem.rightBarButtonItems?.count ?? 0) == 2)

        // Desktop -> Native Look -> Desktop Look again.
        notifyThemeChange(native, window: window)
        let backToNative = modeItems(in: viewer.navigationItem.rightBarButtonItems)
        #expect(backToNative.count == 1)
        #expect(backToNative.first?.customView is UISegmentedControl)
        #expect((viewer.navigationItem.rightBarButtonItems?.count ?? 0) == 2)

        notifyThemeChange(desktop, window: window)
        #expect(modeItems(in: viewer.navigationItem.rightBarButtonItems).count == 1)
        #expect(viewer.children.isEmpty)
        #expect((viewer.navigationItem.rightBarButtonItems?.count ?? 0) == 2)
    }

    @Test func switchingLookInBottomToolbarDoesNotCrash() async throws {
        let native = Self.theme(desktop: false)
        let desktop = Self.theme(desktop: true)
        let (window, nav, viewer) = try await mountViewer(modesUnder: true, theme: native)
        defer { window.isHidden = true }

        #expect(!nav.isToolbarHidden)
        #expect(modeItems(in: viewer.toolbarItems).count == 1)
        #expect(modeItems(in: viewer.toolbarItems).first?.customView is UISegmentedControl)

        notifyThemeChange(desktop, window: window)
        let desktopModes = modeItems(in: viewer.toolbarItems)
        #expect(desktopModes.count == 1)
        let desktopControl = try #require(desktopModes.first?.customView)
        #expect(!(desktopControl is UISegmentedControl))
        #expect(desktopControl.window === window)
        #expect(desktopControl.bounds.width > 0 && desktopControl.bounds.height > 0)
        #expect(viewer.children.isEmpty)

        notifyThemeChange(native, window: window)
        let nativeModes = modeItems(in: viewer.toolbarItems)
        #expect(nativeModes.count == 1)
        #expect(nativeModes.first?.customView is UISegmentedControl)
    }

    @Test func openingDirectlyInDesktopLookDoesNotCrash() async throws {
        let desktop = Self.theme(desktop: true)
        for under in [false, true] {
            let (window, _, viewer) = try await mountViewer(modesUnder: under, theme: desktop)
            defer { window.isHidden = true }
            let items = under ? viewer.toolbarItems : viewer.navigationItem.rightBarButtonItems
            let modes = modeItems(in: items)
            #expect(modes.count == 1)
            #expect(!(modes.first?.customView is UISegmentedControl))
            #expect(viewer.children.isEmpty)
        }
    }

    @Test func sheetCloseItemStaysInOrderAcrossThemeChanges() async throws {
        let native = Self.theme(desktop: false)
        let desktop = Self.theme(desktop: true)
        let (window, _, viewer) = try await mountViewer(modesUnder: false, theme: native)
        defer { window.isHidden = true }

        let done = UIBarButtonItem(systemItem: .done)
        done.accessibilityLabel = "Done"
        viewer.navigationItem.rightBarButtonItems = [done] + (viewer.navigationItem.rightBarButtonItems ?? [])
        window.layoutIfNeeded()

        notifyThemeChange(desktop, window: window)
        let items = viewer.navigationItem.rightBarButtonItems ?? []
        #expect(items.count == 3)
        #expect(items[0] === done)
        #expect(items[1].accessibilityLabel == "Share")
        #expect(items[2].customView?.accessibilityIdentifier == "artifact.text.mode")

        notifyThemeChange(native, window: window)
        let afterNative = viewer.navigationItem.rightBarButtonItems ?? []
        #expect(afterNative.count == 3)
        #expect(afterNative[0] === done)
        #expect(afterNative[1].accessibilityLabel == "Share")
        #expect(afterNative[2].customView?.accessibilityIdentifier == "artifact.text.mode")
    }
}
