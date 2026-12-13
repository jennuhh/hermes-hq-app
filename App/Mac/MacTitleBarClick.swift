// [mac] Double-clicking the top of a window resizes (fills or zooms) or minimises it, as any Mac window's title bar
// does (owner 2026-11-22: "Double clicking on the top of the Mac app isn't resizing it like other apps do"). The
// windows hide their title and toolbar (MacWindow.configure), and the main window places its own workspace bar, sidebar
// header, and floating canvas with pane navigation bars across the top. MacTitleBarClick handles the entire top chrome
// uniformly (suppressing AppKit's blind titlebar double-click recognizer on the NSWindow when present so buttons and
// tabs in MacWorkspaceBar / MacSidebarHeader never accidentally zoom the window, while empty space in those bars and
// every pane's top navigation bar reliably resize in lockstep with macOS's Fill / Zoom / Minimize / Do Nothing setting).

import CoreGraphics
import Foundation
import ObjectiveC
import UIKit

/// Pure decision rules for `MacTitleBarClick`, kept platform-neutral so unit tests run on the iOS simulator host too.
nonisolated enum MacTitleBarClickPolicy {
    enum Action: Equatable { case fill, zoom, minimize, none }

    /// System Settings › Desktop & Dock › "Double-click a window's title bar to": Fill, Zoom (Maximize), Minimize,
    /// Do Nothing. Unset follows `AppleMiniaturizeOnDoubleClick`, then AppKit's Fill-vs-Zoom default.
    static func preferredAction(actionSetting: String?, legacyMiniaturize: Bool, defaultFill: Bool) -> Action {
        switch actionSetting {
        case "Fill": return .fill
        case "Maximize": return .zoom
        case "Minimize": return .minimize
        case "None": return .none
        case .some: return .zoom
        case nil:
            if legacyMiniaturize { return .minimize }
            return defaultFill ? .fill : .zoom
        }
    }

    /// UIKit's own controller and transition wrappers (such as `UITabBarController`'s `UILayoutContainerView` on
    /// macOS 26/27, which attaches internal unnamed tap recognizers) are layout plumbing, not interactive controls.
    static func isSystemContainerClassName(_ name: String) -> Bool {
        switch name {
        case "UILayoutContainerView", "UITransitionView", "UINavigationTransitionView",
             "UIViewControllerWrapperView", "UIDropShadowView":
            return true
        default:
            return false
        }
    }

    /// Whether a `UINavigationBar` sits at the window's top chrome edge (not a lower sheet or nested page bar) and
    /// contains `pointY`.
    static func isBarAtWindowTop(barFrame: CGRect, pointY: CGFloat, chromeTop: CGFloat, tolerance: CGFloat) -> Bool {
        barFrame.minY <= chromeTop + tolerance && pointY <= barFrame.maxY
    }

    /// Whether a click outside any `UINavigationBar` or top bar control lands in the window's top band.
    static func isBareTopHit(
        pointY: CGFloat,
        titleStrip: CGFloat,
        chromeTop: CGFloat,
        gap: CGFloat,
        scrolls: Bool,
        inSidebar: Bool
    ) -> Bool {
        // Inside the top title strip (`y < titleStrip`), non-interactive empty space counts as the title bar even
        // when a full-bleed scroll view (Sign-In, document viewer) extends behind the transparent titlebar.
        if pointY < titleStrip { return true }
        // In the main glass-shell window, the canvas's top corner inset (`topBarHeight ..< chromeTop`) sits above
        // every pane's navigation bar, even when a full-bleed collection/scroll view lies behind that inset.
        if !inSidebar, pointY < chromeTop { return true }
        return !scrolls && pointY <= chromeTop + gap
    }

    /// Whether `windowFrame` currently fills `visibleFrame` (allowing up to 24 pt for macOS's optional tile margins).
    static func isFillingScreen(windowFrame: CGRect, visibleFrame: CGRect, tolerance: CGFloat = 24) -> Bool {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return false }
        return abs(windowFrame.width - visibleFrame.width) <= tolerance
            && abs(windowFrame.height - visibleFrame.height) <= tolerance
    }
}

#if targetEnvironment(macCatalyst)
final class MacTitleBarClick: NSObject, UIGestureRecognizerDelegate {
    typealias Action = MacTitleBarClickPolicy.Action

    static let shared = MacTitleBarClick()

    /// Top resize border left to AppKit so double-clicking the very top edge still triggers vertical window snap.
    static let topEdgeInset: CGFloat = 4

    /// The strip AppKit's own title bar answers in: the window's safe area ends under it (28–32 pt on the screen;
    /// 37 design points fallback, `MacIdiom`).
    static func titleStrip(_ window: UIWindow) -> CGFloat { window.safeAreaInsets.top > 0 ? window.safeAreaInsets.top : dp(37) }

    /// Where a pane's own navigation bar starts in `window`: below the top chrome bar and canvas inset in the main
    /// glass-shell window (`MacGlassShell.topBarHeight + MacGlassShell.canvasTopInset`), or below AppKit's title strip
    /// in standalone windows (Tasks, Files, Sign-In).
    static func chromeTop(in window: UIWindow) -> CGFloat {
        let strip = titleStrip(window)
        guard window.rootViewController is RootSplitController else { return strip }
        return max(strip, MacGlassShell.topBarHeight + MacGlassShell.canvasTopInset)
    }

    /// How far under `chromeTop` a pane with no navigation bar (the empty right pane, the inspector header, the
    /// sidebar top) still counts as the top: a navigation bar's height.
    static let gap: CGFloat = MacIdiom.pt(54)

    private static var attachObserverInstalled = false
    private static var suppressedAppKitKey: UInt8 = 0

    static func install(on window: UIWindow) {
        if !attachObserverInstalled {
            attachObserverInstalled = true
            NotificationCenter.default.addObserver(shared, selector: #selector(windowAttached(_:)), name: MacGlassShell.didAttachWindow, object: nil)
        }
        guard !(window.gestureRecognizers ?? []).contains(where: { $0.name == "hq.mac.titleBarDoubleClick" }) else { return }
        let click = UITapGestureRecognizer(target: shared, action: #selector(doubleClicked(_:)))
        click.numberOfTapsRequired = 2
        click.cancelsTouchesInView = false
        click.delaysTouchesBegan = false
        click.delaysTouchesEnded = false
        click.delegate = shared
        click.name = "hq.mac.titleBarDoubleClick"
        window.addGestureRecognizer(click)
        _ = suppressAppKitTitleBarDoubleClick(in: window)
    }

    @objc private func windowAttached(_ note: Notification) {
        if let attached = note.object as? UIWindow {
            _ = Self.suppressAppKitTitleBarDoubleClick(in: attached)
        }
    }

    @objc private func doubleClicked(_ click: UITapGestureRecognizer) {
        guard click.state == .ended, let window = click.view as? UIWindow else { return }
        Self.perform(Self.preferredAction(), in: window)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = gestureRecognizer.view as? UIWindow else { return false }
        let point = touch.location(in: window)
        // Own the entire top bar once AppKit's titlebar double-click recognizer is suppressed; otherwise leave
        // `y < titleStrip` to AppKit so the window never double-toggles.
        let ownsStrip = Self.suppressAppKitTitleBarDoubleClick(in: window)
        let minY = ownsStrip ? Self.topEdgeInset : Self.titleStrip(window)
        let upperLimit = Self.chromeTop(in: window) + Self.gap + dp(120)
        guard point.y >= minY, point.y <= upperLimit else { return false }
        return Self.isWindowTop(touch.view, at: point, in: window)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    /// A click on the window's top chrome (`MacWorkspaceBar`, `MacSidebarHeader`, top strip) or a top-level pane's
    /// navigation bar, skipping anything interactive (buttons, workspace tabs, search fields, title menus, dividers).
    /// A pane with no navigation bar (the sidebar top, inspector header, empty right pane) matches the navigation bar's
    /// band beside it.
    static func isWindowTop(_ hit: UIView?, at point: CGPoint, in window: UIWindow) -> Bool {
        var bar: UIView?
        var scrolls = false
        var inSidebar = false
        var view = hit
        while let current = view, current !== window {
            if answersClicks(current) { return false }
            if current is MacWorkspaceBar || current is MacSidebarHeader { return true }
            if current is MacSidebar { inSidebar = true }
            if bar == nil, current is UINavigationBar { bar = current }
            if current is UIScrollView { scrolls = true }
            view = current.superview
        }
        let chromeTop = Self.chromeTop(in: window)
        guard let bar else {
            return MacTitleBarClickPolicy.isBareTopHit(
                pointY: point.y,
                titleStrip: titleStrip(window),
                chromeTop: chromeTop,
                gap: gap,
                scrolls: scrolls,
                inSidebar: inSidebar
            )
        }
        let frame = bar.convert(bar.bounds, to: window)
        return MacTitleBarClickPolicy.isBarAtWindowTop(barFrame: frame, pointY: point.y, chromeTop: chromeTop, tolerance: dp(12))
    }

    private static var interactiveKey: UInt8 = 0

    /// Marks a view (such as a SwiftUI strip, tab control, or modal card) as answering clicks so double-clicking it
    /// never zooms the window.
    static func markInteractive(_ view: UIView) {
        objc_setAssociatedObject(view, &interactiveKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    static func answersClicks(_ view: UIView) -> Bool {
        if objc_getAssociatedObject(view, &interactiveKey) != nil { return true }
        if view is UIControl || view is UITextView || view is UISearchBar { return true }
        if view.accessibilityTraits.contains(.button) || view.accessibilityTraits.contains(.link) { return true }
        if MacTitleBarClickPolicy.isSystemContainerClassName(NSStringFromClass(type(of: view))) { return false }
        return view.gestureRecognizers?.contains { $0 is UITapGestureRecognizer && $0.isEnabled } ?? false
    }

    /// System Settings › Desktop & Dock › "Double-click a window's title bar to": Fill, Zoom (Maximize), Minimize,
    /// Do Nothing. Unset follows AppKit's own preference (`AppleMiniaturizeOnDoubleClick` / `_shouldFillOnDoubleClick`
    /// / Zoom).
    static func preferredAction(_ defaults: UserDefaults = .standard, defaultFill: Bool? = nil) -> Action {
        MacTitleBarClickPolicy.preferredAction(
            actionSetting: defaults.string(forKey: "AppleActionOnDoubleClick"),
            legacyMiniaturize: defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick"),
            defaultFill: defaultFill ?? systemPrefersFill()
        )
    }

    private static func systemPrefersFill() -> Bool {
        guard let nsWindowClass: AnyClass = NSClassFromString("NSWindow") else { return false }
        let sel = NSSelectorFromString("_shouldFillOnDoubleClick")
        guard let method = class_getClassMethod(nsWindowClass, sel) else { return false }
        typealias BoolFn = @convention(c) (AnyClass, Selector) -> Bool
        return unsafeBitCast(method_getImplementation(method), to: BoolFn.self)(nsWindowClass, sel)
    }

    /// The window's own AppKit fill, zoom, or minimise, matching System Settings › Desktop & Dock.
    static func perform(_ action: Action, in window: UIWindow) {
        guard action != .none, let host = nsWindow(for: window) else { return }
        switch action {
        case .none:
            return
        case .minimize:
            let sel = NSSelectorFromString("performMiniaturize:")
            guard host.responds(to: sel) else { return }
            _ = host.perform(sel, with: nil)
        case .zoom:
            let sel = NSSelectorFromString("performZoom:")
            guard host.responds(to: sel) else { return }
            _ = host.perform(sel, with: nil)
        case .fill:
            performFill(on: host)
        }
        AppLog.note("mac", "title bar double-click: \(action)")
    }

    private static func performFill(on host: NSObject) {
        let untileSel = NSSelectorFromString("_zoomUntile:")
        let fillSel = NSSelectorFromString("_zoomFill:")
        let zoomSel = NSSelectorFromString("performZoom:")
        if isFillingScreen(host) {
            if host.responds(to: untileSel) {
                let before = (host.value(forKey: "frame") as? NSValue)?.cgRectValue
                _ = host.perform(untileSel, with: nil)
                // If the window wasn't tiled by WindowManager (for instance, launched already full-size or zoomed
                // earlier), `_zoomUntile:` is a no-op; fall back to `performZoom:` when the window is zoomed.
                let after = (host.value(forKey: "frame") as? NSValue)?.cgRectValue
                if before == after, (host.value(forKey: "zoomed") as? Bool) == true, host.responds(to: zoomSel) {
                    _ = host.perform(zoomSel, with: nil)
                }
                return
            }
            if host.responds(to: zoomSel) { _ = host.perform(zoomSel, with: nil) }
            return
        }
        if host.responds(to: fillSel) {
            _ = host.perform(fillSel, with: nil)
        } else if host.responds(to: zoomSel) {
            _ = host.perform(zoomSel, with: nil)
        }
    }

    private static func isFillingScreen(_ host: NSObject) -> Bool {
        guard let frame = (host.value(forKey: "frame") as? NSValue)?.cgRectValue,
              let screen = host.value(forKey: "screen") as? NSObject,
              let visible = (screen.value(forKey: "visibleFrame") as? NSValue)?.cgRectValue else { return false }
        return MacTitleBarClickPolicy.isFillingScreen(windowFrame: frame, visibleFrame: visible)
    }

    /// Disables AppKit's blind `NSTitledFrame` double-click recognizer on the backing `NSWindow` so `MacTitleBarClick`
    /// handles the entire top bar uniformly (protecting interactive buttons/tabs in `MacWorkspaceBar` and
    /// `MacSidebarHeader` while keeping `NSThemeFrame`'s edge-resize snap intact). Returns `false` if AppKit's
    /// recognizer wasn't found so the caller safely restricts itself to `y >= titleStrip`.
    @discardableResult
    private static func suppressAppKitTitleBarDoubleClick(in window: UIWindow) -> Bool {
        guard let host = nsWindow(for: window) else { return false }
        if let cached = objc_getAssociatedObject(host, &suppressedAppKitKey) as? Bool { return cached }
        guard let contentView = host.value(forKey: "contentView") as? NSObject,
              let themeFrame = contentView.value(forKey: "superview") as? NSObject,
              let recognizers = themeFrame.value(forKey: "gestureRecognizers") as? [NSObject] else {
            return false
        }
        let actionSel = NSSelectorFromString("action")
        let setEnabledSel = NSSelectorFromString("setEnabled:")
        typealias ActionFn = @convention(c) (NSObject, Selector) -> Selector?
        typealias SetBoolFn = @convention(c) (NSObject, Selector, Bool) -> Void
        var suppressed = false
        for recognizer in recognizers {
            guard recognizer.responds(to: actionSel), recognizer.responds(to: setEnabledSel) else { continue }
            guard let act = unsafeBitCast(recognizer.method(for: actionSel), to: ActionFn.self)(recognizer, actionSel) else { continue }
            if NSStringFromSelector(act) == "_handleTitledFrameDoubleClickGesture:" {
                unsafeBitCast(recognizer.method(for: setEnabledSel), to: SetBoolFn.self)(recognizer, setEnabledSel, false)
                suppressed = true
            }
        }
        objc_setAssociatedObject(host, &suppressedAppKitKey, suppressed, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return suppressed
    }

    /// The AppKit window showing `window`: the one listing it among its UIWindows, else the key window (the first
    /// click of the double-click made it key).
    private static func nsWindow(for window: UIWindow) -> NSObject? {
        if let cached = MacGlassShell.nsWindow(for: window) { return cached }
        guard let type: AnyObject = NSClassFromString("NSApplication"),
              let app = type.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject
        else { return nil }
        return app.value(forKey: "keyWindow") as? NSObject
    }
}
#endif
