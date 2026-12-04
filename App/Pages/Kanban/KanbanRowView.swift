// Kanban pieces (docs/spec/1x-pages.md §4.3–§4.4): a task row (the assignee's robot head, the title, the meta line),
// a status chip, the board button and the empty chip state.

import SwiftUI
import UIKit

/// A status tone (`model.ts:35-38`).
enum KanbanTone {
    static func color(_ status: String) -> Color {
        switch status {
        case "blocked": return .hqRed   // the theme's red, as the blocked alert beside it
        case "triage": return .hqLabel3
        case "todo": return .hqLabel2
        case "scheduled": return Color(red: 0xAF / 255, green: 0x52 / 255, blue: 0xDE / 255)
        case "ready": return .hqTintText
        case "running": return .hqGreen
        case "review": return .hqOrange
        case "done": return .hqLabel3
        default: return .hqLabel3
        }
    }
}

struct KanbanRowModel: Hashable {
    var id: String
    var title: String
    var assignee: String?
    var head: JSONValue?
    var bits: [Bit]
    var status: String = ""
    var priority: Int = 0

    /// [kanban-edge] Owner 2026-11-10 (design pick 5): the age stands at the trailing edge of the title's line, where
    /// Bots and Sessions have their times, and the comments are a bubble with a count at the trailing edge of the
    /// meta line. Left as one more bit, "· 2 comments" wrapped to a third line on its own. `edge` marks the two bits
    /// that move; at the accessibility text sizes they stay in the flow, so the title keeps the row's width.
    struct Bit: Hashable {
        enum Edge: Hashable { case age, comments(Int) }
        var text: String
        var alert: Bool
        var edge: Edge? = nil
    }

    var isDone: Bool { status == "done" }
    var isRunning: Bool { status == "running" }
    var assigneeLabel: String? { bits.first { $0.edge == nil && !$0.alert }?.text }
    var alertBits: [Bit] { bits.filter(\.alert) }
    var runningText: String? {
        guard isRunning else { return nil }
        return bits.dropFirst().first { $0.edge == nil && !$0.alert }?.text
    }
    var ageText: String? { bits.first { $0.edge == .age }?.text }
    var commentCount: Int? {
        for bit in bits { if case .comments(let count) = bit.edge { return count } }
        return nil
    }
    var spokenLabel: String {
        var parts = bits.map(\.text)
        if priority > 0 { parts.append("priority \(priority)") }
        return "\(title). \(parts.joined(separator: ", "))"
    }

    /// The meta bits (`board-page.tsx` `rowMeta`): who, why blocked, no-one-assigned, running for, age, comments.
    static func bits(_ task: KanbanTask, fallback: String, botName: (String?) -> String, now: Date = Date()) -> [Bit] {
        let who = task.assignee ?? (task.status == "ready" && !fallback.isEmpty ? fallback : nil)
        var bits = [Bit(text: botName(who), alert: false)]
        if task.status == "blocked" { bits.append(Bit(text: KanbanModel.blockReason(task.blockKind), alert: true)) }
        if task.status == "ready" && task.assignee == nil && fallback.isEmpty {
            bits.append(Bit(text: "No one assigned, won’t run", alert: true))
        }
        if task.status == "running" {
            bits.append(Bit(text: "Running \(KanbanModel.shortAge(task.currentRunStartedAt ?? task.startedAt, now: now))".pgTrim, alert: false))
        }
        let age = KanbanModel.shortAge(task.status == "done" ? (task.completedAt ?? task.createdAt) : task.createdAt, now: now)
        if !age.isEmpty && task.status != "running" { bits.append(Bit(text: age, alert: false, edge: .age)) }
        if let count = task.commentCount, count > 0 {
            bits.append(Bit(text: "\(count) \(count == 1 ? "comment" : "comments")", alert: false, edge: .comments(count)))
        }
        return bits
    }
}

/// Shared subtle unassigned avatar placeholder: a dashed squircle with a quiet person silhouette instead of a blank box.
struct KanbanUnassignedAvatar: View {
    var size: CGFloat
    var cornerRadius: CGFloat
    var strokeWidth: CGFloat = 1.25
    var dash: [CGFloat] = [2.5, 2.5]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape.fill(Color.hqFill3.opacity(0.45))
            shape.strokeBorder(Color.hqLabel3.opacity(0.7), style: StrokeStyle(lineWidth: strokeWidth, dash: dash))
            Image(systemName: "person.fill")
                .hqSymbolFont(max(9, (size * 0.44).rounded()), weight: .medium, cap: size * 0.55)
                .foregroundStyle(Color.hqLabel3.opacity(0.75))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Compact priority flag badge shared across board cards and list rows (`>= 3` orange, `1–2` quiet secondary).
struct KanbanPriorityMark: View {
    var priority: Int
    var compact: Bool = true

    var body: some View {
        let high = priority >= 3
        HStack(spacing: dp(2)) {
            Image(systemName: "flag.fill")
                .imageScale(.small)
            Text("\(priority)")
                .monospacedDigit()
        }
        .font(Font.hq(compact ? .caption2 : .footnote).weight(.semibold))
        .foregroundStyle(high ? Color.hqOrange : Color.hqLabel2)
        .padding(.horizontal, compact ? dp(5) : dp(6))
        .padding(.vertical, compact ? dp(1.5) : dp(2))
        .background {
            let radius = Theme.isDesktop ? HQShape.desktopRadius(.inline) : 5
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(high ? Color.hqOrange.opacity(0.13) : Color.hqFill3.opacity(0.75))
        }
        .fixedSize()
    }
}

struct KanbanRowView: View {
    var row: KanbanRowModel
    @Environment(\.dynamicTypeSize) private var typeSize

    static let side: CGFloat = 16, faceGap: CGFloat = 14
    /// Where the row's words start in its card: the hairline starts there too. On the Mac it follows the face as UI
    /// Scale grows it; the iPhone and iPad keep their 62.
    static var textLeading: CGFloat { side + (DeviceWord.isMac ? HQFont.scaled(32) : 32) + faceGap }

    var body: some View {
        HStack(alignment: .top, spacing: Self.faceGap) {
            face.padding(.top, 1)
            VStack(alignment: .leading, spacing: dp(4)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(10)) {
                    Text(row.title.isEmpty ? row.id : row.title)
                        .font(Font.hq(.body).weight(.medium))
                        .foregroundStyle(row.isDone ? Color.hqLabel.opacity(0.78) : Color.hqLabel)
                        .lineSpacing(1.5)
                        .lineLimit(typeSize.isAccessibilitySize ? 6 : 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let age = edgeAge {
                        HStack(spacing: dp(4)) {
                            if row.isDone {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqGreen.opacity(0.85))
                            }
                            edgeText(age)
                        }
                        .fixedSize()
                    }
                }
                HStack(alignment: .center, spacing: dp(8)) {
                    meta.frame(maxWidth: .infinity, alignment: .leading)
                    if edged && (row.priority > 0 || edgeComments != nil) {
                        HStack(spacing: dp(7)) {
                            if row.priority > 0 {
                                KanbanPriorityMark(priority: row.priority, compact: true)
                            }
                            if let count = edgeComments {
                                HStack(spacing: dp(3)) {
                                    Image(systemName: "bubble.left")
                                        .font(Font.hq(.caption2).weight(.medium))
                                    Text("\(count)").monospacedDigit()
                                }
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                                .fixedSize()
                            }
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .padding(.vertical, Theme.isDesktop ? dp(13) : dp(11))   // [compact] iOS look: balanced calm rhythm
        .padding(.horizontal, Self.side)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.spokenLabel)
        .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var face: some View {
        let avatarSize = HQFont.scaled(32)
        if let who = row.assignee {
            HeadImage(raw: row.head, profile: who, size: avatarSize)   // [ui-sizing] × UI Scale, as its title
        } else {
            KanbanUnassignedAvatar(size: avatarSize, cornerRadius: HQShape.radius(8, .control), strokeWidth: 1.5, dash: [3, 3])
        }
    }

    /// [kanban-edge] The bits at the edges (none at the accessibility sizes: there every bit is in the flow).
    private var edged: Bool { !typeSize.isAccessibilitySize }
    private var edgeAge: String? { edged ? row.ageText : nil }
    private var edgeComments: Int? { edged ? row.commentCount : nil }
    private var flowBits: [KanbanRowModel.Bit] { edged ? row.bits.filter { $0.edge == nil } : row.bits }

    private func edgeText(_ text: String) -> some View {
        Text(text).font(Font.hq(.footnote)).monospacedDigit().foregroundStyle(Color.hqLabel3).lineLimit(1).fixedSize()
    }

    /// Bits joined by " · ". The dot stays with the bit before it (a no-break space), so a bit that wraps starts its
    /// line with its own words, never with a dot (verify round 1: "· 2 comments" at XXL).
    private var meta: some View {
        PagesFlowLayout(spacing: dp(4), lineSpacing: 3) {
            let bits = flowBits
            ForEach(Array(bits.enumerated()), id: \.offset) { index, bit in
                let isRunBit = row.isRunning && index > 0 && !bit.alert && bit.edge == nil
                HStack(alignment: .center, spacing: dp(3)) {
                    if bit.alert {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqRed)
                    } else if isRunBit {
                        Circle()
                            .fill(Color.hqGreen)
                            .frame(width: dp(6), height: dp(6))
                    }
                    HStack(alignment: .lastTextBaseline, spacing: 0) {
                        Text(bit.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .fontWeight(bit.alert ? .semibold : isRunBit ? .medium : .regular)
                            .foregroundStyle(bit.alert ? Color.hqRed : isRunBit ? Color.hqGreen : Color.hqLabel2)
                        if index < bits.count - 1 { Text("\u{00A0}·").foregroundStyle(Color.hqLabel3).layoutPriority(1) }
                    }
                }
                .font(Font.hq(.footnote))
            }
            if !edged && row.priority > 0 {
                KanbanPriorityMark(priority: row.priority, compact: false)
            }
        }
    }
}

/// Wraps its children like text, `spacing` apart on a line.
struct PagesFlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = Self.size(of: view, within: width)
            if x > 0 && x + size.width > width { y += line + lineSpacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    /// [a11y] A child wider than the whole line wraps inside it and takes the height it then needs (stress round 2:
    /// "Needs your…" was cut to one line at the largest text size). Everything else keeps its one-line size.
    static func size(of view: LayoutSubview, within width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        guard width.isFinite, width > 0, ideal.width > width else { return ideal }
        let wrapped = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: min(wrapped.width, width), height: wrapped.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = Self.size(of: view, within: bounds.width)
            if x > bounds.minX && x + size.width > bounds.maxX { y += line + lineSpacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: size.width, height: size.height))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// A status chip: dot, label, count. Selected: tint fill 16 %, tint text. Blocked with tasks: red text.
struct KanbanChipView: View {
    var status: String
    var count: Int
    var selected: Bool
    /// [a11y] The pill's height: 36 pt, taller when the text is (`KanbanChipView.height(for:)`).
    var height: CGFloat = dp(36)

    /// 36 pt at the standard sizes; at larger text the pill grows with its words (stress round 2: the text stood
    /// taller than the pill at the largest size). The chip row's layout uses the same number.
    static func height(for traits: UITraitCollection) -> CGFloat {
        max(36, ceil(HQFont.preferred(.subheadline, compatibleWith: traits).lineHeight) + MacIdiom.pt(14))
    }

    var body: some View {
        let alert = status == "blocked" && count > 0 && !selected
        let empty = count == 0 && !selected
        // [paper-pills] the picked chip is the solid accent or the soft pill; [paper-glass] in an ink skin the solid ink
        let solid = selected && (Theme.flatPills || Theme.inkIcons != nil)
        let textColor: Color = solid ? Theme.pickedPillInk : selected ? .hqTintText : alert ? .hqRed : empty ? .hqLabel2 : .hqLabel
        let dotColor: Color = solid ? Theme.pickedPillInk : KanbanTone.color(status).opacity(empty ? 0.45 : 1)
        HStack(spacing: dp(6)) {
            // [theme review] On the solid picked chip the dot takes the chip's own ink (a green dot vanished on a green accent).
            Circle().fill(dotColor).frame(width: dp(8), height: dp(8))
            Text(KanbanModel.label(status))
                .font(Font.hq(.subheadline).weight(empty ? .regular : .semibold))
                .foregroundStyle(textColor)
            Text("\(count)")
                .font(Font.hq(.footnote).weight(selected || alert ? .semibold : .medium))
                .monospacedDigit()
                .foregroundStyle(solid ? Theme.pickedPillInk.opacity(0.78) : selected ? Color.hqTintText.opacity(0.9) : alert ? Color.hqRed : empty ? Color.hqLabel3 : Color.hqLabel2)
        }
        .lineLimit(1)
        .padding(.horizontal, dp(13))
        .frame(height: height)
        .modifier(KanbanChipShape(selected: selected, alert: alert, empty: empty))   // [desktoplook2] outlined in the look
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(KanbanModel.label(status)), \(count) \(count == 1 ? "task" : "tasks")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// [desktoplook2] The chip's shape: iOS's filled capsule, or in the Desktop Look an outlined box following the look's
/// corner radius, the chosen one on the active-row fill with the stronger stroke (phone-ui-desktop.css, kanban chips).
private struct KanbanChipShape: ViewModifier {
    var selected: Bool
    var alert: Bool
    var empty: Bool

    func body(content: Content) -> some View {
        if Theme.isDesktop {
            let shape = RoundedRectangle(cornerRadius: HQShape.desktopRadius(.control), style: .continuous)
            let fill: Color = selected ? Color(uiColor: HQPalette.cellPressed) : alert ? Color.hqRed.opacity(0.10) : .clear
            let stroke: Color = selected ? Color.hqTintText : alert ? Color.hqRed.opacity(0.5) : Color.hqStroke.opacity(empty ? 0.65 : 1)
            content
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(stroke, lineWidth: HQShape.hairline))
                .hqPointerFill(shape, on: !selected)
                .contentShape(shape)
        } else if let paper = Theme.paperPills, paper != .glass {
            // [paper-pills] As every pill in a flat-pill skin (`Theme.PaperPills`).
            let picked: Color = paper == .soft ? Color(uiColor: HQPalette.iconTile) : .hqTint
            let rest: Color = alert ? Color.hqRed.opacity(0.10) : paper == .outlined ? Color(uiColor: HQPalette.card) : .clear
            let stroke: Color = alert ? Color.hqRed.opacity(0.32) : Color.hqStroke
            content
                .background(Capsule().fill(selected ? picked : rest))
                .overlay(Capsule().strokeBorder(stroke, lineWidth: selected ? 0 : (alert || paper == .outlined ? HQShape.hairline : 0)))
                .hqPointerFill(Capsule(), on: !selected)
                .contentShape(Capsule())
        } else {
            let fill: Color = selected
                ? (Theme.inkIcons != nil ? Color.hqTint : Color.hqTint.opacity(0.16))
                : alert ? Color.hqRed.opacity(0.11)
                : empty ? Color.hqFill3.opacity(0.58)
                : Color.hqFill3
            let stroke: Color = selected
                ? (Theme.inkIcons != nil ? .clear : Color.hqTint.opacity(0.34))
                : alert ? Color.hqRed.opacity(0.28)
                : empty ? .clear
                : Color(uiColor: HQPalette.cardEdge)
            content
                // [paper-glass] An ink skin's picked chip is the solid ink: its 16 % wash vanished on Paper's ink.
                .background(Capsule().fill(fill))
                .overlay(Capsule().strokeBorder(stroke, lineWidth: HQShape.hairline))
                .hqPointerFill(Capsule(), on: !selected)
                .contentShape(Capsule())
        }
    }
}

/// An empty status: the board glyph, "Nothing in <Status>", its help line and New Task (not for locked statuses or Done).
/// A board with no tasks at all: "No Tasks Yet" (`wholeBoard`).
struct KanbanEmptyView: View {
    static let wholeBoard = "*board"
    var status: String
    var query: String
    var newTask: (() -> Void)?
    /// [mac] Stress test 2026-10-28 #9: the room above, so the state sits where every page's does (40 elsewhere).
    var top: CGFloat = dp(40)

    var body: some View {
        // [mac] Stress test 2026-10-28 #52: the Mac's one empty-state symbol, title and line (MacType).
        let symbol: CGFloat = HQFont.scaled(34)
        VStack(spacing: dp(8)) {
            Image(uiImage: PagesTabIcons.kanban)
                .renderingMode(.template)
                .resizable()
                .frame(width: symbol, height: symbol)
                .foregroundStyle(Color.hqLabel3)
                .padding(.bottom, dp(4))
            // [mac] Stress test 2026-10-31: the Mac's fonts in place of the phone's, not after them (a Text's own font
            // wins over one set around it, so the iOS look's title stayed Headline, smaller than every other state's).
            Text(title)
                .font(DeviceWord.isMac ? MacType.emptyTitleFont : Font.hq(.headline))
                .foregroundStyle(Color.hqLabel)
                .multilineTextAlignment(.center)
            Text(help)
                .font(DeviceWord.isMac ? MacType.emptyBodyFont : Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .lineSpacing(2)
                .multilineTextAlignment(.center)
            if let newTask, query.isEmpty {
                Button("New Task…", action: newTask)
                    .hqEmptyActionButtonStyle(glass: true)   // [mac] Stress test 2026-10-28 #55 (round 6): the plain push button on the Mac
                    .padding(.top, dp(10))
                    .accessibilityIdentifier("kanban.empty.new")
            }
        }
        .frame(maxWidth: DeviceWord.isMac ? MacInset.emptyMeasure : 320)
        .hqPictureBacking()   // [backdrop-cards]
        .frame(maxWidth: .infinity)
        .padding(.top, top)
        .padding(.bottom, dp(40))
        .padding(.horizontal, dp(24))
    }

    private var title: String {
        if !query.isEmpty { return "No Results for “\(query)”" }
        return status == Self.wholeBoard ? "No Tasks Yet" : "Nothing in \(KanbanModel.label(status))"
    }

    private var help: String {
        // [mac-tools] The Mac's board searches every status at once.
        if !query.isEmpty { return status == Self.wholeBoard ? "Try another word." : "Try another word, or another status." }
        return status == Self.wholeBoard ? "Tasks you and your bots add to this board show here." : KanbanModel.statusHelp[status] ?? ""
    }
}

/// "Loading…" with a spinner, or the board's failure with Try Again.
struct KanbanStatusView: View {
    var loading: Bool
    var error: String?
    var retrying: Bool
    var retry: () -> Void

    var body: some View {
        if let error {
            let shape = RoundedRectangle(cornerRadius: HQShape.radius(18, .card), style: .continuous)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: dp(12)) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqOrange)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: dp(4)) {
                        Text("Couldn’t Load the Board")
                            .font(Font.hq(.subheadline).weight(.semibold))
                            .foregroundStyle(Color.hqLabel)
                        // The gateway's own reason, in the card: a fixed red "Check your connection" sat over it for an
                        // auth or server error too, and the reason hung below the card in an overlay that took no room.
                        Text(error)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, dp(14))
                .padding(.horizontal, dp(16))
                // [Mac AAA 2026-11-16] A whole-pixel line (a Divider drew blurry at the Mac's scale).
                SettingsHairline().padding(.leading, dp(16))   // iPhone: its Divider
                Button(action: retry) {
                    HStack(spacing: dp(6)) {
                        if retrying {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(Font.hq(.footnote).weight(.semibold))
                        }
                        Text(retrying ? "Trying…" : "Try Again")
                            .font(Font.hq(.subheadline).weight(.semibold))
                    }
                    .foregroundStyle(Color.hqTintText)
                    .padding(.vertical, dp(12))
                    .padding(.horizontal, dp(16))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(retrying)
            }
            .background(shape.fill(Theme.isDesktop ? Color.hqGroupedCard : Color(uiColor: HQPalette.card)))
            .overlay(shape.strokeBorder(Color(uiColor: Theme.isDesktop ? UIColor(Color.hqStroke) : HQPalette.cardEdge), lineWidth: HQShape.hairline))
            .frame(maxWidth: DeviceWord.isMac ? dp(480) : .infinity)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, ListGutter.side)
            .padding(.top, DeviceWord.isMac ? dp(28) : 8)
            .padding(.bottom, dp(20))
        } else {
            HStack(spacing: dp(10)) {
                ProgressView()
                Text("Loading…")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            }
            .hqPictureBacking(capsule: true)   // [backdrop-cards]
            .frame(maxWidth: .infinity)
            .padding(.vertical, dp(40))
        }
    }
}
