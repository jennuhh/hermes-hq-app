// [mac-ui-issues] Owner 2026-11-09 ("really refine the app"): the sidebar's places didn't agree on where a page's
// title goes. Sessions, Jobs, Kanban, Artifacts and More lead the bar with it (a tab's inline title); the Tools made
// from More's rows (Files, Changes, Tiles, Tasks, Status & Maintenance, Marketplace, Terminal, Usage…) are pushed-page
// classes standing as a place's first page, so theirs sat in the middle of the bar. A place's first page now leads
// the bar with its title too. Not the inline large title: that one moves to the middle once rows scroll under the bar
// unless the page pins it (`ListBarAppearance.pinTitle`), which these pages don't.

#if targetEnvironment(macCatalyst)
import UIKit

@MainActor
enum MacPlaceTitle {
    private static var markKey: UInt8 = 0
    private static var watchKey: UInt8 = 0

    /// `page` is a sidebar place's first page: its title leads the bar when it first shows.
    static func mark(_ page: UIViewController) {
        objc_setAssociatedObject(page, &markKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Before a place's first page shows. The page's own bar is made by then (its view is loaded here), so a page with
    /// leading buttons or a title view of its own keeps them.
    static func leadIfMarked(_ page: UIViewController) {
        guard objc_getAssociatedObject(page, &markKey) != nil else { return }
        lead(page)
    }

    /// [mac-ui-issues] A page of the Settings window (the right side's stack): its title leads the bar too, after Back
    /// on a page a row opened, as System Settings names its pages. Settings in the main window's pane keeps the app's
    /// pushed-page title.
    static func leadInSettingsPane(_ page: UIViewController, in stack: UINavigationController) {
        guard stack.parent is SettingsRootController || stack is MacSettingsNavigationController else { return }
        lead(page, afterBack: stack.viewControllers.first !== page)
    }

    /// [Mac UI check 2026-11-13] V17, owner: "Unify". Every page of the main window leads its bar with its title, as
    /// the places and the Settings window do: a page opened in the right pane (Capabilities, Gateway, Passwords…) at
    /// the left, and a page pushed over another after Back ("‹ Capabilities  Skills"), not centred. A chat keeps its
    /// own centred header (the bot and its model), and a page with a title view or leading buttons of its own keeps them.
    static func leadPage(_ page: UIViewController, in stack: UINavigationController) {
        guard !(stack.parent is SettingsRootController), !(stack is MacSettingsNavigationController), !(page is ChatViewController),
              !(page is DetailPlaceholderViewController) else { return }
        let root = stack.viewControllers.first === page
        if root {
            // A tab's first page leads by its own inline title or `mark`; the right pane's first page leads here.
            guard stack is DetailNavigationController else { return }
            lead(page)
        } else {
            lead(page, afterBack: true)
        }
    }

    private final class LeadWatch {
        let observations: [NSKeyValueObservation]
        let leading: NSLayoutConstraint
        init(observations: [NSKeyValueObservation], leading: NSLayoutConstraint) {
            self.observations = observations
            self.leading = leading
        }
    }

    private static func lead(_ page: UIViewController, afterBack: Bool = false) {
        if let existing = objc_getAssociatedObject(page, &watchKey) as? LeadWatch {
            page.navigationItem.leftItemsSupplementBackButton = afterBack
            existing.leading.constant = afterBack ? dp(2) : max(0, MacCanvas.pageLeading - dp(10))
            return
        }
        page.loadViewIfNeeded()
        let item = page.navigationItem
        guard item.titleView == nil, item.leftBarButtonItems?.isEmpty ?? true, item.largeTitleDisplayMode != .inline else { return }
        item.leftItemsSupplementBackButton = afterBack
        let label = PlaceTitleLabel()
        label.font = MacType.pageTitle
        label.textColor = HQPalette.label
        label.adjustsFontForContentSizeCategory = true
        label.text = item.title ?? page.title
        label.accessibilityTraits = .header
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Whole-page tools align to `MacCanvas.pageLeading` (20 pt); UIKit starts bar items ~10 pt from the edge.
        let box = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        let leading = label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: afterBack ? dp(2) : max(0, MacCanvas.pageLeading - dp(10)))
        NSLayoutConstraint.activate([
            leading,
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            label.topAnchor.constraint(equalTo: box.topAnchor),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        let lead = UIBarButtonItem(customView: box)
        lead.hidesSharedBackground = true   // words on the bar, not a glass button
        item.leftBarButtonItem = lead
        item.titleView = UIView()           // the middle of the bar stays empty; `title` still names the page (Back, VoiceOver)
        // A page that renames itself (Gateway → Gateways, a folder) renames the label.
        let watch = [item.observe(\.title, options: [.new]) { [weak label, weak page] item, _ in
            MainActor.assumeIsolated { label?.text = item.title ?? page?.title}
        }, page.observe(\.title, options: [.new]) { [weak label, weak item] page, _ in
            MainActor.assumeIsolated { label?.text = item?.title ?? page.title}
        }]
        objc_setAssociatedObject(page, &watchKey, LeadWatch(observations: watch, leading: leading), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}

/// A place's title at UI Scale: View › Make Text Bigger (or Settings › UI Scale) changed every other text and left the
/// title at the size it opened with (`adjustsFontForContentSizeCategory` follows the system's text size alone).
private final class PlaceTitleLabel: UILabel {
    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([ThemeGenerationTrait.self, UITraitPreferredContentSizeCategory.self]) { (label: PlaceTitleLabel, _) in
            label.refreshFont()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: Theme.didChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func themeChanged() { refreshFont() }

    override var text: String? { didSet { track() } }

    /// [portal] The display face's tracking (`ThemeChrome.titleAttributes`): a label's `font` carries none, so the
    /// bar's own titles were tracked and these were not. Nothing for any other font.
    private var tracked = false
    private func track() {
        guard let words = text, let font = self.font else { return }
        guard let kern = ThemeChrome.titleAttributes(font)[.kern] else {
            // Leaving Portal: the plain words again, as every other look sets them.
            if tracked { tracked = false; attributedText = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: textColor ?? HQPalette.label]) }
            return
        }
        tracked = true
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: textColor ?? HQPalette.label, .kern: kern]
        if let line = ThemeChrome.titleLine(font) { attributes[.paragraphStyle] = line }
        attributedText = NSAttributedString(string: words, attributes: attributes)
    }

    private func refreshFont() {
        let next = MacType.pageTitle
        guard font != next else { return }
        font = next
        track()
        invalidateIntrinsicContentSize()
        superview?.invalidateIntrinsicContentSize()
        superview?.setNeedsLayout()
    }
}
#endif
