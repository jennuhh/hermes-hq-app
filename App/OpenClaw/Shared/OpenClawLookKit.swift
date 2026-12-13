// [openclaw-look] One layout, two skins (owner 2026-12-08: "I want it to look like native iOS, but then with the theme
// that could get it to look kind of like OpenClaw"). Every OpenClaw page is laid out once from the pieces here; each
// piece draws itself for the look in use:
// - Native (the look off): iOS's own colours, filled cards with round corners and no edge, segmented controls,
//   capsule buttons, sentence-case section names, green switches.
// - OpenClaw Look (the look on): the theme's colours, hairline cards, the accent on buttons and switches, underline
//   tabs, small-caps section names, figures in the code face.
// Pages never ask which look is on; they use these pieces. Colours come from the theme's tokens only.

import SwiftUI
import UIKit

// MARK: - Look and measures

@MainActor enum OCLook {
    /// The OpenClaw Look is on (the Desktop Look's switch, named "OpenClaw Look" on this side). Notes the live theme.
    static var on: Bool { Theme.touch(); return Theme.isDesktop }

    enum Corner { case small, control, card }

    /// OpenClaw's own corners (6, 10, 14) at the look's standard radius, scaled with Corners when the person changed
    /// it; iOS's rounder ones with the look off.
    static func radius(_ corner: Corner) -> CGFloat {
        guard on else {
            switch corner {
            case .small: return dp(8)
            case .control: return dp(12)
            case .card: return dp(DeviceWord.isMac ? 14 : 20)
            }
        }
        let scale = CGFloat(ThemeTable.desktopRadius) / CGFloat(ThemeState.defaultDesktopRadius)
        switch corner {
        case .small: return dp(min(10, (6 * scale).rounded()))
        case .control: return dp(min(16, (10 * scale).rounded()))
        case .card: return dp(min(22, (14 * scale).rounded()))
        }
    }

    /// The page's side room: 16 pt on a phone, wider in a wide pane.
    static func gutter(_ wide: Bool) -> CGFloat { dp(wide ? 28 : 16) }

    static var rowTitle: Font { Font.hq(on || DeviceWord.isMac ? .subheadline : .body) }
    static var rowNote: Font { Font.hq(.footnote) }
    static var mono: Font { Font.hqSystem(.footnote, design: .monospaced) }
}

/// Theme colours the pages need beyond `Color.hq…` (one Color per token per theme generation, as those are).
@MainActor enum OCColor {
    private static var generation = -1
    private static var cache: [PartialKeyPath<ThemeTokens>: Color] = [:]

    private static func themed(_ token: KeyPath<ThemeTokens, RGBA> & Sendable) -> Color {
        Theme.touch()
        let now = Theme.shared.generation
        if now != generation { generation = now; cache.removeAll(keepingCapacity: true) }
        if let made = cache[token] { return made }
        let made = Color(uiColor: ThemedColor.make(token))
        cache[token] = made
        return made
    }

    /// The page behind the cards.
    static var page: Color { OCLook.on ? Color.hqPage : Color.hqGroupedPage }
    /// A card on the page.
    static var card: Color { Color.hqGroupedCard }
    /// A tile, field or code block inside a card (a step lighter than the card).
    static var inset: Color { OCLook.on ? themed(\.elevated) : themed(\.fill3) }
    /// A field or search box on the page.
    static var field: Color { OCLook.on ? themed(\.editor) : themed(\.fill3) }
    /// Hairlines. In the look they are the theme's ink faded, never the accent: the look's stroke tokens mix the
    /// accent in (the desktop's own mix), which drew every card coral-edged on Claw; OpenClaw's own borders are grey.
    static var edge: Color { OCLook.on ? Color.hqLabel.opacity(HQAlpha.border) : Color.hqStroke }
    static var strongEdge: Color { OCLook.on ? Color.hqLabel.opacity(HQAlpha.pressed) : themed(\.strokePrimary) }
    static var divider: Color { OCLook.on ? Color.hqLabel.opacity(0.10) : themed(\.separator) }
    /// The chosen segment's pill on the look's segment track.
    static var chosenSegment: Color { Color.hqLabel.opacity(HQAlpha.border) }
    static var pressed: Color { themed(\.cellPressed) }
    /// [openclaw-look] The mockups' `--glass` (#ffffff0d) and `--glass-bd` (#ffffff14): a capsule's fill and its 1 pt
    /// ring on the page (chats.html `.sw`, `.pill`, `.tp`); black at the same weights on a light page.
    static let glass = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.05) : UIColor(white: 0, alpha: 0.04)   // scale-ok: the mockup's --glass
    })
    static let glassEdge = Color(uiColor: UIColor { @Sendable traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.08)   // scale-ok: the mockup's --glass-bd
    })
    /// [openclaw-look] The mockups' `--bg-hover` (#1f2330 on Claw dark): the raised surface a step further from the
    /// page, cool as the theme's own surfaces (a chosen segment, a group's folder tile).
    static var hover: Color { themed(\.elevated).mix(with: Color.hqLabel, by: 0.035) }
    /// The accent: the theme's (coral on Claw) in the look, iOS's tint with it off.
    static var accent: Color { Color.hqTint }
    static var accentText: Color { Color.hqTintText }
}

/// What a chip, dot, notice or figure says about its subject.
enum OCTone: Equatable {
    case neutral, ok, warn, bad, accent

    @MainActor var color: Color {
        switch self {
        case .neutral: Color.hqLabel2
        case .ok: Color.hqGreen
        case .warn: Color.hqOrange
        case .bad: Color.hqRed
        case .accent: Color.hqTintText
        }
    }
}

// MARK: - Page

extension EnvironmentValues {
    @Entry var ocFitsInspector = false
}

/// An iPad detail pane can inherit the whole window's regular size class even beside a wide sidebar.
/// Pass the available room down to the page without changing the navigation stack or sheet presentation.
struct OCPaneLayout: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    static func columns(width: CGFloat, regular: Bool, accessibility: Bool) -> Int {
        guard regular, !accessibility, width >= dp(680) else { return 1 }
        // Systems has a 244 pt machine list, a 270 pt inspector and two 20 pt gutters.
        return width >= dp(1000) ? 3 : 2
    }

    func body(content: Content) -> some View {
        GeometryReader { pane in
            let columns = Self.columns(width: pane.size.width, regular: sizeClass == .regular,
                                       accessibility: typeSize.isAccessibilitySize)
            content
                .environment(\.horizontalSizeClass, columns == 1 ? .compact : .regular)
                .environment(\.ocFitsInspector, columns == 3)
        }
    }
}

/// The bar names the page on every platform. A heading inside the scroll view names a distinct
/// subject, such as the session in a usage report. Help and actions can stand on their own.
struct OCPage<Actions: View, Content: View>: View {
    var title: String?
    var subtitle: String?
    /// The column's greatest width in a wide pane (a board passes `.infinity`).
    var maxWidth: CGFloat
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(_ title: String? = nil, subtitle: String? = nil, maxWidth: CGFloat = 980,
         @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.maxWidth = maxWidth
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        let wide = sizeClass == .regular
        ScrollView {
            VStack(alignment: .leading, spacing: dp(wide ? 16 : 14)) {
                if title != nil || subtitle != nil {
                    OCPageHead(title: title, subtitle: subtitle) { actions }
                }
                content
            }
            .frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.horizontal, OCLook.gutter(wide))
            .padding(.top, dp(wide ? 20 : 8))
            .padding(.bottom, dp(28))
            .frame(maxWidth: .infinity, alignment: wide ? .top : .topLeading)
        }
        .background(OCColor.page.ignoresSafeArea())
        // [openclaw-look] The page it stands in takes the look's page-coloured bar with round buttons (`OCLookBar`).
        .background(OCBarMarker().frame(width: 0, height: 0).accessibilityHidden(true))
        .tint(OCColor.accentText)
        .scrollDismissesKeyboard(.interactively)
    }
}

extension OCPage where Actions == EmptyView {
    init(_ title: String? = nil, subtitle: String? = nil, maxWidth: CGFloat = 980, @ViewBuilder content: () -> Content) {
        self.init(title, subtitle: subtitle, maxWidth: maxWidth, actions: { EmptyView() }, content: content)
    }
}

/// Shared introduction for both plain and linked help. Only a detail or a sheet needs a title here.
struct OCPageHead<Actions: View>: View {
    var title: String? = nil
    var subtitle: String?
    var learnMore: URL? = nil
    var helpIdentifier: String? = nil
    var openHelp: (() -> Void)? = nil
    @ViewBuilder var actions: Actions

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let stacked = typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(8)))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: dp(12)))
        layout {
            VStack(alignment: .leading, spacing: dp(4)) {
                if let title {
                    Text(title)
                        .font(Font.hq(DeviceWord.isMac ? .title3 : .title2, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                }
                if let subtitle {
                    help(subtitle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if Actions.self != EmptyView.self {
                HStack(spacing: dp(8)) { actions }
            }
        }
    }

    private func line(_ subtitle: String) -> AttributedString {
        var text = AttributedString(subtitle)
        if let learnMore {
            var link = AttributedString("Learn more")
            link.link = learnMore
            text.append(AttributedString(" "))
            text.append(link)
        }
        return text
    }

    @ViewBuilder private func help(_ subtitle: String) -> some View {
        let label = Text(line(subtitle))
            .font(OCLook.rowNote)
            .foregroundStyle(Color.hqLabel2)
            .tint(OCColor.accentText)
            .fixedSize(horizontal: false, vertical: true)
        if let openHelp {
            label
                .environment(\.openURL, OpenURLAction { _ in openHelp(); return .handled })
                .accessibilityAction(named: "Learn more", openHelp)
                .accessibilityIdentifier("openclaw.hub.learn-more")
        } else if let helpIdentifier {
            label.accessibilityIdentifier(helpIdentifier)
        } else {
            label
        }
    }
}

// MARK: - Section name, hint

/// A section's name above its card: small caps in the look, iOS's sentence-case grey line with it off.
struct OCLabel: View {
    var text: String
    var count: Int?

    init(_ text: String, count: Int? = nil) {
        self.text = text
        self.count = count
    }

    var body: some View {
        let look = OCLook.on
        HStack(spacing: dp(6)) {
            Text(look ? text.uppercased() : text)
                .font(Font.hq(look ? .caption2 : .footnote, weight: look ? .semibold : .regular))
                .tracking(look ? 0.9 : 0)
                .foregroundStyle(Color.hqLabel2)
            if let count {
                if look {
                    Text(count.formatted())
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                        .padding(.horizontal, dp(6))
                        .padding(.vertical, dp(1))
                        .overlay { Capsule().strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) }
                } else {
                    Text(count.formatted())
                        .font(Font.hq(.footnote))
                        .monospacedDigit()
                        .foregroundStyle(Color.hqLabel3)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel(count.map { "\(text), \($0)" } ?? text)
    }
}

/// A grey line of help under a name or a card.
struct OCHint: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Cards

private struct OCCardBack: ViewModifier {
    var corner: OCLook.Corner
    var fill: Color?

    func body(content: Content) -> some View {
        let look = OCLook.on
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(corner), style: .continuous)
        content
            .background(fill ?? OCColor.card, in: shape)
            .overlay { if look { shape.strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) } }
            .clipShape(shape)
    }
}

extension View {
    /// A card's back alone, for a view that lays out its own inside.
    func ocCardBack(_ corner: OCLook.Corner = .card, fill: Color? = nil) -> some View {
        modifier(OCCardBack(corner: corner, fill: fill))
    }
}

/// A card with room inside: a hairline box in the look, a filled round card with it off.
struct OCCard<Content: View>: View {
    var spacing: CGFloat
    @ViewBuilder var content: Content

    init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(spacing)) { content }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(14))
            .frame(maxWidth: .infinity, alignment: .leading)
            .ocCardBack()
    }
}

/// A card of rows: each child is one row, with a hairline between rows. Rows are `OCRow`, or any view (it gets the
/// row's room).
struct OCRows<Content: View>: View {
    @ViewBuilder var content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Rectangle().fill(OCColor.divider).frame(height: HQShape.hairline).padding(.leading, dp(16))
                    }
                    row
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }
}

/// A named section: the name (and a trailing control), the card, a hint under it.
struct OCSection<Trailing: View, Content: View>: View {
    var title: String?
    var count: Int?
    var hint: String?
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content

    init(_ title: String? = nil, count: Int? = nil, hint: String? = nil,
         @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title
        self.count = count
        self.hint = hint
        self.trailing = trailing()
        self.content = content()
    }

    // Move the actions to their own line before they squeeze the heading or hide the count.
    @ViewBuilder private func header(_ title: String) -> some View {
        let name = OCLabel(title, count: count)
        if Trailing.self == EmptyView.self {
            name
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    name
                    Spacer(minLength: 0)
                    trailing
                }
                VStack(alignment: .leading, spacing: dp(6)) {
                    name
                    OCChipFlow { trailing }
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if let title {
                header(title)
                // Native: the name sits over the card's text (iOS's inset header); a control at its end keeps to the
                // card's right edge.
                .padding(.leading, dp(OCLook.on ? 2 : 16))
                .padding(.trailing, dp(2))
            }
            content
            if let hint { OCHint(hint).padding(.leading, dp(OCLook.on ? 2 : 16)).padding(.trailing, dp(2)) }
        }
    }
}

extension OCSection where Trailing == EmptyView {
    init(_ title: String? = nil, count: Int? = nil, hint: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, count: count, hint: hint, trailing: { EmptyView() }, content: content)
    }
}

// MARK: - Rows

/// One row of a card: an icon, the name and a grey line under it, then a value, a control, or a chevron.
struct OCRow<Leading: View, Trailing: View>: View {
    var title: String
    var subtitle: String?
    var value: String?
    /// The value in the code face (an id, a path, a figure).
    var monoValue = false
    var chevron = false
    var titleTone: OCTone?
    /// A group's head (`OCFold`) is semibold; rows are regular.
    var titleWeight: Font.Weight = .regular
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, subtitle: String? = nil, value: String? = nil, monoValue: Bool = false, chevron: Bool = false,
         titleTone: OCTone? = nil, @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.value = value
        self.monoValue = monoValue
        self.chevron = chevron
        self.titleTone = titleTone
        self.leading = leading()
        self.trailing = trailing()
    }

    private var name: some View {
        Text(title)
            .font(OCLook.rowTitle.weight(titleWeight))
            .foregroundStyle(titleTone?.color ?? Color.hqLabel)
            .fixedSize(horizontal: false, vertical: true)
    }

    // A long id, path or model name stays available for inspection and copying. Measure just
    // the name and value together. A long description can then use the whole line below them.
    @ViewBuilder private var summary: some View {
        if let value, !value.isEmpty {
            let detail = Text(value)
                .font(monoValue ? OCLook.mono : Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .textSelection(.enabled)
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
                        name
                        Spacer(minLength: 0)
                        detail
                    }
                }
                VStack(alignment: .leading, spacing: dp(4)) {
                    name
                    detail.fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            name
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: dp(12)) {
            leading
            VStack(alignment: .leading, spacing: dp(4)) {
                summary
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(OCLook.rowNote)
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
            if chevron {
                Image(systemName: "chevron.right")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(OCLook.on || DeviceWord.isMac ? 10 : 11))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 36 : 44), alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension OCRow where Leading == EmptyView {
    init(_ title: String, subtitle: String? = nil, value: String? = nil, monoValue: Bool = false, chevron: Bool = false,
         titleTone: OCTone? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.init(title, subtitle: subtitle, value: value, monoValue: monoValue, chevron: chevron, titleTone: titleTone,
                  leading: { EmptyView() }, trailing: trailing)
    }
}

extension OCRow where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil, value: String? = nil, monoValue: Bool = false, chevron: Bool = false,
         titleTone: OCTone? = nil, @ViewBuilder leading: () -> Leading) {
        self.init(title, subtitle: subtitle, value: value, monoValue: monoValue, chevron: chevron, titleTone: titleTone,
                  leading: leading, trailing: { EmptyView() })
    }
}

extension OCRow where Leading == EmptyView, Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil, value: String? = nil, monoValue: Bool = false, chevron: Bool = false,
         titleTone: OCTone? = nil) {
        self.init(title, subtitle: subtitle, value: value, monoValue: monoValue, chevron: chevron, titleTone: titleTone,
                  leading: { EmptyView() }, trailing: { EmptyView() })
    }
}

/// A row's icon: the glyph in the accent (the look) or the tint (off), in a fixed column so names line up.
struct OCRowIcon: View {
    var systemName: String
    var tone: OCTone = .accent

    var body: some View {
        Image(systemName: systemName)
            .font(Font.hq(.body))
            .foregroundStyle(tone.color)
            .frame(width: dp(24))
            .accessibilityHidden(true)
    }
}

/// A row that is a switch.
struct OCToggleRow: View {
    var title: String
    var subtitle: String?
    @Binding var isOn: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ title: String, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.subtitle = subtitle
        _isOn = isOn
    }

    var body: some View {
        let isAX = typeSize.isAccessibilitySize
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title)
                    .font(OCLook.rowTitle)
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(isAX ? nil : 1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                        .lineLimit(isAX ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .ocSwitch()
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(OCLook.on || DeviceWord.isMac ? 8 : 9))
        .frame(minHeight: dp(DeviceWord.isMac ? 36 : 44))
    }
}

extension View {
    /// A switch: the accent in the look, iOS's green with it off.
    @ViewBuilder func ocSwitch() -> some View {
        if OCLook.on { self.tint(OCColor.accentText).hqInkSwitches() } else { self.tint(nil) }
    }

    /// A whole row or card that is a button (no pill; it dims under the finger).
    func ocPress() -> some View { buttonStyle(HQPressStyle.dims(0.55)) }
}

// MARK: - Tabs

/// A page's tabs: an underline strip in the look; iOS's segments with it off, or a row of capsules when there are more
/// than four. Every tab shows without scrolling (owner 2026-12-09: Agent Files' Memory, Activity's Artifacts and
/// Session Tools' Storage sat off the edge): the row steps down to a smaller size and closer spacing while that is
/// what it takes to fit (the mockups' phone strips: all seven Agent Files tabs on one line in small type), and only
/// when the smallest step still runs past the column do the tabs wrap onto a second line. Labels are never cut.
struct OCTabs<Tab: Hashable>: View {
    var tabs: [Tab]
    var title: (Tab) -> String
    var count: ((Tab) -> Int?)?
    @Binding var selection: Tab
    var identifier: String

    init(_ tabs: [Tab], selection: Binding<Tab>, identifier: String, count: ((Tab) -> Int?)? = nil,
         title: @escaping (Tab) -> String) {
        self.tabs = tabs
        _selection = selection
        self.identifier = identifier
        self.count = count
        self.title = title
    }

    var body: some View {
        #if DEBUG
        bar.task {
            // `-HQDebugOpenClawTab <title>`: pictures of a page on one of its tabs (App/Debug/OpenClawPageDebugHook.swift).
            if let tab = OpenClawPageDebugHook.wantedTab(among: tabs, bar: identifier, title: title) { selection = tab }
        }
        #else
        bar
        #endif
    }

    /// How large the row's labels are and how close they stand: the first step whose row fits is drawn.
    enum Step: CaseIterable {
        case regular, tight, small, smallest

        var font: Font.TextStyle {
            switch self {
            case .regular: .subheadline
            case .tight: .footnote
            case .small: .caption
            case .smallest: .caption2
            }
        }
        /// Between the look's underline tabs.
        var lookSpacing: CGFloat {
            switch self {
            case .regular: 18
            case .tight: 14
            case .small: 10
            case .smallest: 8
            }
        }
        /// Inside a capsule (the look off), each side.
        var capsulePadding: CGFloat {
            switch self {
            case .regular: 14
            case .tight: 12
            case .small, .smallest: 10
            }
        }
    }

    /// The steps a row may take: a phone's many tabs start a step smaller; the look off never goes below Caption
    /// (capsules of 11 pt words read as chips, not tabs), and wraps instead.
    private func steps(look: Bool) -> [Step] {
        let all: [Step] = tight ? [.tight, .small, .smallest] : Step.allCases
        return look ? all : all.filter { $0 != .smallest }
    }

    @ViewBuilder private var bar: some View {
        let look = OCLook.on
        if !look && tabs.count <= 4 {
            // A count rides in the segment's title ("Pending 3"): iOS's segments, never loose capsules, for a few tabs.
            HQSegmentedTabs(tabs: tabs, title: { tab in count?(tab).map { "\(title(tab)) \($0.formatted())" } ?? title(tab) },
                            selection: $selection, identifier: identifier)
        } else {
            let steps = steps(look: look)
            ViewThatFits(in: .horizontal) {
                ForEach(steps, id: \.self) { step in row(step, look: look) }
                // Nothing fits on one line (a large text size): the tabs wrap, at the first step's size.
                OCFlowLayout(spacing: look ? 0 : dp(6)) {
                    ForEach(tabs, id: \.self) { tab in button(tab, step: steps[0], look: look) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay(alignment: .bottom) {
                if look { Rectangle().fill(OCColor.edge).frame(height: HQShape.hairline).allowsHitTesting(false) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier)
        }
    }

    private func row(_ step: Step, look: Bool) -> some View {
        HStack(spacing: look ? 0 : dp(step == .regular ? 6 : 4)) {
            ForEach(tabs, id: \.self) { tab in button(tab, step: step, look: look) }
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func button(_ tab: Tab, step: Step, look: Bool) -> some View {
        Button {
            guard selection != tab else { return }
            Haptics.play(.selection)
            selection = tab
        } label: { label(tab, step: step, look: look) }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selection == tab ? .isSelected : [])
    }

    /// Many tabs on a phone: a step smaller from the start, so the row does not jump between sizes as it loads.
    private var tight: Bool { !DeviceWord.isMac && tabs.count > 4 }

    @ViewBuilder private func label(_ tab: Tab, step: Step, look: Bool) -> some View {
        let chosen = selection == tab
        // As wide as its semibold self whichever tab is chosen: picking one never changes the row's width (nor so
        // its step).
        let words = ZStack {
            words(tab, chosen: true, look: look).hidden()
            words(tab, chosen: chosen, look: look)
        }
        .font(Font.hq(step.font))
        .lineLimit(1)
        .fixedSize()
        if look {
            // Include the space between labels in the hit areas. Keep the underline the width
            // of the selected label, and leave the outer edges flush with the page.
            words
                .foregroundStyle(chosen ? Color(uiColor: OCLookBar.ink) : Color.hqLabel2)
                .padding(.top, dp(8))
                .padding(.bottom, dp(10))
                .frame(minHeight: dp(DeviceWord.isMac ? 32 : 44))
                .overlay(alignment: .bottom) {
                    Capsule().fill(chosen ? OCColor.accent : Color.clear).frame(height: dp(2))
                }
                .padding(.leading, tab == tabs.first ? 0 : dp(step.lookSpacing / 2))
                .padding(.trailing, tab == tabs.last ? 0 : dp(step.lookSpacing / 2))
                .contentShape(Rectangle())
        } else {
            words
                .foregroundStyle(chosen ? Color.hqOnTint : Color.hqLabel)
                .padding(.horizontal, dp(step.capsulePadding))
                .frame(minHeight: dp(DeviceWord.isMac ? 26 : 32))
                .background(chosen ? OCColor.accent : OCColor.inset, in: Capsule())
                .contentShape(Capsule())
                .padding(.vertical, DeviceWord.isMac ? 0 : dp(6))   // drawn 32 pt, touched over 44 pt
                .contentShape(Rectangle())
        }
    }

    private func words(_ tab: Tab, chosen: Bool, look: Bool) -> some View {
        HStack(spacing: dp(6)) {
            Text(title(tab))
            if let number = count?(tab) {
                Text(number.formatted()).monospacedDigit().foregroundStyle(chosen && !look ? Color.hqOnTint.opacity(0.8) : Color.hqLabel3)
            }
        }
        .fontWeight(chosen ? .semibold : .regular)
    }
}

/// A short choice inside a card or a head (Form | Raw, Columns | List): the app's one segmented control, which
/// already draws for the look in use.
/// In the look: OpenClaw's segmented control, a soft rounded track with the chosen option on a raised grey pill and
/// no lines between options. With it off: the app's one segmented control (iOS's segments).
struct OCSeg<Value: Hashable>: View {
    var label: String
    var options: [(title: String, value: Value)]
    @Binding var selection: Value
    /// Across the column (a page's own switch between views) instead of as wide as its labels.
    var fills: Bool

    init(_ label: String, options: [(title: String, value: Value)], selection: Binding<Value>, fills: Bool = false) {
        self.label = label
        self.options = options
        _selection = selection
        self.fills = fills
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                if OCLook.on {
                    track.fixedSize(horizontal: !fills, vertical: true)
                } else {
                    HQSegmentedPicker(label, options: options, selection: $selection, keepsLabelsWhole: true)
                        .fixedSize(horizontal: !fills, vertical: true)
                }
            }
            // Even the shortest track can outgrow a narrow sheet. Keep the current choice
            // and every alternative readable without widening the page.
            Menu {
                Picker(label, selection: $selection) {
                    ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                        Text(option.title).tag(option.value)
                    }
                }
            } label: {
                HStack(spacing: dp(8)) {
                    Text(options.first { $0.value == selection }?.title ?? label)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down").font(Font.hq(.caption))
                }
                .font(Font.hq(.subheadline, weight: .semibold))
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(6))
                .frame(maxWidth: fills ? .infinity : nil, minHeight: dp(DeviceWord.isMac ? 28 : 44))
                .background(OCColor.inset, in: RoundedRectangle(cornerRadius: OCLook.radius(.control)))
                .contentShape(Rectangle())
            }
            .accessibilityLabel(label)
            .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
        }
    }

    private var track: some View {
        let outer = OCLook.radius(.control)
        let inner = max(outer - dp(4), dp(4))
        return HStack(spacing: dp(2)) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let chosen = selection == option.value
                Button {
                    guard selection != option.value else { return }
                    Haptics.play(.selection)
                    if HQMotion.reduced { selection = option.value }
                    else { withAnimation(.easeOut(duration: HQMotion.quick)) { selection = option.value } }
                } label: {
                    ZStack {
                        Text(option.title).fontWeight(.semibold).hidden()
                        Text(option.title).fontWeight(chosen ? .semibold : .regular)
                    }
                        .font(Font.hq(.footnote))
                        .foregroundStyle(chosen ? Color.hqLabel : Color.hqLabel2)
                        .lineLimit(1)
                        // Never cut ("Me…" for Medium): a spread track gives each label its own width first.
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, dp(fills ? 6 : 12))
                        .frame(maxWidth: fills ? .infinity : nil, minHeight: dp(DeviceWord.isMac ? 24 : 28))
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: inner, style: .continuous).fill(OCColor.chosenSegment)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: inner, style: .continuous)
                                            .strokeBorder(OCColor.edge, lineWidth: HQShape.hairline)
                                    }
                            }
                        }
                        .contentShape(Rectangle())
                        .ocTapRoom(drawn: dp(28))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? [.isSelected] : [])
            }
        }
        .padding(dp(4))
        .background(OCColor.inset, in: RoundedRectangle(cornerRadius: outer, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: outer, style: .continuous).strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

// MARK: - Figures

/// A figure tile: a small name, the number, a note. In the look the name is small caps and the number is in the code
/// face, as on OpenClaw's own pages.
struct OCStat: View {
    var label: String
    var value: String
    var note: String?
    var tone: OCTone
    /// The tile sits inside a card (a step lighter than it) or straight on the page (a card itself).
    var inCard: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(_ label: String, value: String, note: String? = nil, tone: OCTone = .neutral, inCard: Bool = false) {
        self.label = label
        self.value = value
        self.note = note
        self.tone = tone
        self.inCard = inCard
    }

    var body: some View {
        let look = OCLook.on
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(look ? label.uppercased() : label)
                .font(look ? Font.hqSystem(.caption2, design: .monospaced) : Font.hq(.caption))
                .tracking(look ? 0.8 : 0)
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(look ? Font.hqSystem(.title3, design: .monospaced) : Font.hq(.title3, weight: .semibold))
                .foregroundStyle(tone == .neutral ? Color.hqLabel : tone.color)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                .minimumScaleFactor(typeSize.isAccessibilitySize ? 1 : 0.82)
                .fixedSize(horizontal: false, vertical: true)
            if let note, !note.isEmpty {
                Text(note).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.control, fill: inCard || look ? OCColor.inset : OCColor.card)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(value)\(note.map { ", \($0)" } ?? "")")
    }
}

/// At accessibility sizes a single column gives the numbers and their labels room to wrap.
struct OCGrid<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var minimum: CGFloat
    var spacing: CGFloat
    @ViewBuilder var content: Content

    init(minimum: CGFloat = 150, spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.minimum = minimum
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        let size: GridItem.Size = typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: dp(minimum))
        LazyVGrid(columns: [GridItem(size, spacing: dp(spacing), alignment: .top)],
                  alignment: .leading, spacing: dp(spacing)) { content }
    }
}

// MARK: - Chips and dots

struct OCDot: View {
    var tone: OCTone
    init(_ tone: OCTone) { self.tone = tone }

    var body: some View {
        Circle().fill(tone == .neutral ? Color.hqLabel3 : tone.color).frame(width: dp(7), height: dp(7)).accessibilityHidden(true)
    }
}

/// A small state or tag pill: outlined and tinted in the look, a soft filled capsule with it off.
struct OCChip: View {
    var text: String
    var tone: OCTone
    var systemImage: String?
    var dot: Bool
    var mono: Bool

    init(_ text: String, tone: OCTone = .neutral, systemImage: String? = nil, dot: Bool = false, mono: Bool = false) {
        self.text = text
        self.tone = tone
        self.systemImage = systemImage
        self.dot = dot
        self.mono = mono
    }

    var body: some View {
        let look = OCLook.on
        let ink = tone == .neutral ? Color.hqLabel : tone.color
        HStack(spacing: dp(6)) {
            if dot { OCDot(tone) }
            if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
            Text(text).lineLimit(1)
        }
        .font(mono ? Font.hqSystem(.caption, design: .monospaced) : Font.hq(.caption))
        .foregroundStyle(ink)
        .padding(.horizontal, dp(10))
        .padding(.vertical, dp(4))
        .background((tone == .neutral ? (look ? Color.clear : OCColor.inset) : tone.color.opacity(look ? 0.08 : 0.14)), in: Capsule())
        .overlay {
            if look { Capsule().strokeBorder(tone == .neutral ? OCColor.strongEdge : tone.color.opacity(0.32), lineWidth: HQShape.hairline) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Chips on as many lines as they need.
struct OCChipFlow<Content: View>: View {
    @ViewBuilder var content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View { OCFlowLayout(spacing: dp(6)) { content } }
}

struct OCFlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal, subviews: subviews)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(proposal, subviews: subviews, origin: bounds.origin)
    }

    // Use the same line breaks in both passes. A pixel-rounded fitted width can otherwise
    // push the last link onto a new line with no space reserved for it in the row.
    private func layout(_ proposal: ProposedViewSize, subviews: Subviews, origin: CGPoint? = nil) -> CGSize {
        let width = proposal.width ?? .infinity
        let childProposal = ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(childProposal)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            if let origin {
                view.place(at: CGPoint(x: origin.x + x, y: origin.y + y), proposal: childProposal)
            }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }
}

// MARK: - Buttons

enum OCButtonKind: Equatable {
    /// The page's one main action: filled with the accent.
    case primary
    /// An everyday action: a quiet box (the look) or a grey capsule (off).
    case secondary
    /// The accent as an outline: a second strong action beside a primary one.
    case outline
    /// Words alone.
    case ghost
    /// Removes or stops something.
    case danger
}

struct OCButtonStyle: ButtonStyle {
    var kind: OCButtonKind
    var iconOnly = false
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        OCButtonBody(kind: kind, iconOnly: iconOnly, fullWidth: fullWidth, pressed: configuration.isPressed) { configuration.label }
    }
}

private struct OCButtonBody<Label: View>: View {
    var kind: OCButtonKind
    var iconOnly: Bool
    var fullWidth: Bool
    var pressed: Bool
    @ViewBuilder var label: Label
    @Environment(\.isEnabled) private var enabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let look = OCLook.on
        let height = dp(DeviceWord.isMac ? 28 : (look ? 36 : 34))
        let shape = look ? AnyShape(RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)) : AnyShape(Capsule())
        // A switched-off main action is a grey box with grey words: the accent faded to 40 % read as a smudge.
        let greyed = !enabled && kind == .primary
        label
            .font(Font.hq(.subheadline, weight: .semibold))
            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(greyed ? Color.hqLabel3 : ink(look))
            .padding(.horizontal, iconOnly ? 0 : dp(13))
            .frame(minWidth: iconOnly ? height : nil, maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(greyed ? OCColor.inset : fill(look), in: shape)
            .overlay { if let edge = edge(look) { shape.stroke(edge, lineWidth: HQShape.hairline) } }
            .contentShape(shape)
            .opacity(enabled ? (pressed ? 0.6 : 1) : (greyed ? 1 : 0.4))
            .frame(minWidth: dp(DeviceWord.isMac ? 28 : 44))
            .contentShape(Rectangle())
            .ocTapRoom(drawn: height)
    }

    private func ink(_ look: Bool) -> Color {
        switch kind {
        case .primary: Color.hqOnTint
        case .secondary: look ? Color.hqLabel : OCColor.accentText
        case .outline: OCColor.accentText
        case .ghost: look ? Color.hqLabel : OCColor.accentText
        case .danger: Color.hqRed
        }
    }

    private func fill(_ look: Bool) -> Color {
        switch kind {
        case .primary: OCColor.accent
        case .secondary: OCColor.inset
        case .outline: look ? Color.clear : OCColor.accent.opacity(0.18)
        case .ghost: Color.clear
        case .danger: look ? Color.clear : Color.hqRed.opacity(0.12)
        }
    }

    private func edge(_ look: Bool) -> Color? {
        guard look else { return nil }
        switch kind {
        case .primary, .ghost: return nil
        case .secondary: return contrast == .increased ? Color.hqLabel2 : OCColor.strongEdge
        case .outline: return OCColor.accent
        case .danger: return Color.hqRed.opacity(0.4)
        }
    }
}

extension View {
    /// A page's button, drawn for the look in use.
    func ocButton(_ kind: OCButtonKind = .secondary, iconOnly: Bool = false, fullWidth: Bool = false) -> some View {
        buttonStyle(OCButtonStyle(kind: kind, iconOnly: iconOnly, fullWidth: fullWidth))
    }

    /// A control drawn shorter than 44 pt on the iPhone is touched over 44 pt: room above and below it that takes
    /// touches but no room in the layout (as the desktop strip's segments, UX #160).
    @ViewBuilder func ocTapRoom(drawn: CGFloat) -> some View {
        let extra = DeviceWord.isMac ? 0 : max(0, (dp(44) - drawn) / 2)
        if extra > 0 {
            self.padding(.vertical, extra).contentShape(Rectangle()).padding(.vertical, -extra)
        } else {
            self
        }
    }
}

// MARK: - Fields

/// The search box above a page's cards.
struct OCSearchField: View {
    var prompt: String
    @Binding var text: String

    init(_ prompt: String, text: Binding<String>) {
        self.prompt = prompt
        _text = text
    }

    var body: some View {
        HStack(spacing: dp(8)) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Color.hqLabel)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.hqLabel2)
                        .frame(minWidth: dp(DeviceWord.isMac ? 24 : 44), minHeight: dp(DeviceWord.isMac ? 28 : 44))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(Font.hq(.subheadline))
        .padding(.leading, dp(12))
        .padding(.trailing, text.isEmpty ? dp(12) : 0)
        .frame(minHeight: dp(DeviceWord.isMac ? 28 : 44))
        .ocFieldBack()
    }
}

private struct OCFieldBack: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let look = OCLook.on
        let shape = RoundedRectangle(cornerRadius: look ? OCLook.radius(.control) : dp(10), style: .continuous)
        content
            .background(OCColor.field, in: shape)
            .overlay { if look { shape.strokeBorder(contrast == .increased ? Color.hqLabel2 : OCColor.strongEdge, lineWidth: HQShape.hairline) } }
    }
}

extension View {
    /// A text field's box (a bordered well in the look, a grey fill with it off).
    func ocFieldBack() -> some View { modifier(OCFieldBack()) }

    /// A plain `TextField`, `SecureField` or `Menu` label as one of the page's fields.
    func ocField(mono: Bool = false) -> some View {
        self.textFieldStyle(.plain)
            .font(mono ? OCLook.mono : Font.hq(.subheadline))
            .foregroundStyle(Color.hqLabel)
            .padding(.horizontal, dp(12))
            .frame(minHeight: dp(DeviceWord.isMac ? 28 : 36))
            .ocFieldBack()
    }
}

/// A field with its name above it and a hint under it.
struct OCFieldGroup<Field: View>: View {
    var label: String
    var hint: String?
    @ViewBuilder var field: Field

    init(_ label: String, hint: String? = nil, @ViewBuilder field: () -> Field) {
        self.label = label
        self.hint = hint
        self.field = field()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(label).font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel)
            field
            if let hint { OCHint(hint) }
        }
    }
}

/// What a `Menu` shows as its label when it stands in a row or a head: the pick and the up-down mark, in a field's box.
struct OCMenuLabel: View {
    var text: String
    var systemImage: String?
    /// In a row: words and mark alone, no box.
    var bare = false

    var body: some View {
        let words = HStack(spacing: dp(6)) {
            if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
            Text(text).lineLimit(1)
            Image(systemName: OCLook.on ? "chevron.down" : "chevron.up.chevron.down")
                .font(Font.hq(.caption2, weight: .semibold)).foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .font(Font.hq(.subheadline))
        .foregroundStyle(bare && !OCLook.on ? OCColor.accentText : Color.hqLabel)
        if bare {
            words.contentShape(Rectangle())
        } else {
            words.padding(.horizontal, dp(12)).frame(minHeight: dp(DeviceWord.isMac ? 28 : 34)).ocFieldBack()
                .ocTapRoom(drawn: dp(DeviceWord.isMac ? 28 : 34))
        }
    }
}

// MARK: - Code, notices, empty pages, folds

/// A block of text in the code face (a command, a path, JSON, a log).
struct OCCode: View {
    var text: String
    var lineLimit: Int?

    init(_ text: String, lineLimit: Int? = nil) {
        self.text = text
        self.lineLimit = lineLimit
    }

    var body: some View {
        Text(text)
            .font(Font.hqSystem(.caption, design: .monospaced))
            .foregroundStyle(Color.hqLabel)
            .lineLimit(lineLimit)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(10))
            .ocCardBack(.control, fill: OCColor.inset)
    }
}

/// A thin strip under the page's head: saved, a warning, an error, a read-only note.
struct OCNotice<Trailing: View>: View {
    var text: String
    var tone: OCTone
    var systemImage: String?
    @ViewBuilder var trailing: Trailing

    init(_ text: String, tone: OCTone = .neutral, systemImage: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.text = text
        self.tone = tone
        self.systemImage = systemImage
        self.trailing = trailing()
    }

    private var glyph: String {
        if let systemImage { return systemImage }
        switch tone {
        case .ok: return "checkmark.circle.fill"
        case .warn: return "exclamationmark.triangle.fill"
        case .bad: return "exclamationmark.octagon.fill"
        case .neutral, .accent: return "info.circle"
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let look = OCLook.on
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(8)))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: dp(8)))
        layout {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Image(systemName: glyph).foregroundStyle(tone.color).accessibilityHidden(true)
                Text(text).foregroundStyle(Color.hqLabel).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            trailing
        }
        .font(Font.hq(.footnote))
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        .background(tone == .neutral ? OCColor.card : tone.color.opacity(look ? 0.08 : 0.13), in: shape)
        .overlay { if look { shape.strokeBorder(tone == .neutral ? OCColor.edge : tone.color.opacity(0.32), lineWidth: HQShape.hairline) } }
        .accessibilityElement(children: .contain)
    }
}

extension OCNotice where Trailing == EmptyView {
    init(_ text: String, tone: OCTone = .neutral, systemImage: String? = nil) {
        self.init(text, tone: tone, systemImage: systemImage, trailing: { EmptyView() })
    }
}

/// Nothing here yet, or nothing matches: two lines in the middle and, when there is one, the way forward.
struct OCEmpty<Action: View>: View {
    var title: String
    var message: String?
    var systemImage: String?
    @ViewBuilder var action: Action

    init(_ title: String, message: String? = nil, systemImage: String? = nil, @ViewBuilder action: () -> Action) {
        self.title = title
        self.message = message
        self.systemImage = systemImage
        self.action = action()
    }

    var body: some View {
        VStack(spacing: dp(6)) {
            if let systemImage {
                Image(systemName: systemImage).font(Font.hq(.title2)).foregroundStyle(Color.hqLabel3).padding(.bottom, dp(4))
                    .accessibilityHidden(true)
            }
            Text(title).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
            if let message {
                Text(message).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action.padding(.top, dp(8))
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(32))
    }
}

extension OCEmpty where Action == EmptyView {
    init(_ title: String, message: String? = nil, systemImage: String? = nil) {
        self.init(title, message: message, systemImage: systemImage, action: { EmptyView() })
    }
}

/// A folding group: its head (icon, name, a grey line, a summary at the right) opens the rows under it.
struct OCFold<Content: View>: View {
    var title: String
    var subtitle: String?
    var systemImage: String?
    var summary: String?
    @Binding var isOpen: Bool
    @ViewBuilder var content: Content

    init(_ title: String, subtitle: String? = nil, systemImage: String? = nil, summary: String? = nil,
         isOpen: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.systemImage = systemImage
        self.summary = summary
        _isOpen = isOpen
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if HQMotion.reduced { isOpen.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { isOpen.toggle() } }
            } label: {
                head
            }
            .ocPress()
            .accessibilityValue(isOpen ? "Open" : "Closed")
            if isOpen {
                OCDivider().padding(.leading, dp(16))
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    private var head: some View {
        var row = OCRow(title, subtitle: subtitle, value: summary) {
            if let systemImage { OCRowIcon(systemName: systemImage, tone: .accent) }
        } trailing: {
            Image(systemName: "chevron.right")
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .rotationEffect(.degrees(isOpen ? 90 : 0))
                .accessibilityHidden(true)
        }
        row.titleWeight = .semibold
        return row
    }
}

/// A hairline across a card (between groups of loose content in an `OCCard`).
struct OCDivider: View {
    var body: some View { Rectangle().fill(OCColor.divider).frame(height: HQShape.hairline) }
}
