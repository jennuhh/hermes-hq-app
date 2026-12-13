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
        let scrollType: AnyClass = UIScrollView.self
        // Hide indicators at init time so subclasses that override `didMoveToWindow` without calling
        // `UIScrollView.didMoveToWindow` (notably `UICollectionView`, which backs every primary list page and
        // SwiftUI `List`) never start with scroll bars enabled.
        exchange(scrollType, #selector(UIScrollView.init(frame:)), #selector(UIScrollView.hqInitWithFrame(_:)))
        exchange(scrollType, #selector(UIScrollView.init(coder:)), #selector(UIScrollView.hqInitWithCoder(_:)))
        hookMoveToWindow(on: scrollType, hook: #selector(UIScrollView.hqScrollDidMoveToWindow))
        hookMoveToWindow(on: UICollectionView.self, hook: #selector(UICollectionView.hqCollectionDidMoveToWindow))
        hookMoveToWindow(on: UITableView.self, hook: #selector(UITableView.hqTableDidMoveToWindow))
        exchange(scrollType, #selector(setter: UIScrollView.showsVerticalScrollIndicator), #selector(UIScrollView.hqSetShowsVerticalScrollIndicator(_:)))
        exchange(scrollType, #selector(setter: UIScrollView.showsHorizontalScrollIndicator), #selector(UIScrollView.hqSetShowsHorizontalScrollIndicator(_:)))
        exchange(scrollType, #selector(UIScrollView.flashScrollIndicators), #selector(UIScrollView.hqFlashScrollIndicators))
    }

    /// Add `didMoveToWindow` onto `type` itself first so `UIView`'s implementation is untouched for non-scroll views.
    private static func hookMoveToWindow(on type: AnyClass, hook: Selector) {
        let moveSelector = #selector(UIView.didMoveToWindow)
        guard let original = class_getInstanceMethod(type, moveSelector),
              let replacement = class_getInstanceMethod(type, hook) else { return }
        if class_addMethod(type, moveSelector, method_getImplementation(replacement), method_getTypeEncoding(replacement)) {
            class_replaceMethod(type, hook, method_getImplementation(original), method_getTypeEncoding(original))
        } else if let own = class_getInstanceMethod(type, moveSelector) {
            method_exchangeImplementations(own, replacement)
        }
    }

    private static func exchange(_ type: AnyClass, _ selector: Selector, _ hook: Selector) {
        guard let original = class_getInstanceMethod(type, selector),
              let replacement = class_getInstanceMethod(type, hook) else { return }
        method_exchangeImplementations(original, replacement)
    }
}

private extension UIScrollView {
    @objc dynamic func hqInitWithFrame(_ frame: CGRect) -> UIScrollView {
        let view = hqInitWithFrame(frame)
        view.hqSetShowsVerticalScrollIndicator(false)
        view.hqSetShowsHorizontalScrollIndicator(false)
        return view
    }

    @objc dynamic func hqInitWithCoder(_ coder: NSCoder) -> UIScrollView? {
        guard let view = hqInitWithCoder(coder) else { return nil }
        view.hqSetShowsVerticalScrollIndicator(false)
        view.hqSetShowsHorizontalScrollIndicator(false)
        return view
    }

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

private extension UICollectionView {
    @objc dynamic func hqCollectionDidMoveToWindow() {
        hqCollectionDidMoveToWindow()
        hqSetShowsVerticalScrollIndicator(false)
        hqSetShowsHorizontalScrollIndicator(false)
    }
}

private extension UITableView {
    @objc dynamic func hqTableDidMoveToWindow() {
        hqTableDidMoveToWindow()
        hqSetShowsVerticalScrollIndicator(false)
        hqSetShowsHorizontalScrollIndicator(false)
    }
}
