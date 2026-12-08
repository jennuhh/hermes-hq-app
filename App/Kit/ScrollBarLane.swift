// Scroll bars are hidden globally across iOS, iPadOS, and Mac Catalyst (`ScrollBarHider.install`), so no scroll bar
// gutters are reserved beside lists or under horizontal strips.

import CoreGraphics
import ObjectiveC
import UIKit

nonisolated enum ScrollBarLane {
    static var height: CGFloat { 0 }

    static var listTrailing: CGFloat {
        #if DEBUG
        if debugOff { return 0 }
        #endif
        return 0
    }

    #if DEBUG
    nonisolated(unsafe) static var debugOff = false
    #endif
}

/// Suppresses vertical and horizontal scroll indicators on every `UIScrollView` (UIKit lists, tables, text views,
/// SwiftUI-backed scroll views, and `WKWebView.scrollView`) while keeping touch, trackpad, mouse-wheel, and keyboard
/// scrolling intact.
@MainActor enum ScrollBarHider {
    private static var installed = false

    static func install() {
        guard !installed else { return }
        installed = true
        let type: AnyClass = UIScrollView.self
        // Add `didMoveToWindow` onto UIScrollView itself first so UIView's method is untouched for non-scroll views.
        let moveSelector = #selector(UIView.didMoveToWindow)
        let moveHook = #selector(UIScrollView.hqScrollDidMoveToWindow)
        if let original = class_getInstanceMethod(type, moveSelector),
           let replacement = class_getInstanceMethod(type, moveHook) {
            if class_addMethod(type, moveSelector, method_getImplementation(replacement), method_getTypeEncoding(replacement)) {
                class_replaceMethod(type, moveHook, method_getImplementation(original), method_getTypeEncoding(original))
            } else if let own = class_getInstanceMethod(type, moveSelector) {
                method_exchangeImplementations(own, replacement)
            }
        }
        exchange(type, #selector(setter: UIScrollView.showsVerticalScrollIndicator), #selector(UIScrollView.hqSetShowsVerticalScrollIndicator(_:)))
        exchange(type, #selector(setter: UIScrollView.showsHorizontalScrollIndicator), #selector(UIScrollView.hqSetShowsHorizontalScrollIndicator(_:)))
        exchange(type, #selector(UIScrollView.flashScrollIndicators), #selector(UIScrollView.hqFlashScrollIndicators))
    }

    private static func exchange(_ type: AnyClass, _ selector: Selector, _ hook: Selector) {
        guard let original = class_getInstanceMethod(type, selector),
              let replacement = class_getInstanceMethod(type, hook) else { return }
        method_exchangeImplementations(original, replacement)
    }
}

private extension UIScrollView {
    @objc dynamic func hqScrollDidMoveToWindow() {
        hqScrollDidMoveToWindow()
        hqSetShowsVerticalScrollIndicator(false)
        hqSetShowsHorizontalScrollIndicator(false)
    }

    @objc dynamic func hqSetShowsVerticalScrollIndicator(_ show: Bool) {
        hqSetShowsVerticalScrollIndicator(false)
    }

    @objc dynamic func hqSetShowsHorizontalScrollIndicator(_ show: Bool) {
        hqSetShowsHorizontalScrollIndicator(false)
    }

    @objc dynamic func hqFlashScrollIndicators() {}
}
