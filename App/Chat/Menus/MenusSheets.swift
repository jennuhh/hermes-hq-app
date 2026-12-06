import UIKit

// Shared pieces of the menus stream's sheets (spec 1x §6, §7.3): the picker sheet frame (page sheet, medium → large on
// search, grabber, leading ✕ (the Mac: Cancel or Done), a glass page with solid rows), skeleton rows, footnote section headers, and the HUD (the app's toast).

enum MenusSheet {
    /// A picker sheet: a pick closes it, so the close leads and there is no Done (S:ui-chat/model-sheet.tsx:125).
    /// [mac] Stress test 2026-10-28 #55: `closeWord` .done for a sheet that is a list to browse (Commands): nothing in it
    /// is thrown away by closing, so the Mac says Done, not Cancel.
    /// [popup-consistency] The iPhone closes with the system's ✕ (`.close`), as Chat Info and every `ChatSheet` does:
    /// `.cancel` drew the same ✕ but VoiceOver called it Cancel, and a pick-or-close list throws nothing away.
    static func wrap(_ root: UIViewController, title: String, closeWord: UIBarButtonItem.SystemItem = .cancel) -> UINavigationController {
        root.title = title
        let cancel = UIBarButtonItem.hqClose(DeviceWord.isMac ? closeWord : .close, action: UIAction { [weak root] _ in
            guard let root else { return }
            MenusSheet.close(root) {}
        })
        cancel.accessibilityIdentifier = "sheet.cancel"
        // [mac] Stress test 2026-10-28 #55: a lone Done (Commands) sits trailing on the Mac; a picker's Cancel leads.
        if DeviceWord.isMac && closeWord != .cancel { root.navigationItem.hqPlaceClose(cancel) } else { root.navigationItem.leftBarButtonItem = cancel }
        root.navigationItem.largeTitleDisplayMode = .never
        let navigation = UINavigationController(rootViewController: root)
        SheetStyle.apply(navigation, from: nil)   // UX study #161: a form sheet in two panes
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.hqPreferLargeAtAccessibilitySizes()   // [a11y]
            sheet.selectedDetentIdentifier = .medium
            // No grabber, as every other sheet (ChatSheet.wrap; verify round 1 found the two kinds side by side).
            sheet.prefersGrabberVisible = false
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
            // [glass] On Liquid Glass at half height, rows on solid cards (the bubbles never tint a value); opaque at
            // full height and in the Desktop Look.
            sheet.hqGlassPage()
        }
        return navigation
    }

    /// The search field under the bar: stacked, never hidden, focusing it opens the sheet to large.
    static func searchController(placeholder: String, autocorrect: Bool, delegate: UISearchBarDelegate & UISearchResultsUpdating)
        -> UISearchController {
        #if targetEnvironment(macCatalyst)
        let search: UISearchController = MacCardAlignedSearch(searchResultsController: nil)   // [mac] Stress test 2026-10-28 #53
        #else
        let search = UISearchController(searchResultsController: nil)
        #endif
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        search.searchResultsUpdater = delegate
        search.searchBar.delegate = delegate
        search.searchBar.placeholder = placeholder
        search.searchBar.autocapitalizationType = .none
        if !autocorrect { search.searchBar.autocorrectionType = .no; search.searchBar.spellCheckingType = .no }
        search.searchBar.searchTextField.accessibilityIdentifier = "sheet.search"
        search.searchBar.hqSolidOnGlass()   // [glass-design] solid like the cards while the sheet sits on glass
        return search
    }

    #if targetEnvironment(macCatalyst)
    /// [mac] Stress test 2026-10-28 #53: the sheets' search field (Commands, Models, Model Prices) started 4 pt left of the
    /// cards under it, and ended 4 pt right of them. Its field is drawn 4 pt in at each end, so its edges are the cards'.
    private final class MacCardAlignedSearch: UISearchController {
        private let bar = CardAlignedBar()
        override var searchBar: UISearchBar { bar }
    }

    private final class CardAlignedBar: UISearchBar {
        static let inset: CGFloat = MacIdiom.half(4)
        override func layoutSubviews() {
            super.layoutSubviews()
            let field = searchTextField
            guard field.frame.width > 4 * Self.inset else { return }
            // From the field's own place each pass (the bar lays it out again), never compounding.
            var frame = field.frame
            if let laid = laidOut, abs(laid.minX - frame.minX) < 0.5, abs(laid.width - frame.width) < 0.5 { return }
            frame = frame.insetBy(dx: Self.inset, dy: 0)
            field.frame = frame
            laidOut = frame
        }
        private var laidOut: CGRect?
    }
    #endif

    /// Opens the sheet to its large detent (Reduce Motion: without animation).
    static func expand(_ controller: UIViewController) {
        guard let sheet = controller.navigationController?.sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
        if HQMotion.reduced {
            sheet.selectedDetentIdentifier = .large
        } else {
            sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
        }
    }

    /// Closes the whole sheet `controller` sits in, then runs `done`. Not `controller.dismiss`: with its search field
    /// active, that only ends the search (the search controller is what it presents).
    static func close(_ controller: UIViewController, then done: @escaping () -> Void) {
        let sheet = controller.navigationController ?? controller
        guard let presenter = sheet.presentingViewController else { done(); return }
        presenter.dismiss(animated: true, completion: done)
    }

    /// The topmost controller above `base` that isn't on its way out (alerts go there).
    static func top(_ base: UIViewController?) -> UIViewController? {
        var top = base
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

extension UITableView {
    /// After the rows above it changed (a star added or took away Favorites), scrolls so the row at `path` is back at
    /// `before` (its top on screen, window coordinates). Estimated heights settle as rows lay out: measure the row as
    /// drawn, move, and measure again (≤ 3 passes).
    func hqHoldRow(at path: IndexPath, onScreenAt before: CGFloat) {
        for _ in 0..<3 {
            layoutIfNeeded()
            let drawn = cellForRow(at: path).map { $0.convert($0.bounds, to: nil).minY }
            let after = drawn ?? convert(rectForRow(at: path), to: nil).minY
            let delta = after - before
            guard abs(delta) > 0.5 else { return }
            let minOffset = -adjustedContentInset.top
            let maxOffset = max(minOffset, contentSize.height - bounds.height + adjustedContentInset.bottom)
            let target = min(maxOffset, max(minOffset, contentOffset.y + delta))
            guard abs(target - contentOffset.y) > 0.25 else { return }
            contentOffset.y = target
        }
    }
}

/// A loading row: one bar of a given width in the one placeholder (`HQSkeleton`), VoiceOver silent (the table
/// announces "Loading …").
final class MenusSkeletonCell: UITableViewCell {
    static let reuse = "menus.skeleton"
    private let skeleton = HQSkeletonView()
    private lazy var bar = skeleton.addBar()
    private var fraction: CGFloat = 0.5

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        contentView.addSubview(skeleton)
        _ = bar
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func configure(fraction: CGFloat) {
        self.fraction = fraction
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset = contentView.layoutMargins.left
        skeleton.frame = contentView.bounds
        bar.frame = CGRect(x: inset, y: (contentView.bounds.height - dp(16)) / 2, width: (contentView.bounds.width - 2 * inset) * fraction, height: dp(16))
        skeleton.setNeedsLayout()
    }
}

/// [design-study step 2] The menus' section headers: the one section header (`HQSectionHeaderView`), as typed in the
/// Native look (it was Footnote here alone), the desktop's capitals in the Desktop Look.
final class MenusSectionHeader: HQSectionHeaderView {
    static let reuse = "menus.header"
}

/// The HUD (S:ui-kit/hud.ts), now the app's one toast (`HQToast`): confirming something you can't see ("Moved to
/// Work"), over the screen `view` belongs to, announced. A thin forwarder kept for its many callers.
enum MenusHUD {
    /// `seconds` nil: it stays until `hide(_:)` (a "Preparing to Share…" toast that the answer takes down); the default
    /// is the toast's own clock. `atFoot` is kept for callers: every toast is at the foot now.
    @discardableResult
    static func show(_ text: String, symbol: String? = "checkmark", in view: UIView? = nil, seconds: Double? = 1.5,
                     atFoot: Bool = false) -> UIView? {
        let duration: HQToast.Duration = seconds.map { $0 == 1.5 ? .auto : .seconds($0) } ?? .untilDismissed
        return HQToast.show(text, symbol: symbol, duration: duration, over: view, identifier: "menus.hud")
    }

    static func hide(_ hud: UIView?) {
        (hud as? HQToast)?.dismiss(animated: true)
    }
}

extension UIFont {
    /// A text style's font at another weight, scaling with Dynamic Type.
    static func menusFont(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
        let base = HQFont.preferred(style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        return UIFontMetrics(forTextStyle: style).scaledFont(for: HQFont.face(ofSize: base.pointSize, weight: weight))
    }
}
