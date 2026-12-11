// [mac] Stress test 2026-10-28 #52, #53, #9, #55, #58: the Mac's one set of page tokens. Text of one role, the page's
// edges, empty and error states, and icon columns were sized page by page (footers 10 to 15 pt, empty titles 15 to
// 28, sides 16, 20 or 24, icons of every weight). Every Mac page, UIKit or SwiftUI, in both looks, reads them here.
// Sizes are HQFont styles, so they follow the look's base and UI Scale as the rest of the Mac's text does. Nothing
// here changes the iPhone or iPad: the helpers that apply them are no-ops off the Mac.

import ObjectiveC
import SwiftUI
import UIKit

/// [mac] #52: one font per text role.
@MainActor enum MacType {
    /// A page's title in its bar (the bar's own appearance draws it; see `MacWindow.pageBar`).
    /// [portal] In Portal the desktop's display face at its panel heading's size (`HQFont.barDisplayTitle`).
    static var pageTitle: UIFont { HQFont.barDisplayTitle() ?? titleWords }
    /// Words set at a title's size that are not a title (a sheet's Done): the look's text face in every look.
    static var titleWords: UIFont { HQFont.preferred(.headline).pagesWeight(.medium) }
    /// A section's header in the iOS look (the Desktop Look keeps its tracked capitals, `hqDesktopLabel`).
    static var sectionHeader: UIFont { HQFont.preferred(.subheadline).pagesWeight(.medium) }
    /// A row's title.
    static var row: UIFont { HQFont.preferred(.body) }
    /// A row's value or subtitle.
    static var value: UIFont { HQFont.preferred(.subheadline) }
    /// A section's footer and any help line under a control.
    static var footnote: UIFont { HQFont.preferred(.footnote) }
    /// An empty or error state's title and its line.
    static var emptyTitle: UIFont { HQFont.preferred(.title3).pagesWeight(.medium) }
    static var emptyBody: UIFont { HQFont.preferred(.subheadline) }
    /// An empty state's symbol: one size everywhere (was 23 to 44).
    static var emptySymbol: UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: HQFont.scaled(34), weight: .regular)
    }
    private static var cachedEmptySymbol: (scale: CGFloat, height: CGFloat)?

    /// [mac] Stress test 2026-10-28 round 9: one height for every empty state's symbol, the detail placeholder's
    /// (`sidebar.right` at `emptySymbol`). At one point size the symbols still drew 35 to 40 pt tall (Jobs' clock was 40
    /// beside the placeholder's 35), which pushed the Jobs title down beside the placeholder's in the iOS look.
    static var emptySymbolHeight: CGFloat {
        let s = HQFont.scale
        if let cached = cachedEmptySymbol, cached.scale == s { return cached.height }
        let h = ceil(UIImage(systemName: "sidebar.right", withConfiguration: emptySymbol)?.size.height ?? HQFont.scaled(34))
        cachedEmptySymbol = (s, h)
        return h
    }

    // SwiftUI twins.
    static var sectionHeaderFont: Font { Font.hq(.subheadline, weight: .medium) }
    static var rowFont: Font { Font.hq(.body) }
    static var valueFont: Font { Font.hq(.subheadline) }
    static var footnoteFont: Font { Font.hq(.footnote) }
    static var emptyTitleFont: Font { Font.hq(.title3, weight: .medium) }
    static var emptyBodyFont: Font { Font.hq(.subheadline) }
    static var emptySymbolFont: Font { Font.system(size: HQFont.scaled(34), weight: .regular) }
}

/// [mac] #53: one page inset. Sides and the gap under the bar, for More pages, sheets, search fields over cards and the
/// chat's column; and how far above the middle an empty state sits.
nonisolated enum MacInset {
    static let side: CGFloat = MacIdiom.on ? 16 : 20
    static let top: CGFloat = MacIdiom.on ? 12 : 16
    /// The gap under the bar on the Mac; `otherwise` (the page's own) elsewhere.
    static func top(otherwise: CGFloat) -> CGFloat { DeviceWord.isMac ? top : otherwise }
    /// Room above a section header in the iOS look, so the footer before it doesn't run into it (#52).
    static let headerGap: CGFloat = MacIdiom.on ? 8 : 10
    /// Empty and error states are centred this far above the middle of the space they have (#9).
    static let emptyLift: CGFloat = MacIdiom.on ? 32 : 40
    /// [mac-ten] The widest an empty state's words run before they wrap (about 430 pt on the screen at 100 %): a long
    /// line under the title is two centred lines, not one line across a wide window.
    @MainActor static var emptyMeasure: CGFloat { HQFont.scaled(480) }
}

/// [mac] #58: one symbol size and weight per context, in a fixed-width column.
@MainActor enum MacIcon {
    /// A list row's leading glyph (More, Settings hubs): the size of the row's own text, regular weight.
    static var rowSize: CGFloat { HQFont.preferred(.body).pointSize }
    static var row: UIImage.SymbolConfiguration { UIImage.SymbolConfiguration(pointSize: rowSize, weight: .regular) }
    static var rowFont: Font { Font.system(size: rowSize, weight: .regular) }
    /// The column the row glyph is centred in, so titles start at one x whatever the symbol's width.
    static var rowColumn: CGFloat { (rowSize * 1.45).rounded() }
}

/// Unified floating-canvas and gutter geometry for Mac Catalyst.
/// [breathing-room] Owner 2026-11-28: "I still don't feel like everything has proper room to breathe". The Mac draws
/// this app at 77 %, so the 16 pt rail was 12 pt on the screen, and a selected row's pill stood 6 pt from the pane's
/// edge with its content 6 pt inside it: about half of what a Mac sidebar or list leaves (Finder, Mail: about 10 and
/// 10). One rule now, in steps of 12 (`MacSpacing.lg`): the pill 12 in from the pane's edge, the content 12 inside the
/// pill, so rows, titles and the chat's column all start 24 in (about 18.5 pt on the screen).
nonisolated enum MacCanvas {
    /// Unified leading edge for list-pane titles and row content (`Bots`, `Sessions`, `Jobs`, `Tasks`).
    static let leading: CGFloat = MacIdiom.on ? 20 : 24
    /// Selection pill inset inside list panes (`leading / 2`).
    static let selectionInset: CGFloat = MacIdiom.on ? 10 : 12
    /// Whole-page tools leading edge (`Kanban` board, `Usage`, `Status`, `More`).
    static let pageLeading: CGFloat = MacInset.side
    /// Reading panes leading edge (`Chat`, `Files`, the terminal), the same 20 pt rail as lists.
    static let readingLeading: CGFloat = MacIdiom.on ? 20 : 24
    /// Top safe-area inset inside `macCanvas` so navigation bars clear the 14 pt top corner arc.
    static let topInset: CGFloat = MacIdiom.on ? 14 : 18
    /// Continuous corner radius of `macCanvas` (concentric with macOS window chrome).
    static let cornerRadius: CGFloat = MacIdiom.on ? 14 : 15
    /// Standard chrome/toolbar button target size on Mac (28 screen pt).
    static let chromeButtonSize: CGFloat = MacIdiom.on ? 28 : 36
    /// Standard in-row / tab close / accessory hit area on Mac (24 screen pt).
    static let accessoryTargetSize: CGFloat = MacIdiom.on ? 24 : 32
    /// Standard sidebar row height on Mac (32 screen pt, matching Sand menu/row rhythm).
    static let sidebarRowHeight: CGFloat = MacIdiom.on ? 32 : 37
}

/// Unified Mac spacing scale snapped to a native 2pt/4pt grid under the Mac idiom (zero 0.77× rounding drift).
nonisolated enum MacSpacing {
    static let xs2: CGFloat = 2
    static let xs: CGFloat = 4
    static let sm: CGFloat = 6
    static let md: CGFloat = 8
    static let lg: CGFloat = MacIdiom.on ? 10 : 12
    static let xl: CGFloat = MacIdiom.on ? 12 : 16
    static let xl2: CGFloat = MacIdiom.on ? 16 : 20
    static let xl3: CGFloat = MacIdiom.on ? 20 : 24
    static let xl4: CGFloat = MacIdiom.on ? 24 : 32
}

/// Unified concentric Mac corner-radius scale snapped to Sand's native radius ladder (`6 / 8 / 12 / 14 / 18`).
nonisolated enum MacRadius {
    static let chip: CGFloat = 6
    static let control: CGFloat = 8
    static let card: CGFloat = 12
    static let canvas: CGFloat = MacIdiom.on ? 14 : 15
    static let composer: CGFloat = MacIdiom.on ? 18 : 20
}

/// Unified Mac SF Symbol sizing in design points (`MacIdiom.design`) that follows UI Scale.
@MainActor enum MacGlyph {
    /// UI Scale percent factor alone (matches `MacSidebar.chrome`), cross-platform safe.
    /// [mac-idiom] In design points (`MacIdiom.design`): the sizes below were tuned on the iPad idiom's 77 %.
    static var chromeScale: CGFloat { uiScale * MacIdiom.design }
    /// The UI Scale percent alone, for sizes already in window points (saved pane widths, `MacSavedWidth`).
    static var uiScale: CGFloat { CGFloat(ThemeTable.current.state.uiScalePercent) / 100 }
    /// Leading icon in sidebar and list rows (~19.5 app pt → 15 screen pt).
    static var rowSize: CGFloat { MacIcon.rowSize }
    /// Title-bar, nav-bar, and pane-header symbols (18 app pt → 13.9 screen pt).
    static var barSize: CGFloat { (18 * chromeScale).rounded() }
    /// Chevrons, pins, locks, and secondary indicators (14.5 app pt → 11.2 screen pt).
    static var accessorySize: CGFloat { (14.5 * chromeScale).rounded() }
    /// Close `×` inside tabs and chips — floor (13 app pt → 10 screen pt).
    static var closeSize: CGFloat { (13 * chromeScale).rounded() }

    static func bar(weight: UIImage.SymbolWeight = .regular) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: barSize, weight: weight)
    }
    static func accessory(weight: UIImage.SymbolWeight = .medium) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: accessorySize, weight: weight)
    }
    static func close(weight: UIImage.SymbolWeight = .medium) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: closeSize, weight: weight)
    }

    static func barFont(weight: Font.Weight = .regular) -> Font {
        Font.system(size: barSize, weight: weight)
    }
    static func accessoryFont(weight: Font.Weight = .medium) -> Font {
        Font.system(size: accessorySize, weight: weight)
    }
    static func closeFont(weight: Font.Weight = .medium) -> Font {
        Font.system(size: closeSize, weight: weight)
    }
    static func inlineFont(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        Font.hq(style, weight: weight)
    }
}

extension View {
    /// [mac] #9: an empty or error state that fills its space sits a little above the middle, the same on every page.
    /// Elsewhere: centred, as it was.
    @ViewBuilder func hqMacEmptyPlacement() -> some View {
        #if targetEnvironment(macCatalyst)
        self.padding(.bottom, 2 * MacInset.emptyLift)
        #else
        self
        #endif
    }
}

extension View {
    /// [mac] #9: an empty or error state drawn as a row under a list's Bot picker (Messaging) stood near the top in a
    /// 380 pt row. On the Mac it takes the list's height less the picker's card, so it sits where the page's own state
    /// would; elsewhere the fixed `minHeight` it had. `above`: about how tall the rows over it are.
    /// [mac] Stress test 2026-10-28 #9 (round 2): the row draws no box in the Desktop Look either (it read as a card
    /// near the top on Messaging and Import Sessions, while the iOS look had none).
    @ViewBuilder func hqListedEmptyState(minHeight: CGFloat, above: CGFloat = 160) -> some View {
        #if targetEnvironment(macCatalyst)
        self.modifier(MacListedEmptyHeight(minHeight: minHeight, above: above))
            .listRowBackground(Color.clear)
            .hqDesktopBareRow()
        #else
        self.frame(minHeight: minHeight)
        #endif
    }

    /// [mac] Stress test 2026-10-28 round 7: tells the rows of this List how tall it is, for `hqListedEmptyState`. Inside
    /// a List a row's `containerRelativeFrame` doesn't get the list's height, so Import Sessions' state kept its 280 pt
    /// minimum and stood a third of the way down while the pages laid out without a List were centred. Elsewhere nothing.
    @ViewBuilder func hqMacListHeight() -> some View {
        #if targetEnvironment(macCatalyst)
        modifier(MacListHeightReader())
        #else
        self
        #endif
    }

    /// [mac] Stress test 2026-10-28 #9: `hqListedEmptyState` on the Mac only (a page whose iPhone layout has no
    /// fixed height for the row, as Prompts). Elsewhere nothing.
    @ViewBuilder func hqMacListedEmptyState(above: CGFloat) -> some View {
        #if targetEnvironment(macCatalyst)
        self.hqListedEmptyState(minHeight: dp(280), above: above)
        #else
        self
        #endif
    }
}

extension View {
    /// [mac] #55: a segmented control's row in a List, placed one way on every page: a section of its own with no card,
    /// edge to edge at the cards' width in both looks (round 7: no Desktop Look outline round it). Elsewhere the row
    /// keeps the insets its page gave it (`otherwise`).
    /// The Desktop Look on the iPhone and iPad takes the same bare row (owner 2026-11-19: Bot Info's tabs sat in an
    /// outlined card, a box in a box).
    @ViewBuilder func hqSegmentRow(otherwise insets: EdgeInsets) -> some View {
        if DeviceWord.isMac || Theme.isDesktop {
            // [mac] Stress test 2026-10-28 round 7: the Desktop Look outlined the segments' section as a card, so the
            // bordered strip sat in a second bordered frame (Import Sessions; Command Center while it had tabs). The row is now bare in
            // both looks: the strip stands on the page at the cards' width, as the iOS look's does.
            self.listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: dp(4), trailing: 0))
                .hqDesktopBareRow()
        } else {
            self.listRowBackground(Color.clear).listRowInsets(insets)
        }
    }
}

extension UIListContentConfiguration {
    /// [mac] Stress test 2026-10-28 #52: a UIKit list's section header (More, its search results, Artifacts, Kanban,
    /// the Models and Commands sheets, the slash drawer) in the iOS look on the Mac: the section-header token in
    /// label-2, as typed, so the UIKit headers match the SwiftUI pages' (`DesktopLayout`). The Desktop Look keeps its
    /// tracked capitals; the iPhone and iPad keep each header as it was.
    @MainActor func hqMacSectionHeader() -> UIListContentConfiguration {
        guard DeviceWord.isMac, !Theme.isDesktop, attributedText == nil else { return self }
        var copy = self
        copy.textProperties.font = MacType.sectionHeader
        copy.textProperties.color = HQPalette.label2
        copy.textProperties.transform = .none
        return copy
    }
}

/// [mac] #52: a SwiftUI section footer. On the Mac the footnote token (a hosted page's default font is the scaled
/// body, which made footers as big as the rows above them); elsewhere its content as it was.
struct HQSectionFooter<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if targetEnvironment(macCatalyst)
        // [mac] Stress test 2026-10-28 #106: in the Desktop Look the look's own secondary text (kept at 4.5:1 or better
        // on its page, `ThemeResolver.desktop`), not the system's dimmer grey on near-black.
        // [mac] Stress test 2026-10-28 round 8: the iOS look too. The system's footer grey was 117 on the 236 page,
        // 3.9:1; the look's secondary label colour reads at about 7:1 there. HQPalette is unchanged, as is the iPhone.
        let _ = Theme.touch()
        content.font(Font.hqDetail).foregroundStyle(Color.hqDetail)   // [portal] the desktop's description in Portal
        #else
        // [ui-sizing] A footnote, not the page's scaled body (`HQListText`): iOS's own at a UI Scale, the look's in the
        // Desktop Look; nothing set at 100 % in the iOS look.
        // [theme-audit] Always render section footers in the active skin's contrast-checked secondary ink.
        let _ = Theme.touch()
        content
            .font(HQListText.scaledRoot ? (Theme.isDesktop ? .hqDetail : HQListText.footer) : nil)   // [portal] as the Mac's
            .foregroundStyle(Color.hqDetail)
        #endif
    }
}

/// [mac] Stress test 2026-10-28 round 7: a list's empty state and the detail pane's placeholder beside it put their
/// titles 9 to 18 pt apart: the placeholder holds its title at `MacInset.emptyLift` above the middle, the lists centred
/// their whole symbol-title-text stack, so a two-line text or a button moved the list's title. On the Mac a list's
/// state now holds its title there too. `parts`: the room above the title (the symbol and its gap), the title's height
/// and the room under it (the text, buttons) at `width`, from the configuration's own fonts and gaps.
@MainActor enum MacEmptyTitle {
    static func parts(_ config: UIContentUnavailableConfiguration, width: CGFloat) -> (above: CGFloat, title: CGFloat, below: CGFloat) {
        func height(_ text: String?, _ font: UIFont) -> CGFloat {
            guard let text, !text.isEmpty, width > 0 else { return 0 }
            let box = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                      options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                      attributes: [.font: font], context: nil)
            return ceil(box.height)
        }
        var above: CGFloat = 0
        if let image = config.image {
            let sized = config.imageProperties.preferredSymbolConfiguration.flatMap { image.applyingSymbolConfiguration($0) } ?? image
            // [mac] Stress test 2026-10-28 round 9: as tall as the state draws it, under its maximum height.
            let most = config.imageProperties.maximumSize.height
            above = ceil(most > 0 ? min(sized.size.height, most) : sized.size.height) + config.imageToTextPadding
        }
        let title = height(config.text, config.textProperties.font)
        var below: CGFloat = 0
        var secondary = height(config.secondaryText, config.secondaryTextProperties.font)
        if secondary == 0, let styled = config.secondaryAttributedText, width > 0 {   // [mac-ui-issues] Tiles' how-to lines
            secondary = ceil(styled.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                                 options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil).height)
        }
        if secondary > 0 { below += config.textToSecondaryTextPadding + secondary }
        if config.button.title != nil {
            let button = config.button
            below += config.textToButtonPadding + ceil(UIButton(configuration: button).hqPad().intrinsicContentSize.height)
        }
        if config.secondaryButton.title != nil {
            let button = config.secondaryButton
            below += config.buttonToSecondaryButtonPadding + ceil(UIButton(configuration: button).hqPad().intrinsicContentSize.height)
        }
        return (above, title, below)
    }

    /// A list's own `contentUnavailableConfiguration` (centred by the system in its view's safe area less its margins),
    /// with top and bottom margins that put its title's middle `MacInset.emptyLift` above the safe area's middle, as the
    /// placeholder's is. The margins start from a fresh configuration's, so placing it again changes nothing.
    static func placed(_ config: UIContentUnavailableConfiguration, in view: UIView) -> UIContentUnavailableConfiguration {
        let base = UIContentUnavailableConfiguration.empty().directionalLayoutMargins
        var copy = config
        // [mac] Stress test 2026-10-28 round 9: the text runs the list's width less the rows' side room (20), not the
        // state's own 24 a side: "Jobs run a prompt on a schedule." needed 273 of a laptop pane's 272 and wrapped to
        // leave "a schedule." alone.
        // [Mac AAA 2026-11-17] …and no wider than the empty states' one measure, centred (`MacEmptyMeasure`).
        let side = MacEmptyMeasure.side(in: view.bounds.inset(by: view.safeAreaInsets).width, least: MacInset.side)
        copy.directionalLayoutMargins.leading = side
        copy.directionalLayoutMargins.trailing = side
        let margins = copy.directionalLayoutMargins
        let width = view.bounds.inset(by: view.safeAreaInsets).width - margins.leading - margins.trailing
        let parts = parts(copy, width: width)
        // The margins box's middle sits (top − bottom) / 2 below the safe area's, and the title's middle sits
        // (above − below) / 2 below the box's; together they come to −lift.
        let gap = parts.below - parts.above - 2 * MacInset.emptyLift
        copy.directionalLayoutMargins.top = base.top + max(0, gap)
        copy.directionalLayoutMargins.bottom = base.bottom + max(0, -gap)
        return copy
    }
}

/// [Mac AAA 2026-11-17] One measure for every empty state on the Mac. The SwiftUI states and Artifacts' state cell
/// wrapped at `MacInset.emptyMeasure`; every UIKit `UIContentUnavailableConfiguration` ran its one long line across the
/// whole pane ("Can't Reach Hermes" beside the bots: 760 pt of words in a wide window). Whoever set the state, its
/// view now keeps it to the measure, centred: the side margins grow to `(width − measure) / 2` and never shrink below
/// the page's own. Installed at launch on the Mac (`UIContentUnavailableView.layoutSubviews`, exchanged on that class
/// alone).
@MainActor enum MacEmptyMeasure {
    private static var installed = false
    fileprivate static let marginsKey = malloc(1)!

    /// The side margin that keeps a state `MacInset.emptyMeasure` wide in `width`, and at least `least`.
    static func side(in width: CGFloat, least: CGFloat) -> CGFloat {
        max(least, ((width - MacInset.emptyMeasure) / 2).rounded(.down))
    }

    static func install() {
        #if targetEnvironment(macCatalyst)
        guard !installed else { return }
        installed = true
        let type: AnyClass = UIContentUnavailableView.self
        let selector = #selector(UIView.layoutSubviews), hook = #selector(UIContentUnavailableView.hqMeasureLayoutSubviews)
        guard let original = class_getInstanceMethod(type, selector), let replacement = class_getInstanceMethod(type, hook) else { return }
        // Added on the class itself first, so UIView's own is never swapped for every view.
        if class_addMethod(type, selector, method_getImplementation(replacement), method_getTypeEncoding(replacement)) {
            class_replaceMethod(type, hook, method_getImplementation(original), method_getTypeEncoding(original))
        } else if let own = class_getInstanceMethod(type, selector) {
            method_exchangeImplementations(own, replacement)
        }
        #endif
    }
}

#if targetEnvironment(macCatalyst)
extension UIContentUnavailableView {
    @objc fileprivate func hqMeasureLayoutSubviews() {
        if bounds.width > 0, let config = configuration as? UIContentUnavailableConfiguration {
            let now = config.directionalLayoutMargins
            // [page's leading, page's trailing, leading set here, trailing set here]: a configuration whose sides aren't
            // the ones set here was set since, by its page, and its sides are the page's own.
            var kept = objc_getAssociatedObject(self, MacEmptyMeasure.marginsKey) as? [CGFloat] ?? []
            if kept.count != 4 || kept[2] != now.leading || kept[3] != now.trailing {
                kept = [now.leading, now.trailing, now.leading, now.trailing]
            }
            let width = bounds.inset(by: safeAreaInsets).width
            kept[2] = MacEmptyMeasure.side(in: width, least: kept[0])
            kept[3] = MacEmptyMeasure.side(in: width, least: kept[1])
            objc_setAssociatedObject(self, MacEmptyMeasure.marginsKey, kept, .OBJC_ASSOCIATION_RETAIN)
            if kept[2] != now.leading || kept[3] != now.trailing {
                var copy = config
                copy.directionalLayoutMargins.leading = kept[2]
                copy.directionalLayoutMargins.trailing = kept[3]
                configuration = copy
            }
        }
        hqMeasureLayoutSubviews()
    }
}
#endif

extension UIViewController {
    /// [mac] Round 7: places the page's empty state's title as the detail placeholder's (`MacEmptyTitle.placed`). Call
    /// from `viewDidLayoutSubviews`; nothing off the Mac or without a state.
    func hqPlaceMacEmptyTitle() {
        // [backdrop-cards] A state wrapped for Soft Cards is placed inside its wrapper, and stays wrapped.
        let wrapped = contentUnavailableConfiguration is BackdropStateConfiguration
        guard DeviceWord.isMac, view.bounds.width > 0,
              let config = BackdropState.unwrap(contentUnavailableConfiguration) as? UIContentUnavailableConfiguration else { return }
        let placed = MacEmptyTitle.placed(config, in: view)
        guard placed.directionalLayoutMargins != config.directionalLayoutMargins else { return }
        contentUnavailableConfiguration = wrapped ? BackdropStateConfiguration(inner: placed) : placed
    }
}

#if targetEnvironment(macCatalyst)
private struct MacListHeightKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// [mac] Round 7: the height of the List this row is in, when the page measured it (`hqMacListHeight`); 0 otherwise.
    var hqMacListHeight: CGFloat {
        get { self[MacListHeightKey.self] }
        set { self[MacListHeightKey.self] = newValue }
    }
}

private struct MacListHeightReader: ViewModifier {
    @State private var height: CGFloat = 0
    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .environment(\.hqMacListHeight, height)
    }
}

/// [mac] Round 7: an empty state's row as tall as the List's room under the rows above it (`above`), when the List said
/// its height; else the container-relative frame it had.
private struct MacListedEmptyHeight: ViewModifier {
    var minHeight: CGFloat
    var above: CGFloat
    @Environment(\.hqMacListHeight) private var list

    func body(content: Content) -> some View {
        if list > 0 {
            content.frame(height: max(minHeight, list - above))
        } else {
            content.containerRelativeFrame(.vertical) { height, _ in max(minHeight, height - above) }
        }
    }
}
#endif

/// [mac-message-box] The Mac message box's surface in the iOS look (owner 2026-11-11: "the lines and shadows aren't
/// done right"; see `ComposerView.macPlainBox`). The page one step lighter (darker in light), opaque, so the chat
/// under it never shows through; one line all round, in the label at a tenth; no shadow, no glass.
nonisolated enum MacMessageBox {
    static let radius: CGFloat = MacIdiom.on ? 18 : 20
    /// How far the words drop so their capitals stand on the middle line of the ☰, +, model name and mic.
    static let textDrop: CGFloat = MacIdiom.on ? 2 : 3
    static let fill = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark
            ? ChatPalette.elevated.resolvedColor(with: traits)
            : HQPalette.lifted.resolvedColor(with: traits)
    }
    static let line = UIColor { @Sendable traits in
        ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.10 : 0.12)
    }
    /// [Mac AAA 2026-11-16] Under the pointer: half a step up from the resting line, short of typing's.
    static let lineHover = UIColor { @Sendable traits in
        ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.16 : 0.18)
    }
    static let lineTyping = UIColor { @Sendable traits in
        ChatPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.22 : 0.24)
    }

    /// The box's filled circle (Talk, Send, Stop): the iPhone's 36 pt circle in its 44 pt bar, here in a 54 pt row.
    static let circle: CGFloat = MacIdiom.pt(36)
    /// [mac-talk-glyph] Talk's waveform, the iPhone's symbol (17 pt in its 36 pt circle), a little larger because the
    /// Mac draws the app at 77 %.
    static let talkSymbol: CGFloat = MacIdiom.pt(19)

    /// `a` with `share` of `b` laid over it, opaque.
    static func mix(_ a: UIColor, _ b: UIColor, _ share: CGFloat) -> UIColor {
        var (ar, ag, ab, aa): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (br, bg, bb, ba): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard a.getRed(&ar, green: &ag, blue: &ab, alpha: &aa), b.getRed(&br, green: &bg, blue: &bb, alpha: &ba) else { return a }
        return UIColor(red: ar + (br - ar) * share, green: ag + (bg - ag) * share, blue: ab + (bb - ab) * share, alpha: 1)
    }
}
