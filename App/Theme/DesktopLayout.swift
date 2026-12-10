// desktoplook2: the Desktop Look's LAYOUT (spec 3x-desktoplook §5; the web's v2/v3, phone-ui-desktop.css:139-375,
// owner-approved on web builds 100–105). One place for the desktop's metrics, its press and lift, its section label
// and its outlined box, so every screen draws them alike. Every helper here is only reached when `Theme.isDesktop`;
// with the look off the callers keep their own iOS code path untouched.

import ObjectiveC
import SwiftUI
import UIKit

/// A list's side margin: its rows, captions and headers start and end this far from the list's edges.
/// 24 pt on Mac (`MacCanvas.leading`, locking list titles and rows onto one clean rail with a 12 pt selection inset);
/// 20 pt on iPhone and iPad.
nonisolated enum ListGutter {
    static var side: CGFloat {
        #if targetEnvironment(macCatalyst)
        return MacCanvas.leading
        #else
        return 20
        #endif
    }
}

nonisolated enum DesktopRows {
    /// Bots and Sessions rows, one height (phone-ui-desktop.css:272-275), × UI Scale.
    static var height: CGFloat { HQFont.scaled(roomy ? 74 : 60) }
    /// The face: a 32 pt square (the desktop sidebar's).
    static var face: CGFloat { HQFont.scaled(roomy ? 42 : 32) }
    /// Face to text.
    static var gap: CGFloat { roomy ? 12 : 10 }
    /// [desktop-density] Density › Standard in the look (Compact is the look as it was).
    static var roomy: Bool { ThemeTable.current.state.desktopRoomy }
    /// The page gutter (phone-ui-desktop.css:349).
    static var gutter: CGFloat { ListGutter.side }
    /// [top-bar-gap] Owner 2026-11-09: the extra room the first thing under a tab's bar gets in the Desktop Look on the
    /// iPhone and iPad, where the bar is a frosted band whose edge shows (pills, tiles and rows sat 4–8 pt under it).
    /// The Mac already opens its pages with the iOS look's room (stress test 2026-10-28 round 7); the iOS look's bar is
    /// clear, with nothing to crowd.
    @MainActor static var underBar: CGFloat { Theme.isDesktop && !DeviceWord.isMac ? 8 : 0 }
    /// A pressed row's box: 2 pt in from the row's top and foot, 8 pt in from its sides (phone-ui-desktop.css:330).
    /// [breathing-room] 12 on the Mac (`MacCanvas.selectionInset`): 8 was 6 pt on its screen.
    static let pressInset: NSDirectionalEdgeInsets = {
        let side: CGFloat = DeviceWord.isMac ? MacCanvas.selectionInset : 8
        return NSDirectionalEdgeInsets(top: dp(2), leading: side, bottom: dp(2), trailing: side)
    }()
    /// [desktop-radius] The Hermes Look's card/box corner radius (4 pt by default).
    static var radius: CGFloat { HQShape.desktopRadius(.card) }
    /// A button, a segmented control, a search field: the box corner, [portal] and the desktop's 3 pt control corner
    /// where its own corners are drawn (`--portal-radius-control`, app/redesign/tokens/shape.css:8;
    /// portal-controls.css:11-13, :264, :503). A stored Corners value keeps `radius`.
    static var controlRadius: CGFloat { ThemeTable.portalOwnShape ? HQShape.desktopRadius(.control) : radius }
    /// A grouped page's card: a list section's outline with the rows clipped to it (`DesktopListOutliner`,
    /// `MacSelection`), and a settings group's box. On the look's scale it is the card step, so every look draws what
    /// `radius` drew here. [portal] In Portal it is the desktop's settings card, 15 pt (`HQShape.portalRadius(.group)`:
    /// `--portal-radius-settings-card`, app/redesign/tokens/shape.css:29-30, drawn by `.portal-card`,
    /// app/redesign/page-section.css:63-70).
    static var groupRadius: CGFloat { HQShape.desktopRadius(.group) }
    /// The desktop's label (SESSIONS, WORK · 2): 11 pt semibold capitals tracked 0.08 em (phone-ui-desktop.css:74-75).
    static let labelSize: CGFloat = 11
    static let labelTracking: CGFloat = 0.08
}

@MainActor enum DesktopLayout {
    static var on: Bool { Theme.isDesktop }

    /// A list row's background in the look: clear on plain lists, `ChatPalette.editor` on boxed grouped panes so panes
    /// visibly separate from the page background; pressed or selected, one flat rounded box inset in the row.
    static func rowBackground(_ state: UICellConfigurationState, filled: Bool = false) -> UIBackgroundConfiguration {
        var background = UIBackgroundConfiguration.clear()
        if state.isHighlighted || state.isSelected {
            background.backgroundColor = HQPalette.cellPressed
            if !(DeviceWord.isMac && filled) {
                background.backgroundInsets = DesktopRows.pressInset
                background.cornerRadius = DesktopRows.radius
            }
        } else if filled {
            background.backgroundColor = HQPalette.card
        }
        return background
    }

    /// A held row lifted for its menu: flat (no drop shadow), square-cornered, on the editor surface, the box the
    /// press drew. The stroke is drawn by `outlineLift`.
    static func liftParameters(for bounds: CGRect, inset: CGFloat = 8) -> UIPreviewParameters {
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = ChatPalette.editor
        let box = bounds.insetBy(dx: inset, dy: 0)
        parameters.visiblePath = UIBezierPath(roundedRect: box, cornerRadius: DesktopRows.radius)
        parameters.shadowPath = UIBezierPath()        // no iOS drop shadow
        return parameters
    }

    /// The lift's outline: a 1 pt stroke on the lifted view while its menu is up (removed with `clearLift`).
    static func outlineLift(_ view: UIView, inset: CGFloat = 8) {
        clearLift(view)
        let stroke = CAShapeLayer()
        stroke.name = liftLayerName
        stroke.path = UIBezierPath(roundedRect: view.bounds.insetBy(dx: inset + 0.5, dy: 0.5), cornerRadius: DesktopRows.radius).cgPath
        stroke.fillColor = nil
        stroke.strokeColor = ChatPalette.strokeSecondary.resolvedColor(with: view.traitCollection).cgColor
        stroke.lineWidth = HQShape.hairline
        stroke.zPosition = 1000
        view.layer.addSublayer(stroke)
    }

    static func clearLift(_ view: UIView) {
        view.layer.sublayers?.filter { $0.name == liftLayerName }.forEach { $0.removeFromSuperlayer() }
    }
    private static let liftLayerName = "hq.desktop.lift"

    /// A glass panel that draws its own Desktop Look (the chat title): ThemeChrome leaves it alone.
    static func keepOwnLook(_ view: UIVisualEffectView) {
        objc_setAssociatedObject(view, ownLookKey, true, .OBJC_ASSOCIATION_RETAIN)
    }
    static func keepsOwnLook(_ view: UIView) -> Bool { (objc_getAssociatedObject(view, ownLookKey) as? Bool) ?? false }
    private static let ownLookKey = malloc(1)!

    /// [portal] A label is words as typed in Portal, where the desktop's section name is 14 px semibold with no
    /// tracking and no capitals (`PortalChrome.wordedLabels`).
    nonisolated static var wordedLabels: Bool { ThemeTable.portalDesktop }
    /// A label's words: capitals, [portal] as typed in Portal.
    nonisolated static func labelText(_ text: String) -> String { wordedLabels ? text : text.uppercased() }
    /// A label's size before Dynamic Type: `size`, [portal] the desktop's 14 px in Portal for the look's own size.
    nonisolated static func labelSize(_ size: CGFloat = DesktopRows.labelSize) -> CGFloat {
        wordedLabels && size == DesktopRows.labelSize ? PortalChrome.labelSize : size
    }

    /// The label font (UIKit).
    static func labelFont() -> UIFont {
        HQFont.system(ofSize: HQFont.legibleLiteral(labelSize() * HQFont.dynamicRatio(nil)), weight: .semibold)
    }

    /// Attributes of the desktop's label (UIKit), for bar titles and headers. `color` nil: label 2, [portal] the
    /// section ink in Portal.
    static func labelAttributes(color: UIColor? = nil, size: CGFloat = DesktopRows.labelSize) -> [NSAttributedString.Key: Any] {
        let font = HQFont.system(ofSize: HQFont.legibleLiteral(labelSize(size) * HQFont.dynamicRatio(nil)), weight: .semibold)
        if wordedLabels { return [.font: font, .foregroundColor: color ?? HQPalette.section] }
        return [.font: font, .foregroundColor: color ?? HQPalette.label2, .kern: font.pointSize * DesktopRows.labelTracking]
    }
}

// MARK: - SwiftUI

@MainActor extension DesktopRows {
    /// [desktop-density] A row's title and preview at the density in use.
    static var titleStyle: Font.TextStyle { roomy ? .body : .callout }
    static var previewStyle: Font.TextStyle { roomy ? .subheadline : .footnote }
    static var previewLines: Int { roomy ? 2 : 1 }
    /// A Bots row's own height: fixed in Compact (as the look was); Standard's two-line preview may grow past `height`
    /// at iOS's larger text sizes, so there it is only the least.
    static var fixedHeight: CGFloat? { roomy ? nil : height }
    static var padV: CGFloat { roomy ? 8 : 0 }
}

extension View {
    /// The desktop's label: capitals, tracked, semibold, secondary colour. Look off: the view as it is.
    /// [portal] In Portal the desktop's section name: the words as typed, 14 px semibold in the section ink
    /// (`DesktopLayout.wordedLabels`).
    @ViewBuilder func hqDesktopLabel(_ on: Bool = Theme.isDesktop, size: CGFloat = DesktopRows.labelSize,
                                     color: Color? = nil) -> some View {
        if on, DesktopLayout.wordedLabels {
            self.textCase(nil)
                .font(Font.hqSystem(size: HQFont.legibleLiteral(DesktopLayout.labelSize(size) * HQFont.dynamicRatio(nil)), weight: .semibold))
                .foregroundStyle(color ?? .hqSection)
        } else if on {
            self.textCase(.uppercase)
                .font(Font.hqSystem(size: HQFont.legibleLiteral(size * HQFont.dynamicRatio(nil)), weight: .semibold))
                .tracking(HQFont.legibleLiteral(size * HQFont.dynamicRatio(nil)) * DesktopRows.labelTracking)
                .foregroundStyle(color ?? .hqLabel2)
        } else {
            self
        }
    }

    /// A 4 pt outlined box on the page (the desktop's settings fields and roster sections). Look off: unchanged.
    @ViewBuilder func hqDesktopBox(_ on: Bool = Theme.isDesktop, fill: Color = .hqPage) -> some View {
        if on {
            self.background(fill, in: RoundedRectangle(cornerRadius: DesktopRows.radius))
                .overlay(RoundedRectangle(cornerRadius: DesktopRows.radius).strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline))
        } else {
            self
        }
    }
}

extension View {
    /// `.buttonStyle(.glass)` with the look off; the desktop's outlined button with it on (`hqButton`).
    func hqGlassButtonStyle() -> some View { hqButton(.secondary, glass: true) }

    /// `.buttonStyle(.bordered)` with the look off; the desktop's outlined button with it on; the Mac's push button in
    /// both looks ([mac] stress test 2026-10-28 #55, round 6) (`hqButton`).
    func hqBorderedButtonStyle() -> some View { hqButton(.secondary) }

    /// A small action at a row's trailing edge (Get, Connect, Approve, Add): a small capsule like the App Store's, not a
    /// full-height button (owner 2026-10-16: rows read too big), inside a 44 pt touch target. The look keeps its own
    /// outlined button; the Mac its push button (`HQButtonStyle`, regular).
    func hqRowActionButtonStyle(prominent: Bool = false) -> some View {
        buttonStyle(HQButtonStyle(prominent ? .primary : .secondary, touchTarget: true))
    }

    /// A row that draws nothing behind it (a note standing on the page): in the look its section gets no outline.
    @ViewBuilder func hqDesktopBareRow() -> some View {
        if Theme.isDesktop { self.background(DesktopBareRowMarker()) } else { self }
    }

    /// `.buttonStyle(.borderedProminent)` with the look off; the desktop's accent button with it on; the Mac's default
    /// push button in both looks (`hqButton`).
    func hqProminentButtonStyle() -> some View { hqButton(.primary) }

    /// `.buttonStyle(.glassProminent)` with the look off; the desktop's accent button with it on; the Mac's default push
    /// button ([mac] stress test 2026-10-28 #55, round 6).
    @ViewBuilder func hqGlassProminentButtonStyle() -> some View {
        if DeviceWord.isMac { hqButton(.primary) } else { hqButton(.primary, glass: true) }
    }

    /// [paper-ink] A prominent button's words in an ink skin (Paper): the accent's own ink, since iOS writes them white
    /// and Paper's accent is ivory in dark (2026-11-16 audit: New Chat's Start Chat vanished). Elsewhere unchanged.
    @ViewBuilder func hqInkLabel() -> some View {
        if Theme.inkIcons != nil { self.foregroundStyle(Color.hqOnTint) } else { self }
    }

    /// [mac] Stress test 2026-10-28 #55 (round 6): an empty state's or a failure's action (New Task…, Try Again, Show
    /// All). Elsewhere the prominent button it was; on the Mac the plain push button, since it isn't the page's one
    /// default action (Kanban's io New Task… was a white-on-grey capsule that read as switched off).
    @ViewBuilder func hqEmptyActionButtonStyle(glass: Bool = false) -> some View {
        if DeviceWord.isMac { hqButton(.secondary) } else { hqButton(.primary, glass: glass) }
    }
}

/// The desktop's segmented strip (phone-ui-desktop.css, segmented): one 4 pt outlined box, 1 pt dividers, the chosen
/// segment on the active-row fill. SwiftUI's segmented Picker draws iOS 26's own pill whatever its images, so a
/// screen that wants the strip in the look shows this in its place.
struct DesktopSegmentStrip<Value: Hashable>: View {
    var options: [(title: String, value: Value)]
    @Binding var selection: Value
    /// Each segment at least as wide as its whole label (for `ViewThatFits`, which then falls back to rows).
    var wholeLabels = false
    /// A tick when a tap changes the segment, as iOS-look segments (`HQSegmentsControl`) give. False where the
    /// caller plays its own (Artifacts' filter), so one pick never taps twice.
    var ticks = true
    /// Optional explicit outer radius so strips nested inside rounded Mac cards keep concentric corners.
    var cornerRadius: CGFloat? = nil
    /// An identifier for each segment.
    var segmentIdentifier: ((Value) -> String)? = nil

    var body: some View {
        let stripRadius = min(cornerRadius ?? DesktopRows.controlRadius, 16)
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                // [mac-polish-1209] The Mac's track draws no outlines, so no dividers either (as HQSegmentedControl's).
                if index > 0, !DeviceWord.isMac { HQHairline(axis: .vertical, color: .hqStroke) }
                let first = index == 0, last = index == options.count - 1, radius = stripRadius
                Button {
                    if ticks, selection != option.value { Haptics.play(.selection) }
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(Font.hq(.footnote, weight: selection == option.value ? .semibold : .regular))   // [mac-polish-1209] chosen semibold on the Mac too, as the UIKit strip
                        .foregroundStyle(selection == option.value ? Self.chosenInk : Color.hqLabel2)
                        .lineLimit(1)
                        .minimumScaleFactor(wholeLabels ? 1 : (DeviceWord.isMac ? 0.72 : 1))
                        .fixedSize(horizontal: wholeLabels, vertical: false)
                        // [page-tabs] At least iOS's own room beside a whole label (about 19 pt a segment): 14 put Bot
                        // Info's five tabs in a pull-down one size above the standard text.
                        .padding(.horizontal, wholeLabels ? 10 : (DeviceWord.isMac ? dp(3) : 0))
                        .frame(maxWidth: .infinity, minHeight: dp(32))
                        // The fill's own corners (the strip isn't clipped: a clip would cut the taller hit area below).
                        // [mac-polish-1209] Mac: the chosen cell is a real thumb (HQSegmentedControl's colours) with a
                        // hairline in light; the press tint read about 1.05:1 against the rest in dark.
                        .background(selection == option.value ? Self.chosenFill : Color.clear,
                                    in: UnevenRoundedRectangle(topLeadingRadius: first ? radius : 0, bottomLeadingRadius: first ? radius : 0,
                                                               bottomTrailingRadius: last ? radius : 0, topTrailingRadius: last ? radius : 0,
                                                               style: .continuous))
                        .overlay { if DeviceWord.isMac, !HQSegmentStyle.brandThumb, selection == option.value { Self.thumbEdge(first: first, last: last, radius: radius) } }   // [mac-polish-1209] the light thumb's edge
                        // [mac] Feel list B: a segment that isn't the chosen one lights under the pointer.
                        .hqPointerFill(UnevenRoundedRectangle(topLeadingRadius: first ? radius : 0, bottomLeadingRadius: first ? radius : 0,
                                                              bottomTrailingRadius: last ? radius : 0, topTrailingRadius: last ? radius : 0,
                                                              style: .continuous),
                                       on: selection != option.value)
                        // UX #160: drawn 32 pt tall, touched over 44 pt.
                        .padding(.vertical, dp(6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -dp(6))
                .accessibilityAddTraits(selection == option.value ? [.isSelected] : [])
                .accessibilityIdentifier(segmentIdentifier?(option.value) ?? "")
            }
        }
        .background { if DeviceWord.isMac { RoundedRectangle(cornerRadius: stripRadius, style: .continuous).fill(Self.track) } }
        .overlay { if !DeviceWord.isMac { RoundedRectangle(cornerRadius: stripRadius, style: .continuous).strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline) } }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// [mac-polish-1209] The Mac's soft track and thumb, the same colours as `HQSegmentStyle`'s Desktop images.
    private static var track: Color { Color(uiColor: HQSegmentStyle.desktopTrack) }
    private static func thumbEdge(first: Bool, last: Bool, radius: CGFloat) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: first ? radius : 0, bottomLeadingRadius: first ? radius : 0,
                               bottomTrailingRadius: last ? radius : 0, topTrailingRadius: last ? radius : 0, style: .continuous)
            .strokeBorder(Color(uiColor: HQSegmentStyle.desktopThumbEdge), lineWidth: HQShape.hairline)
    }
    /// [portal] The desktop's selected tab: its brand fill and the ink on it (`HQSegmentStyle.brandThumb`).
    private static var chosenInk: Color { HQSegmentStyle.brandThumb ? .hqOnTintFill : .hqLabel }
    private static var chosenFill: Color {
        if HQSegmentStyle.brandThumb { return .hqTintFill }
        return DeviceWord.isMac ? Color(uiColor: HQSegmentStyle.desktopThumb) : Color(uiColor: HQPalette.cellPressed)
    }
}

/// A SwiftUI section header (scripts/desktoplook2-headers.py wraps every one): its content unchanged with the look
/// off; the desktop's label with it on.
struct HQSectionLabel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if targetEnvironment(macCatalyst)
        // [mac] Stress test 2026-10-28 #52: in the iOS look a header was the same 15 pt grey as the footer above it,
        // 8 pt away, so a page read as one grey paragraph. On the Mac it is the header token, with room above it.
        if Theme.isDesktop {
            content.hqDesktopLabel()
        } else {
            content.font(MacType.sectionHeaderFont).foregroundStyle(Color.hqLabel2).padding(.top, MacInset.headerGap)
        }
        #else
        // [ui-sizing] iOS's own header at the UI Scale in use, not the page's scaled body (`HQListText`).
        // [theme-audit] Always render section headers in the active skin's contrast-checked secondary ink.
        let _ = Theme.touch()
        content.hqDesktopLabel().font(HQListText.header).foregroundStyle(DesktopLayout.wordedLabels ? Color.hqSection : Color.hqLabel2)
        #endif
    }
}

// MARK: - UIKit buttons

extension UIButton.Configuration {
    /// `.glass()` with the look off; the desktop's outlined button with it on; Paper's grey capsule. Icon-only glass
    /// circles (photo arrows, Talk) keep it on the Mac too (`hq(.icon, glass: true)`).
    @MainActor static func hqGlass() -> UIButton.Configuration { hq(.icon, glass: true) }

    /// [mac] Stress test 2026-10-28 #50, #55 (round 6): a worded button (Copy Chat Info, Try Again, Show All): the Mac's
    /// push button in both looks; elsewhere `hqGlass`.
    @MainActor static func hqPush() -> UIButton.Configuration {
        DeviceWord.isMac ? hq(.secondary) : hqGlass()
    }

    /// [mac] Stress test 2026-10-28 #55 (round 6): the Mac's plain push button; elsewhere `other`, as a capsule when
    /// `capsule`.
    @MainActor static func hqMacPush(or other: UIButton.Configuration, capsule: Bool = false) -> UIButton.Configuration {
        if DeviceWord.isMac { return hq(.secondary) }
        var config = other
        if capsule { config.cornerStyle = .capsule }
        return config
    }

    /// The accent button (`hq(.primary)`); [paper-ink] its words in the accent's own ink in an ink skin.
    @MainActor static func hqBorderedProminent() -> UIButton.Configuration { hq(.primary) }
    @MainActor static func hqFilled() -> UIButton.Configuration { hq(.primary) }

    /// `.prominentGlass()` with the look off; the desktop's accent button with it on (`hq(.primary, glass: true)`).
    @MainActor static func hqProminentGlass() -> UIButton.Configuration { hq(.primary, glass: true) }
}

extension View {
    /// [paper-solid] Paper's stand-in for a glass panel: its raised card inside a hairline, in the panel's own shape.
    func hqPaperPanel<S: Shape>(in shape: S) -> some View {
        self.background(Color(uiColor: ChatPalette.promptCard), in: shape)
            .overlay(shape.stroke(Color.hqStroke, lineWidth: HQShape.line(0.5)))
    }
}

// MARK: - [desktoplook3] No glass anywhere in the look (owner: "the Liquid Glass on the desktop look throws off the look
// a lot"). Each helper is the iOS 26 glass call with the look off, and a flat, solid, outlined desktop piece with it on.

extension View {
    /// `.glassEffect(.regular, in: shape)` with the look off; the editor surface with a 1 pt outline, 4 pt corners, on.
    @ViewBuilder func hqGlassEffect<S: Shape>(in shape: S) -> some View {
        if Theme.isDesktop {
            self.background(Color(uiColor: ChatPalette.editor), in: RoundedRectangle(cornerRadius: DesktopRows.radius))
                .overlay(RoundedRectangle(cornerRadius: DesktopRows.radius).strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline))
        } else if Theme.solidChrome {
            self.hqPaperPanel(in: shape)   // [paper-solid]
        } else {
            self.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    /// [desktop-composer] The composer's glass (Theme's Text Box preview), tinted `tint` when given: Liquid Glass in
    /// both looks unless Text Box › Desktop is picked, as the chat's own bar (`ComposerView.holdsOwnGlass`).
    @ViewBuilder func hqComposerGlass<S: Shape>(tint: Color? = nil, in shape: S) -> some View {
        if Theme.boxComposer {
            self.background(Color(uiColor: ChatPalette.editor), in: shape)
        } else if Theme.solidChrome {
            self.hqPaperPanel(in: shape)   // [paper-solid]
        } else if let tint {
            self.glassEffect(.regular.tint(tint), in: shape)
        } else {
            self.glassEffect(.regular, in: shape)
        }
    }
}

extension View {
    /// [glass-bubbles] A chat bubble on the Theme page: Liquid Glass tinted `glass` (`GlassBubbles`), or filled `solid`
    /// when that is nil (the switch off, Reduce Transparency, the Desktop Look).
    @ViewBuilder func hqChatBubble<S: Shape>(_ glass: Color?, solid: Color, in shape: S) -> some View {
        if let glass, !Theme.isDesktop, !Theme.solidChrome {
            self.glassEffect(.regular.tint(glass), in: shape)
        } else {
            self.background(shape.fill(solid))
        }
    }
}

extension View {
    /// [glass] A pick standing on a glass sheet (New Job's bots, templates and frequency chips; owner 2026-10-31: "as much
    /// that is inside of it as possible should be liquid glass too"): interactive Liquid Glass with the look off, the
    /// picked one tinted and ringed in the tint, or (`prominent`, a chip) the tint itself. One glass whatever the state,
    /// so a pick changes its tint rather than its view. With the look on, nothing: the caller draws the desktop's piece.
    /// `still`: glass that does not answer a touch itself ([pill-reorder]: a pill that is held and dragged draws its own
    /// lift; the glass's own answer to a long press made the pill fold up and come back when it was let go).
    /// `glassTint`: optional subtle glass tint when unselected (used by segmented Liquid Glass tracks).
    func hqPickGlass<S: InsettableShape>(_ selected: Bool, in shape: S, prominent: Bool = false, still: Bool = false,
                                         glassTint: Color? = nil) -> some View {
        modifier(PickGlass(selected: selected, shape: shape, prominent: prominent, still: still, glassTint: glassTint))
    }

    /// A row of `hqPickGlass` picks in one glass container: glass can't sample glass, so without it a pick lenses its
    /// tinted neighbour into a smear along its edge. Spacing 0: the picks never melt into each other.
    @ViewBuilder func hqPickGlassRow() -> some View {
        modifier(PickGlassRow())
    }

    /// [Mac UI check 2026-11-13] Opt-in, for a row of chips on the Mac (Tasks' views, New Job's chips): its picks are
    /// drawn as solid pills (the chosen one the tint, the others the card's colour with a hairline) instead of live
    /// glass. Owner: "What is this bleed over from Today to Bots?": in one glass container the unchosen chips' glass
    /// took the chosen chip's solid blue into its rim (a blue "(" on Upcoming, an arc along Bots' top once the row
    /// wrapped). Pills that aren't glass can't lens a neighbour.
    func hqFlatPicks(_ flat: Bool = true) -> some View { environment(\.hqFlatPicks, flat) }
}

private struct FlatPicksKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// `hqFlatPicks`.
    var hqFlatPicks: Bool {
        get { self[FlatPicksKey.self] }
        set { self[FlatPicksKey.self] = newValue }
    }
}

/// `hqPickGlassRow`'s container (none in the Desktop Look, or with flat picks).
private struct PickGlassRow: ViewModifier {
    @Environment(\.hqFlatPicks) private var flat
    @ViewBuilder func body(content: Content) -> some View {
        if Theme.isDesktop || flat || Theme.flatPills { content } else { GlassEffectContainer(spacing: 0) { content } }
    }
}

/// `hqPickGlass`'s glass.
private struct PickGlass<S: InsettableShape>: ViewModifier {
    var selected: Bool
    var shape: S
    var prominent: Bool
    var still = false
    var glassTint: Color? = nil
    @Environment(\.colorScheme) private var scheme
    @Environment(\.hqFlatPicks) private var flat

    @ViewBuilder func body(content: Content) -> some View {
        if Theme.isDesktop {
            content
        } else if flat || Theme.flatPills {
            // `hqFlatPicks`: the same pill, drawn solid. [paper-pills] A flat-pill skin's accent as it is (no glass lifts
            // it in the dark); a picked card (New Job's bots and templates, ink words) keeps the page's card and its ring.
            let paper = Theme.paperPills
            let ink = prominent && scheme == .dark && paper == nil ? Color.hqTint.mix(with: .black, by: 0.3) : Color.hqTint
            if paper == .solid || paper == .soft {
                // [paper-pills] No outlines: an unpicked pill is its words alone; the picked one the solid ink, or a soft
                // grey pill. A picked card (New Job's bots and templates) keeps a ring, as its words are the ink.
                let picked: Color = paper == .soft ? Color(uiColor: HQPalette.iconTile) : ink
                content
                    .background(shape.fill(selected && prominent ? picked : Color.clear))
                    .overlay(shape.strokeBorder(Color.hqTint, lineWidth: selected && !prominent ? 2 : 0))
            } else {
                let fill: Color = selected ? (prominent ? ink : paper != nil ? Color(uiColor: HQPalette.card) : Color.hqTint.opacity(0.18))
                    : Color(uiColor: HQPalette.card)
                content
                    .background(shape.fill(fill))
                    .overlay(shape.strokeBorder(selected ? (prominent ? Color.clear : Color.hqTint) : Color.hqStroke,
                                                lineWidth: selected ? (prominent ? 0 : 2) : 1))
            }
        } else {
            // In the dark the glass lifts the tint, and white words on a chosen chip read 3.3:1; a third darker, 7.5:1.
            // [paper-glass] Not in an ink skin: Paper's dark accent is ivory under dark words, and darkened it went a muddy grey.
            let ink = prominent && scheme == .dark && Theme.inkIcons == nil ? Color.hqTint.mix(with: .black, by: 0.3) : Color.hqTint
            let tint: Color? = selected ? (prominent ? ink : Color.hqTint.opacity(0.18)) : glassTint
            // The ring rides on the content, under the glass's own layer: an overlay after it vanished in a container.
            content.overlay(shape.strokeBorder(Color.hqTint, lineWidth: selected && !prominent ? 2 : 0))
                .glassEffect(Glass.regular.tint(tint).interactive(!still), in: shape)
        }
    }
}
