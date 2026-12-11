// [segments] Owner 2026-12-05 (Grok Bot design study, step 2): one segmented control. `HQSegmentedPicker` is the
// standard in SwiftUI (lint holds the segmented picker style to it): iOS 26's segments with the look off, the desktop's
// outlined strip (`DesktopSegmentStrip`) with it on. `HQSegmentedTabs` lays pages' tabs out on it (whole labels,
// rows of two, a pull-down). In UIKit the twin is `HQSegmentedControl`, and every `UISegmentedControl` is drawn by
// one styler, `HQSegmentStyle` (the Desktop Look's strip, a skin's track and thumb, the UI Scale's titles).
// `TerminalTabStrip` and the Mac inspector's strips are tab bars, not segments.

import ObjectiveC
import SwiftUI
import UIKit

/// A segmented choice: iOS 26's segmented Picker with the look off; the desktop's outlined strip with it on (SwiftUI's
/// segmented Picker draws its own glass pill whatever images UIKit is given). With `keepsLabelsWhole`, or at a UI Scale,
/// UIKit's segments (`HQSegmentedControl`), whose labels are never cut and whose titles follow the scale.
struct HQSegmentedPicker<Value: Hashable>: View {
    var label: String
    var options: [(title: String, value: Value)]
    @Binding var selection: Value
    /// A tick on a new pick, whichever of the three controls draws it. False where the binding plays its own.
    var ticks: Bool
    /// [Mac UI check 2026-11-13] The desktop strip's segments each as wide as their whole label with room beside it:
    /// set where the picker is `fixedSize()` beside a row's name (it drew its labels touching, with no padding).
    var wholeLabels: Bool
    /// Every label whole in both looks: the control reports the width they need (for `ViewThatFits`), each segment
    /// as wide as its label when they don't fit equal ones (page tabs, Edit Head's choices).
    var keepsLabelsWhole: Bool
    /// An identifier for each segment of the desktop strip (UI tests find UI Scale's presets by theirs).
    var segmentIdentifier: ((Value) -> String)?

    init(_ label: String, options: [(title: String, value: Value)], selection: Binding<Value>, ticks: Bool = true,
         wholeLabels: Bool = false, keepsLabelsWhole: Bool = false, segmentIdentifier: ((Value) -> String)? = nil) {
        self.label = label
        self.options = options
        _selection = selection
        self.ticks = ticks
        self.wholeLabels = wholeLabels
        self.keepsLabelsWhole = keepsLabelsWhole
        self.segmentIdentifier = segmentIdentifier
    }

    /// The system segments' binding, with the tick the other two controls play themselves.
    private var ticking: Binding<Value> {
        Binding(get: { selection }, set: { next in
            if ticks, next != selection { Haptics.play(.selection) }
            selection = next
        })
    }

    var body: some View {
        let _ = Theme.touch()         // follows a live toggle of the look
        if Theme.isDesktop {
            DesktopSegmentStrip(options: options, selection: $selection, wholeLabels: wholeLabels || keepsLabelsWhole,
                                ticks: ticks, segmentIdentifier: segmentIdentifier)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(label)
        } else if keepsLabelsWhole || HQFont.scale != 1 {
            // [ui-sizing 2026-11-09] At a UI Scale, UIKit's segments, whose titles follow it: iOS 26's SwiftUI segmented
            // Picker keeps its 13 pt titles whatever font it is given (Chat Bubbles' Style, Marketplace).
            HQSegmentsControl(titles: options.map(\.title),
                              selected: Binding(get: { options.firstIndex { $0.value == selection } ?? UISegmentedControl.noSegment },
                                                set: { if options.indices.contains($0) { selection = options[$0].value } }),
                              fitsWhole: keepsLabelsWhole, ticks: ticks)
                .frame(height: HQFont.scaled(32))   // [ui-sizing] × UI Scale, as its titles
                .accessibilityLabel(label)
        } else {
            Picker(label, selection: ticking) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in Text(option.title).tag(option.value) }
            }
            .pickerStyle(.segmented)   // segments-ok: the standard itself
        }
    }
}

/// Tabs whose labels are never cut (3x §2, DECISION 2-a): one row while every whole label fits, else rows of two acting
/// as one control; a pull-down at accessibility sizes. Bot Info's five tabs and Theme's three ([cap-pages] Capabilities'
/// four are pages of their own since 2026-11-03).
/// [page-tabs] An odd number of tabs that doesn't fit one row is the pull-down too: rows of two would leave one alone.
struct HQSegmentedTabs<Tab: Hashable>: View {
    var tabs: [Tab]
    var title: (Tab) -> String
    @Binding var selection: Tab
    var identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            pullDown
        } else if tabs.count.isMultiple(of: 2) {
            ViewThatFits(in: .horizontal) {
                oneRow
                VStack(spacing: dp(8)) {
                    ForEach(Array(stride(from: 0, to: tabs.count, by: 2)), id: \.self) { start in
                        let pair = Array(tabs[start..<min(start + 2, tabs.count)])
                        HQSegmentedPicker(identifier, options: pair.enumerated().map { (title($0.element), $0.offset) },
                                          selection: Binding(get: { pair.firstIndex(of: selection) ?? UISegmentedControl.noSegment },
                                                             set: { if pair.indices.contains($0) { selection = pair[$0] } }),
                                          keepsLabelsWhole: true)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
            }
        } else {
            ViewThatFits(in: .horizontal) {
                oneRow
                pullDown
            }
        }
    }

    private var oneRow: some View {
        HQSegmentedPicker(identifier, options: tabs.map { (title($0), $0) }, selection: $selection, keepsLabelsWhole: true)
            .accessibilityIdentifier(identifier)
    }

    private var pullDown: some View {
        Menu {
            ForEach(tabs, id: \.self) { tab in
                Button { selection = tab } label: {
                    if tab == selection { Label(title(tab), systemImage: "checkmark") } else { Text(title(tab)) }
                }
            }
        } label: {
            HStack {
                Text(title(selection)).font(Font.hq(.body, weight: .semibold))
                Image(systemName: "chevron.up.chevron.down").font(Font.hq(.footnote))
            }
            // [page-tabs] The whole row opens it, not only its words (a tap beside them did nothing).
            .frame(maxWidth: .infinity, minHeight: dp(44), alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(identifier)
    }
}

/// The app's UIKit segmented control (`HQSegmentStyle` draws it in each look and skin), whose labels are never cut: equal segments while every label fits one, else each segment as
/// wide as its label (`apportionsSegmentWidthsByContent`, `MEM/segmented-labels-whole.md`).
final class HQSegmentedControl: UISegmentedControl {
    /// [page-tabs] The font the titles are drawn in: the control's own 13 pt (the chosen one semibold, the widest), which
    /// doesn't grow with the text size, unless one is set (the Mac's). Measured in Body was a guess that ran 15–40 % wide:
    /// Bot Info's five tabs, 304 pt in a 370 pt row, read as not fitting.
    var drawnFont: UIFont {
        (titleTextAttributes(for: .selected)?[.font] as? UIFont) ?? (titleTextAttributes(for: .normal)?[.font] as? UIFont)
            ?? HQFont.segmentedDefault
    }

    /// False: the page sets `apportionsSegmentWidthsByContent` itself (Artifacts' filter: equal segments on the Mac).
    var autoWidths = true

    override func layoutSubviews() {
        guard autoWidths else { return super.layoutSubviews() }
        let font = drawnFont
        let widest = (0..<numberOfSegments).map { (titleForSegment(at: $0) ?? "") as NSString }
            .map { $0.size(withAttributes: [.font: font]).width }.max() ?? 0
        let fits = numberOfSegments > 0 && widest + 24 <= bounds.width / CGFloat(numberOfSegments)
        if apportionsSegmentWidthsByContent == fits { apportionsSegmentWidthsByContent = !fits }
        super.layoutSubviews()
    }
}

/// [desktoplook] The UIKit segments in SwiftUI. In the Desktop Look `HQSegmentedPicker` draws the strip instead: the
/// control draws its own glass pill over any images UIKit is given, which on the look showed the chosen tab as a dark
/// smudge (owner, 2026-10-14: "it's currently black instead of, like, showing that it's selected").
private struct HQSegmentsControl: UIViewRepresentable {
    var titles: [String]
    @Binding var selected: Int
    var fitsWhole = false
    var ticks = true

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UISegmentedControl, context: Context) -> CGSize? {
        let font = (uiView as? HQSegmentedControl)?.drawnFont ?? HQFont.segmentedDefault
        // Each whole label and the control's own room around it (about 19 pt a segment on iOS 26; 24 kept to spare).
        let needed = titles.reduce(CGFloat(0)) { $0 + ($1 as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 24 }
        let height = proposal.height ?? 32
        if fitsWhole, proposal.width == nil { return CGSize(width: needed, height: height) }
        return CGSize(width: proposal.width ?? needed, height: height)
    }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = HQSegmentedControl(items: titles)
        control.apportionsSegmentWidthsByContent = true
        control.addAction(UIAction { [weak control] _ in
            guard let control else { return }
            if context.coordinator.ticks { Haptics.play(.selection) }
            context.coordinator.selected.wrappedValue = control.selectedSegmentIndex
        }, for: .valueChanged)
        control.setContentHuggingPriority(.required, for: .vertical)
        HQSegmentStyle.macTitles(control)   // [ui-sizing] its titles at the UI Scale (iOS's 13 pt at 100 %)
        return control
    }

    func updateUIView(_ control: UISegmentedControl, context: Context) {
        context.coordinator.selected = $selected
        context.coordinator.ticks = ticks
        if control.selectedSegmentIndex != selected { control.selectedSegmentIndex = selected }
        // [ui-sizing] A UI Scale change redraws the strip (`HQSegmentedPicker` reads the theme): the titles follow it.
        let before = control.titleTextAttributes(for: .normal)?[.font] as? UIFont
        HQSegmentStyle.macTitles(control)
        if (control.titleTextAttributes(for: .normal)?[.font] as? UIFont) !== before { control.setNeedsLayout(); control.invalidateIntrinsicContentSize() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(selected: $selected, ticks: ticks) }

    final class Coordinator {
        var selected: Binding<Int>
        var ticks: Bool
        init(selected: Binding<Int>, ticks: Bool) { self.selected = selected; self.ticks = ticks }
    }
}

/// The one styler of every `UISegmentedControl` (the UIKit twin of `HQSegmentedPicker`). In the Desktop Look: the desktop's outlined strip (phone-ui-desktop.css, segmented): a 1 pt 4 pt-cornered
/// outline, 1 pt dividers, the chosen segment on the active-row fill. Public `UISegmentedControl` image API; the
/// appearance proxy covers controls made later, the window walk the ones on screen. Nothing in the app sets these
/// images itself, so the look going off clears them.
@MainActor enum HQSegmentStyle {
    static func setAppearance(_ desktop: Bool) {
        let proxy = UISegmentedControl.appearance()
        images(desktop).forEach { proxy.setBackgroundImage($0.image, for: $0.state, barMetrics: .default) }
        proxy.setDividerImage(desktop ? divider() : nil, forLeftSegmentState: .normal, rightSegmentState: .normal, barMetrics: .default)
        macTitles(proxy)
    }

    static func apply(_ control: UISegmentedControl, desktop: Bool) {
        images(desktop).forEach { control.setBackgroundImage($0.image, for: $0.state, barMetrics: .default) }
        control.setDividerImage(desktop ? divider() : nil, forLeftSegmentState: .normal, rightSegmentState: .normal, barMetrics: .default)
        macTitles(control)
    }

    /// [mac] The segments' own 13 pt titles carry no UI Scale, the Mac's text size: in either look they came out
    /// smaller than the rows under them (stress test 2026-10-28: Capabilities, Import Sessions, Command Center while it had tabs).
    static func macTitles(_ control: UISegmentedControl) {
        #if targetEnvironment(macCatalyst)
        for state in [UIControl.State.normal, .selected] {
            var attributes = control.titleTextAttributes(for: state) ?? [:]
            // [type] One weight: the thumb shows the choice (as AppKit's segments). [primary-look] 13 pt on the
            // screen in both looks: the literal 13 is × 1.3 in the Desktop Look but × 1.15 in the primary look, where
            // the segments (the inspector's Info | Steps | Files | Helpers, Preview | Source) came out at 11.5 pt,
            // smaller than the same control in the look the owner uses least (2026-11-16).
            let size = 13 * 1.3 * MacIdiom.design / max(ThemeState.macBase(desktopLook: Theme.isDesktop), 0.01)   // [mac-idiom] 13 pt on the screen in both idioms
            // [mac-polish-1209] The Desktop Look's chosen title semibold: its old one-weight titles left the choice to a
            // thumb nobody could see (about 1.05:1 in dark). The iOS look keeps the system's thumb and one weight.
            let weight: UIFont.Weight = Theme.isDesktop && state == .selected ? .semibold : .regular
            attributes[.font] = HQFont.system(ofSize: size, weight: weight)
            if Theme.isDesktop {
                let current = attributes[.foregroundColor] as? UIColor
                if current == nil || ownInk(current) {
                    attributes[.foregroundColor] = state == .selected ? chosenInk : HQPalette.label2
                }
            } else if ownInk(attributes[.foregroundColor] as? UIColor) {
                attributes[.foregroundColor] = nil
            }
            control.setTitleTextAttributes(attributes, for: state)
        }
        #else
        // [ui-sizing 2026-11-09] The iPhone and iPad too, now that UI Scale reaches the iOS look: at 150 % the segments
        // (Edit Bot's Head / Upload, Chat Bubbles' Style, Tasks' To Do / Ideas…) stayed 13 pt under 25 pt rows. At 100 %
        // in the iOS look iOS's own titles stay. A control that set a font of its own (Artifacts' filter) keeps it.
        let scaled = Theme.isDesktop || HQFont.scale != 1
        for state in [UIControl.State.normal, .selected] {
            var attributes = control.titleTextAttributes(for: state) ?? [:]
            let own = (attributes[.font] as? UIFont).map { !ScaledTitles.marked($0) } ?? false
            if !own {
                attributes[.font] = scaled ? ScaledTitles.mark(HQFont.system(ofSize: 13, weight: state == .selected ? .semibold : .medium)) : nil
            }
            if Theme.isDesktop {
                let current = attributes[.foregroundColor] as? UIColor
                if current == nil || ownInk(current) {
                    attributes[.foregroundColor] = state == .selected ? chosenInk : HQPalette.label2
                }
            } else if ownInk(attributes[.foregroundColor] as? UIColor) {
                attributes[.foregroundColor] = nil
            }
            control.setTitleTextAttributes(attributes, for: state)
        }
        #endif
    }

    /// [portal] The chosen segment is the desktop's selected tab: its brand fill under the ink on it, in both modes
    /// (portal-page-header.css:427-432; measured #0000F2 in dark, desktop-05a). Every other state: the look's thumb.
    static var brandThumb: Bool { ThemeTable.current.state.isPortalDesktop }
    private static var chosenInk: UIColor { brandThumb ? HQPalette.onTintFill : HQPalette.label }
    /// A title colour `macTitles` set itself (a page's own colour is left alone).
    private static func ownInk(_ colour: UIColor?) -> Bool {
        colour === HQPalette.label || colour === HQPalette.label2 || colour === HQPalette.onTintFill
    }

    /// [ui-sizing] The fonts `macTitles` set, told apart from a font a page gave its control.
    private enum ScaledTitles {
        nonisolated(unsafe) static var made: [UIFont] = []   // held, so an identity is never reused
        static func mark(_ font: UIFont) -> UIFont {
            if !made.contains(where: { $0 === font }) { made.append(font) }
            return font
        }
        static func marked(_ font: UIFont) -> Bool { made.contains { $0 === font } }
    }

    private static func images(_ desktop: Bool) -> [(image: UIImage?, state: UIControl.State)] {
        guard desktop else { return [(nil, .normal), (nil, .selected), (nil, .highlighted)] }
        #if targetEnvironment(macCatalyst)
        // [mac-polish-1209] The Mac's Desktop Look: a soft track with no outline on every cell, and a real thumb for the
        // chosen one. The press tint it had read about 1.05:1 against the rest in dark (UI Scale's 100 %), the strip a
        // row of empty outlined boxes. The iPhone keeps the outlined strip.
        return [(box(fill: desktopTrack, stroke: nil), .normal),
                (brandThumb ? box(fill: HQPalette.tintFill, stroke: nil) : box(fill: desktopThumb, stroke: desktopThumbEdge), .selected),
                (box(fill: desktopTrackPressed, stroke: nil), .highlighted)]
        #else
        return [(box(fill: .clear), .normal), (box(fill: brandThumb ? HQPalette.tintFill : HQPalette.cellPressed), .selected),
                (box(fill: HQPalette.cellPressed), .highlighted)]
        #endif
    }

    /// [mac-polish-1209] The Desktop Look's segment track: the ink at 6 % in dark, 15 % in light (over a white card about
    /// 217 grey, so the white thumb stands about 1.4:1 off it, as AppKit's light segments). Also for `DesktopSegmentStrip`.
    static let desktopTrack = UIColor { @Sendable traits in
        HQPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.06 : 0.15)
    }
    /// A pressed segment that isn't the chosen one: a step deeper than the track.
    static let desktopTrackPressed = UIColor { @Sendable traits in
        HQPalette.label.resolvedColor(with: traits).withAlphaComponent(traits.userInterfaceStyle == .dark ? 0.11 : 0.22)
    }
    /// The chosen segment: the ink at 24 % in dark (about 1.7:1 off the track on the dark card), the card itself in light
    /// (white on the grey track).
    static let desktopThumb = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark
            ? HQPalette.label.resolvedColor(with: traits).withAlphaComponent(0.24)
            : HQPalette.card.resolvedColor(with: traits)
    }
    /// The light thumb's one hairline, so white on light grey keeps a crisp edge; none in dark, where the fill shows it.
    static let desktopThumbEdge = UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? .clear : ChatPalette.strokeSecondary.resolvedColor(with: traits)
    }

    /// A resizable outlined box, light and dark variants in one asset. Size and cap insets grow with `DesktopRows.radius`
    /// so corners above 4 pt never distort inside a 32 pt segmented control.
    /// [mac-polish-1209] `stroke` nil (or clear) draws the fill alone, to the image's whole-pixel edges (the Mac's segment track).
    static func box(fill: UIColor, stroke: UIColor? = ChatPalette.strokeSecondary, height: CGFloat = 11) -> UIImage {
        let radius = min(DesktopRows.controlRadius, 14)
        let cap = max(5, ceil(radius) + 1)
        let side = max(height, cap * 2 + 1)
        return dynamic { traits in
            let size = CGSize(width: side, height: side)
            return UIGraphicsImageRenderer(size: size).image { _ in
                // A clear edge (the dark thumb's) counts as none, so its fill isn't pulled half a pixel in.
                let edge = stroke?.resolvedColor(with: traits)
                let drawn = edge.flatMap { $0.cgColor.alpha > 0 ? $0 : nil }
                let inset: CGFloat = drawn == nil ? 0 : 0.5
                let path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset), cornerRadius: radius)
                fill.resolvedColor(with: traits).setFill(); path.fill()
                if let drawn {
                    drawn.setStroke(); path.lineWidth = HQShape.hairline; path.stroke()
                }
            }.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
        }
    }

    private static func divider() -> UIImage {
        dynamic { traits in
            UIGraphicsImageRenderer(size: CGSize(width: 1, height: 11)).image { context in
                ChatPalette.strokeSecondary.resolvedColor(with: traits).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 1, height: 11))
            }
        }
    }

    static func dynamic(_ draw: (UITraitCollection) -> UIImage) -> UIImage {
        let light = UITraitCollection(userInterfaceStyle: .light), dark = UITraitCollection(userInterfaceStyle: .dark)
        let asset = UIImageAsset()
        asset.register(draw(light), with: light)
        asset.register(draw(dark), with: dark)
        return asset.image(with: UITraitCollection.current)
    }

    // MARK: A skin

    /// [skin-segments] Owner 2026-11-02 (Theme's Themes / Chats / Backgrounds on a coloured skin): "The top tabs are not
    /// themed." A segmented control (the page tabs, SwiftUI's segmented pickers) drew iOS's grey track and pill on the skin's
    /// page. With a skin that paints its own page and the Desktop Look off, the track is the skin's card and the chosen
    /// segment lifted from it as iOS's is (its card in light; in the dark a fifth of the way to the skin's ink, where the
    /// pressed card read as no pill at all), in the skin's ink; otherwise iOS's own. Set as a control joins a window and
    /// again when the theme changes under it.
    private static let skinWatchedKey = malloc(1)!
    private static let trackFill = UIColor { @Sendable traits in
        let card = HQPalette.card.resolvedColor(with: traits)
        guard traits.userInterfaceStyle != .dark else { return card }
        // In light mode, step the track softly toward the skin's ink so the `card`-coloured selected thumb visibly lifts off it.
        let ink = HQPalette.label.resolvedColor(with: traits)
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), (ir, ig, ib, ia) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        card.getRed(&r, green: &g, blue: &b, alpha: &a); ink.getRed(&ir, green: &ig, blue: &ib, alpha: &ia)
        return UIColor(red: r + (ir - r) * 0.08, green: g + (ig - g) * 0.08, blue: b + (ib - b) * 0.08, alpha: 1)
    }
    private static let chosenFill = UIColor { @Sendable traits in
        let card = HQPalette.card.resolvedColor(with: traits)
        guard traits.userInterfaceStyle == .dark else { return card }
        let ink = HQPalette.label.resolvedColor(with: traits)
        var (r, g, b, a) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0)), (ir, ig, ib, ia) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        card.getRed(&r, green: &g, blue: &b, alpha: &a); ink.getRed(&ir, green: &ig, blue: &ib, alpha: &ia)
        return UIColor(red: r + (ir - r) * 0.2, green: g + (ig - g) * 0.2, blue: b + (ib - b) * 0.2, alpha: 1)
    }

    static func skin(_ control: UISegmentedControl) {
        if objc_getAssociatedObject(control, skinWatchedKey) == nil {
            objc_setAssociatedObject(control, skinWatchedKey, true, .OBJC_ASSOCIATION_RETAIN)
            control.registerForTraitChanges([ThemeGenerationTrait.self]) { (control: UISegmentedControl, _) in skin(control) }
        }
        let skinned = SkinListCards.skinned(control.traitCollection)
        let track: UIColor? = skinned ? trackFill : nil
        if control.backgroundColor != track { control.backgroundColor = track }
        let chosen: UIColor? = skinned ? chosenFill : nil
        if control.selectedSegmentTintColor != chosen { control.selectedSegmentTintColor = chosen }
        for state in [UIControl.State.normal, .selected] {
            var attributes = control.titleTextAttributes(for: state) ?? [:]
            let ink: UIColor? = skinned ? (state == .selected ? HQPalette.label : HQPalette.label2) : nil
            guard (attributes[.foregroundColor] as? UIColor) != ink else { continue }
            attributes[.foregroundColor] = ink
            control.setTitleTextAttributes(attributes, for: state)
        }
    }
}
