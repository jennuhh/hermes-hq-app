// [project-cards] Group By Project draws each project as a card (owner, 2026-10-31: "A + B, the card with the line on
// the inside"). The card is drawn in slices, one per list item: the header is its top, each chat and Show More a middle,
// New Chat its foot. Only an open project has its card (owner: "only have a shadow when selected"); a closed one is a
// row on the page, as Pinned's, until a dragged chat is held over it. A line runs from the project's folder down through each chat's face to New
// Chat, so every bot's chat reads as part of the project. Rows are Pinned's size (owner: "everything is too big").
//
// Pictures: artifacts/project-groups/mock3.html. The cells draw their slice as a background (so a press can fill it);
// the header and New Chat, which are never pressed as cells, draw theirs in SwiftUI (the header's a UIKit piece in it, for
// its fade). All share `ProjectCard`'s numbers.

import SwiftUI
import UIKit

/// Where a piece of a project's card sits.
enum ProjectCardSlice {
    /// A closed project with a dragged chat held over it: its header is the whole card.
    case whole
    /// An open project's header.
    case top
    /// A chat or Show More.
    case middle
    /// New Chat, the card's last row.
    case bottom

    /// A chat, Show More and New Chat are cells the layout already sets in to the card's edges (`ProjectCard.inset`);
    /// the header is the list's full width.
    var inCell: Bool { self == .middle || self == .bottom }
}

@MainActor enum ProjectCard {
    /// The card stands this far in from the list's edges.
    static let inset: CGFloat = MacIdiom.pt(12)
    /// Space above and below each card (the "Projects" caption has its own).
    static let gap: CGFloat = MacIdiom.pt(12)
    /// Space between two closed projects: none, they are rows on the page 44 pt apart, as Pinned's.
    static let rowGap: CGFloat = 0
    static var radius: CGFloat {
        guard Theme.isDesktop else { return 22 }
        let sheet = HQShape.desktopRadius(.sheet)
        return sheet == 0 ? 0 : min(22, sheet + 2)
    }
    /// The face column: 40 pt from the list's edge plus 20 pt in, as Pinned's rows, so faces line up with Pinned's.
    /// [card-gutters] Owner 2026-11-15 (a screenshot of Sessions, Bot Faces off): "there's less open space on the right
    /// hand side than there is on the left … the stuff that's on the left should move over to the left". Under Group By
    /// Recent no face is wider than `face`, so the column is the face's own width (40 pt left 6 pt of air each side of a
    /// folder and 16 pt each side of a dot): the folder starts where "Projects" and Pinned's titles do, and a chat's
    /// title 14 pt further left. The other groupings keep the 40 pt column of their 40 pt faces.
    /// [slim-rail] Owner 2026-11-15 (build 1017 on his phone, Bot Faces off): "You happy with the spacing on the
    /// left???", then "Slim the rail ~10pt more (Bot Faces off)". With no faces the column held an 8 pt dot in 28 pt:
    /// it is `slimColumn` wide, the folder stands in it without its box, and the names start 10 pt further left.
    static var column: CGFloat {
        Theme.isDesktop ? DesktopRows.face : slim ? slimColumn : fresh ? face : Density.ios(40, 32)   // [density] the chat rows' column too
    }
    static var slimColumn: CGFloat { Density.ios(18, 16) }
    /// [slim-rail] Group By Recent with Bot Faces off, outside the Desktop Look (the list sets it as it reloads).
    static var facesOff = false
    static var slim: Bool { fresh && facesOff && !Theme.isDesktop }
    static var columnGap: CGFloat { Theme.isDesktop ? DesktopRows.gap : fresh ? Density.ios(10, 8) : Density.ios(12, 10) }
    /// [card-gutters] Group By Recent is drawn (the list sets it as it reloads, and draws every row again when it flips).
    static var fresh = false
    /// [card-gutters] The least room between a title and its time in a card's or Recent's row (it was 8: a long title
    /// read as running into its time).
    static let titleGap: CGFloat = MacIdiom.pt(12)
    /// [soft-cards] Owner 2026-11-13 (a screenshot of Sessions): on a soft card the chats stand `side` in from the list's
    /// edge and the projects did not, so a project's folder stood 10 pt left of the faces over and under it. On a card
    /// the projects, and the chats inside an open one, keep the same column as every other chat.
    static var lead: CGFloat { soft ? gutter + BackdropCards.side : gutter }
    /// [projects-tidy] The list's side margin (`ListGutter`: 14 pt on the Mac).
    static var gutter: CGFloat { ListGutter.side }
    /// Compact Option 2A project tile size (28pt on iOS, 28pt on Mac) so 7-10 projects fit cleanly above the fold.
    static var grokTileSize: CGFloat { dp(28) }
    static let grokCardRadius: CGFloat = 14
    static let grokTreeRadius: CGFloat = 8
    static let grokTreeWidth: CGFloat = 1.5
    static let grokTreeStemEnd: CGFloat = 15
    static var grokTreeStroke: Color { Color(uiColor: ChatPalette.strokePrimary).opacity(0.68) }
    static var grokTreeX: CGFloat { lead + (Density.compact ? face : grokTileSize) / 2 }
    static var grokNestedAvatarLead: CGFloat { grokTreeX + grokTreeStemEnd + 6 }
    /// The line's centre: the middle of the face column.
    static var lineX: CGFloat { lead + column / 2 }
    static let lineWidth: CGFloat = MacIdiom.half(2)
    /// The text's trailing edge inside the card. [card-gutters] On a soft card, as far in from the card's right edge as
    /// the captions and the folders are from its left (20 pt): the times, the ⋯ and See All end on one edge.
    static var trailing: CGFloat { soft ? gutter + BackdropCards.side : gutter + 6 }
    /// The same edges in the card's own cells (a chat, Show More, New Chat), which start at the card's edge, so a swipe
    /// moves a chat inside the card and its buttons sit inside it.
    static var cellLead: CGFloat { lead - inset }
    static var cellTrailing: CGFloat { trailing - inset }
    static var cellLineX: CGFloat { lineX - inset }
    /// A closed project's trailing edge on the page: a chat row's, so its count stands under Pinned's times.
    /// [card-gutters] On a soft card, the card's own edge (a closed project's ⋯ stood 12 pt from the card's side).
    static var pageTrailing: CGFloat { soft ? gutter + BackdropCards.side : gutter }
    /// A chat's face, and the space above and below it in its row (a one-line row is 44 pt, as Pinned's).
    static var face: CGFloat { Theme.isDesktop ? HQFont.scaled(22) : Density.ios(28, 22) }
    static var rowPad: CGFloat { Theme.isDesktop ? 7 : SessionRowView.macTight(8, 5, mac: 4) }   // [mac-pane] 36 pt rows on the Mac, as a chat's
    /// Where a row's face (and its node on the line) is centred, from the row's top.
    static var nodeY: CGFloat { rowPad + face / 2 }
    /// An open card's header and New Chat stand this much further in from the card's rounded ends.
    static let cardTop: CGFloat = MacIdiom.half(4)
    /// The line stops this far short of a face, so it reads as passing behind it.
    static let lineClearance: CGFloat = MacIdiom.half(3)

    /// [soft-cards] Sessions stands on soft cards (Theme › App Background › Soft Cards, the app's picture showing): the
    /// projects share one soft card, and an open project draws no card of its own on it (its line holds its chats).
    static var soft: Bool { Backdrop.app.cards && Backdrop.app.shows }
    /// [project-card-colour] Owner 2026-11-17 ("What about the background behind an opened project folder? Keep or
    /// get rid of?", then "Yes" to keeping it and making it show in every look): the theme's card, stepped toward its
    /// ink where it stood too close to the page to read as a card (31 of 84 looks: the Desktop Look's, Paper light,
    /// Rose Pine, Catppuccin, Everforest light), as the project page's header card is (`ProjectPageHeader.fill`). A
    /// closed project's folder box, a piece of this card, shows in those looks too.
    static var fill: UIColor { soft ? SoftCard.rowClear : ProjectPageHeader.fill }
    static var pressedFill: UIColor { soft ? SoftCard.rowPressed : HQPalette.cellPressed }
    /// The folder's box on the card: the page colour in light, a raised grey in dark.
    static let box: UIColor = {
        let raised = HQPalette.fill3, page = HQPalette.page     // read here: the provider resolves off the main thread
        return UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark ? raised.resolvedColor(with: traits) : page.resolvedColor(with: traits)
        }
    }()
    /// The folder's box on the page (a closed project): a small piece of card. On a soft card, a shade of the ink.
    static var boxOnPage: UIColor { soft ? SoftCard.rowPressed : fill }
    static var line: UIColor { HQPalette.separator }
    /// Whisper-quiet Sand hairline border on open project cards in standard look; full stroke in Desktop Look.
    static var edge: UIColor? { Theme.isDesktop ? HQPalette.stroke : (soft ? nil : ChatPalette.strokeSecondary) }
    static let edgeWidth: CGFloat = 1

    /// The piece of card behind a cell: the card's fill (the press's while pressed), its corners where the slice has them.
    /// `edged` false: a chat over `ProjectCardUnderRow`, which draws the card's edges; the chat's piece stops short of
    /// them, so a swipe doesn't slide a copy of the edge across the card.
    /// `line`: the project's line through the piece (a chat's, with its gap round the face).
    static func background(_ slice: ProjectCardSlice, _ state: UICellConfigurationState, edged: Bool = true,
                           line: ProjectCardSliceView.Line = .none) -> UIBackgroundConfiguration {
        var background = UIBackgroundConfiguration.clear()
        let view = ProjectCardSliceView(slice: slice)
        view.edged = edged
        view.line = line
        var pressed = state.isHighlighted || state.isSelected
        #if targetEnvironment(macCatalyst)
        if DeviceWord.isMac, let mark = MacSelection.fill(selected: state.isSelected, pressed: state.isHighlighted, in: .list) {
            view.mark = mark
            pressed = false
        }
        #endif
        view.fillColor = pressed ? pressedFill : fill
        background.customView = view
        return background
    }

    /// Background slice for a nested live chat cell grouped beneath a collapsed project row (Sand `14 pt` card).
    static func nestedBackground(last: Bool, _ state: UICellConfigurationState) -> UIBackgroundConfiguration {
        var background = UIBackgroundConfiguration.clear()
        let view = ProjectNestedSliceView(slice: last ? .bottom : .middle)
        var pressed = state.isHighlighted || state.isSelected
        #if targetEnvironment(macCatalyst)
        if DeviceWord.isMac, let mark = MacSelection.fill(selected: state.isSelected, pressed: state.isHighlighted, in: .list) {
            view.mark = mark
            pressed = false
        }
        #endif
        view.fillColor = pressed ? pressedFill : fill
        background.customView = view
        return background
    }

    /// The rect the card's rounded box is drawn in for a slice of `bounds`: past the slice's open ends, so only the
    /// corners the slice has show (the rest is clipped).
    static func box(for slice: ProjectCardSlice, in bounds: CGRect) -> CGRect {
        let r = radius * 2
        var box = bounds.insetBy(dx: slice.inCell ? 0 : inset, dy: 0)
        switch slice {
        case .whole: break
        case .top: box.size.height += r
        case .middle: box.origin.y -= r; box.size.height += r * 2
        case .bottom: box.origin.y -= r; box.size.height += r
        }
        return box
    }
}

/// A cell's piece of card (UIKit, so the cell's press fills it).
final class ProjectCardSliceView: UIView {
    var fillColor: UIColor = ProjectCard.fill { didSet { setNeedsLayout() } }
    /// [mac] The Mac's selection over the card.
    var mark: UIColor? { didSet { setNeedsLayout() } }
    /// [mac] Pointer hover clipped to the card slice when the row isn't selected/pressed.
    var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }
    /// Draws the card's edges (the Desktop Look's); without them it stands clear of where they go.
    var edged = true { didSet { setNeedsLayout() } }
    var slice: ProjectCardSlice { didSet { if slice != oldValue { setNeedsLayout() } } }
    /// [card-line-swipe] The project's line through a chat's own piece, at `x` (`ProjectCard.cellLineX`, handed in so the
    /// line moves when the column does), with a gap round its face (`node`, from the top, `clear` each way). The piece hides while the chat slides, and the line with it (owner
    /// 2026-11-04: the lines above and below went with the row; "The line should disappear when sliding a session").
    enum Line: Equatable { case none, node(x: CGFloat, y: CGFloat, clear: CGFloat) }
    var line: Line = .none { didSet { if line != oldValue { setNeedsLayout() } } }
    private let fillLayer = CAShapeLayer()
    private let hoverLayer = CAShapeLayer()
    private let markLayer = CAShapeLayer()
    private let edgeLayer = CAShapeLayer()
    private let lineLayer = CAShapeLayer()

    init(slice: ProjectCardSlice) {
        self.slice = slice
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.addSublayer(fillLayer)
        layer.addSublayer(hoverLayer)
        layer.addSublayer(markLayer)
        layer.addSublayer(edgeLayer)
        layer.addSublayer(lineLayer)
        edgeLayer.fillColor = nil
        edgeLayer.lineWidth = ProjectCard.edgeWidth
        lineLayer.fillColor = nil
        lineLayer.lineWidth = ProjectCard.lineWidth
        lineLayer.lineCap = .butt
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ProjectCardSliceView, _) in view.setNeedsLayout() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let edge = ProjectCard.edge
        let strokeW: CGFloat = Theme.isDesktop ? ProjectCard.edgeWidth : HQShape.pixel(traitCollection.displayScale)
        let box = ProjectCard.box(for: slice, in: bounds).insetBy(dx: edge != nil && !edged ? strokeW : 0, dy: 0)
        let radius = ProjectCard.radius
        let rounded = UIBezierPath(roundedRect: box, cornerRadius: radius).cgPath
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.path = rounded
        fillLayer.fillColor = fillColor.resolvedColor(with: traitCollection).cgColor
        #if targetEnvironment(macCatalyst)
        let showHover = hovered && mark == nil
        hoverLayer.path = showHover ? rounded : nil
        hoverLayer.fillColor = showHover ? MacHover.rowFill.resolvedColor(with: traitCollection).cgColor : nil
        #else
        hoverLayer.path = nil
        hoverLayer.fillColor = nil
        #endif
        markLayer.path = mark == nil ? nil : rounded
        markLayer.fillColor = mark?.resolvedColor(with: traitCollection).cgColor
        if let edge, edged {
            edgeLayer.lineWidth = strokeW
            edgeLayer.path = UIBezierPath(roundedRect: box.insetBy(dx: strokeW / 2, dy: strokeW / 2), cornerRadius: radius).cgPath
            edgeLayer.strokeColor = edge.resolvedColor(with: traitCollection).cgColor
        } else {
            edgeLayer.path = nil
        }
        lineLayer.path = linePath()
        lineLayer.strokeColor = ProjectCard.line.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }

    /// As `ProjectLine` draws it.
    private func linePath() -> CGPath? {
        let end = bounds.height
        let path = UIBezierPath()
        switch line {
        case .none: return nil
        case .node(let x, let y, let clear):
            if y - clear > 0 { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: y - clear)) }
            if end > y + clear { path.move(to: CGPoint(x: x, y: y + clear)); path.addLine(to: CGPoint(x: x, y: end)) }
        }
        return path.cgPath
    }
}

/// UIKit card slice for a Grok Bot / Sand grouped live-project container (`14 pt` continuous corners, `0.5 pt` hairline rim,
/// inset `ProjectCard.inset` from list edges so content inside aligns cleanly with uncarded rows).
final class ProjectNestedSliceView: UIView {
    var fillColor: UIColor = ProjectCard.fill { didSet { setNeedsLayout() } }
    var mark: UIColor? { didSet { setNeedsLayout() } }
    var hovered = false { didSet { if hovered != oldValue { setNeedsLayout() } } }
    var slice: ProjectCardSlice { didSet { if slice != oldValue { setNeedsLayout() } } }
    private let fillLayer = CAShapeLayer()
    private let hoverLayer = CAShapeLayer()
    private let markLayer = CAShapeLayer()
    private let edgeLayer = CAShapeLayer()

    init(slice: ProjectCardSlice) {
        self.slice = slice
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        clipsToBounds = true
        layer.addSublayer(fillLayer)
        layer.addSublayer(hoverLayer)
        layer.addSublayer(markLayer)
        layer.addSublayer(edgeLayer)
        edgeLayer.fillColor = nil
        registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: ProjectNestedSliceView, _) in
            view.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let radius = ProjectCard.grokCardRadius
        let extend = radius * 2
        let strokeW = HQShape.pixel(traitCollection.displayScale)
        var box = bounds.insetBy(dx: ProjectCard.inset, dy: 0)
        switch slice {
        case .whole: break
        case .top: box.size.height += extend
        case .middle: box.origin.y -= extend; box.size.height += extend * 2
        case .bottom:
            box.origin.y -= extend
            box.size.height += extend - 4
        }
        let rounded = UIBezierPath(roundedRect: box, cornerRadius: radius).cgPath
        let edgeColor = traitCollection.userInterfaceStyle == .dark ? ChatPalette.strokeTertiary : ChatPalette.strokeSecondary
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fillLayer.path = rounded
        fillLayer.fillColor = fillColor.resolvedColor(with: traitCollection).cgColor
        #if targetEnvironment(macCatalyst)
        let showHover = hovered && mark == nil
        hoverLayer.path = showHover ? rounded : nil
        hoverLayer.fillColor = showHover ? MacHover.rowFill.resolvedColor(with: traitCollection).cgColor : nil
        #else
        hoverLayer.path = nil
        hoverLayer.fillColor = nil
        #endif
        markLayer.path = mark == nil ? nil : rounded
        markLayer.fillColor = mark?.resolvedColor(with: traitCollection).cgColor
        edgeLayer.lineWidth = strokeW
        edgeLayer.path = UIBezierPath(roundedRect: box.insetBy(dx: strokeW / 2, dy: strokeW / 2), cornerRadius: max(0, radius - strokeW / 2)).cgPath
        edgeLayer.strokeColor = edgeColor.resolvedColor(with: traitCollection).cgColor
        CATransaction.commit()
    }
}

/// SwiftUI wrapper for `ProjectNestedSliceView` (used on the header top slice of a live-nested project card).
struct ProjectNestedCardSlice: UIViewRepresentable {
    var slice: ProjectCardSlice
    var hovered = false
    func makeUIView(context: Context) -> ProjectNestedSliceView { ProjectNestedSliceView(slice: slice) }
    func updateUIView(_ view: ProjectNestedSliceView, context: Context) {
        let _ = Theme.touch()
        view.slice = slice
        view.fillColor = ProjectCard.fill
        view.hovered = hovered
        view.setNeedsLayout()
    }
}

/// Deterministic status-safe muted folder palette (plum, teal, rose, sage, mauve, slate — strictly excluding
/// amber/orange and system blue so project folder icons never collide with `Needs You` or `New` status markers).
/// Shared identically across Projects list (`2A`), Project Page (`3B`), and Mac Sidebar (`1A`).
enum ProjectTileTint {
    private static let darkRGB: [(r: Double, g: Double, b: Double)] = [
        (0.66, 0.50, 0.86),   // plum
        (0.34, 0.72, 0.70),   // teal
        (0.84, 0.46, 0.56),   // rose
        (0.48, 0.72, 0.56),   // sage
        (0.76, 0.52, 0.78),   // mauve
        (0.58, 0.65, 0.74),   // slate
    ]
    private static let lightRGB: [(r: Double, g: Double, b: Double)] = [
        (0.48, 0.30, 0.72),   // plum
        (0.14, 0.52, 0.50),   // teal
        (0.68, 0.28, 0.38),   // rose
        (0.26, 0.52, 0.35),   // sage
        (0.58, 0.32, 0.62),   // mauve
        (0.36, 0.44, 0.54),   // slate
    ]

    private static func index(for key: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.lowercased().utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return Int(hash % UInt64(darkRGB.count))
    }

    static func color(for key: String, dark: Bool) -> Color {
        let rgb = (dark ? darkRGB : lightRGB)[index(for: key)]
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }

    static func uiColor(for key: String, dark: Bool) -> UIColor {
        let rgb = (dark ? darkRGB : lightRGB)[index(for: key)]
        return UIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
    }
}

/// Shared rounded squircle folder tile used on Projects list cards.
struct ProjectFolderTile: View {
    var key: String
    var look: ProjectLook
    var home = false
    var size: CGFloat = ProjectCard.grokTileSize
    var cornerRadius: CGFloat = dp(10)
    var showsWorkingBadge = false
    var showsFavoriteBadge = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let dark = colorScheme == .dark
        let effectiveLook = home ? ProjectLook() : look
        let explicitColor = effectiveLook.color.map { Color(uiColor: SessionsOrganizer.uiColor($0)) }
        let autoColor: Color? = (!home && explicitColor == nil && effectiveLook.emoji == nil && !key.isEmpty)
            ? ProjectTileTint.color(for: key, dark: dark)
            : nil
        let accent = explicitColor ?? autoColor
        let backed = (effectiveLook.emoji != nil || effectiveLook.symbol != nil) && explicitColor != nil
        let tileFill: Color = {
            if backed, let explicitColor { return explicitColor.opacity(effectiveLook.emoji != nil ? 0.32 : 0.20) }
            if let accent { return accent.opacity(dark ? 0.16 : 0.11) }
            return Color.hqFill3
        }()
        let tileEdge: Color = {
            if let accent { return accent.opacity(dark ? 0.28 : 0.22) }
            return Color(uiColor: dark ? ChatPalette.strokeTertiary : ChatPalette.strokeSecondary)
        }()
        let glyphSize = size * (effectiveLook.emoji != nil ? 0.56 : 0.47)
        return Group {
            if let emoji = effectiveLook.emoji {
                Text(emoji).font(.system(size: glyphSize))   // a11y-font-ok: sized to tile box
            } else if let symbol = effectiveLook.symbol {
                Image(systemName: symbol)
                    .font(.system(size: glyphSize, weight: .semibold))   // a11y-font-ok: sized to tile box
                    .foregroundStyle(accent ?? Color.hqLabel2)
            } else {
                Image(systemName: home ? "house" : accent != nil ? "folder.fill" : "folder")
                    .font(.system(size: glyphSize, weight: .medium))   // a11y-font-ok: sized to tile box
                    .foregroundStyle(accent ?? Color.hqLabel2)
            }
        }
        .frame(width: size, height: size)
        .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(tileFill))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(tileEdge, lineWidth: HQShape.pixel(displayScale))
        }
        .overlay(alignment: .bottomTrailing) {
            if showsWorkingBadge {
                Circle()
                    .frame(width: dp(14), height: dp(14))
                    .offset(x: dp(3.5), y: dp(3.5))
                    .blendMode(.destinationOut)
            } else if showsFavoriteBadge {
                Circle()
                    .frame(width: dp(17), height: dp(17))
                    .offset(x: dp(4), y: dp(4))
                    .blendMode(.destinationOut)
            }
        }
        .compositingGroup()
        .overlay(alignment: .bottomTrailing) {
            if showsWorkingBadge {
                StatusWorkingRing(size: dp(10.5), lineWidth: dp(1.6))
                    .frame(width: dp(14), height: dp(14))
                    .offset(x: dp(3.5), y: dp(3.5))
            } else if showsFavoriteBadge {
                Image(systemName: "star.fill")
                    .font(.system(size: dp(7.5), weight: .bold))   // a11y-font-ok, scale-ok: sized to corner badge
                    .foregroundStyle(Color.hqOrange)
                    .frame(width: dp(14), height: dp(14))
                    .background(Circle().fill(Color(uiColor: ChatPalette.elevated)))
                    .overlay(Circle().strokeBorder(Color(uiColor: ChatPalette.strokeSecondary), lineWidth: HQShape.pixel(displayScale)))
                    .frame(width: dp(17), height: dp(17))
                    .offset(x: dp(4), y: dp(4))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Grok Bot curved SVG-style tree branch (`1.5 pt` stroke, `r = 8 pt` elbow) dropping from the parent project's folder center
/// into each nested live chat row, continuing straight down when more nested chats follow.
struct ProjectTreeBranch: View {
    var x: CGFloat = ProjectCard.grokTreeX
    var targetY: CGFloat
    var stemEnd: CGFloat = ProjectCard.grokTreeStemEnd
    var isLast: Bool

    var body: some View {
        GeometryReader { geo in
            let r = min(ProjectCard.grokTreeRadius, max(2, targetY))
            Path { path in
                path.move(to: CGPoint(x: x, y: 0))
                if targetY > r {
                    path.addLine(to: CGPoint(x: x, y: targetY - r))
                }
                path.addQuadCurve(to: CGPoint(x: x + r, y: targetY), control: CGPoint(x: x, y: targetY))
                path.addLine(to: CGPoint(x: x + stemEnd, y: targetY))
                if !isLast, geo.size.height > targetY - r {
                    path.move(to: CGPoint(x: x, y: max(0, targetY - r)))
                    path.addLine(to: CGPoint(x: x, y: geo.size.height))
                }
            }
            .stroke(ProjectCard.grokTreeStroke,
                    style: StrokeStyle(lineWidth: ProjectCard.grokTreeWidth, lineCap: .butt, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Swipes inside a card

/// The Sessions list's layout, with a piece of card under each chat in an open project. A swipe moves the whole cell,
/// its own piece of card included, and lays its buttons on whatever is under it (owner 2026-11-01: "Sliding session
/// over moves the background with it"). This piece stays, so the card does.
final class SessionsListLayout: BackdropCardLayout {   // [soft-cards] one card behind the projects
    static let cardUnderRow = "sessions.cardUnderRow"
    /// Whether the item at a path is a chat in an open project's card.
    var cardRow: (IndexPath) -> Bool = { _ in false }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let all = super.layoutAttributesForElements(in: rect) else { return nil }
        return all + all.compactMap { $0.representedElementCategory == .cell && cardRow($0.indexPath) ? under($0) : nil }
    }

    override func layoutAttributesForDecorationView(ofKind kind: String, at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard kind == Self.cardUnderRow else { return super.layoutAttributesForDecorationView(ofKind: kind, at: indexPath) }
        return layoutAttributesForItem(at: indexPath).map(under)
    }

    private func under(_ item: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        let under = UICollectionViewLayoutAttributes(forDecorationViewOfKind: Self.cardUnderRow, with: item.indexPath)
        under.frame = item.frame
        under.zIndex = item.zIndex - 10
        under.alpha = item.alpha
        under.isHidden = item.isHidden
        return under
    }

    // MARK: [project-unfold] A group opening or closing

    /// A group a header tap opens or closes (owner, 2026-11-02: "smoothly roll out … not a jarring jump"). Its rows
    /// travel as one piece: opening, from under the header's foot down to their places; closing, back up under it. They
    /// don't fade (the list masks each at the header's foot), so they read as one sheet unrolling from the header. Set
    /// only while the list applies the change.
    struct Unfold {
        /// The group's section after the change, and before it.
        var section: Int
        var oldSection: Int
        var opening: Bool
        /// Opening: how many rows it draws now.
        var count: Int
        /// The header's foot before the change.
        var lip: CGFloat
        /// Closing: its rows' frames before the change, by their index paths then.
        var before: [IndexPath: CGRect] = [:]
        /// How far the rows travel (the last row's foot to the header's foot), worked out once the new layout is ready.
        var shift: CGFloat?
    }
    var unfold: Unfold?

    /// How far the moving rows travel: opening, from the header's foot before to the last row's foot after; closing,
    /// from the last row's foot before to the header's foot after.
    func unfoldShift() -> CGFloat? {
        guard var unfold else { return nil }
        if let shift = unfold.shift { return shift }
        let shift: CGFloat?
        if unfold.opening {
            shift = unfold.count > 0
                ? layoutAttributesForItem(at: IndexPath(item: unfold.count - 1, section: unfold.section)).map { $0.frame.maxY - unfold.lip }
                : nil
        } else {
            let lip = layoutAttributesForSupplementaryView(ofKind: UICollectionView.elementKindSectionHeader,
                                                          at: IndexPath(item: 0, section: unfold.section))?.frame.maxY
            shift = unfold.before.values.map(\.maxY).max().flatMap { bottom in lip.map { bottom - $0 } }
        }
        unfold.shift = shift.map { max(0, $0) }
        self.unfold = unfold
        return unfold.shift
    }

    /// Opening: a row starts that far up, its foot at the header's foot (hidden under it), and comes down whole.
    private func unfoldStart(_ path: IndexPath, _ end: UICollectionViewLayoutAttributes?) -> UICollectionViewLayoutAttributes? {
        guard let unfold, unfold.opening, path.section == unfold.section, let shift = unfoldShift(),
              let start = end?.copy() as? UICollectionViewLayoutAttributes else { return nil }
        start.frame.origin.y -= shift
        start.alpha = 1
        return start
    }

    /// Closing: a row ends that far up from where it was, under the header, whole.
    private func unfoldEnd(_ path: IndexPath, _ start: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes? {
        guard let unfold, !unfold.opening, path.section == unfold.oldSection, let frame = unfold.before[path],
              let shift = unfoldShift() else { return nil }
        start.frame = frame.offsetBy(dx: 0, dy: -shift)
        start.alpha = 1
        return start
    }

    override func initialLayoutAttributesForAppearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        unfoldStart(itemIndexPath, layoutAttributesForItem(at: itemIndexPath))
            ?? super.initialLayoutAttributesForAppearingItem(at: itemIndexPath)
    }

    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let base = super.finalLayoutAttributesForDisappearingItem(at: itemIndexPath)
        let start = base?.copy() as? UICollectionViewLayoutAttributes ?? UICollectionViewLayoutAttributes(forCellWith: itemIndexPath)
        return unfoldEnd(itemIndexPath, start) ?? base
    }

    override func initialLayoutAttributesForAppearingDecorationElement(ofKind elementKind: String,
                                                                       at decorationIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard elementKind == Self.cardUnderRow,
              let start = unfoldStart(decorationIndexPath, layoutAttributesForDecorationView(ofKind: elementKind, at: decorationIndexPath))
        else { return super.initialLayoutAttributesForAppearingDecorationElement(ofKind: elementKind, at: decorationIndexPath) }
        return start
    }

    override func finalLayoutAttributesForDisappearingDecorationElement(ofKind elementKind: String,
                                                                        at decorationIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let base = super.finalLayoutAttributesForDisappearingDecorationElement(ofKind: elementKind, at: decorationIndexPath)
        guard elementKind == Self.cardUnderRow else { return base }
        var start = base?.copy() as? UICollectionViewLayoutAttributes
        if start == nil {
            start = UICollectionViewLayoutAttributes(forDecorationViewOfKind: elementKind, with: decorationIndexPath)
            start?.zIndex = -10
        }
        return start.flatMap { unfoldEnd(decorationIndexPath, $0) } ?? base
    }
}

/// The piece of card under a chat (`SessionsListLayout.cardUnderRow`).
final class ProjectCardUnderRow: UICollectionReusableView {
    private let piece = ProjectCardSliceView(slice: .middle)
    /// [project-unfold] Its chat's place, so an opening or closing group can mask it with its chat.
    private(set) var indexPath: IndexPath?

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        indexPath = layoutAttributes.indexPath
    }

    /// [project-unfold] Its chat's piece of the project's line, drawn here while a project opens: the chat hides its own
    /// piece meanwhile (`SessionListCell.cardPieceHidden`), and with this one bare the line through the chats came only
    /// once the spring had settled, ~0.4 s after the card looked open (owner 2026-11-09, screen recording). None at rest,
    /// so a swiping chat's line still goes with it ([card-line-swipe]).
    var line: ProjectCardSliceView.Line {
        get { piece.line }
        set { piece.line = newValue }
    }

    // [project-unfold] One that left mid-fold kept its faded mask: whole again.
    override func prepareForReuse() {
        super.prepareForReuse()
        layer.mask = nil
        line = .none
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        piece.frame = bounds
        piece.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(piece)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        piece.fillColor = ProjectCard.fill     // read again: the theme may have changed since this view was made
    }
}

/// A chat's cell. In an open project's card, what it draws stops at the card's edges while a swipe moves it, so the chat
/// slides inside the card instead of out over the page. While a cell swipes, UIKit masks it to the list with a view it
/// moves against the cell in step with the slide; in a card that mask's opaque part is narrowed to the card. (A mask of
/// our own lagged the slide's animation: the chat flickered half cut.) No mask from UIKit: the cell isn't swiping and
/// stands inside the card anyway.
final class SessionListCell: UICollectionViewListCell {
    var clipsToCard = false { didSet { fitMask() } }
    private static let cardPiece = 0x48514350, softPiece = 0x48515343

    override var mask: UIView? { didSet { fitMask(); fitPiece() } }

    /// [card-line-swipe] Where the list put it across. A swipe moves the cell by frame; UIKit's mask only comes once
    /// the buttons do, so a short pull would slide the line along with it.
    private var laidOutX: CGFloat?
    private var slid: Bool { laidOutX.map { abs(frame.minX - $0) > 0.5 } ?? false }

    override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
        super.apply(layoutAttributes)
        laidOutX = layoutAttributes.frame.minX
        fitPiece()
    }

    override var frame: CGRect {
        didSet { if frame.minX != oldValue.minX { fitPiece() } }
    }

    /// [project-unfold] Its own piece of card hidden while a fold moves it, faded: over the piece under it the two read
    /// lighter than the card around them. The one under it (`ProjectCardUnderRow`, with the card's edges) draws it alone.
    var cardPieceHidden = false { didSet { fitPiece() } }
    /// [project-unfold] Its own piece of card draws the card's edges too, while a project closes: the one under it
    /// (which has them) goes at once.
    var cardPieceEdged = false {
        didSet {
            guard cardPieceEdged != oldValue else { return }
            if cardPieceEdged { fitPiece() } else { setNeedsUpdateConfiguration() }
        }
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        fitPiece()
    }

    private func fitPiece() {
        // [card-line-swipe] While it slides (UIKit's mask is on, or it stands off its place), the piece under it draws
        // alone: its own piece, and the line in it, would slide with the chat. So its piece of the line is gone meanwhile.
        backgroundConfiguration?.customView?.isHidden = (cardPieceHidden || mask != nil || slid) && clipsToCard
        if cardPieceEdged && clipsToCard { (backgroundConfiguration?.customView as? ProjectCardSliceView)?.edged = true }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cardPieceHidden = false
        cardPieceEdged = false
    }

    private func fitMask() {
        guard let mask else { return }
        let piece = mask.viewWithTag(Self.cardPiece)
        guard clipsToCard else {
            if let piece {
                piece.removeFromSuperview()
                mask.backgroundColor = .black
            }
            // [soft-cards] A chat on a soft card slides inside that card.
            BackdropCards.fit(mask, of: self, tag: Self.softPiece)
            return
        }
        mask.viewWithTag(Self.softPiece)?.removeFromSuperview()
        guard piece == nil else { return }
        // The mask is the list's bounds; the card stands `inset` in from its sides, and inside its edges if it has them.
        let card = UIView(frame: mask.bounds.insetBy(dx: ProjectCard.inset + (ProjectCard.edge == nil ? 0 : ProjectCard.edgeWidth), dy: 0))
        card.tag = Self.cardPiece
        card.backgroundColor = .black
        card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        mask.backgroundColor = .clear
        mask.addSubview(card)
    }
}

/// [project-unfold] A group's header. Over the first project, "Projects" is a view of its own beside the content (not
/// in it): the list moves the content as the project opens or closes (the row going into its card), and the caption
/// above stays where it is.
final class SessionHeaderCell: UICollectionViewListCell {
    private(set) var captionView: (UIView & UIContentView)?
    /// [perf] Last rendered header signature so `refreshVisibleHeaders()` skips rebuilding `UIHostingConfiguration` when nothing changed.
    var renderedHeaderSignature: AnyHashable?

    var caption: UIContentConfiguration? {
        didSet {
            guard let caption else {
                captionView?.removeFromSuperview()
                captionView = nil
                return
            }
            if let captionView, captionView.supports(caption) {
                captionView.configuration = caption
                return
            }
            captionView?.removeFromSuperview()
            let view = caption.makeContentView()
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: topAnchor),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            captionView = view
        }
    }

    // VoiceOver reads "Projects" first, then the row.
    override var accessibilityElements: [Any]? {
        get { captionView.map { [$0, contentView] } ?? super.accessibilityElements }
        set { super.accessibilityElements = newValue }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        caption = nil
        renderedHeaderSignature = nil
    }

    /// [sessions-collapse] "Projects" takes its own taps (it closes every project; See All, Edit): kept over the
    /// content, which UIKit's list cell can bring back to the front as it lays out.
    override func layoutSubviews() {
        super.layoutSubviews()
        if let captionView, subviews.last !== captionView { bringSubviewToFront(captionView) }
    }
}

/// The same piece of card in SwiftUI (the header, New Chat). `highlight`: a dragged chat is held over the project.
struct ProjectCardFill: View {
    var slice: ProjectCardSlice
    var highlight = false
    /// The card's fill under the highlight; false: the highlight alone, over a `ProjectCardPiece`.
    var fills = true

    var body: some View {
        GeometryReader { geo in
            let box = ProjectCard.box(for: slice, in: CGRect(origin: .zero, size: geo.size))
            let shape = RoundedRectangle(cornerRadius: ProjectCard.radius, style: .continuous)
            shape
                .fill(fills ? Color(uiColor: ProjectCard.fill) : .clear)
                .overlay { if highlight { shape.fill(Color.hqTint.opacity(0.12)) } }
                .overlay {
                    if highlight {
                        shape.strokeBorder(Color.hqTint.opacity(0.56), lineWidth: dp(1.5))
                    } else if fills, let edge = ProjectCard.edge {
                        shape.strokeBorder(Color(uiColor: edge), lineWidth: HQShape.hairline)
                    }
                }
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
        }
        .clipped()
        .accessibilityHidden(true)
    }
}

/// [project-unfold] A project header's piece of card in UIKit, so its fade as the project opens or closes is Core
/// Animation's: the list's spring, begun with the chats' own fade as the change is committed. SwiftUI's fade ran about
/// 4 frames behind theirs, a seam where the folder's card met the chats' (2026-11-02, frame by frame). A tap mid-fade
/// turns it round from where it stands, as the chats' does.
struct ProjectCardPiece: UIViewRepresentable {
    var slice: ProjectCardSlice
    var shown: Bool
    /// A fold's motion runs: the change fades on its spring, otherwise it's at once.
    var fades: Bool

    func makeUIView(context: Context) -> ProjectCardSliceView {
        let view = ProjectCardSliceView(slice: slice)
        view.alpha = shown ? 1 : 0
        return view
    }

    func updateUIView(_ view: ProjectCardSliceView, context: Context) {
        view.slice = slice
        Self.fade(view, shown: shown, fades: fades)
    }

    /// In or out on the fold's spring (`fades`), from where its fade stands; otherwise at once.
    static func fade(_ view: UIView, shown: Bool, fades: Bool) {
        let alpha: CGFloat = shown ? 1 : 0
        guard view.alpha != alpha else { return }
        let from = view.layer.presentation().map { CGFloat($0.opacity) } ?? view.alpha
        UIView.performWithoutAnimation { view.alpha = alpha }
        view.layer.removeAnimation(forKey: "fade")
        guard fades else { return }
        view.layer.add(SessionsViewController.unfoldFade(from: from - alpha), forKey: "fade")
    }
}

/// [project-unfold] An open project header's piece of the project's line, from under the folder to the first chat, in
/// UIKit so it fades with the header's card (`ProjectCardPiece`): on SwiftUI's fade it stayed under the folder 4-6
/// frames after the card had gone (2026-11-03, frame by frame). Drawn as `ProjectLine` draws it.
struct ProjectLinePiece: UIViewRepresentable {
    var top: CGFloat
    var shown: Bool
    var fades: Bool
    /// [card-gutters] The line's centre, handed in: the column is narrower under Group By Recent.
    var x = ProjectCard.lineX

    final class LineView: UIView {
        var top: CGFloat = 0 { didSet { if top != oldValue { setNeedsLayout() } } }
        var x: CGFloat = 0 { didSet { if x != oldValue { setNeedsLayout() } } }
        private let line = CAShapeLayer()

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            line.fillColor = nil
            line.lineWidth = ProjectCard.lineWidth
            line.lineCap = .butt
            layer.addSublayer(line)
            registerForTraitChanges([UITraitUserInterfaceStyle.self, ThemeGenerationTrait.self]) { (view: LineView, _) in view.setNeedsLayout() }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            line.path = bounds.height > top ? UIBezierPath(rect: CGRect(x: x, y: top, width: 0, height: bounds.height - top)).cgPath : nil
            line.strokeColor = ProjectCard.line.resolvedColor(with: traitCollection).cgColor   // read again: the theme may have changed
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> LineView {
        let view = LineView()
        view.top = top
        view.x = x
        view.alpha = shown ? 1 : 0
        return view
    }

    func updateUIView(_ view: LineView, context: Context) {
        view.top = top
        view.x = x
        ProjectCardPiece.fade(view, shown: shown, fades: fades)
    }
}

/// The project's line through one row: from `top` to `bottom` (nil: the row's foot), leaving a gap around the row's node
/// at `node` (`clear` each way). Dashed into New Chat, the place the next chat will go.
struct ProjectLine: View {
    /// The line's centre from the view's leading edge (`cellLineX` in the card's cells).
    var x = ProjectCard.lineX
    var top: CGFloat = 0
    var bottom: CGFloat? = nil
    var node: CGFloat? = nil
    var clear: CGFloat = 0
    var dashed = false

    var body: some View {
        GeometryReader { geo in
            let end = bottom ?? geo.size.height
            Path { path in
                if let node {
                    let above = node - clear, below = node + clear
                    if above > top { path.move(to: CGPoint(x: x, y: top)); path.addLine(to: CGPoint(x: x, y: above)) }
                    if end > below { path.move(to: CGPoint(x: x, y: below)); path.addLine(to: CGPoint(x: x, y: end)) }
                } else if end > top {
                    path.move(to: CGPoint(x: x, y: top))
                    path.addLine(to: CGPoint(x: x, y: end))
                }
            }
            .stroke(Color(uiColor: ProjectCard.line),
                    style: StrokeStyle(lineWidth: ProjectCard.lineWidth, lineCap: .butt, dash: dashed ? [4, 4] : []))
        }
        .accessibilityHidden(true)
    }
}

/// A bot as a project's card names it: its profile, face and display name.
struct ProjectBot: Hashable {
    var profile: String
    var head: JSONValue?
    var name: String
}

/// A project's header as the top of its card (open; closed, a row on the page): one line, as Pinned's rows (owner,
/// 2026-11-01: "they should just be one line each, so that it's easy just to see the name of the project"). The folder
/// (Home: a house) in a box the size of a face, the name (star, how many chats it holds while closed, caret), then on
/// the right the working dots while a bot works in it (closed), its unread count, and the time of its newest chat
/// (closed). Its bots are VoiceOver's alone: an open card's chats show their own faces.
struct ProjectCardHeader: View {
    /// [card-gutters] The column in use, as an input: the row is drawn again when the grouping (or Bot Faces) changes
    /// it (a header whose own values had not changed kept the old column).
    var column = ProjectCard.column
    var title: String
    var summary: SessionProjectSummary
    var favorite = false
    var folds = true
    /// [project-opens-page] The row opens the project's page (nothing unfolds under it).
    var opensPage = false
    var dropTarget = false
    /// [project-unfold] Opening or closing: what changes across the row (the count, time and dots tucking away, the
    /// caret, the card's fill) moves on this. Its move down into the card is the list's (see `rowShift`).
    var motion: Animation? = nil
    /// [header-menus] Room at the far right for the header's ⋯, which its header sets over it (`HeaderMenuSpot`).
    var menuSpot = false
    /// [projects-tidy] The pointer is over the row.
    var over = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    private var large: Bool { typeSize.isAccessibilitySize }
    private var desk: Bool { Theme.isDesktop && !large }
    private var open: Bool { !summary.collapsed }
    /// [projects-tidy] Owner 2026-11-22 (the Mac's Projects side: "very visually messy"; a row held a boxed folder, the
    /// name, a star, a count, a caret, a time and a ⋯). The Mac's row that opens a page is quieter: the folder without
    /// its box, no caret, and a trailing ⋯ under the pointer. A click on the row opens the page.
    private var quiet: Bool { DeviceWord.isMac && opensPage && !large }
    /// Grok Bot / Sand project row on BOTH Mac and iOS: calm decluttered row with tinted folder tile, cutout corner
    /// star & working badges, and curved tree connectors to live nested chats inside a bordered card.
    private var grokRow: Bool { opensPage && !Theme.isDesktop && !large }
    /// 2-line Grok Bot rhythm at standard density (collapses cleanly to 1-line when Compact density or Bot Faces off).
    private var grokTwoLine: Bool { grokRow && !Density.compact && !ProjectCard.slim }
    private var showsNestedCard: Bool { grokRow && summary.hasNested && !ProjectCard.soft && !carded }
    private var hoverMenu: Bool { quiet && menuSpot && !grokRow }
    /// [projects-tidy] Owner 2026-11-22 ("more left align the projects so that the sessions under them can feel like
    /// they belong to them"): the quiet row's folder stands on the list's edge, where "Projects" starts, in a column
    /// its own size (it was centred in a face's column, 9 pt in from the caption in the Desktop Look), and its name
    /// straight after. The chats under it then start further in than their project does.
    /// The column is the glyph's own width (a face's left 7 pt of air after it), so the name, and the chats under it,
    /// start closer to the edge.
    static var quietColumn: CGFloat { (ProjectCard.face * 0.8).rounded() }
    // [ui-sizing] Compact's callout, as the chat rows under it.
    private var nameFont: Font {
        if grokTwoLine { return Font.hq(.callout).weight(.semibold) }
        if grokRow { return Font.hq(.callout).weight(.medium) }
        return desk || Density.compact ? Font.hq(.callout).weight(.semibold) : Font.hq(.body).weight(.semibold)
    }
    /// The header sits on its card: open, or closed with a dragged chat held over it.
    private var carded: Bool { open || dropTarget }
    private var boxSize: CGFloat { grokTwoLine ? ProjectCard.grokTileSize : ProjectCard.face }
    /// [openclaw-look] One of the gateway's own groups in the OpenClaw Look on an iPhone: chats.html's `.fd`, a plain
    /// tile of `--bg-hover` (7 pt corners, no ring) at the chat faces' size, standing where Pinned's faces do so its
    /// name starts under theirs (review 2026-12-09: a ringed, wider tile put the names 14 pt right of the titles).
    private var ocTile: Bool { summary.ownGroup && Theme.isDesktop && !DeviceWord.isMac && !grokRow && ProjectCard.fresh }
    /// The fresh rows' face (`SessionRowView.freshBody`) and where it stands from the list's edge.
    private var ocFace: CGFloat { HQFont.scaled(DesktopRows.roomy ? 24 : 20) }
    private var ocFaceX: CGFloat { (ProjectCard.soft ? ProjectCard.gutter : dp(4)) + dp(14) }
    /// The tile's column, so the name starts at the fresh rows' titles (`SessionRowView.freshTitleLead`).
    private var ocColumn: CGFloat { max(ocFace, SessionRowView.freshTitleLead - ocFaceX - ProjectCard.columnGap) }
    /// An open card's folder stands a little lower than a row's face, clear of the card's rounded top.
    private var topPad: CGFloat {
        if showsNestedCard { return dp(10) }
        if grokTwoLine { return dp(8) }
        return Self.topPad(open: open)
    }
    private var bottomPad: CGFloat {
        if showsNestedCard { return dp(6) }
        if grokTwoLine { return dp(8) }
        return ProjectCard.rowPad
    }
    static func topPad(open: Bool) -> CGFloat { ProjectCard.rowPad + (open ? ProjectCard.cardTop : 0) }

    var body: some View {
        HStack(alignment: large ? .top : .center, spacing: grokTwoLine ? dp(10) : ProjectCard.columnGap) {
            folder
                .animation(motion, value: carded)   // motion-ok: nil unless a fold's unfold runs (reload skips it under Reduce Motion)
                .geometryGroup()   // [project-unfold] its move down is the list's: only what changes inside it animates
                .frame(width: ocTile && !carded ? ocColumn : grokTwoLine ? boxSize : quiet ? Self.quietColumn : ProjectCard.column,
                       alignment: .leading)
                .padding(.leading, ocTile && !carded ? ocFaceX - ProjectCard.lead : 0)
            Group {
                if grokTwoLine {
                    grokTwoLineBody
                } else if DeviceWord.isMac && !large {
                    // [mac] A narrow list: the count goes first, then the time, before the name is cut short (it
                    // read "Pro…" beside "1 › 1:55 PM"). Each choice is measured with the name capped at `keep`, so a
                    // long name in a wide list still truncates with its count and time beside it.
                    ViewThatFits(in: .horizontal) {
                        line(count: true, time: true)
                        line(count: false, time: true)
                        line(count: false, time: false)
                    }
                } else {
                    line(count: true, time: true)
                }
            }
            .frame(minHeight: boxSize)
            // [project-unfold] An open card's right edge further in, inside the row, so it moves with the rest across.
            .padding(.trailing, open ? max(0, ProjectCard.trailing - ProjectCard.pageTrailing) : 0)
            // [project-unfold] Across only: nothing in here moves up or down, so a busy moment can't make the row jolt.
            .animation(motion, value: summary.collapsed)   // motion-ok: nil unless a fold's unfold runs (reload skips it under Reduce Motion)
            .geometryGroup()   // [project-unfold] its move down is the list's: only what changes inside it animates
        }
        .padding(.top, topPad)
        .padding(.bottom, bottomPad)
        .padding(.leading, ProjectCard.lead)
        .padding(.trailing, ProjectCard.pageTrailing)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if targetEnvironment(macCatalyst)
        .background {
            if !carded && !showsNestedCard && over && (opensPage || folds) {
                RoundedRectangle(cornerRadius: MacSelection.radius, style: .continuous)
                    .fill(Color(uiColor: MacHover.rowFill))
                    .padding(.top, MacSelection.insets.top)
                    .padding(.bottom, MacSelection.insets.bottom)
                    .padding(.leading, MacSelection.insets.leading)
                    .padding(.trailing, MacSelection.insets.trailing)
                    .allowsHitTesting(false)
            }
        }
        #endif
        // [project-unfold] Both always there, faded in and out: only the fade animates (a removed piece faded where it
        // stood while its row moved), the move down is the list's.
        .background(alignment: .topLeading) {
            if showsNestedCard {
                // Seamless vertical tree trunk leaving the bottom of the folder tile into the first nested live chat.
                GeometryReader { geo in
                    let x = ProjectCard.grokTreeX
                    let startY = topPad + boxSize + dp(1.5)
                    if geo.size.height > startY {
                        Path { path in
                            path.move(to: CGPoint(x: x, y: startY))
                            path.addLine(to: CGPoint(x: x, y: geo.size.height))
                        }
                        .stroke(ProjectCard.grokTreeStroke,
                                style: StrokeStyle(lineWidth: ProjectCard.grokTreeWidth, lineCap: .butt))
                    }
                }
                .accessibilityHidden(true)
            } else {
                // An open card's line leaves the folder for the first chat.
                // [slim-rail] The bare folder is shorter than its box: the line starts closer under it.
                ProjectLinePiece(top: topPad + boxSize + ProjectCard.lineClearance - (ProjectCard.slim ? 5 : 0), shown: open, fades: motion != nil)
            }
        }
        .background {
            if grokTwoLine && summary.needs > 0 && !carded && !showsNestedCard {
                let dark = colorScheme == .dark
                HStack(spacing: 0) {
                    Rectangle()
                        .fill(Color.hqOrange)
                        .frame(width: dp(2.5))   // scale-ok: crisp 2.5pt Needs You leading accent rail
                    // [refine 2026-12-08] Mac: the rail alone, as the chat rows' (`SessionRowView`): no orange wash
                    // across the whole row. The iPhone and iPad keep it.
                    if DeviceWord.isMac {
                        Spacer(minLength: 0)
                    } else {
                        LinearGradient(
                            colors: [Color.hqOrange.opacity(dark ? 0.10 : 0.06), Color.hqOrange.opacity(0)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    }
                }
                .accessibilityHidden(true)
            }
        }
        .background {
            if showsNestedCard {
                ProjectNestedCardSlice(slice: .top, hovered: over)
            } else {
                // [project-unfold] The top of a card unless a closed row is held as a drop target: closing, a whole card's
                // rounded foot left notches of page at the chats' straight top on their way in.
                let slice: ProjectCardSlice = open || !dropTarget ? .top : .whole
                ProjectCardPiece(slice: slice, shown: carded, fades: motion != nil)
                    .overlay { if dropTarget { ProjectCardFill(slice: slice, highlight: true, fills: false) } }
            }
        }
        .animation(HQMotion.reduced ? nil : .snappy(duration: 0.2), value: dropTarget)
    }

    /// Option 2A Compact 2-Line Live-Digest Project Row (~56-60pt tall, fitting 7-10 projects above the fold):
    /// - Line 1: Project name + favorite star + right-aligned non-zero triage badges (`◆ N`, `◌ N`, `N`, or calm grey time) + 1-tap `+` quick-start.
    /// - Line 2: Tappable live digest (amber prompt / live step / latest unread title + `· BotName`, or `N chats · latest` if quiet)
    ///           jumping straight to the top active chat in 1 tap.
    private var grokTwoLineBody: some View {
        let digest = summary.digestSubtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let latest = digest.isEmpty ? (summary.latestTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") : digest
        let countText = summary.total == 1 ? "1 chat" : "\(summary.total) chats"
        let hasActiveBadge = summary.needs > 0 || summary.busy > 0 || summary.ready > 0
        let dark = colorScheme == .dark
        return VStack(alignment: .leading, spacing: dp(2)) {
            HStack(alignment: .center, spacing: dp(6)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(4)) {
                    Text(title)
                        .font(nameFont)
                        .foregroundStyle(dropTarget ? Color.hqTint : Color.hqLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if favorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: dp(10), weight: .semibold))   // a11y-font-ok: compact favorite mark
                            .foregroundStyle(Color.hqLabel3)
                            .accessibilityHidden(true)
                    }
                }
                Spacer(minLength: dp(6))
                if summary.needs > 0 {
                    HStack(spacing: dp(4)) {
                        StatusDiamond(size: dp(5.5), color: Color.hqOrange)
                        Text(BadgeMath.badge(summary.needs))
                            .font(Font.hq(.caption2).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqOrange)
                    }
                    .padding(.horizontal, dp(6))
                    .frame(minHeight: dp(20))
                    .background(Capsule().fill(Color.hqOrange.opacity(dark ? 0.18 : 0.12)))
                    .accessibilityHidden(true)
                }
                if summary.busy > 0 {
                    HStack(spacing: dp(4)) {
                        StatusWorkingRing(size: dp(9.5), lineWidth: dp(1.5), neutral: true)
                        Text(BadgeMath.badge(summary.busy))
                            .font(Font.hq(.caption2).weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Color.hqLabel2)
                    }
                    .padding(.horizontal, dp(6))
                    .frame(minHeight: dp(20))
                    .background(Capsule().fill(Color.hqFill3))
                    .accessibilityHidden(true)
                }
                if summary.ready > 0 {
                    Text(BadgeMath.badge(summary.ready))
                        .font(Font.hq(.caption2).weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.hqTintText)
                        .padding(.horizontal, dp(6))
                        .frame(minWidth: dp(20), minHeight: dp(20))
                        .background(Capsule().fill(Color.hqTint.opacity(dark ? 0.18 : 0.12)))
                        .accessibilityHidden(true)
                }
                if !hasActiveBadge, !summary.time.isEmpty {
                    Text(summary.time)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel3)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
                if let onQuickNewChat = summary.onQuickNewChat {
                    quickNewChatButton(onTap: onQuickNewChat, onPickBot: summary.onPickBotNewChat)
                }
            }
            liveDigestLine(latest: latest, countText: countText)
        }
    }

    /// 1-tap `+` quick-start button on a compact project row (long-press picks bot).
    @ViewBuilder
    private func quickNewChatButton(onTap: @escaping () -> Void, onPickBot: (() -> Void)?) -> some View {
        let icon = Image(systemName: "plus")
            .font(.system(size: dp(12), weight: .semibold))   // a11y-font-ok: compact quick-start action
            .foregroundStyle(Color.hqLabel2)
            .frame(width: dp(26), height: dp(26))
            .background(Circle().fill(Color.hqFill3))
            .contentShape(Rectangle())
        if let onPickBot {
            Button(action: onTap) { icon }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(action: onTap) { Label("New Chat in \(title)", systemImage: "square.and.pencil") }
                    Button(action: onPickBot) { Label("New Chat With…", systemImage: "person.2") }
                }
                .accessibilityLabel("New Chat in \(title)")
                .accessibilityIdentifier("sessions.project.quickNew.\(title)")
        } else {
            Button(action: onTap) { icon }
                .buttonStyle(.plain)
                .accessibilityLabel("New Chat in \(title)")
                .accessibilityIdentifier("sessions.project.quickNew.\(title)")
        }
    }

    @ViewBuilder
    private func liveDigestLine(latest: String, countText: String) -> some View {
        let botSuffix: String = summary.digestBotName.flatMap { $0.isEmpty ? nil : " · \($0)" } ?? ""
        let content = Group {
            if summary.total == 0 {
                Text("No chats yet")
                    .foregroundStyle(Color.hqLabel3)
            } else if summary.digestState == .needsYou {
                let lead = latest.isEmpty ? "Needs Your Input" : latest
                Text("\(Text(lead).fontWeight(.medium).foregroundStyle(Color.hqOrange))\(Text(botSuffix).foregroundStyle(Color.hqLabel3))")
            } else if summary.digestState == .working {
                let lead = latest.isEmpty ? "Working…" : latest
                Text("\(Text(lead).foregroundStyle(Color.hqLabel2))\(Text(botSuffix).foregroundStyle(Color.hqLabel3))")
            } else if summary.digestState == .ready {
                Text("\(Text(latest).foregroundStyle(Color.hqLabel2))\(Text(botSuffix).foregroundStyle(Color.hqLabel3))")
            } else if latest.isEmpty {
                Text(countText)
                    .monospacedDigit()
                    .foregroundStyle(Color.hqLabel3)
            } else {
                Text("\(Text("\(countText) · ").monospacedDigit().foregroundStyle(Color.hqLabel3))\(Text(latest).foregroundStyle(Color.hqLabel2))")
            }
        }
        .font(Font.hq(.footnote))
        .lineLimit(1)
        .truncationMode(.tail)
        if let onOpenDigest = summary.onOpenDigest, summary.digestState != .quiet {
            Button(action: onOpenDigest) {
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(latest)")
            .accessibilityHint("Jumps directly into the top active chat in \(title)")
        } else {
            content.accessibilityHidden(true)
        }
    }

    /// [mac] How much of a project's name a narrow list keeps before it lets the count and then the time go.
    @ScaledMetric(relativeTo: .callout) private var keep: CGFloat = dp(120)

    /// The name, its count, the caret and the trailing pieces; `count` and `time` false leave those out.
    private func line(count showCount: Bool, time showTime: Bool) -> some View {
        HStack(alignment: .center, spacing: dp(6)) {
            // The count on the name's baseline, so the smaller grey number reads as the name's. [project-unfold]
            // Each piece its own gap before it, so the count's is gone with it while open.
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(title)
                    .font(nameFont)
                    .foregroundStyle(dropTarget ? Color.hqTint : Color.hqLabel)
                    .lineLimit(large ? 3 : 1)
                    .modifier(KeepIdealWidth(cap: DeviceWord.isMac ? keep : .infinity))
                    .layoutPriority(1)
                if favorite && !grokRow {
                    // In the name's font, so the symbol centres on its capitals (on the baseline at a caption's
                    // size it sat low: owner, 2026-11-01), then drawn at about a caption's size.
                    Text(Image(systemName: "star.fill"))
                        .font(nameFont)
                        .imageScale(.small)
                        .scaleEffect(0.8)
                        .foregroundStyle(Color.hqLabel3)
                        .fixedSize()
                        .padding(.leading, dp(6))
                        .accessibilityHidden(true)
                }
                // Owner, 2026-11-01: "I want the count next to the project name and the time on the far right",
                // then "What if there wasn't a backdrop behind the number just to make it blend in more?" and "Should the
                // number be just a bit softer?": between the time's grey and the caret's (the caret's is too faint for
                // words), the time's grey under Increase Contrast.
                if summary.total > 0 && showCount {
                    // [openclaw-chats] One of the gateway's own groups: the bare number, as the web lists a group.
                    let bare = grokRow || summary.ownGroup
                    Text(bare ? "\(summary.total)" : (summary.total == 1 ? "1 chat" : "\(summary.total) chats"))
                        .font(Font.hq(desk || bare ? .footnote : .subheadline))
                        .foregroundStyle(bare ? Color.hqLabel3 : Color.hqLabel2.opacity(contrast == .increased ? 1 : 0.75))
                        .monospacedDigit()
                        .fixedSize()
                        .modifier(ClosedRowOnly(shown: summary.collapsed, anchor: .leading, gap: 6, gapEdge: .leading))
                        .accessibilityHidden(true)
                }
            }
            .layoutPriority(1)
            if folds && !quiet && !grokRow {
                Image(systemName: "chevron.down")
                    .font(Font.hq(.caption).weight(.semibold))
                    .foregroundStyle(Color.hqLabel3)
                    // [openclaw-chats] One of the gateway's own groups folds as the web's does (chats.png, both looks'
                    // mockups): ⌄ while closed, ⌃ while open. A project's row keeps › closed, ⌄ open.
                    .rotationEffect(.degrees(summary.ownGroup ? (summary.collapsed ? 0 : 180) : (summary.collapsed ? -90 : 0)))
            }
            Spacer(minLength: 4)
            trailing(time: showTime)
        }
    }

    /// A folder (Home: a house) in a status-safe muted tinted tile (clean, with no overlaid cutout dots).
    @ViewBuilder private var folder: some View {
        if ocTile {
            Image(systemName: "folder")
                .font(Font.hqSystem(size: ocFace * 0.58, weight: .regular))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: ocFace, height: ocFace)
                .background(RoundedRectangle(cornerRadius: dp(7), style: .continuous).fill(OCColor.hover))   // scale-ok: the mockup's .fd corner
                .frame(height: boxSize)
                .accessibilityHidden(true)
        } else if grokRow && !ProjectCard.slim {
            ProjectFolderTile(
                key: summary.key.isEmpty ? title : summary.key,
                look: summary.look,
                home: summary.home,
                size: boxSize,
                cornerRadius: dp(8),
                showsWorkingBadge: false,
                showsFavoriteBadge: false
            )
        } else {
            let look = summary.home ? ProjectLook() : summary.look
            let colour = look.color.map { Color(uiColor: SessionsOrganizer.uiColor($0)) }
            let backed = (look.emoji != nil || look.symbol != nil) && colour != nil
            let bare = quiet && !carded
            let cornerRadius: CGFloat = desk ? dp(6) : dp(8)
            let tileFill: Color = {
                if backed { return (colour ?? .clear).opacity(look.emoji != nil ? 0.32 : 0.20) }
                return Color(uiColor: carded && !ProjectCard.soft ? ProjectCard.box : ProjectCard.boxOnPage)
            }()
            // [openclaw-chats] A gateway group's folder in the Native look: a soft grey tile with no outline.
            let tileEdge: Color? = summary.ownGroup && !Theme.isDesktop ? nil : ProjectCard.edge.map { Color(uiColor: $0) }
            Group {
                if let emoji = look.emoji {
                    Text(emoji).font(.system(size: boxSize * 0.56))     // a11y-font-ok: sized to the face column, as the faces
                } else if let symbol = look.symbol {
                    Image(systemName: symbol)
                        .font(.system(size: boxSize * 0.48, weight: .semibold))     // a11y-font-ok: sized to the face column, as the faces
                        .foregroundStyle(colour ?? Color.hqLabel2)
                } else {
                    Image(systemName: summary.home ? "house" : colour != nil ? "folder.fill" : "folder")
                        .font(.system(size: boxSize * 0.52, weight: .medium))     // a11y-font-ok: sized to the face column, as the faces
                        .foregroundStyle(colour ?? Color.hqLabel2)
                }
            }
            .frame(width: ProjectCard.slim ? ProjectCard.column : bare ? Self.quietColumn : boxSize, height: boxSize,
                   alignment: bare && look.emoji == nil && !backed ? .leading : .center)
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tileFill)
                .frame(width: backed && ProjectCard.slim ? boxSize : nil, height: backed && bare ? Self.quietColumn : nil)
                .opacity((ProjectCard.slim || bare) && !backed ? 0 : 1))
            .overlay {
                if let tileEdge, !bare || backed {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(tileEdge, lineWidth: HQShape.hairline)
                        .opacity((ProjectCard.slim || bare) && !backed ? 0 : 1)
                }
            }
            .accessibilityHidden(true)
        }
    }

    /// The time at a chat row's size on the far right, so a closed project's reads as Pinned's do (in the tint while
    /// it holds an unread chat, as an unread chat's time), the working dots and unread count before it.
    @ViewBuilder private func trailing(time showTime: Bool) -> some View {
        let showsMenu = menuSpot && !grokRow
        HStack(spacing: 0) {
            if !grokRow {
                StatusWorkingRing(size: dp(11), lineWidth: dp(1.6))
                    .modifier(ClosedRowOnly(shown: summary.collapsed && summary.working, anchor: .trailing,
                                            gap: summary.unread > 0 ? 8 : 0, gapEdge: .trailing))
            }
            if summary.unread > 0 { ProjectCountBadge(count: summary.unread) }
            if large && showsMenu {
                // [header-menus] At the accessibility sizes the ⋯ goes under the time: beside it, the name lost the
                // little room it has (a row read "1 › 4:04 AM ⋯", no name).
                VStack(alignment: .trailing, spacing: 0) {
                    time
                    menuSpotView
                }
            } else {
                if showTime { time }
                if showsMenu { menuSpotView.padding(.leading, dp(8)) }
            }
        }
    }

    @ViewBuilder private var time: some View {
        if !summary.time.isEmpty {
            Text(summary.time)
                .font(Font.hq(desk ? .caption2 : DeviceWord.isMac ? .caption : ProjectCard.fresh ? .footnote : .subheadline))   // [card-gutters] as its chats' times
                // [projects-tidy] The Mac's quiet row: the unread count beside it already says it in the tint.
                .foregroundStyle(summary.unread > 0 && !quiet ? Color.hqTint : grokRow ? Color.hqLabel3 : Color.hqLabel2)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()   // [ui-sizing] whole: a long project name squeezed it to "Yest…"
                .modifier(ClosedRowOnly(shown: summary.collapsed, anchor: .trailing, gap: 8, gapEdge: .leading))
        }
    }

    /// [header-menus] The ⋯'s glyph width, so the glyph ends on the row's trailing edge where the time did (and on an
    /// open card's, as its chats' times); its 44 pt touch reaches past it on both sides.
    private var menuSpotView: some View {
        Color.clear
            .frame(width: desk ? dp(16) : dp(18), height: boxSize)
            .anchorPreference(key: HeaderMenuSpot.self, value: .bounds) { !hoverMenu || over ? $0 : nil }
            .accessibilityHidden(true)
    }
}

/// [mac] Its view's ideal width no wider than `cap` (a project's name, so `ViewThatFits` tries a row with the name cut
/// to `cap` before it drops the count or the time); any real width it is offered passes through.
private struct KeepIdealWidth: ViewModifier {
    var cap: CGFloat
    func body(content: Content) -> some View { KeepIdeal(cap: cap) { content } }
}

private struct KeepIdeal: Layout {
    var cap: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(proposal)
        return proposal.width == nil ? CGSize(width: min(size.width, cap), height: size.height) : size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// [project-unfold] A piece of a closed project's row alone (its count, the working dots, its time), kept at no width
/// while it's open: opening or closing, it narrows under its neighbour or widens out from behind it as that moves over
/// (added and taken away, it faded in where it stands, and the caret or the unread count ran across it).
private struct ClosedRowOnly: ViewModifier {
    var shown: Bool
    /// The side it holds to as it narrows (away from the neighbour that covers it).
    var anchor: HorizontalAlignment
    /// Its gap from the next piece on `gapEdge`, which closes with it.
    var gap: CGFloat
    var gapEdge: Edge.Set
    func body(content: Content) -> some View {
        content
            .modifier(Unroll(shown: shown ? 1 : 0, anchor: anchor, gap: gap, gapEdge: gapEdge))
            .accessibilityHidden(!shown)
    }
}

/// [project-unfold] Its width and its fade on one animated value: the width as `UnrollLayout`, and whole letters faded,
/// not cut (clipped as it narrowed, a time read "•M", "• PM", "3:54 PM" on its way to "8:54 PM": owner on 679, "not
/// perfect"). It shows only over the last part of its width, so what's half there is all but gone.
private struct Unroll: ViewModifier, Animatable {
    var shown: CGFloat
    var anchor: HorizontalAlignment
    /// Its gap closes on the same value (a gap of its own, padded on, closed at once as a quick tap turned the fold
    /// round, while the width and fade went on: the count stood against the name for a moment, "Website1").
    var gap: CGFloat = 0
    var gapEdge: Edge.Set = .leading
    var animatableData: CGFloat {
        get { shown }
        set { shown = newValue }
    }
    func body(content: Content) -> some View {
        UnrollLayout(shown: shown, anchor: anchor, gap: gap, gapEdge: gapEdge) {
            content.opacity(Double(max(0, min(1, (shown - 0.5) / 0.5))))
        }
    }
}

/// [project-unfold] Its one view at `shown` of its width, held to `anchor`, a width stepped frame by frame (by `Unroll`)
/// as the row moves into its card: a frame going from its own width to none moved at once to the row's new place,
/// ahead of the row.
private struct UnrollLayout: Layout {
    /// Stepped by `Unroll`, which animates (animating here too ran the width on a second clock).
    var shown: CGFloat
    var anchor: HorizontalAlignment
    /// Its gap from the next piece on `gapEdge`, part of its width.
    var gap: CGFloat
    var gapEdge: Edge.Set

    /// Its view whole, whatever the row offers (offered its part, a time came out cut short: "Yesterd…").
    private func whole(_ view: LayoutSubview, _ proposal: ProposedViewSize) -> CGSize {
        view.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = whole(view, proposal)
        return CGSize(width: (size.width + gap) * shown, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = whole(view, proposal)
        let x = anchor == .trailing
            ? bounds.maxX - size.width - (gapEdge == .trailing ? gap * shown : 0)
            : bounds.minX + (gapEdge == .leading ? gap * shown : 0)
        view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(size))
    }
}

/// A count in a tinted capsule (a project's unread).
struct ProjectCountBadge: View {
    var count: Int
    var body: some View {
        Text(BadgeMath.badge(count))
            .font(Font.hq(.caption).weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(Color.hqOnTint)
            .padding(.horizontal, dp(8))
            .frame(minWidth: dp(20), minHeight: dp(20))
            .background(Capsule().fill(Color.hqTint))
            .accessibilityHidden(true)
    }
}

/// Three dots in the tint, the middle one breathing: a bot is at work in a closed project.
private struct WorkingDots: View {
    var body: some View {
        HStack(spacing: dp(4)) {
            ForEach(0..<3, id: \.self) { index in
                Circle().fill(Color.hqTint).frame(width: dp(5), height: dp(5)).opacity([0.4, 0.7, 1][index])
            }
        }
        .accessibilityHidden(true)
    }
}

/// The card's foot: New Chat, the next stop on the line. A tap asks which bot: the project's own bots first (the one
/// with its newest chat, or the picked chip's, ticked), then Other Bots… (every bot, Choose a Bot).
struct ProjectNewChatRow: View {
    var column = ProjectCard.column   // [card-gutters] drawn again when the column changes
    var title: String
    var bots: [ProjectBot]
    var pick: String?
    var otherBots: Bool
    var onPick: (String) -> Void
    var onOther: () -> Void
    /// [openclaw-chats] One of an OpenClaw gateway's own groups: the row says where the chat goes ("New Chat in Add-on").
    var named = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var desk: Bool { Theme.isDesktop && !typeSize.isAccessibilitySize }
    private var picked: ProjectBot? { bots.first { $0.profile == pick } ?? bots.first }
    /// [slim-rail] A smaller ring in the slim column (a face's size stood 5 pt out of it each side).
    private var ring: CGFloat { ProjectCard.slim ? ProjectCard.slimColumn + 2 : ProjectCard.face }

    var body: some View {
        // One tap starts the chat with the bot shown (owner, 2026-11-02: the menu first was "not good UX"); the bot
        // on the right is its own menu, for another.
        Button {
            if let picked { onPick(picked.profile) } else { onOther() }
        } label: {
            HStack(spacing: ProjectCard.columnGap) {
                Image(systemName: "plus")
                    .font(.system(size: ring * 0.5, weight: .medium))     // a11y-font-ok: sized to the node, as the faces
                    .foregroundStyle(Color.hqTint)
                    .frame(width: ring, height: ring)
                    .overlay(Circle().strokeBorder(Color.hqTint, style: StrokeStyle(lineWidth: dp(1.5), dash: [3, 2.5])))
                    .frame(width: ProjectCard.column)
                Text(named ? "New Chat in \(title)" : "New Chat")
                    .font(desk || Density.compact ? Font.hq(.callout) : Font.hq(.body))   // [ui-sizing] Compact too
                    .foregroundStyle(Color.hqTintText)
                    .lineLimit(1)
                Spacer(minLength: 8)
            }
            .padding(.vertical, ProjectCard.rowPad)
            .padding(.leading, ProjectCard.cellLead)
            .padding(.trailing, ProjectCard.cellTrailing)
            .frame(maxWidth: .infinity, minHeight: ProjectCard.rowPad * 2 + ProjectCard.face, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New Chat in \(title)")
        .accessibilityValue(picked.map { "With \($0.name)" } ?? "")
        .accessibilityIdentifier("sessions.project.newChat")
        .overlay(alignment: .trailing) {
            if let picked { botMenu(picked) }
        }
        .background(alignment: .topLeading) {
            ProjectLine(x: ProjectCard.cellLineX, bottom: ProjectCard.nodeY - ring / 2 - ProjectCard.lineClearance, dashed: true)
        }
        .padding(.bottom, ProjectCard.cardTop)
        .background { ProjectCardFill(slice: .bottom) }
    }

    /// The bot a new chat starts with, as a capsule: its menu starts one with another of the project's bots.
    private func botMenu(_ picked: ProjectBot) -> some View {
        Menu {
            Section("New Chat With") {
                ForEach(bots, id: \.profile) { bot in
                    Button { onPick(bot.profile) } label: {
                        if bot.profile == picked.profile { Label(bot.name, systemImage: "checkmark") } else { Text(bot.name) }
                    }
                }
            }
            if otherBots {
                Button { onOther() } label: { Label("Other Bots…", systemImage: "person.2") }
            }
        } label: {
            HStack(spacing: dp(6)) {
                HeadImage(raw: picked.head, profile: picked.profile, size: HQFont.scaled(desk ? 14 : 16))
                Text(picked.name)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(Font.hq(.caption2).weight(.semibold))
            }
            .font(Font.hq(desk ? .footnote : .subheadline))
            .foregroundStyle(Color.hqLabel2)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(6))
            .background(Capsule().fill(Color.hqLabel2.opacity(0.12)))
            // The whole height of the row, so a tap beside the capsule isn't taken as New Chat.
            .frame(maxHeight: .infinity)
            .padding(.leading, dp(12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuOrder(.fixed)
        // The name 4 pt in from the times above it, so the capsule keeps clear of the card's edge. [card-gutters] On a
        // soft card the times stand further in: the capsule ends on their edge.
        .padding(.trailing, ProjectCard.soft ? ProjectCard.cellTrailing : ProjectCard.cellTrailing - dp(4))
        .accessibilityLabel("Bot for New Chat")
        .accessibilityValue(picked.name)
        .accessibilityIdentifier("sessions.project.newChatBot")
    }
}

/// Show More inside a card: a hollow node on the line, then "Show X More" or "Show Less".
struct ProjectShowMoreRow: View {
    var column = ProjectCard.column   // [card-gutters] drawn again when the column changes
    var more: Int
    @Environment(\.dynamicTypeSize) private var typeSize
    private var desk: Bool { Theme.isDesktop && !typeSize.isAccessibilitySize }

    var body: some View {
        HStack(spacing: ProjectCard.columnGap) {
            Circle()
                .strokeBorder(Color(uiColor: ProjectCard.line), lineWidth: dp(2))
                .frame(width: dp(10), height: dp(10))
                .frame(width: ProjectCard.column)
            Text(more > 0 ? "Show \(more) More" : "Show Less")   // Owner 2026-11-17 (Mac calls Q12): was "Show More (X)"
                .font(Font.hq(desk ? .footnote : .subheadline).weight(.medium))
                .foregroundStyle(Color.hqTintText)
            Spacer(minLength: 0)
        }
        .padding(.leading, ProjectCard.cellLead)
        .padding(.trailing, ProjectCard.cellTrailing)
        .frame(minHeight: ProjectCard.rowPad * 2 + ProjectCard.face)
        .background(alignment: .topLeading) {
            ProjectLine(x: ProjectCard.cellLineX, node: ProjectCard.nodeY, clear: 5 + ProjectCard.lineClearance)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(SessionRowWords.showMoreLabel(more))
        .accessibilityAddTraits(.isButton)
    }
}
