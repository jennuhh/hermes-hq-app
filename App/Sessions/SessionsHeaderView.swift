// [sessions-m9] The Sessions page's fixed header (docs/spec/3x-sessions.md §6.2, §7.2): the bot chips rail, then the
// strip that names the Filter menu's filters. It sits under the navigation bar and never scrolls with the list (the
// owner rejected chips that scroll away). It draws no blur or tint of its own. Owner 2026-11-01: in the iOS look it is
// clear, with no rule, and sits over the list's soft edge as the bar's title does (`pinTitle(softEdgeAround:)` reaches
// under it); the Desktop Look keeps a band in the page colour under its bar.

import SwiftUI
import UIKit

/// [perf] What a chip draws, and nothing else: a bot's preview, time or unread changing (every stream event) leaves
/// the rail's array equal, so the rail is not drawn and measured again. The head is resolved once here, not per body.
struct SessionChipBot: Identifiable, Equatable {
    let id: String
    let name: String
    let head: Head
    let isWorking: Bool

    /// The chips for a roster: none with fewer than two bots (no rail).
    static func chips(from bots: [Bot]) -> [SessionChipBot] {
        guard bots.count > 1 else { return [] }
        return bots.map { SessionChipBot(id: $0.id, name: $0.name, head: Head.resolve($0.head, profile: $0.id), isWorking: $0.isWorking) }
    }
}

@MainActor @Observable
final class SessionsHeaderModel {
    /// The chips, in order (Hermes first); empty with fewer than two bots: no rail.
    var bots: [SessionChipBot] = []
    /// The chip's bot; nil: All.
    var picked: String?
    /// The strip's words; nil: no strip.
    var strip: String?
    /// [sessions-fresh] The New and Working chips after All (iPhone and iPad, Group By Recent): their counts under the
    /// bot chip, and the one picked. A chip shows while it has a chat or is picked.
    var statusChips: [SessionStatusChip: Int] = [:]
    var status: SessionStatusChip?
    /// [project-pills] The pills are the bots or the projects (Filter › Pills); the project pills, in order, and the
    /// lit one(s) (Filter › Project's picks).
    var pills: SessionPills = .bots
    var projects: [SessionProjectPill] = []
    /// [project-look] The projects' own emoji and colour (key → look; only the ones that say something).
    var projectLooks: [String: ProjectLook] = [:]
    var pickedProjects: Set<String> = []
    /// [project-pills] A bot picked another way (Filter › All Bots off) keeps All from lighting.
    var botPicked = false
    /// Show › Bot Names in Bar: label each bot pill (`[face] Name`) in the horizontal Chats strip instead of compact faces-only.
    var botStripNames = false
    @ObservationIgnored var onToggleBotStripNames: () -> Void = {}
    /// [mac-top] The Mac shows a project's page: its header carries the counts, so the row under the bar leaves them out.
    var onPage = false
    /// Wide-window reading-column padding computed by `SessionsViewController.layoutHeader()` so Mac header controls
    /// and filter strips line up pixel-for-pixel with the centered list below.
    var macLeadingPad: CGFloat = 0
    var macTrailingPad: CGFloat = 0
    /// [mac-scope-menu] Each bot's New and Working counts, for its row in the Mac's menu.
    var botCounts: [String: [SessionStatusChip: Int]] = [:]
    /// [mac-scope-menu] A bot's face (its photo as a circle, or its head): profile, side, dark, scale.
    @ObservationIgnored var face: (String, CGFloat, Bool, CGFloat) -> UIImage? = { _, _, _, _ in nil }
    @ObservationIgnored var onPick: (String?) -> Void = { _ in }
    @ObservationIgnored var onPickProject: (String?) -> Void = { _ in }
    /// [project-pills] A project pill's hold: Archive Project / Unarchive Project.
    @ObservationIgnored var onArchiveProject: (String, Bool) -> Void = { _, _ in }
    /// [project-look] A project pill's hold/right-click: Icon & Color… and Project Settings….
    @ObservationIgnored var onLookProject: (String, String) -> Void = { _, _ in }
    @ObservationIgnored var onSettingsProject: (String, String) -> Void = { _, _ in }
    /// [pill-reorder] VoiceOver's Move Before / Move After: this project onto that one, among the pills shown.
    @ObservationIgnored var onMoveProject: (String, String, [String]) -> Void = { _, _, _ in }
    /// [pill-reorder] A dragged pill let go: the pills shown, in their new order.
    @ObservationIgnored var onOrderProjects: ([String]) -> Void = { _ in }

    /// [project-pills] The project pills drawn: a status pill (New, Working) keeps the projects it stands for (and the
    /// picked one, so it can be tapped off).
    var shownProjects: [SessionProjectPill] {
        guard let status else { return projects }
        return projects.filter { $0.matches(status) || pickedProjects.contains($0.key) }
    }
    @ObservationIgnored var onPickStatus: (SessionStatusChip?) -> Void = { _ in }
    /// All: every bot and no status chip.
    @ObservationIgnored var onPickAll: () -> Void = {}
    @ObservationIgnored var onClearStrip: () -> Void = {}

    /// The live status chips drawn, in strict triage order (Needs You, Working, New).
    var shownStatus: [SessionStatusChip] {
        SessionStatusChip.liveChips.filter { (statusChips[$0] ?? 0) > 0 || status == $0 }
    }

    var isEmpty: Bool { !hasRail && strip == nil }
    /// When true on Mac (no Projects switch shown), the scope picker lives inline in the navigation bar beside Filter
    /// and Search instead of occupying a mostly-empty sub-row beneath the bar.
    var macBarHoldsScope = false
    /// Option 3B hides the header rail on iPhone Project Page (reclaiming ~86pt); Mac keeps its compact 1-row queue
    /// triage bar off a Project Page (`1A`).
    var hasRail: Bool {
        if DeviceWord.isMac { return !onPage }
        if onPage { return false }
        return hasPills || !shownStatus.isEmpty || showsSwitch
    }
    /// [projects-switch] Owner 2026-11-15: the project view was three taps into Filter. With projects to show, the rail
    /// starts with a Bots | Projects switch (one tap; Group By follows it).
    var showsSwitch = false
    @ObservationIgnored var onSwitch: (SessionPills) -> Void = { _ in }
    /// [project-pills] A bot pill or a project pill to draw.
    var hasPills: Bool { pills == .projects ? !projects.isEmpty : !bots.isEmpty }
    /// The lit project pill's scroll id (the first picked, in the pills' order).
    var pickedProjectId: String? {
        projects.first { pickedProjects.contains($0.key) }.map { SessionsHeaderModel.projectPillId($0.key) }
    }
    static func projectPillId(_ key: String) -> String { "project:" + key }
}

struct SessionsHeaderView: View {
    var model: SessionsHeaderModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var scopeHover = Self.debugHover
    /// `-HQDebugScopeHover YES` draws the menu button as under the pointer, for a picture.
    private static var debugHover: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "HQDebugScopeHover")
        #else
        false
        #endif
    }
    /// [mac] Stress test 2026-10-28 #11: chips cut off at either end of the rail; that end fades as a hint to scroll.
    /// Round 2: the ends were read only from `onScrollGeometryChange`, which runs when
    /// the rail scrolls, not when it first lays out, so a rail cut at the pane's edge showed no fade until it was
    /// scrolled. The widths are now measured as laid out (`onGeometryChange` runs with the first value too).
    @State private var railOffset: CGFloat = 0
    @State private var railWidth: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @State private var position = ScrollPosition()
    /// [mac] Stress test 2026-10-28 round 7: the width the rail has in the pane.
    @State private var available: CGFloat = 0
    /// [pill-reorder] The project rail's scroll, for a dragged pill that reaches an end of it.
    @State private var pillScroll = PillRailScroll()
    private var moreBefore: Bool { DeviceWord.isMac && railOffset > 1 }
    private var moreAfter: Bool { DeviceWord.isMac && railWidth > 0 && railOffset + railWidth < contentWidth - 1 }
    /// [mac] The rail scrolls (its scroller can show): owner 2026-10-29, the scroller sat on the names under the faces.
    /// Then the names keep the scroller's lane under them, and the arrows rise with the faces.
    private var barLane: CGFloat {
        guard DeviceWord.isMac, railWidth > 0, contentWidth > railWidth + 0.5 else { return 0 }
        return max(0, ScrollBarLane.height - dp(8))
    }

    // [mac] Stress test 2026-10-28 round 7: the last chip was cut under the fade and the "›" button ("Res", "Researc",
    // the arrow over its face). On the Mac a rail that doesn't fit is now as wide as the whole chips that fit, it
    // stops on a chip (`ChipPaging`), and its two arrows stand in the room after it, so nothing is half shown or covered.
    /// The rail's side room inside its scroll view.
    private var side: CGFloat { Theme.isDesktop ? DesktopRows.gutter - 4 : 16 }
    private static let chipGap: CGFloat = MacIdiom.pt(14)
    /// [mac] Stress test 2026-10-28 round 8: the least gap a clamped rail closes to so one more whole chip fits. The
    /// Desktop Look's chips are 83 pt (UI Scale x 1.3), so at 14 pt gaps a 440 pt pane held three with 84 pt empty
    /// after the arrows, where the iOS look's 74 pt chips held four.
    private static let leastGap: CGFloat = MacIdiom.half(4)
    /// The gap between chips: 14, or on a clamped rail what fills the pane (never under `leastGap`).
    /// [mac] Stress test 2026-10-28 round 10: a clamped rail's gaps were capped at 14, so the room the whole chips left
    /// all stood between the last chip and the arrows (about 67 pt at laptop width). Now that room is shared out: the
    /// gaps between the chips and the one before the arrows are equal, and the arrows still end on the rows' edge.
    private var gap: CGFloat {
        guard clamped, shown > 1 else { return Self.chipGap }
        let room = available - side - CGFloat(shown) * macPitch - Self.pagersWidth - DesktopRows.gutter
        return max(Self.leastGap, (room / CGFloat(shown)).rounded(.down))
    }
    /// [mac] Stress test 2026-10-28 round 10: the two arrows' width on a clamped rail (two 26 pt frames 2 pt apart).
    private static var pagersWidth: CGFloat { 2 * (24 + 2 * pagerSlack) + 2 }
    private var macPitch: CGFloat { SessionChip<EmptyView>.macPitch }
    /// One chip and the gap after it.
    private var chipStep: CGFloat { macPitch + gap }
    /// The room the two arrows take after a clamped rail.
    private static let arrowRoom: CGFloat = MacIdiom.pt(64)
    /// [mac] Stress test 2026-10-28 round 9: a clamped rail's arrow frame is 26 pt round its 24 pt circle, so the circle
    /// stands 1 pt inside the frame's trailing edge. The frame ends `DesktopRows.gutter` in from the pane's edge, where
    /// the rows' text ends (both looks), so the circle's ink ends where the time's does (its glyphs keep 1 pt of side
    /// bearing): measured 646 and 646 in a 440 pt pane, 526 and 526 at laptop width.
    private static let pagerSlack: CGFloat = 1
    /// [mac] Stress test 2026-10-28 round 8: every chip (All and each bot) at the full gap, counted rather than measured, so closing the gaps
    /// can't unclamp the rail.
    private var fullWidth: CGFloat {
        let count = CGFloat(model.bots.count + 1)
        return 2 * side + count * macPitch + (count - 1) * Self.chipGap
    }
    /// The rail doesn't fit its pane (the Mac only).
    private var clamped: Bool { DeviceWord.isMac && available > 0 && fullWidth > available + 0.5 }
    /// How many whole chips a clamped rail shows, at the least gap.
    private var shown: Int {
        max(1, Int(((available - Self.arrowRoom - 2 * side + Self.leastGap) / (macPitch + Self.leastGap)).rounded(.down)))
    }
    /// A clamped rail's width: its leading side room and `shown` whole chips. [mac] Stress test 2026-10-28 round 8: it ends at the last whole
    /// chip (the side room after it goes before the arrows instead); with the gaps closed to 4 pt the next chip began
    /// inside a trailing 16 pt and its name's first letter showed.
    private var clampedWidth: CGFloat { side + CGFloat(shown) * chipStep - gap }

    static let allId = "sessions.chip.all"

    var body: some View {
        VStack(spacing: 0) {
            if model.hasRail { rail }
            if let strip = model.strip {
                PageFilterToken(text: strip, identifier: "sessions.filter-strip", clearWords: "Clear Filters", clear: model.onClearStrip)
                    .padding(.leading, DeviceWord.isMac ? model.macLeadingPad : 0)
                    .padding(.trailing, DeviceWord.isMac ? model.macTrailingPad : 0)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(uiColor: DesktopPillBand.color))   // [desktop-hard-edge] the hard band shows through on the iPhone
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.strip)
    }

    @ViewBuilder private var rail: some View {
        if DeviceWord.isMac { macRow } else { pillRail }
    }

    /// [1A] Mac 3-column Sessions Queue header: crisp 1-row triage bar (`[◆ N Needs] [◌ N Work] [● N New] [Done]`)
    /// plus a compact bot scope menu when multiple bots exist, fitting cleanly down to 320pt with zero clipping.
    private var macRow: some View {
        ViewThatFits(in: .horizontal) {
            macTriageRow(words: true, showScope: !model.bots.isEmpty)
            macTriageRow(words: false, showScope: !model.bots.isEmpty)
            macTriageRow(words: false, showScope: false)
        }
        .frame(height: SessionsMacControl.height)
        .padding(.leading, ProjectCard.lead + model.macLeadingPad)
        .padding(.trailing, ProjectCard.lead + model.macTrailingPad)
        .padding(.top, Theme.isDesktop ? dp(6) : dp(4))
        .padding(.bottom, dp(8))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func macTriageRow(words: Bool, showScope: Bool) -> some View {
        HStack(spacing: dp(6)) {
            ForEach(SessionStatusChip.liveChips, id: \.self) { chip in
                if (model.statusChips[chip] ?? 0) > 0 || model.status == chip {
                    macStatus(chip, words: words)
                }
            }
            macStatus(.done, words: true)
            Spacer(minLength: dp(4))
            if showScope {
                macBotScopeButton(compact: !words)
            }
        }
    }

    /// Compact `[All Bots ⌄]` scope menu for the Mac Sessions Queue header (always picks bots, since projects live in the sidebar).
    private func macBotScopeButton(compact: Bool) -> some View {
        let dark = colorScheme == .dark
        let pickedName = model.picked.flatMap { id in model.bots.first { $0.id == id }?.name }
        let title = pickedName ?? (compact ? "Bots" : "All Bots")
        let side = HQFont.scaled(14)
        return HStack(spacing: dp(4)) {
            if let id = model.picked, let face = model.face(id, side, dark, displayScale) {
                Image(uiImage: face).resizable().frame(width: side, height: side)
            }
            Text(title)
                .font(Font.hq(.footnote).weight(.medium))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: dp(96), alignment: .leading)
            Image(systemName: "chevron.down")
                .font(MacGlyph.accessoryFont(weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize()
        }
        .padding(.horizontal, dp(8))
        .frame(height: SessionsMacControl.height)
        .background {
            let shape = RoundedRectangle(cornerRadius: SessionsMacControl.radius, style: .continuous)
            shape.fill(scopeHover ? Color.hqLabel.opacity(0.18) : Color.clear)
                .overlay { shape.strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline) }
        }
        .fixedSize()
        .accessibilityHidden(true)
        .overlay {
            SessionsScopeMenuButton(model: model, title: pickedName ?? "All Bots", botsOnly: true) { scopeHover = $0 }
        }
    }

    /// [popup-room] The menu's box ends the row (no New / Working counts after it).
    private var menuEndsRow: Bool { model.hasPills && (model.onPage || model.shownStatus.isEmpty) }

    private func macRowContent(switchIcons: Bool, countWords: Bool, menuPicture: Bool = true, keepName: Bool = true) -> some View {
        HStack(spacing: countWords ? dp(8) : dp(6)) {
            if model.showsSwitch { SessionsPillsSwitch(model: model, macIcons: switchIcons).fixedSize() }
            Spacer(minLength: 0)
            if model.hasPills { scopeMenu(picture: menuPicture, keepName: keepName).layoutPriority(1) }
            if !model.onPage {
                ForEach(model.shownStatus, id: \.self) { chip in macStatus(chip, words: countWords) }
            }
        }
    }

    /// Triage chip in the Mac Queue bar (`◆ N Needs`, `◌ N Work`, `● N New`, `Done`).
    private func macStatus(_ chip: SessionStatusChip, words: Bool = true) -> some View {
        let count = model.statusChips[chip] ?? 0
        let picked = model.status == chip
        let shortWord: String = switch chip {
        case .needsYou: "Needs"
        case .working: "Work"
        case .new: "New"
        case .done: "Done"
        }
        let spokenWord: String = switch chip {
        case .needsYou: "Needs You"
        case .working: "Working"
        case .new: "New"
        case .done: "Done"
        }
        let helpText: String = switch chip {
        case .needsYou: "Chats waiting for your input or approval"
        case .working: "Chats a bot is actively working in"
        case .new: "Chats with an unread reply"
        case .done: "Archived and completed chats"
        }
        let activeFill: Color = switch chip {
        case .needsYou: Color.hqOrange.opacity(picked ? 0.24 : 0.12)
        case .new: picked ? Color.hqTint.opacity(0.18) : Color.hqFill3
        case .working, .done: picked ? Color.hqLabel.opacity(0.18) : Color.hqFill3
        }
        let activeStroke: Color = switch chip {
        case .needsYou: Color.hqOrange.opacity(picked ? 0.56 : 0.32)
        case .new: picked ? Color.hqTint.opacity(0.40) : Color.hqStroke.opacity(0.56)
        case .working, .done: picked ? Color.hqLabel.opacity(0.32) : Color.hqStroke.opacity(0.56)
        }
        let ink: Color = switch chip {
        case .needsYou: Color.hqOrange
        case .new: picked ? Color.hqTintText : Color.hqLabel2
        case .working, .done: picked ? Color.hqLabel : Color.hqLabel2
        }
        let text: String = chip == .done ? (count > 0 ? "Done \(count)" : "Done") : (words ? "\(count) \(shortWord)" : "\(count)")
        return Button { model.onPickStatus(picked ? nil : chip) } label: {
            HStack(spacing: dp(4)) {
                if chip != .done {
                    StatusChipMark(chip: chip, picked: false)
                }
                Text(text)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .font(Font.hq(.footnote).weight(DeviceWord.isMac
                                            ? (picked || chip == .needsYou ? .medium : .regular)
                                            : (picked || chip == .needsYou ? .semibold : .medium)))
            .foregroundStyle(ink)
            .padding(.horizontal, dp(8))
            .frame(height: SessionsMacControl.height)
            .background {
                Capsule()
                    .fill(activeFill)
                    .overlay {
                        Capsule().strokeBorder(activeStroke, lineWidth: HQShape.hairline)
                    }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(helpText)
        .accessibilityLabel(chip == .done ? "Done" : "\(spokenWord), \(count) \(count == 1 ? "chat" : "chats")")
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier("sessions.chip.status.\(chip.rawValue)")
    }

    /// The view's choices: every bot or one, every project or one (a project opens its page).
    /// [mac-scope-menu] Owner 2026-11-19: "The all bots drop down needs to be better." The button shows the picked bot's
    /// face (a project's folder) before its name, and the menu is a UIKit menu (`SessionsHeaderModel.scopeMenuElements`)
    /// so each row can carry the bot's face and what is going on there ("2 working · 1 new"), archived projects
    /// folded into a submenu. It had been names alone in a SwiftUI picker.
    private func scopeMenu(picture: Bool, keepName: Bool = true) -> some View {
        let projects = model.pills == .projects
        let title = SessionsHeaderModel.scopeTitle(projects: projects, pickedProjects: model.pickedProjects,
                                                   labels: model.projects.map { ($0.key, $0.label) },
                                                   bot: model.picked.flatMap { id in model.bots.first { $0.id == id }?.name })
        let side = HQFont.scaled(15)
        // [mac-scope-button] Owner 2026-11-19 ("And the button to open that drop down?"): it was a grey box like the
        // switch beside it, so it read as the switch's third side. It is a Mac pop-up button now: an outline on the page
        // (the switch is the filled control), a picture before the words (the first bots' faces overlapping for All
        // Bots, the picked bot's face, a folder for projects), a downward chevron, and a fill under the pointer.
        return HStack(spacing: dp(6)) {
            if picture { scopePicture(projects: projects, side: side) }
            if keepName {
                ScopeNameKeep(least: HQFont.scaled(84)) { Text(title).lineLimit(1).truncationMode(.tail) }
            } else {
                // [projects-tidy] The pane at its narrowest, where the name has room for a few letters at most: whole
                // if it fits; else cut, while five letters of it still show; else what still says where you are in
                // that room, never a bare "…": "All" (the lit side of the switch says of what), or the picked bot's
                // face or project's folder.
                let picked = projects ? !model.pickedProjects.isEmpty : model.picked != nil
                ViewThatFits(in: .horizontal) {
                    Text(title).lineLimit(1).fixedSize()
                    Text(title).lineLimit(1).truncationMode(.tail).frame(minWidth: HQFont.scaled(46), idealWidth: HQFont.scaled(46), alignment: .leading)
                    if picked { scopePicture(projects: projects, side: side) } else { Text("All").lineLimit(1).fixedSize() }
                }
            }
            Image(systemName: "chevron.down").font(DeviceWord.isMac ? MacGlyph.accessoryFont(weight: .semibold) : Font.hqSystem(size: HQFont.scaled(9), weight: .bold))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize()
                .padding(.leading, MacPopUpInsets.chevronGap - dp(6))
        }
        .font(SessionsMacControl.font)
        .foregroundStyle(Color.hqLabel)
        // [popup-room] Owner 2026-11-21 ("the box needs to be properly sized. It has not room to breathe"): the shared
        // pop-up inset (a picture needs a little less: its own box has air in it), and the switch's full height. It had
        // been `maxHeight` under a vertical `fixedSize`, which sized the box to the words, shorter than the switch.
        .padding(.leading, picture ? MacPopUpInsets.leading - dp(4) : MacPopUpInsets.leading).padding(.trailing, MacPopUpInsets.trailing)
        .frame(minWidth: dp(64))   // [mac-top] never just its arrows
        .frame(height: SessionsMacControl.height)
        .background {
            let shape = RoundedRectangle(cornerRadius: SessionsMacControl.radius, style: .continuous)
            shape.fill(scopeHover ? Color.hqLabel.opacity(0.18) : Color.clear)
                .overlay { shape.strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline) }
        }
        .fixedSize(horizontal: false, vertical: true)   // a long project's name is cut, not the counts after it
        .accessibilityHidden(true)
        .overlay {
            SessionsScopeMenuButton(model: model, title: title) { scopeHover = $0 }
        }
    }

    /// [mac-scope-button] The picture before the menu's words.
    @ViewBuilder private func scopePicture(projects: Bool, side: CGFloat) -> some View {
        let dark = colorScheme == .dark
        if projects {
            // [bot-home] Home's page: the house its row has.
            Image(systemName: model.pickedProjects == [SessionProjects.homeKey] ? "house" : model.pickedProjects.count == 1 ? "folder" : "square.stack")
                .font(Font.hqSystem(size: HQFont.scaled(11), weight: .medium))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: side, height: side)
        } else if let id = model.picked, let face = model.face(id, side, dark, displayScale) {
            Image(uiImage: face).resizable().frame(width: side, height: side)
        } else {
            // All Bots: the first three faces, each overlapping the one before it by half, ringed in the page colour.
            let faces = model.bots.prefix(3).compactMap { model.face($0.id, side, dark, displayScale) }
            HStack(spacing: -side * 0.45) {
                ForEach(Array(faces.enumerated()), id: \.offset) { index, face in
                    Image(uiImage: face).resizable().frame(width: side, height: side)
                        .padding(1)
                        .background(Circle().fill(Color.hqPage))
                        .zIndex(Double(faces.count - index))
                }
            }
        }
    }

    /// The Mac's faces rail with ‹ › arrows, unused since the pop-up took its place (#20); kept until the owner has seen it.
    @ViewBuilder private var macRail: some View {
        if DeviceWord.isMac {
            HStack(spacing: 0) {
                railScroll
                    .frame(width: clamped ? clampedWidth : nil)
                    .scrollTargetBehavior(ChipPaging(step: clamped ? chipStep : 0))
                if clamped {
                    // [mac] Stress test 2026-10-28 round 9: the arrows end on the rows' trailing edge (the time's), at
                    // every pane width; the room the whole chips leave goes between the last chip and the arrows. They
                    // stood a side room after the rail, so they ran 17 pt past the rows in a wide pane and stopped 27 pt
                    // short of them at laptop width.
                    Spacer(minLength: 0)
                    HStack(spacing: dp(2)) {
                        pager(forward: false).disabled(!moreBefore)
                        pager(forward: true).disabled(!moreAfter)
                    }
                    .padding(.trailing, DesktopRows.gutter)
                }
            }
            // [mac] Stress test 2026-10-28 round 8: the pane's width whatever the rail inside asks. Without a least width
            // the frame grew to a wider rail, so a rail sized in a wider pane (the window at its narrowest, 512) kept
            // reading that width back at 440 and stood 28 pt wider than the pane, its ends cut.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
        } else {
            pillRail
        }
    }

    /// iOS header (`C` on Chats, `2A` on Projects):
    /// - Chats (`C`): Row 1 = `[Chats | Projects]` neutral switch + compact triage counters (`◆ N`, `◌ N`, `● N`);
    ///                Row 2 = `[All]` neutral pill + urgency-sorted avatar face strip (selected bot expands to `[face] Name ×`).
    /// - Projects (`2A`): Row 1 = `[Chats | Projects]` neutral switch + composable `[All Bots ⌄]` menu (preserves bot scope);
    ///                    Row 2 = adaptive triage strip (`◆ N Needs`, `◌ N Work`, `● N New`; collapses to 0pt at Inbox Zero; NO project pill rail).
    private var pillRail: some View {
        let isProjects = model.pills == .projects
        return VStack(spacing: 0) {
            if isProjects {
                iosProjectsPrimaryBar(hasTriageRow: !model.shownStatus.isEmpty)
                if !model.shownStatus.isEmpty {
                    iosProjectsTriageBar
                }
            } else {
                let hasTopRow = model.showsSwitch || !model.shownStatus.isEmpty
                if hasTopRow { iosChatsPrimaryBar(hasFaceRow: !model.bots.isEmpty) }
                if !model.bots.isEmpty {
                    iosBotFaceStrip(underTopRow: hasTopRow)
                }
            }
        }
    }

    private func iosChatsPrimaryBar(hasFaceRow: Bool) -> some View {
        HStack(spacing: dp(8)) {
            if model.showsSwitch {
                SessionsPillsSwitch(model: model, phoneIcons: false, neutralThumb: true)
                    .id("sessions.chip.switch")
            }
            Spacer(minLength: dp(6))
            if !model.shownStatus.isEmpty {
                HStack(spacing: dp(6)) {
                    ForEach(model.shownStatus, id: \.self) { chip in
                        iosStatusPill(chip, words: false)
                    }
                }
                .hqPickGlassRow()
            }
        }
        .frame(height: dp(40))
        .padding(.horizontal, Theme.isDesktop ? DesktopRows.gutter : 16)
        .padding(.top, DesktopRows.underBar)
        .padding(.bottom, dp(4))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func iosProjectsPrimaryBar(hasTriageRow: Bool) -> some View {
        HStack(spacing: dp(8)) {
            if model.showsSwitch {
                SessionsPillsSwitch(model: model, phoneIcons: false, neutralThumb: true)
                    .id("sessions.chip.switch")
            }
            Spacer(minLength: dp(6))
            if !model.bots.isEmpty {
                iosBotScopeDropdown
            }
        }
        .frame(height: dp(40))
        .padding(.horizontal, Theme.isDesktop ? DesktopRows.gutter : 16)
        .padding(.top, DesktopRows.underBar)
        .padding(.bottom, dp(4))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Composable `[All Bots ⌄]` scope dropdown on iPhone Projects (`2A`) — switching Chats <-> Projects keeps the picked bot.
    private var iosBotScopeDropdown: some View {
        let dark = colorScheme == .dark
        let pickedBot = model.picked.flatMap { id in model.bots.first { $0.id == id } }
        let title = pickedBot?.name ?? "All Bots"
        let side = HQFont.scaled(16)
        let active = pickedBot != nil
        return HStack(spacing: dp(6)) {
            if let pickedBot, let face = model.face(pickedBot.id, side, dark, displayScale) {
                Image(uiImage: face).resizable().frame(width: side, height: side)
            }
            Text(title)
                .font(Font.hq(.footnote).weight(active ? .semibold : .medium))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(Font.hqSystem(size: HQFont.scaled(10), weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
        }
        .padding(.horizontal, dp(10))
        .frame(minHeight: HQFont.scaled(30))
        .background {
            Capsule()
                .fill(active ? (dark ? Color.hqLabel.opacity(0.18) : Color(uiColor: ChatPalette.elevated)) : Color.hqFill3)
                .overlay {
                    Capsule().strokeBorder(active ? Color(uiColor: ChatPalette.strokePrimary) : Color(uiColor: ChatPalette.strokeSecondary),
                                           lineWidth: HQShape.pixel(displayScale))
                }
        }
        .frame(minHeight: dp(40))
        .contentShape(Rectangle())
        .accessibilityHidden(true)
        .overlay {
            SessionsScopeMenuButton(model: model, title: title, botsOnly: true)
        }
    }

    /// Adaptive triage strip on iPhone Projects (`2A`): hides zero counts and collapses completely at Inbox Zero.
    private var iosProjectsTriageBar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: dp(6)) {
                ForEach(model.shownStatus, id: \.self) { chip in
                    iosStatusPill(chip, words: true)
                }
            }
            .padding(.horizontal, Theme.isDesktop ? DesktopRows.gutter : 16)
            .padding(.bottom, dp(4))
            .hqPickGlassRow()
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Option C — iPhone Chats Avatar Face Strip:
    /// `[All]` neutral raised pill + bots sorted by urgency (`Needs You -> Working -> New -> Quiet`).
    /// Unselected bots appear as clean bot silhouettes with a minimal corner status badge (`◆` / `◌` / `●`), or as
    /// labeled `[face] Name` pills when `Show › Bot Names in Bar` is enabled; tapping a bot expands it to `[face] Name ×`.
    private func iosBotFaceStrip(underTopRow: Bool) -> some View {
        let sortedBots = Self.urgencySorted(model.bots, counts: model.botCounts)
        let allPicked = model.picked == nil && model.status == nil
        let dark = colorScheme == .dark
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: model.botStripNames ? dp(8) : dp(10)) {
                    // Neutral raised `[All]` pill (NEVER solid bright blue!)
                    Button { model.onPickAll() } label: {
                        Text("All")
                            .font(Font.hq(.footnote).weight(allPicked ? .semibold : .medium))
                            .foregroundStyle(allPicked ? Color.hqLabel : Color.hqLabel2)
                            .padding(.horizontal, dp(12))
                            .frame(height: HQFont.scaled(32))
                            .background {
                                Capsule()
                                    .fill(allPicked ? (dark ? Color.hqLabel.opacity(0.18) : Color(uiColor: ChatPalette.elevated)) : Color.hqFill3.opacity(0.68))
                                    .overlay {
                                        Capsule().strokeBorder(allPicked ? Color(uiColor: ChatPalette.strokePrimary) : Color(uiColor: ChatPalette.strokeSecondary),
                                                               lineWidth: HQShape.pixel(displayScale))
                                    }
                            }
                            .frame(minHeight: dp(44))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        ForEach(sortedBots) { bot in
                            let subtitle = SessionsHeaderModel.countWords(model.botCounts[bot.id] ?? [:])
                            Button {
                                model.onPick(bot.id)
                            } label: {
                                Text(bot.name)
                                if let subtitle {
                                    Text(subtitle)
                                }
                                if model.picked == bot.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        Divider()
                        Button {
                            model.onToggleBotStripNames()
                        } label: {
                            Label(model.botStripNames ? "Compact Bot Faces" : "Show Bot Names",
                                  systemImage: model.botStripNames ? "face.smiling" : "person.text.rectangle")
                        }
                    }
                    .accessibilityLabel("All Bots")
                    .accessibilityAddTraits(allPicked ? .isSelected : [])
                    .accessibilityIdentifier("sessions.chip.all")
                    .id("sessions.chip.all")

                    ForEach(sortedBots) { bot in
                        let _ = BotFaces.shared.version
                        let counts = model.botCounts[bot.id] ?? [:]
                        let needs = counts[.needsYou] ?? 0
                        let working = (counts[.working] ?? 0) > 0 || bot.isWorking
                        let unread = counts[.new] ?? 0
                        let picked = model.picked == bot.id
                        botFaceItem(bot, picked: picked, needs: needs, working: working, unread: unread, dark: dark)
                            .id(bot.id)
                    }
                }
                .padding(.horizontal, Theme.isDesktop ? DesktopRows.gutter : 16)
                .padding(.top, underTopRow ? 0 : DesktopRows.underBar)
                .padding(.bottom, dp(4))
            }
            .scrollIndicators(.never)
            .hqScrollEdgeFade(width: dp(20), preservesGlass: true)
            .onChange(of: model.picked) { _, picked in
                guard let picked else { return }
                if reduceMotion { proxy.scrollTo(picked, anchor: .center) }
                else { withAnimation(.easeInOut(duration: HQMotion.pane)) { proxy.scrollTo(picked, anchor: .center) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bots")
        .accessibilityIdentifier("sessions.chips")
    }

    @ViewBuilder
    private func botFaceItem(_ bot: SessionChipBot, picked: Bool, needs: Int, working: Bool, unread: Int, dark: Bool) -> some View {
        let statusValue: String = {
            var parts: [String] = []
            if needs > 0 { parts.append("\(needs) needs you") }
            if working { parts.append("working") }
            if unread > 0 { parts.append("\(unread) new") }
            return parts.joined(separator: ", ")
        }()
        Button {
            model.onPick(picked ? nil : bot.id)
        } label: {
            Group {
                if picked {
                    // Expanded labeled pill `[face] Name ×` so the selected bot scope is crystal clear.
                    HStack(spacing: dp(6)) {
                        HeadImage(head: bot.head, profile: bot.id, size: HQFont.scaled(22),
                                  working: bot.isWorking, phase: HeadView.phase(for: bot.id))
                        Text(bot.name)
                            .font(Font.hq(.footnote).weight(.semibold))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                            .fixedSize()
                        Image(systemName: "xmark")
                            .font(.system(size: dp(9), weight: .bold))   // a11y-font-ok: compact pill clear glyph
                            .foregroundStyle(Color.hqLabel2)
                    }
                    .padding(.leading, dp(4))
                    .padding(.trailing, dp(10))
                    .frame(height: HQFont.scaled(32))
                    .background {
                        Capsule()
                            .fill(dark ? Color.hqLabel.opacity(0.18) : Color(uiColor: ChatPalette.elevated))
                            .overlay {
                                Capsule().strokeBorder(needs > 0 ? Color.hqOrange.opacity(0.68) : Color(uiColor: ChatPalette.strokePrimary),
                                                       lineWidth: dp(1.5))
                            }
                    }
                } else if model.botStripNames {
                    // Show › Bot Names in Bar: compact `[face] Name [mark]` pill at the exact same 32pt height (+0pt header cost).
                    let hasMark = needs > 0 || working || unread > 0
                    HStack(spacing: dp(6)) {
                        HeadImage(head: bot.head, profile: bot.id, size: HQFont.scaled(22),
                                  working: bot.isWorking, phase: HeadView.phase(for: bot.id))
                        Text(bot.name)
                            .font(Font.hq(.footnote).weight(needs > 0 ? .semibold : .medium))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                            .fixedSize()
                        if needs > 0 {
                            StatusDiamond(size: dp(6.5), color: Color.hqOrange)
                        } else if working {
                            StatusWorkingRing(size: dp(10.5), lineWidth: dp(1.4), neutral: true)
                        } else if unread > 0 {
                            Circle()
                                .fill(Color.hqTint)
                                .frame(width: dp(6.5), height: dp(6.5))
                        }
                    }
                    .padding(.leading, dp(4))
                    .padding(.trailing, hasMark ? dp(8) : dp(10))
                    .frame(height: HQFont.scaled(32))
                    .background {
                        Capsule()
                            .fill(needs > 0 ? Color.hqOrange.opacity(dark ? 0.14 : 0.10) : Color.hqFill3.opacity(0.68))
                            .overlay {
                                Capsule().strokeBorder(needs > 0 ? Color.hqOrange.opacity(0.40) : Color(uiColor: ChatPalette.strokeSecondary),
                                                       lineWidth: HQShape.pixel(displayScale))
                            }
                    }
                } else {
                    // Clean bot silhouette with minimal corner status badge only (no circle rings around custom shapes).
                    let outer: CGFloat = HQFont.scaled(32)
                    let face: CGFloat = HQFont.scaled(28)
                    HeadImage(head: bot.head, profile: bot.id, size: face,
                              working: bot.isWorking, phase: HeadView.phase(for: bot.id))
                        .frame(width: outer, height: outer)
                        .overlay(alignment: .bottomTrailing) {
                            if needs > 0 {
                                StatusDiamond(size: dp(7), color: Color.hqOrange)
                                    .padding(dp(2))
                                    .background(Circle().fill(Color.hqPage))
                                    .offset(x: dp(2), y: dp(2))
                            } else if working {
                                StatusWorkingRing(size: dp(10), lineWidth: dp(1.5), neutral: true)
                                    .padding(dp(2))
                                    .background(Circle().fill(Color.hqPage))
                                    .offset(x: dp(2), y: dp(2))
                            } else if unread > 0 {
                                Circle()
                                    .fill(Color.hqTint)
                                    .frame(width: dp(7.5), height: dp(7.5))
                                    .padding(dp(2))
                                    .background(Circle().fill(Color.hqPage))
                                    .offset(x: dp(2), y: dp(2))
                            }
                        }
                }
            }
            .frame(minHeight: dp(44))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                model.onPick(picked ? nil : bot.id)
            } label: {
                Text(picked ? "Show All Bots" : "Filter by \(bot.name)")
                if !statusValue.isEmpty {
                    Text(statusValue)
                }
            }
            Divider()
            Button {
                model.onToggleBotStripNames()
            } label: {
                Label(model.botStripNames ? "Compact Bot Faces" : "Show Bot Names",
                      systemImage: model.botStripNames ? "face.smiling" : "person.text.rectangle")
            }
        }
        .animation(HQMotion.reduced ? nil : .snappy(duration: 0.2), value: picked)
        .animation(HQMotion.reduced ? nil : .snappy(duration: 0.2), value: model.botStripNames)
        .accessibilityLabel(bot.name)
        .accessibilityValue(statusValue)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier("sessions.chip.\(bot.id)")
    }

    /// Sorts bots by urgency (`Needs You -> Working -> New -> Quiet`), preserving roster order inside each tier.
    nonisolated static func urgencySorted(_ bots: [SessionChipBot], counts: [String: [SessionStatusChip: Int]]) -> [SessionChipBot] {
        func tier(_ bot: SessionChipBot) -> Int {
            let c = counts[bot.id] ?? [:]
            if (c[.needsYou] ?? 0) > 0 { return 0 }
            if (c[.working] ?? 0) > 0 || bot.isWorking { return 1 }
            if (c[.new] ?? 0) > 0 { return 2 }
            return 3
        }
        return bots.enumerated().sorted { a, b in
            let ta = tier(a.element), tb = tier(b.element)
            return ta != tb ? ta < tb : a.offset < b.offset
        }.map(\.element)
    }

    private func iosStatusPill(_ chip: SessionStatusChip, words: Bool) -> some View {
        let count = model.statusChips[chip] ?? 0
        let dark = colorScheme == .dark
        let shortWord: String = switch chip {
        case .needsYou: "Needs"
        case .working: "Work"
        case .new: "New"
        case .done: "Done"
        }
        let spokenWord: String = switch chip {
        case .needsYou: "Needs You"
        case .working: "Working"
        case .new: "New"
        case .done: "Done"
        }
        let picked = model.status == chip
        let pillHeight: CGFloat = Theme.isDesktop ? HQFont.scaled(26) : HQFont.scaled(30)
        let fill: Color = {
            if chip == .needsYou {
                return picked ? Color.hqOrange : Color.hqOrange.opacity(dark ? 0.18 : 0.12)
            }
            if picked {
                return chip == .new ? Color.hqTint : (dark ? Color.hqLabel.opacity(0.24) : Color(uiColor: ChatPalette.elevated))
            }
            return Color.hqFill3
        }()
        let stroke: Color = {
            if chip == .needsYou { return Color.hqOrange.opacity(picked ? 0.80 : 0.32) }
            if picked { return chip == .new ? Color.hqTint : Color(uiColor: ChatPalette.strokePrimary) }
            return Color(uiColor: ChatPalette.strokeSecondary)
        }()
        let ink: Color = {
            if chip == .needsYou { return picked ? Color.black : Color.hqOrange }
            if picked { return chip == .new ? Theme.pickedPillInk : Color.hqLabel }
            return Color.hqLabel
        }()
        return Button {
            model.onPickStatus(picked ? nil : chip)
        } label: {
            HStack(spacing: dp(4)) {
                StatusChipMark(chip: chip, picked: picked && chip != .working)
                Text(words ? "\(count) \(shortWord)" : "\(count)")
                    .font(Font.hq(.footnote).weight(DeviceWord.isMac
                                            ? (picked || chip == .needsYou ? .medium : .regular)
                                            : (picked || chip == .needsYou ? .semibold : .medium)))
                    .monospacedDigit()
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .fixedSize()
            }
            .padding(.horizontal, words ? dp(10) : dp(8))
            .padding(.vertical, dp(4))
            .frame(minHeight: pillHeight)
            .background {
                Capsule()
                    .fill(fill)
                    .overlay { Capsule().strokeBorder(stroke, lineWidth: HQShape.pixel(displayScale)) }
            }
            .frame(minHeight: dp(40))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .animation(HQMotion.reduced ? nil : .snappy(duration: 0.2), value: picked)
        .accessibilityLabel("\(spokenWord), \(count) \(count == 1 ? "chat" : "chats")")
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier("sessions.chip.status.\(chip.rawValue)")
        .id("status-\(chip.rawValue)")
    }

    private func botRail(underTopRow: Bool) -> some View {
        BotPillRail(bots: model.bots, picked: model.picked, allPicked: model.picked == nil && model.status == nil,
                    identifier: "sessions.chip", allCaption: "All", allName: "All Bots",
                    topPadding: underTopRow ? 0 : nil, leading: nil,
                    showsAll: true, onPick: model.onPick, onPickAll: model.onPickAll) {
            EmptyView()
        }
    }

    /// [project-pills] Row 2 on Projects: All + each project pill (drag-reorderable, unclipped).
    private func projectRail(underTopRow: Bool) -> some View {
        BotPillRail(bots: [], picked: model.pickedProjectId,
                    allPicked: model.pickedProjects.isEmpty && model.status == nil && !model.botPicked,
                    identifier: "sessions.chip", label: "Projects", allCaption: "All", allName: "All Projects",
                    topPadding: underTopRow ? 0 : nil, leading: nil,
                    showsAll: true, scroll: pillScroll, onPick: { _ in },
                    onPickAll: model.onPickAll) {
            ProjectPillRun(model: model, scroll: pillScroll)
        }
    }

    private var railRule: some View {
        HQHairline(axis: .vertical, length: 22)
            .accessibilityHidden(true)
    }

    private var railScroll: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: gap) {   // [mac] Stress test 2026-10-28 round 8: closes on a clamped rail
                    SessionChip(caption: "All", name: "All Bots", picked: model.picked == nil, identifier: Self.allId) {
                        model.onPick(nil)
                    } face: {
                        Image(systemName: "square.stack.3d.up")
                            .font(Font.hqSystem(size: 19, weight: .medium))
                            .foregroundStyle(Color.hqLabel2)
                            .frame(width: chipFace, height: chipFace)
                            .background {
                                // [mac] Stress test 2026-10-28 #68: a circle in the look too, like the heads beside it.
                                if Theme.isDesktop && !DeviceWord.isMac { RoundedRectangle(cornerRadius: DesktopRows.radius).fill(Color.hqFill3) }
                                else { Circle().fill(Color.hqFill3) }
                            }
                    }
                    .id(Self.allId)
                    ForEach(model.bots) { bot in
                        let head = bot.head
                        // [photoheads] A photo is an app-icon tile, so its ring is the rounded square. Reading
                        // `version` redraws the ring when a photo arrives or goes.
                        let _ = BotFaces.shared.version
                        let photo = BotFaces.shared.showsPhoto(bot.id)
                        SessionChip(caption: bot.name, name: bot.name, picked: model.picked == bot.id,
                                    identifier: "sessions.chip.\(bot.id)", round: Self.isRound(head) && !photo) {
                            // The lit chip goes back to every bot.
                            model.onPick(model.picked == bot.id ? nil : bot.id)
                        } face: {
                            HeadImage(head: head, profile: bot.id, size: chipFace, working: bot.isWorking,
                                      phase: HeadView.phase(for: bot.id), moods: true)
                        }
                        .id(bot.id)
                    }
                }
                .padding(.horizontal, side)
                // [mac] Stress test 2026-10-28 round 7: the Desktop Look's 4 pt put the ring about 2 pt under the bar on
                // the Mac; there it has the iOS look's room in both looks.
                .padding(.vertical, Theme.isDesktop && !DeviceWord.isMac ? dp(4) : dp(8))
                .padding(.bottom, barLane)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }   // [mac] #11
            }
            // [mac] The Mac shows the scroller while it scrolls (a mouse has no swipe to discover the rail with), fades a
            // cut-off end and puts a scroll button on it (stress test 2026-10-28 #11).
            .scrollIndicators(DeviceWord.isMac ? .automatic : .hidden)
            .scrollPosition($position)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { railWidth = $0 }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                if DeviceWord.isMac { railOffset = x }
            }
            .mask {
                // [mac] Round 7: a clamped rail shows whole chips only, so neither end fades.
                let moreBefore = moreBefore && !clamped, moreAfter = moreAfter && !clamped
                HStack(spacing: 0) {
                    LinearGradient(colors: [.black.opacity(moreBefore ? 0 : 1), .black], startPoint: .leading, endPoint: .trailing).frame(width: Self.fade)
                    Rectangle()
                    LinearGradient(colors: [.black, .black.opacity(moreAfter ? 0 : 1)], startPoint: .leading, endPoint: .trailing).frame(width: Self.fade)
                }
            }
            .overlay(alignment: .leading) { if moreBefore && !clamped { pager(forward: false) } }
            .overlay(alignment: .trailing) { if moreAfter && !clamped { pager(forward: true) } }
            // item 20: the trailing chip read as clipped, not more to scroll to; the picked chip starts in view. The Mac
            // has its own fade and scroll buttons (above), so this is the iPhone's only.
            .hqScrollEdgeFade(width: DeviceWord.isMac ? 0 : 20)
            .onAppear { if !DeviceWord.isMac { proxy.scrollTo(model.picked ?? Self.allId, anchor: .center) } }
            .onChange(of: model.picked) { _, picked in
                // [mac] Round 7: a clamped rail centres the picked chip on a whole-chip stop.
                if clamped {
                    let index = picked.flatMap { id in model.bots.firstIndex { $0.id == id }.map { $0 + 1 } } ?? 0
                    let most = max(0, contentWidth - clampedWidth)
                    let x = min(most, max(0, (CGFloat(index) - CGFloat(shown - 1) / 2).rounded(.down) * chipStep))
                    if reduceMotion { position.scrollTo(x: x) } else { withAnimation(.easeInOut(duration: HQMotion.pane)) { position.scrollTo(x: x) } }
                    return
                }
                if reduceMotion {
                    proxy.scrollTo(picked ?? Self.allId, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: HQMotion.pane)) { proxy.scrollTo(picked ?? Self.allId, anchor: .center) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Bots")
        .accessibilityIdentifier("sessions.chips")
    }

    /// [mac] Stress test 2026-10-28 #11: the width a cut-off end fades over.
    private static let fade: CGFloat = dp(44)

    /// [mac] Stress test 2026-10-28 #11: a small round arrow on a cut-off end, as a Mac's carousels have: the rail
    /// scrolls (a mouse wheel turns it only with Shift), and a click moves it most of the pane's width.
    private func pager(forward: Bool) -> some View {
        Button {
            // [mac] Round 7: a clamped rail moves a page of whole chips.
            let step = clamped ? CGFloat(shown) * chipStep : max(80, railWidth - dp(120))
            let target = forward ? min(railOffset + step, max(0, contentWidth - railWidth)) : max(0, railOffset - step)
            if reduceMotion { position.scrollTo(x: target) } else { withAnimation(.easeInOut(duration: HQMotion.pane)) { position.scrollTo(x: target) } }
        } label: {
            Image(systemName: forward ? "chevron.forward" : "chevron.backward")
                .font(Font.hq(.footnote).weight(.semibold))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: dp(24), height: dp(24))
                .background(Circle().fill(Color.hqPage))
                .overlay(Circle().strokeBorder(Color.hqStroke, lineWidth: HQShape.hairline))
                .frame(width: clamped ? 24 + 2 * Self.pagerSlack : 32, height: dp(44))   // [mac] Stress test 2026-10-28 round 9: was 28 clamped
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(clamped && !(forward ? moreAfter : moreBefore) ? 0.35 : 1)   // [mac] Round 7: an end reached
        .padding(.bottom, (Theme.isDesktop ? dp(14) : dp(20)) + barLane)   // on the faces, not the names under them
        .padding(forward ? .trailing : .leading, clamped ? 0 : dp(2))   // [mac] Stress test 2026-10-28 round 9: the pair ends on the rows' edge
        .accessibilityLabel(forward ? "Show More Bots" : "Show Earlier Bots")
        .accessibilityIdentifier(forward ? "sessions.chips.next" : "sessions.chips.previous")
    }

    /// A head that is a plain circle (a round Shapes head with no backdrop, or any dot-matrix head: its LEDs sit in a
    /// round glow): its ring is a circle too. Every other head (a square, a pill, a star, a head on a tile) is ringed
    /// by a rounded square that clears its corners.
    /// [desktoplook2] 32 pt faces in the look (the roster's), 44 pt otherwise.
    /// [density] UI Scale only: Compact tightens the list's rows, not the controls above it (owner 2026-11-09).
    private var chipFace: CGFloat { Theme.isDesktop ? DesktopRows.face : HQFont.scaled(44) }

    static func isRound(_ head: Head) -> Bool {
        (head.theme == .shape && head.form == .round && head.tile == .none) || head.theme == .matrix
    }
}

/// One chip: a 44 pt face with its name under it; picked, a 2 pt tint ring 2 pt outside the face. The ring follows
/// the face's frame, as the web's does ("the selection ring follows the bot icon's rounded frame",
/// phone-ui-bots.css): a circle around a round face, else a rounded square with the web's 22.37% corner, so it never
/// crosses a square head's corners.
private struct SessionChip<Face: View>: View {
    var caption: String
    var name: String
    var picked: Bool
    var identifier: String
    var round = true
    var action: () -> Void
    @ViewBuilder var face: () -> Face
    /// The caption's room: 64 pt, widening with larger text (to 96 pt, where the caption stops growing) so a name is
    /// not cut to four letters; the web's pitch widens with the names under it the same way.
    @ScaledMetric(relativeTo: .caption2) private var scaledPitch: CGFloat = 64

    /// [mac] Stress test 2026-10-28 round 7: a chip's width on the Mac, where Dynamic Type doesn't move (`scaledPitch`
    /// stays 64), so the rail can size itself to whole chips.
    static var macPitch: CGFloat { min(max(64 * HQFont.scale, dp(64)), 96 * HQFont.scale).rounded() }

    /// [mac] Stress test 2026-10-28 #11: Dynamic Type doesn't move on the Mac but UI Scale grows the caption, so the
    /// pitch grows with UI Scale there ("Not…", "Her…", "Rese…" were cut at 64).
    private var pitch: CGFloat {
        if DeviceWord.isMac { return Self.macPitch }   // [mac] Round 7: the width the rail counts on
        let scale: CGFloat = 1
        return min(max(64 * scale, scaledPitch.rounded()), 96 * scale).rounded()
    }

    /// 52 pt across: the 44 pt face and 4 pt around it.
    private static var ringCorner: CGFloat { 52 * 0.2237 }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 0) {
                face()
                    .padding(dp(4))
                    .overlay {
                        if picked {
                            // [mac] Stress test 2026-10-28 #68: on the Mac the look's ring follows a round face too (the
                            // All chip read as a blue-outlined square among round heads).
                            if Theme.isDesktop && DeviceWord.isMac && round {
                                Circle().strokeBorder(Color.hqTintText, lineWidth: dp(1.5))
                            } else if Theme.isDesktop {   // [desktoplook2] the desktop's square ring in the accent
                                RoundedRectangle(cornerRadius: DesktopRows.radius).strokeBorder(Color.hqTintText, lineWidth: dp(1.5))
                            } else if round {
                                Circle().strokeBorder(Color.hqTint, lineWidth: dp(2))
                            } else {
                                RoundedRectangle(cornerRadius: Self.ringCorner, style: .continuous).strokeBorder(Color.hqTint, lineWidth: dp(2))
                            }
                        }
                    }
                Text(caption)
                    .font(Font.hq(.caption2).weight(picked && !DeviceWord.isMac ? .semibold : .regular))   // [type] Mac: the ring shows the pick
                    .foregroundStyle(picked ? Color.hqLabel : Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    .frame(width: pitch)
            }
            .frame(minHeight: dp(60))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // One element a chip: the button itself carries the name, the picked state and the identifier (a wrapping
        // element left the button inside it in the tree, so each chip was there twice).
        .accessibilityLabel(name)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// [sessions-layout] One pill on the iPhone's and iPad's bot rail: a 24 pt face and the bot's name in a 34 pt capsule
/// on Liquid Glass (the look's flat square corners in Desktop Look); picked, the tint with its words in the tint's ink. "All"
/// has no face. [bot-pills] Tasks' rail draws the same pill (`BotPillRail`).
struct SessionPill<Face: View>: View {
    var caption: String
    var name: String
    var picked: Bool
    var identifier: String
    var hasFace = false
    /// [sessions-fresh] The room before a small mark (a status chip's), in place of the face's.
    var lead: CGFloat? = nil
    /// [tasks-first] A quiet count after the caption ("Today 6"), in the caption's ink at two-thirds strength.
    var detail: String? = nil
    /// [pill-reorder] A pill that can be held and dragged (`ProjectPillRun`), and whether it is lifted now: its run
    /// draws the lift, so its glass stays still under the finger and its words keep their ink while it is carried.
    var lifted: Bool? = nil
    var action: () -> Void
    @ViewBuilder var face: () -> Face

    /// [density] UI Scale in the iOS look too, but not Compact: the pills are controls, kept easy to tap and read beside
    /// the bar's buttons, and shrinking their one row saved about 6 pt (owner 2026-11-09).
    static var faceSize: CGFloat { Theme.isDesktop ? HQFont.scaled(20) : HQFont.scaled(24) }
    /// The pill's own height (its touch reaches 44 pt).
    static var height: CGFloat { Theme.isDesktop ? HQFont.scaled(28) : HQFont.scaled(34) }
    private var height: CGFloat { Self.height }

    var body: some View {
        Button(action: action) {
            HStack(spacing: dp(6)) {
                if hasFace { face() }
                Text(caption)
                    .font(Font.hq(Theme.isDesktop ? .footnote : .subheadline).weight(.medium))
                    .foregroundStyle(picked ? Theme.pickedPillInk : Color.hqLabel)
                    .lineLimit(1)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                if let detail {
                    Text(detail)
                        .font(Font.hq(Theme.isDesktop ? .footnote : .subheadline)).monospacedDigit()
                        .foregroundStyle((picked ? Theme.pickedPillInk : Color.hqLabel).opacity(0.68))
                        .lineLimit(1)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .padding(.leading, -1)
                }
            }
            .padding(.leading, lead ?? (hasFace ? (height - Self.faceSize) / 2 : 14))
            .padding(.trailing, hasFace ? dp(12) : dp(14))
            .padding(.vertical, dp(4))                      // large text grows the pill, never touching its edge
            .frame(minHeight: height)
            .background {
                if Theme.isDesktop {
                    RoundedRectangle(cornerRadius: DesktopRows.radius, style: .continuous).fill(picked ? Color.hqTint : Color.hqFill3)
                }
            }
            // Owner 2026-11-01: the rows scroll under the rail (the bar is clear), so in the iOS look each pill is glass,
            // as the bar's buttons beside it are: a row passing under it is blurred, never read through a grey fill.
            .hqPickGlass(picked, in: Capsule(), prominent: true, still: lifted != nil)
            // The touch reaches 44 pt tall around the 34 pt pill.
            .frame(minHeight: dp(44))
            .contentShape(Rectangle())
        }
        .modifier(PillPress(carried: lifted))
        .animation(HQMotion.reduced ? nil : .snappy(duration: 0.2), value: picked)
        .accessibilityLabel(name)
        .accessibilityAddTraits(picked ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }
}

/// A pill's press: the plain style, but a pill that can be carried keeps its words' ink while it is ([pill-reorder]).
private struct PillPress: ViewModifier {
    /// nil: a pill that is never carried.
    var carried: Bool?

    func body(content: Content) -> some View {
        if let carried { content.buttonStyle(HQPressStyle.dims(carried ? 1 : 0.56)) } else { content.buttonStyle(.plain) }
    }
}

/// Crisp rotated diamond mark reserved exclusively for `Needs You` (approval / user input required).
struct StatusDiamond: View {
    var size: CGFloat = dp(6.5)
    var color: Color = Color.hqOrange

    var body: some View {
        RoundedRectangle(cornerRadius: dp(2), style: .continuous)
            .fill(color)
            .frame(width: size, height: size)
            .rotationEffect(.degrees(45))
            .accessibilityHidden(true)
    }
}

/// Unified spinning ring for all working states across Sessions (status chips, 12pt status rail, subtitles,
/// project rows, and project page counts). `neutral: true` draws in calm secondary ink (`HQPalette.label2`) so
/// Working never visually collides with New/Unread system blue.
struct StatusWorkingRing: View {
    var size: CGFloat = dp(11)
    var lineWidth: CGFloat = dp(1.6)
    var picked = false
    var neutral = false

    var body: some View {
        ProjectWorkingRing(diameter: size, picked: picked, neutral: neutral, lineWidth: lineWidth)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// [sessions-fresh] Strict encoding grammar marks: amber diamond (Needs You), neutral hollow spinning arc (Working),
/// blue dot (New), and archive glyph (Done).
struct StatusChipMark: View {
    var chip: SessionStatusChip
    var picked: Bool

    var body: some View {
        switch chip {
        case .needsYou:
            StatusDiamond(size: dp(6.5), color: picked ? Color.black : Color.hqOrange)
        case .working:
            StatusWorkingRing(size: dp(11), lineWidth: dp(1.6), picked: picked, neutral: !picked)
        case .new:
            Circle().fill(picked ? Theme.pickedPillInk : Color.hqTint).frame(width: dp(7), height: dp(7))
        case .done:
            Image(systemName: "archivebox")
                .font(.system(size: dp(10), weight: .medium))   // a11y-font-ok: compact chip glyph
                .foregroundStyle(picked ? Theme.pickedPillInk : Color.hqLabel2)
        }
    }
}

/// [project-pills] A project pill's mark: what its chats are doing. Needs You an orange dot, Ready the tint's dot,
/// Working a concentric spinning ring orbiting the project's icon (custom or default folder), quiet a folder; archived
/// an archive box.
struct ProjectPillMark: View {
    var state: SessionProjectState
    var archived: Bool
    var picked: Bool
    /// [project-look] The project's own emoji, symbol and colour: they stand where the folder did; Needs You and Ready
    /// show a small dot on its corner, while Working frames the icon inside a concentric spinning ring.
    var look = ProjectLook()

    /// Whether this pill draws the orbiting working ring around its icon.
    nonisolated static func showsOrbitRing(state: SessionProjectState, archived: Bool) -> Bool {
        !archived && state == .working
    }

    /// Concentric diameter of the orbiting ring inside `SessionPill.height` (22 pt on iOS's 34 pt capsule, 20 pt on
    /// Desktop Look's 28 pt box, scaling with UI Scale).
    static var orbitDiameter: CGFloat {
        orbitDiameter(desktop: Theme.isDesktop, scale: HQFont.scale)
    }

    nonisolated static func orbitDiameter(desktop: Bool, scale: CGFloat) -> CGFloat {
        ((desktop ? 20 : 22) * scale * 2).rounded() / 2
    }

    static var orbitLineWidth: CGFloat {
        orbitLineWidth(desktop: Theme.isDesktop)
    }

    nonisolated static func orbitLineWidth(desktop: Bool) -> CGFloat {
        desktop ? 1.5 : 1.75
    }

    /// `ProjectLookMark.size` nested inside the orbiting ring (leaves clean clearance inside the stroke for colored
    /// folders, plain folders, emojis and SF Symbols alike).
    static var orbitIconSize: CGFloat {
        orbitIconSize(desktop: Theme.isDesktop)
    }

    nonisolated static func orbitIconSize(desktop: Bool) -> CGFloat {
        desktop ? 10.5 : 12
    }

    /// Leading inset for a project pill: concentric with the pill's left endcap when the orbiting ring shows
    /// (`(height - orbitDiameter) / 2`, 6 pt on iOS / 4 pt on Desktop Look) so working adds ~0 pt of pill width.
    static func pillLead(state: SessionProjectState, archived: Bool) -> CGFloat {
        pillLead(state: state, archived: archived,
                 pillHeight: SessionPill<EmptyView>.height, orbitDiameter: orbitDiameter)
    }

    nonisolated static func pillLead(state: SessionProjectState, archived: Bool,
                                     pillHeight: CGFloat, orbitDiameter: CGFloat) -> CGFloat {
        guard showsOrbitRing(state: state, archived: archived) else { return 12 }
        return max(4, ((pillHeight - orbitDiameter) / 2 * 2).rounded() / 2)
    }

    var body: some View {
        let pickedInk = Theme.pickedPillInk
        let ink = picked ? pickedInk : Color.hqLabel
        Group {
            if archived {
                Image(systemName: "archivebox").font(Font.hqSystem(size: HQFont.scaled(13), weight: .medium)).foregroundStyle(ink.opacity(0.68))
            } else if Self.showsOrbitRing(state: state, archived: archived) {
                let diameter = Self.orbitDiameter
                ZStack {
                    ProjectWorkingRing(diameter: diameter, picked: picked, lineWidth: Self.orbitLineWidth)
                    ProjectLookMark(look: look, size: Self.orbitIconSize,
                                    ink: picked ? pickedInk : nil, defaultFilled: picked)
                }
                .frame(width: diameter, height: diameter)
            } else if !look.isEmpty {
                // On a picked pill a colour would fight the tint: the folder takes the pill's ink (an emoji keeps its own).
                ProjectLookMark(look: look, size: 15, ink: picked ? pickedInk : nil)
                    .overlay(alignment: .topTrailing) {
                        Group {
                            switch state {
                            case .needsYou: Circle().fill(picked ? pickedInk : Color.hqOrange).frame(width: dp(7), height: dp(7))
                            case .ready: Circle().fill(picked ? pickedInk : Color.hqTint).frame(width: dp(7), height: dp(7))
                            case .working, .quiet: EmptyView()
                            }
                        }
                        .offset(x: dp(3), y: -3)
                    }
            } else {
                switch state {
                case .needsYou: Circle().fill(picked ? pickedInk : Color.hqOrange).frame(width: dp(8), height: dp(8))
                case .ready: Circle().fill(picked ? pickedInk : Color.hqTint).frame(width: dp(8), height: dp(8))
                case .working, .quiet:
                    Image(systemName: picked ? "folder.fill" : "folder")
                        .font(Font.hqSystem(size: HQFont.scaled(14), weight: .medium))
                        .foregroundStyle(picked ? pickedInk : Color.hqLabel2)
                }
            }
        }
        .frame(minWidth: dp(14))
        .accessibilityHidden(true)
    }
}

/// [project-pills] Concentric spinning ring framing a working project pill's icon: Core Animation rotation at
/// 60–120 Hz on the render server, restarting cleanly on window attach and foreground return; still under Reduce
/// Motion so active work stays legible without motion.
struct ProjectWorkingRing: UIViewRepresentable {
    var diameter: CGFloat
    var picked: Bool
    var neutral = false
    var lineWidth: CGFloat = ProjectPillMark.orbitLineWidth

    func makeUIView(context: Context) -> ProjectWorkingRingView { ProjectWorkingRingView() }

    func updateUIView(_ view: ProjectWorkingRingView, context: Context) {
        let _ = Theme.touch()
        view.picked = picked
        view.neutral = neutral
        view.softPaperPicked = Theme.paperPills == .soft
        view.lineWidth = lineWidth
        view.paint()
        view.syncAnimation()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: ProjectWorkingRingView, context: Context) -> CGSize {
        CGSize(width: diameter, height: diameter)
    }
}

final class ProjectWorkingRingView: UIView {
    static let spinKey = "hq.project-pill-spin"
    static let lap: CFTimeInterval = 1.05
    /// ~108° rounded arc (30% of the circle) so the spin reads crisply at 20–22 pt.
    static let arcSweep: CGFloat = 0.30

    var picked = false { didSet { if picked != oldValue { paint() } } }
    var neutral = false { didSet { if neutral != oldValue { paint() } } }
    var softPaperPicked = false { didSet { if softPaperPicked != oldValue { paint() } } }
    var lineWidth: CGFloat = 1.75 { didSet { if lineWidth != oldValue { setNeedsLayout() } } }

    let trackLayer = CAShapeLayer()
    let arcLayer = CAShapeLayer()
    private var observers: [NSObjectProtocol] = []
    private var lastLayoutKey: (size: CGSize, lineWidth: CGFloat)?

    var isSpinning: Bool { arcLayer.animation(forKey: Self.spinKey) != nil }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true

        trackLayer.fillColor = nil
        arcLayer.fillColor = nil
        arcLayer.lineCap = .round
        layer.addSublayer(trackLayer)
        layer.addSublayer(arcLayer)

        let center = NotificationCenter.default
        for name in [HQAccessibility.didChange, UIApplication.willEnterForegroundNotification, AppVisibility.didChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncAnimation() }
            })
        }
        registerForTraitChanges(UITraitCollection.systemTraitsAffectingColorAppearance + [ThemeGenerationTrait.self]) { (self: ProjectWorkingRingView, _) in
            self.paint()
        }
        paint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        paint()
        syncAnimation()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        if let key = lastLayoutKey, key.size == bounds.size, key.lineWidth == lineWidth { return }
        lastLayoutKey = (bounds.size, lineWidth)

        let layerBounds = CGRect(origin: .zero, size: bounds.size)
        let localCenter = CGPoint(x: layerBounds.midX, y: layerBounds.midY)
        let position = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = max(0, (side - lineWidth) / 2)
        let start: CGFloat = -.pi / 2
        let end = start + 2 * .pi * Self.arcSweep

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Set bounds + position (never .frame) so an active rotation transform is never distorted during relayout.
        trackLayer.bounds = layerBounds
        trackLayer.position = position
        trackLayer.lineWidth = lineWidth
        trackLayer.path = UIBezierPath(arcCenter: localCenter, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath

        arcLayer.bounds = layerBounds
        arcLayer.position = position
        arcLayer.lineWidth = lineWidth
        arcLayer.path = UIBezierPath(arcCenter: localCenter, radius: radius, startAngle: start, endAngle: end, clockwise: true).cgPath
        CATransaction.commit()
    }

    func paint() {
        let high = traitCollection.accessibilityContrast == .high
        let base: UIColor = picked ? (softPaperPicked ? HQPalette.label : HQPalette.onTint) : (neutral ? HQPalette.label2 : HQPalette.tint)
        let resolved = base.resolvedColor(with: traitCollection)
        let trackAlpha: CGFloat = picked ? (high ? 0.40 : 0.32) : (high ? 0.32 : 0.24)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackLayer.strokeColor = resolved.withAlphaComponent(trackAlpha).cgColor
        arcLayer.strokeColor = resolved.cgColor
        CATransaction.commit()
    }

    func syncAnimation(reduced: Bool = HQMotion.reduced) {
        guard window != nil, !reduced, AppVisibility.shared.isVisible else {
            arcLayer.removeAnimation(forKey: Self.spinKey)
            return
        }
        guard arcLayer.animation(forKey: Self.spinKey) == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * CGFloat.pi
        spin.duration = Self.lap
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        spin.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 30)
        arcLayer.add(spin, forKey: Self.spinKey)
    }
}

/// The list's empty state when the filters (or a chip) leave nothing (§6.3).
/// A chip alone (`bot`, its name) says the bot has no chats yet and offers New Chat with it; Clear Filters still clears
/// the chip.
struct SessionsNoMatchView: View {
    var bot: String? = nil
    var compose: (() -> Void)? = nil
    var clear: () -> Void

    var body: some View {
        // [design-study step 2] The one empty state (`HQEmptyStateView`).
        HQEmptyStateView(symbol: bot == nil ? "line.3.horizontal.decrease.circle" : "bubble.left.and.bubble.right",
                         title: bot.map { "\($0) Has No Chats Yet" } ?? "No Matching Chats",
                         text: bot.map { "New chats you start with \($0) appear here." } ?? "No chats match these filters.") {
            if bot != nil, let compose {
                Button("New Chat", action: compose)
                    .hqGlassButtonStyle()
                    .accessibilityIdentifier("sessions.empty.compose")
            }
            Button("Clear Filters", action: clear)
                .hqGlassButtonStyle()
                .accessibilityIdentifier("sessions.empty.clear")
        }
    }
}

// MARK: - Item 20: a short fade where a horizontally scrolling chip row has more past the edge

/// Which edges currently have more content past them (so the fade only shows there).
private struct ScrollEdgeFadeState: Equatable {
    var leading = false
    var trailing = false
}

/// Pure rule for whether `hqScrollEdgeFade` applies a `.mask(...)`: skips masking when `preservesGlass` is set and
/// live Liquid Glass is active (masking a `GlassEffectContainer` flattens untinted `Glass.regular` to invisible).
nonisolated enum ScrollEdgeFadeRule {
    static func appliesMask(width: CGFloat, preservesGlass: Bool, desktop: Bool, flatPicks: Bool, flatPills: Bool) -> Bool {
        guard width > 0 else { return false }
        if preservesGlass && !desktop && !flatPicks && !flatPills { return false }
        return true
    }
}

private struct ScrollEdgeFade: ViewModifier {
    var width: CGFloat = dp(20)
    var preservesGlass = false
    @Environment(\.hqFlatPicks) private var flatPicks
    @State private var state = ScrollEdgeFadeState()

    @ViewBuilder func body(content: Content) -> some View {
        let _ = Theme.touch()
        if ScrollEdgeFadeRule.appliesMask(width: width, preservesGlass: preservesGlass,
                                          desktop: Theme.isDesktop, flatPicks: flatPicks, flatPills: Theme.flatPills) {
            content
                .onScrollGeometryChange(for: ScrollEdgeFadeState.self) { geometry in
                    ScrollEdgeFadeState(
                        leading: geometry.contentOffset.x > geometry.contentInsets.leading + 0.5,
                        trailing: geometry.contentOffset.x < geometry.contentSize.width - geometry.containerSize.width - geometry.contentInsets.trailing - 0.5)
                } action: { _, next in state = next }
                .mask(alignment: .leading) {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: state.leading ? width : 0)
                        Rectangle()
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: state.trailing ? width : 0)
                    }
                }
        } else if width > 0 && !Backdrop.app.shows {
            // Preserve live Liquid Glass (no `.mask` over `GlassEffectContainer`) while softening clipped edges over solid pages.
            content
                .onScrollGeometryChange(for: ScrollEdgeFadeState.self) { geometry in
                    ScrollEdgeFadeState(
                        leading: geometry.contentOffset.x > geometry.contentInsets.leading + 0.5,
                        trailing: geometry.contentOffset.x < geometry.contentSize.width - geometry.containerSize.width - geometry.contentInsets.trailing - 0.5)
                } action: { _, next in state = next }
                .overlay {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [Color.hqPage, Color.hqPage.opacity(0)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: state.leading ? width : 0)
                        Spacer(minLength: 0)
                        LinearGradient(colors: [Color.hqPage.opacity(0), Color.hqPage], startPoint: .leading, endPoint: .trailing)
                            .frame(width: state.trailing ? width : 0)
                    }
                    .allowsHitTesting(false)
                }
        } else {
            content
        }
    }
}

extension View {
    /// A chip row cut off flat at the screen edge read as clipping, not more to scroll to (item 20): a short fade on
    /// the trailing edge while more chips lie off screen, and on the leading edge once scrolled.
    /// Pass `preservesGlass: true` on rails carrying live Liquid Glass pills so the mask never flattens the glass.
    func hqScrollEdgeFade(width: CGFloat = 20, preservesGlass: Bool = false) -> some View {
        modifier(ScrollEdgeFade(width: width, preservesGlass: preservesGlass))
    }
}

/// [mac] Stress test 2026-10-28 round 7: a clamped chip rail comes to rest on a chip, so its leading chip sits at the
/// rail's side room and its last shown chip is whole. `step` 0: free scrolling, as before.
struct ChipPaging: ScrollTargetBehavior {
    var step: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard step > 0 else { return }
        let most = max(0, context.contentSize.width - context.containerSize.width)
        target.rect.origin.x = min(most, max(0, (target.rect.origin.x / step).rounded() * step))
    }
}

/// [projects-switch] The Bots | Projects switch: the pill rail's first item (iPhone, iPad and, since 2026-11-17, the Mac).
/// [mac-scope-menu] The Mac's "All Bots" / "All Projects" menu: a clear button over the drawn one, opening a UIKit
/// menu built when it opens (faces, subtitles and the submenu SwiftUI's picker could not draw).
struct SessionsScopeMenuButton: UIViewRepresentable {
    var model: SessionsHeaderModel
    var title: String
    /// Forces the menu to list bots even when `model.pills == .projects` (for `2A` composable bot scope & Mac queue).
    var botsOnly = false
    /// The pointer came over the button, or left it.
    var onHover: (Bool) -> Void = { _ in }

    final class Coordinator: NSObject {
        var onHover: (Bool) -> Void = { _ in }
        @objc func hovered(_ hover: UIHoverGestureRecognizer) {
            switch hover.state {
            case .began, .changed: onHover(true)
            default: onHover(false)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .custom).hqPad()
        button.showsMenuAsPrimaryAction = true
        button.accessibilityIdentifier = "pages.scope"
        #if targetEnvironment(macCatalyst)
        MacHover.drawsOwnHover(button)   // SwiftUI draws the pill's hover via onHover
        #endif
        button.addGestureRecognizer(UIHoverGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.hovered)))
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.onHover = onHover
        let model = model
        let botsOnly = botsOnly
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak button] done in
            let traits = button?.traitCollection ?? .current
            let dark = traits.userInterfaceStyle == .dark
            let scale = traits.displayScale
            done(botsOnly ? model.botMenuElements(dark: dark, scale: scale) : model.scopeMenuElements(dark: dark, scale: scale))
        }])
        button.accessibilityLabel = title
        button.accessibilityHint = (!botsOnly && model.pills == .projects) ? "Picks a project" : "Picks a bot"
        #if targetEnvironment(macCatalyst)
        button.toolTip = title
        #endif
    }
}

extension SessionsHeaderModel {
    /// "1 needs · 2 working · 1 new"; nil when nothing is going on.
    nonisolated static func countWords(_ counts: [SessionStatusChip: Int]) -> String? {
        var parts: [String] = []
        if let needs = counts[.needsYou], needs > 0 { parts.append("\(needs) needs you") }
        if let working = counts[.working], working > 0 { parts.append("\(working) working") }
        if let new = counts[.new], new > 0 { parts.append("\(new) new") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// A project's row: what its bots are doing there ("Needs you · Working"); nil when quiet.
    nonisolated static func projectWords(_ project: SessionProjectPill) -> String? {
        var parts: [String] = []
        if project.states.contains(.needsYou) { parts.append("Needs you") }
        if project.states.contains(.working) { parts.append("Working") }
        if project.states.contains(.ready) { parts.append("New") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// [mac-scope-button] The button's words: the picked project or bot, else every one. [bot-home] Home's page (opened
    /// from its row; Home has no pill and no row in the menu) says Home: it read "All Projects" over one bot's chats.
    nonisolated static func scopeTitle(projects: Bool, pickedProjects: Set<String>, labels: [(key: String, label: String)], bot: String?) -> String {
        guard projects else { return bot ?? "All Bots" }
        guard pickedProjects.count == 1, let key = pickedProjects.first else { return "All Projects" }
        if key == SessionProjects.homeKey { return SessionProjects.homeLabel }
        return labels.first { $0.key == key }?.label ?? "All Projects"
    }

    /// The menu's rows: All, then each bot with its face and counts (or each project with its folder and states, the
    /// archived ones in a submenu). The picked one is checked.
    func scopeMenuElements(dark: Bool, scale: CGFloat) -> [UIMenuElement] {
        if pills == .projects {
            let one = pickedProjects.count == 1 ? pickedProjects.first : nil
            let all = UIAction(title: "All Projects", image: UIImage(systemName: "square.stack"), state: one == nil ? .on : .off) { [weak self] _ in self?.onPickProject(nil) }
            func row(_ project: SessionProjectPill) -> UIAction {
                let action = UIAction(title: project.label, image: UIImage(systemName: "folder"),
                                      state: one == project.key ? .on : .off) { [weak self] _ in self?.onPickProject(project.key) }
                action.subtitle = Self.projectWords(project)
                return action
            }
            let live = projects.filter { !$0.archived }.map(row)
            let archived = projects.filter(\.archived).map(row)
            var out: [UIMenuElement] = [all]
            if !live.isEmpty { out.append(UIMenu(options: .displayInline, children: live)) }
            if !archived.isEmpty {
                out.append(UIMenu(title: "Archived", image: UIImage(systemName: "archivebox"), children: archived))
            }
            return out
        }
        return botMenuElements(dark: dark, scale: scale)
    }

    /// Always builds the bots scope menu (used by `2A` iPhone Projects `[All Bots ⌄]` and Mac Queue `[All Bots ⌄]`).
    func botMenuElements(dark: Bool, scale: CGFloat) -> [UIMenuElement] {
        let all = UIAction(title: "All Bots", image: UIImage(systemName: "person.2"), state: picked == nil ? .on : .off) { [weak self] _ in
            self?.onPick(nil)
        }
        var total: [SessionStatusChip: Int] = [:]
        for counts in botCounts.values { for (chip, count) in counts { total[chip, default: 0] += count } }
        all.subtitle = Self.countWords(total)
        let rows: [UIMenuElement] = bots.map { bot in
            let image = face(bot.id, 18, dark, scale)?.withRenderingMode(.alwaysOriginal)
            let action = UIAction(title: bot.name, image: image, state: picked == bot.id ? .on : .off) { [weak self] _ in
                self?.onPick(bot.id)
            }
            action.subtitle = Self.countWords(botCounts[bot.id] ?? [:])
            return action
        }
        return [all, UIMenu(options: .displayInline, children: rows)]
    }

    /// A photo as a circle, as a face is drawn beside a name.
    private static let circledCache = NSMapTable<UIImage, NSMutableDictionary>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    static func circled(_ image: UIImage, side: CGFloat, scale: CGFloat) -> UIImage {
        let sizeKey = "\(Int((side * 10).rounded()))x\(Int((scale * 10).rounded()))" as NSString
        if let perImage = circledCache.object(forKey: image), let hit = perImage[sizeKey] as? UIImage {
            return hit
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let rendered = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: side, height: side)).addClip()
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        let perImage = circledCache.object(forKey: image) ?? {
            let dict = NSMutableDictionary()
            circledCache.setObject(dict, forKey: image)
            return dict
        }()
        perImage[sizeKey] = rendered
        return rendered
    }
}

/// [mac-top] The Mac row's controls share one height, corner and type size (the switch, the menu, the counts).
@MainActor enum SessionsMacControl {
    /// Uses `MacForm.controlHeight` so the Sessions controls stay one height across Native and Desktop looks (no 13% drift).
    static var height: CGFloat { MacForm.controlHeight }
    static let radius: CGFloat = MacRadius.chip
    static var font: Font { Font.hq(.subheadline).weight(.medium) }
}

struct SessionsPillsSwitch: View {
    var model: SessionsHeaderModel
    /// [mac-top] The Mac's switch names its sides; icons default off for a clean native segmented control.
    var macIcons = false
    /// On iPhone's two-row header, words-only keeps the switch compact beside the labeled status pills.
    var phoneIcons = true
    /// Keeps the active segment a crisp neutral raised thumb when Row 2's `All` pill already owns the accent fill.
    var neutralThumb = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.hqFlatPicks) private var flatPicks
    /// The side drawn is the tint while nothing is picked (unless `neutralThumb`), a soft raised pill otherwise.
    private var allPicked: Bool {
        guard !neutralThumb else { return false }
        return model.pills == .projects ? model.pickedProjects.isEmpty && model.status == nil && !model.botPicked
            : model.picked == nil && model.status == nil
    }

    /// Pure rule for whether the phone segmented switch draws a recessed Liquid Glass track and crisper raised thumb.
    nonisolated static func usesRecessedGlassTrack(desktop: Bool, flatPicks: Bool, flatPills: Bool) -> Bool {
        !desktop && !flatPicks && !flatPills
    }

    var body: some View {
        if DeviceWord.isMac { macBody } else { phoneBody }
    }

    /// [mac-top] Owner 2026-11-19: the Mac's switch is a segmented control of the menu's height and corner beside it (it
    /// was the iPhone's 44 pt glass capsule, a second style of control in one row). The view shown is a raised grey
    /// segment, never the tint. [switch-sides] Each segment goes to its own view, the one shown to its home, as on the
    /// iPhone.
    private var macBody: some View {
        let inner = SessionsMacControl.radius - dp(2)
        return HStack(spacing: 0) {
            ForEach([SessionPills.bots, .projects], id: \.self) { view in
                let here = model.pills == view
                Button { model.onSwitch(view) } label: {
                    HStack(spacing: dp(4)) {
                        if macIcons {
                            Image(systemName: Self.symbol(view)).font(Font.hqSystem(size: HQFont.scaled(11), weight: .medium))
                        }
                        Text(Self.word(view)).lineLimit(1).fixedSize()
                    }
                    .font(SessionsMacControl.font)
                    .foregroundStyle(here ? Color.hqLabel : Color.hqLabel2)
                    .padding(.horizontal, macIcons ? dp(8) : dp(8))
                    .frame(maxHeight: .infinity)
                    .background {
                        if here { RoundedRectangle(cornerRadius: inner, style: .continuous).fill(Color.hqLabel.opacity(0.12)) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(here ? Self.word(view) + ": back to the top" : "Show " + Self.word(view))
                .modifier(SwitchSideAccessibility(view: view, here: here))
            }
        }
        .padding(dp(2))
        .frame(height: SessionsMacControl.height)
        .background(Color.hqFill3, in: RoundedRectangle(cornerRadius: SessionsMacControl.radius, style: .continuous))
    }

    private var phoneBody: some View {
        Group {
            let _ = Theme.touch()
            let glass = Self.usesRecessedGlassTrack(desktop: Theme.isDesktop, flatPicks: flatPicks, flatPills: Theme.flatPills)
            let dark = colorScheme == .dark
            let trackTint: Color? = glass ? (dark ? Color.black.opacity(0.24) : Color.hqLabel.opacity(0.06)) : nil
            let thumbFill: Color = allPicked ? Color.hqTint : glass ? (dark ? Color.hqLabel.opacity(0.18) : Color(uiColor: ChatPalette.elevated)) : Color.hqLabel.opacity(0.12)
            let thumbEdge: Color = Color(uiColor: ChatPalette.strokeSecondary)
            let side: CGFloat = Theme.isDesktop ? HQFont.scaled(22) : phoneIcons ? HQFont.scaled(30) : HQFont.scaled(26)
            let half = side + dp(8)
            // Each side's touch reaches this far past the capsule (into the rail's margin, and the gap before the
            // next pill), so it is 44 pt wide as every pill's is.
            let reach = max(0, 44 - half - 2)
            let touch: CGFloat = phoneIcons ? dp(44) : dp(40)
            let views: [SessionPills] = [.bots, .projects]
            // The drawing: glyphs in the glass (the glass takes its content, as every pill's does).
            HStack(spacing: 0) {
                ForEach(views, id: \.self) { view in
                    let here = model.pills == view
                    switchSide(view, here: here, half: half, side: side)
                        // [switch-neutral] Owner 2026-11-18: "idk why the background to Projects is black?" With a
                        // pill lit, the view's side is a raised pill thumb (a segmented control's), not solid black.
                        .foregroundStyle(!here ? Color.hqLabel2 : allPicked ? Color.hqOnTint : Color.hqLabel)
                        // [switch-thumb] Owner 2026-11-19 (Desktop Look on the iPhone: "the pill showing which is
                        // selected doesn't look right"): the Desktop Look's track is a 4 pt-corner box, so the side shown
                        // is a box of its corner inset by the track's 2 pt, not a capsule rounding past the track's own corners.
                        .background {
                            if here {
                                thumbBackground(fill: thumbFill, edge: thumbEdge, showEdge: !allPicked && glass)
                            }
                        }
                }
            }
            .padding(dp(2))
            .background {
                if Theme.isDesktop { RoundedRectangle(cornerRadius: DesktopRows.radius, style: .continuous).fill(Color.hqFill3) }
            }
            .hqPickGlass(false, in: Capsule(), prominent: true, glassTint: trackTint)
            .accessibilityHidden(true)
            .frame(height: touch)
            // [switch-sides] The touch: a clear button over each side (its own drawing, unseen, sizes it), the outer one
            // reaching past its end of the capsule. Each goes to its own view; the side shown goes to that view's home.
            .overlay {
                HStack(spacing: 0) {
                    ForEach(views, id: \.self) { view in
                        Button {
                            model.onSwitch(view)
                        } label: {
                            switchSide(view, here: model.pills == view, half: half, side: side).hidden()
                                .padding(view == .bots ? .leading : .trailing, 2 + reach)
                                .frame(height: touch)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .modifier(SwitchSideAccessibility(view: view, here: model.pills == view))
                    }
                }
                .fixedSize()
            }
        }
    }

    /// [chats-switch] A tester, 2026-11-20: the switch's left side is "Chats", told apart from the bots themselves (the
    /// Bots tab, a bot's own sessions), with the Sessions tab's chat bubbles for its glyph; it was "Bots" and the
    /// robot. The view's value is still `SessionPills.bots` and its button `sessions.pills.bots`; the rail of bot
    /// pills (and its All Bots) is still the bots'.
    static func word(_ view: SessionPills) -> String { view == .bots ? "Chats" : "Projects" }
    static func symbol(_ view: SessionPills) -> String { view == .bots ? "bubble.left.and.bubble.right" : "folder" }

    /// [switch-thumb] The side shown: concentric with the track (the Desktop Look's box, else the glass capsule).
    @ViewBuilder private func thumbBackground(fill: Color, edge: Color, showEdge: Bool) -> some View {
        if Theme.isDesktop {
            RoundedRectangle(cornerRadius: max(2, DesktopRows.radius - 2), style: .continuous).fill(fill)
        } else {
            Capsule().fill(fill)
                .overlay {
                    if showEdge {
                        Capsule().strokeBorder(edge, lineWidth: HQShape.line(0.5))
                    }
                }
        }
    }

    /// One side of the switch: its name, and optionally its glyph.
    private func switchSide(_ view: SessionPills, here: Bool, half: CGFloat, side: CGFloat) -> some View {
        HStack(spacing: dp(6)) {
            if phoneIcons {
                Image(systemName: Self.symbol(view)).font(Font.hqSystem(size: HQFont.scaled(13), weight: .medium))
            }
            Text(Self.word(view))
                .font(Font.hq(Theme.isDesktop || !phoneIcons ? .footnote : .subheadline).weight(here ? .semibold : .medium))
                .lineLimit(1)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .fixedSize()
        }
        .padding(.horizontal, phoneIcons ? dp(12) : dp(12))
        .frame(minWidth: half, minHeight: side, maxHeight: side)
    }

}

/// [projects-tidy] The scope menu's name, never narrower than `least` (or than itself, when shorter): "All Projects"
/// whole, a long project's name down to its first dozen letters. Past that it is cut as any text is.
private struct ScopeNameKeep: Layout {
    var least: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let ideal = view.sizeThatFits(ProposedViewSize(width: nil, height: proposal.height))
        let floor = min(ideal.width, least)
        guard let width = proposal.width else { return ideal }
        return CGSize(width: min(ideal.width, max(width, floor)), height: ideal.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

/// [switch-sides] One side of the Chats | Projects switch to VoiceOver: its view's name, selected while shown (a tap
/// there goes to that view's home). Its id is the view's (`sessions.pills.bots` is the Chats side).
private struct SwitchSideAccessibility: ViewModifier {
    let view: SessionPills
    let here: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(SessionsPillsSwitch.word(view))
            .accessibilityAddTraits(here ? .isSelected : [])
            .accessibilityHint(here ? "Back to the top of " + SessionsPillsSwitch.word(view) : "")
            .accessibilityIdentifier("sessions.pills.\(view.rawValue)")
    }
}
