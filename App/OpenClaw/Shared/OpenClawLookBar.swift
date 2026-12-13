// [openclaw-look] The bar over a pushed OpenClaw page in the OpenClaw Look (the mockups' _template.png and every page
// picture): the bar is the page's own colour, no grey band, and its buttons are round discs. The Desktop Look's bar
// elsewhere is the frosted chrome surface with flat glyphs (`ThemeChrome`, `DesktopBars`); an OpenClaw page's item
// carries a mark (`mark(_:)`) and, while the look is on, its own appearances and a disc behind each of its buttons.
// With the look off nothing is set (the page keeps iOS's own bar) and what this file set is taken away. Not on the
// Mac: its pages sit in the window's right pane under the Mac's own bar (`MacWindow.pageBar`), which stays as it is.

import ObjectiveC
import UIKit

@MainActor enum OCLookBar {
    private enum Role { case page, tab }
    private static let roleKey = malloc(1)!
    private static let appliedKey = malloc(1)!
    /// The disc's tag (a view this file put inside a bar button).
    private static let discTag = 0x0C_BA_12
    private static let pendingKey = malloc(1)!

    /// The disc's size inside the bar button's 44 pt tap area (the mockups' 36 pt circles).
    static let discDiameter: CGFloat = 36
    /// A bar button's box, the disc centred in it: UIKit's own for an image item (`ocBarGlyph()` gives SwiftUI's the same).
    static let itemBox: CGFloat = 44

    /// An OpenClaw page's item: its bar takes the look's page-coloured bar and round buttons.
    static func mark(_ item: UINavigationItem) {
        guard !isTab(item) else { return }
        objc_setAssociatedObject(item, roleKey, Role.page, .OBJC_ASSOCIATION_RETAIN)
    }

    static func isMarked(_ item: UINavigationItem) -> Bool { objc_getAssociatedObject(item, roleKey) as? Role == .page }

    private static let roundKey = malloc(1)!

    /// [openclaw-look] The OpenClaw chat's item (the Main chat mockup, chat.html): round buttons in the bar's ink, but
    /// not the page-coloured bar. The chat's top stays clear and the conversation fades softly under it (the chat's
    /// own soft edge, `ChatViewController.applyChatLook`), so `sync` leaves its appearances to the chat. Set or cleared
    /// as the chat's gateway is or is not OpenClaw; `active` still decides whether anything is drawn.
    static func setRound(_ item: UINavigationItem, _ on: Bool) {
        objc_setAssociatedObject(item, roundKey, on ? true : nil, .OBJC_ASSOCIATION_RETAIN)
    }

    /// The item's buttons stand on discs in the look: a marked page's, or the OpenClaw chat's (`setRound`).
    static func isRound(_ item: UINavigationItem) -> Bool {
        isMarked(item) || objc_getAssociatedObject(item, roundKey) != nil
    }

    /// [openclaw-look] Review 2026-12-09: marking by a page controller's identifier missed OpenClaw pages hosted under
    /// another one (Usage is "more-usage.page", Questions "openclaw-questions.page"). Every `OCPage` marks the page it
    /// stands in (`OCBarMarker`): the controller directly on a navigation stack, found up the responder chain. A stack
    /// shown as a sheet keeps its own bar (its Done and Save are not round buttons), and the Mac is never marked.
    static func markOwner(of view: UIView) {
        guard !DeviceWord.isMac else { return }
        var responder = view.next
        while let current = responder {
            if let page = current as? UIViewController, let stack = page.parent as? UINavigationController {
                guard stack.presentingViewController == nil, objc_getAssociatedObject(page.navigationItem, roleKey) == nil else { return }
                mark(page.navigationItem)
                stack.navigationBar.setNeedsLayout()
                return
            }
            responder = current.next
        }
    }

    /// The bar's ink in the look: its title and every button's glyph (the mockups' `--text-strong`, #F4F4F5 over
    /// OpenClaw's #BCBCC0 body text: kit.css). The theme's label carried most of the way to white on a dark page, to
    /// black on a light one, so the bar reads as the page's brightest words, never as switched off.
    nonisolated static let ink = UIColor { @Sendable traits in
        let label = HQPalette.label.resolvedColor(with: traits)
        let page = HQPalette.page.resolvedColor(with: traits)
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (pr, pg, pb, pa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        label.getRed(&r, green: &g, blue: &b, alpha: &a)
        page.getRed(&pr, green: &pg, blue: &pb, alpha: &pa)
        let target: CGFloat = 0.2126 * pr + 0.7152 * pg + 0.0722 * pb < 0.5 ? 1 : 0
        let keep: CGFloat = 0.15
        return UIColor(red: r * keep + target * (1 - keep), green: g * keep + target * (1 - keep),
                       blue: b * keep + target * (1 - keep), alpha: 1)
    }

    /// The glyph colour of a bar item on `item`'s bar: the bar's ink on a marked page in the look, the Desktop Look's
    /// quiet grey (`label2`) everywhere else (`DesktopBars.flattenButtons`).
    static func glyphInk(for item: UINavigationItem) -> UIColor {
        active && isRound(item) ? ink : HQPalette.label2
    }

    /// Whether the round, page-coloured bar is drawn now: the OpenClaw Look, off the Mac.
    static var active: Bool { Theme.touch(); return Theme.isDesktop && !DeviceWord.isMac }

    // MARK: Tab roots

    /// The tag of the capsule this file put behind a tab's bar buttons.
    private static let capsuleTag = 0x0C_CA_95

    /// Promoting a More page to a tab replaces its pushed-page role. A later OCBarMarker must leave
    /// the tab's shared capsule intact when SwiftUI attaches the page to a window.
    static func markTab(_ item: UINavigationItem) {
        objc_setAssociatedObject(item, roleKey, Role.tab, .OBJC_ASSOCIATION_RETAIN)
    }

    static func isTab(_ item: UINavigationItem) -> Bool { objc_getAssociatedObject(item, roleKey) as? Role == .tab }

    /// Called once per new pinned stack, after the page can resolve its navigation controller.
    static func stylePinnedPage(_ page: UIViewController) {
        let item = page.navigationItem
        guard !DeviceWord.isMac, !isTab(item), item.titleView == nil, item.leftBarButtonItems?.isEmpty != false,
              let title = item.title ?? page.title, !title.isEmpty else { return }
        markTab(item)
        item.largeTitleDisplayMode = .inline
        ListBarAppearance.pinTitle(in: page, grouped: true)
    }

    /// The tab's mockup bar is drawn now.
    static func tabActive(_ item: UINavigationItem) -> Bool { active && isTab(item) }

    /// Chats, Jobs and More fade rows under a clear bar. A pinned SwiftUI page has no edge host, so
    /// its bar covers the scrolling rows with the same page colour. Both use the system's inline title.
    static func applyTabBar(to item: UINavigationItem) {
        let appearance = UINavigationBarAppearance()
        if ListBarAppearance.owns(item) && ListBarAppearance.hasBand(item) {
            appearance.configureWithOpaqueBackground()
            appearance.backgroundColor = HQPalette.page
        } else {
            appearance.configureWithTransparentBackground()
        }
        appearance.shadowColor = .clear
        appearance.titleTextAttributes[.foregroundColor] = ink
        appearance.largeTitleTextAttributes[.foregroundColor] = ink
        item.scrollEdgeAppearance = appearance
        item.standardAppearance = appearance
        item.compactAppearance = appearance
        item.compactScrollEdgeAppearance = appearance
    }

    // MARK: Appearances

    /// Every marked page in `bar`: its appearances for the look in use (set once a change of look, not each layout).
    static func sync(_ bar: UINavigationBar) {
        let on = active
        for item in bar.items ?? [] where isMarked(item) {
            let applied = (objc_getAssociatedObject(item, appliedKey) as? Bool) ?? false
            guard applied != on else { continue }
            objc_setAssociatedObject(item, appliedKey, on, .OBJC_ASSOCIATION_RETAIN)
            if on {
                let rest = pageBar(scrolled: false)
                let scrolled = pageBar(scrolled: true)
                item.scrollEdgeAppearance = rest
                item.compactScrollEdgeAppearance = rest
                item.standardAppearance = scrolled
                item.compactAppearance = scrolled
            } else {
                item.scrollEdgeAppearance = nil
                item.compactScrollEdgeAppearance = nil
                item.standardAppearance = nil
                item.compactAppearance = nil
            }
        }
    }

    /// The page's own colour in both states: no line at rest; scrolled, a whisper line under it. Not frosted: the
    /// frost's blur lifted the scrolled bar to a grey band (#232527 over Claw's #0E0F13, review 2026-12-09), the very
    /// band the mockups do away with; rows pass under a solid bar of the page's colour as they do in the web app.
    private static func pageBar(scrolled: Bool) -> UINavigationBarAppearance {
        let appearance = ThemeChrome.solidBar(solid: true)
        appearance.backgroundEffect = nil
        appearance.backgroundColor = HQPalette.page
        appearance.shadowColor = scrolled ? DesktopFrost.whisperLine : .clear
        appearance.titleTextAttributes[.foregroundColor] = ink
        appearance.largeTitleTextAttributes[.foregroundColor] = ink
        return appearance
    }

    // MARK: Round buttons

    /// A disc behind each of the top page's bar buttons while it is marked and the look is on; none otherwise. Run
    /// after the bar laid out. Each bar item, a UIKit one (`_UIButtonBarButton`, as `ChatViewController`'s header tips
    /// read them) or a SwiftUI toolbar item, sits in its own `NavigationButtonBar.ItemWrapperView` (iOS 26): the disc
    /// goes in that wrapper, under the button.
    static func placeDiscs(in bar: UINavigationBar) {
        place(in: bar)
        // The buttons are SwiftUI-hosted views the bar's platter lays out after the bar itself, often a turn later
        // (a page just pushed has none yet): one more pass then, once per bar however many layouts ask for it.
        guard objc_getAssociatedObject(bar, pendingKey) == nil else { return }
        objc_setAssociatedObject(bar, pendingKey, true, .OBJC_ASSOCIATION_RETAIN)
        DispatchQueue.main.async { [weak bar] in
            MainActor.assumeIsolated {
                guard let bar else { return }
                objc_setAssociatedObject(bar, pendingKey, nil, .OBJC_ASSOCIATION_RETAIN)
                place(in: bar)
            }
        }
    }

    private static func place(in bar: UINavigationBar) {
        placeCapsule(in: bar)
        let wanted = active && (bar.topItem.map(isRound) ?? false)
        var buttons: [UIView] = []
        func walk(_ view: UIView) {
            for sub in view.subviews {
                if NSStringFromClass(type(of: sub)).hasSuffix("ItemWrapperView") {
                    buttons.append(sub)
                } else if sub.tag != discTag {
                    walk(sub)
                }
            }
        }
        walk(bar)
        for button in buttons {
            let disc = button.viewWithTag(discTag)
            if wanted {
                (disc as? OCBarDisc ?? addDisc(to: button)).center(in: button.bounds)
            } else {
                disc?.removeFromSuperview()
            }
        }
    }

    /// One capsule behind its trailing buttons (`markTab`), in the bar's own platter under them; gone
    /// with the look, off the tab, or while the search field stands in the buttons' place.
    private static func placeCapsule(in bar: UINavigationBar) {
        var wrappers: [UIView] = []
        var capsules: [UIView] = []
        func walk(_ view: UIView) {
            for sub in view.subviews {
                if sub.tag == capsuleTag { capsules.append(sub); continue }
                if NSStringFromClass(type(of: sub)).hasSuffix("ItemWrapperView") { wrappers.append(sub) } else { walk(sub) }
            }
        }
        walk(bar)
        // Trailing items only (a leading one, none today, keeps no capsule), each shown, every one in its own platter
        // host (iOS 26): the capsule goes in their nearest shared holder, under all of them.
        let mid = bar.bounds.midX
        let trailing = wrappers.filter { $0.convert($0.bounds, to: bar).midX > mid && !$0.isHidden && $0.alpha > 0.01 && $0.window != nil }
        guard let top = bar.topItem, tabActive(top), !trailing.isEmpty, let host = sharedHolder(of: trailing, in: bar) else {
            capsules.forEach { $0.removeFromSuperview() }
            return
        }
        let union = trailing.map { $0.convert($0.bounds, to: host) }.reduce(CGRect.null) { $0.union($1) }
        let height = min(OCLookBar.itemBox, union.height)
        let frame = CGRect(x: union.minX, y: union.midY - height / 2, width: union.width, height: height).integral
        let capsule = capsules.first { $0.superview === host } as? OCBarDisc ?? {
            let made = OCBarDisc(diameter: height)
            made.tag = capsuleTag
            host.addSubview(made)
            return made
        }()
        capsules.filter { $0 !== capsule }.forEach { $0.removeFromSuperview() }
        // Just under the lowest of the holder's children that carry a button, so nothing of the bar's covers it.
        if let lowest = host.subviews.firstIndex(where: { child in child !== capsule && trailing.contains { $0.isDescendant(of: child) } }),
           let at = host.subviews.firstIndex(of: capsule), at != lowest - 1 {
            host.insertSubview(capsule, belowSubview: host.subviews[lowest])
        }
        capsule.fill(frame)
    }

    /// The nearest view holding every one of `views`, at most `bar`.
    private static func sharedHolder(of views: [UIView], in bar: UIView) -> UIView? {
        guard var holder = views.first?.superview else { return nil }
        while !views.allSatisfy({ $0.isDescendant(of: holder) }) {
            guard holder !== bar, let up = holder.superview else { return nil }
            holder = up
        }
        return holder
    }

    private static func addDisc(to button: UIView) -> OCBarDisc {
        let disc = OCBarDisc(diameter: discDiameter)
        disc.tag = discTag
        button.insertSubview(disc, at: 0)
        return disc
    }
}

/// The round backing of an OpenClaw page's bar button: the theme's raised surface with a faint ring, never glass.
final class OCBarDisc: UIView {
    private let diameter: CGFloat

    init(diameter: CGFloat) {
        self.diameter = diameter
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        isUserInteractionEnabled = false
        layer.cornerRadius = diameter / 2
        layer.cornerCurve = .circular
        layer.borderWidth = HQShape.hairline
        autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        backgroundColor = ThemedColor.make(\.elevated)
        accessibilityElementsHidden = true
        tint()
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (disc: OCBarDisc, _: UITraitCollection) in
            disc.tint()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func tint() {
        layer.borderColor = HQPalette.label.withAlphaComponent(HQAlpha.border).resolvedColor(with: traitCollection).cgColor
    }

    /// [openclaw-look] Stretched to a capsule over `frame` (the Chats tab's three buttons).
    func fill(_ frame: CGRect) {
        if self.frame != frame {
            self.frame = frame
            layer.cornerRadius = frame.height / 2
        }
    }

    /// Centred in the button, at most as big as it.
    func center(in box: CGRect) {
        let side = min(diameter, box.width, box.height > 0 ? box.height : diameter)
        let frame = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side).integral
        if self.frame != frame {
            self.frame = frame
            layer.cornerRadius = frame.width / 2
        }
    }
}

import SwiftUI

/// Marks the page an `OCPage` stands in (`OCLookBar.markOwner`), once it is in a window.
struct OCBarMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> MarkerView { MarkerView() }
    func updateUIView(_ view: MarkerView, context: Context) {}

    final class MarkerView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { OCLookBar.markOwner(of: self) }
        }
    }
}

extension View {
    /// [openclaw-look] A SwiftUI bar item's glyph in the look: the bar's ink (`OCLookBar.ink`), as the UIKit items take
    /// it. iOS 26 draws a SwiftUI toolbar button in the system's own label colour (pure white over the page), whatever
    /// the tint. Its box is a UIKit item's 44 pt (`itemBox`): SwiftUI's own is 36 pt, so Gateway Config's discs stood
    /// 48 pt apart and 4 pt further out than Models' 56 pt (review 2026-12-09); with one box every page's discs sit
    /// alike. Unchanged with the look off and on the Mac.
    @MainActor @ViewBuilder func ocBarGlyph() -> some View {
        if OCLookBar.active {
            foregroundStyle(Color(uiColor: OCLookBar.ink))
                .frame(width: OCLookBar.itemBox, height: OCLookBar.itemBox)
                .contentShape(Rectangle())
        } else {
            self
        }
    }
}

extension ToolbarContent {
    /// [openclaw-look] A page's own SwiftUI bar item (refresh, ⋯) in the OpenClaw Look: no shared glass capsule, so it
    /// stands on its own round disc (`OCLookBar`) as the UIKit items do. Unchanged with the look off and on the Mac.
    /// Its glyph takes `ocBarGlyph()`, for the bar's ink and a UIKit item's box.
    @MainActor func ocBarItem() -> some ToolbarContent {
        sharedBackgroundVisibility(OCLookBar.active ? .hidden : .automatic)
    }
}
