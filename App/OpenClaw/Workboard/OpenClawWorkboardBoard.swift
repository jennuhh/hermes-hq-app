// The Workboard's board: cards (and, on a sessions board, chats) in one column per status in a wide pane and in
// stacked groups on a phone, the card and session tiles, the Filters panel and the bar for selected cards.

import SwiftUI

// MARK: - Words

@MainActor enum WorkboardWords {
    /// "just now", "5m ago", "3h ago", "2d ago" from a gateway stamp in milliseconds.
    static func age(_ ms: Double?, now: Date = Date()) -> String? {
        guard let ms, ms > 0 else { return nil }
        guard let short = span(ms, now: now) else { return "just now" }
        return "\(short) ago"
    }

    /// "5m", "3h", "2d"; nil under a minute (or a gateway clock ahead of this one).
    static func span(_ ms: Double, now: Date = Date()) -> String? {
        let seconds = now.timeIntervalSince1970 - ms / 1000
        if seconds < 60 { return nil }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h" }
        return "\(Int(seconds / 86400))d"
    }

    static func stamp(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened)
    }

    static func proofWord(_ status: String) -> String {
        switch status.lowercased() {
        case "passed": "Passed"
        case "skipped": "Skipped"
        case "failed": "Failed"
        default: "Unknown"
        }
    }

    static func proofTone(_ status: String) -> OCTone {
        switch status.lowercased() {
        case "passed": .ok
        case "failed": .bad
        default: .neutral
        }
    }

    static func templateName(_ id: String) -> String {
        WorkboardTemplate.all.first { $0.id == id }?.name ?? id.replacingOccurrences(of: "_", with: " ").capitalized
    }
}

/// The web's card templates: a start for the title and the notes.
struct WorkboardTemplate: Identifiable, Hashable {
    var id: String
    var name: String
    var title: String
    var notes: String

    static let all: [WorkboardTemplate] = [
        WorkboardTemplate(id: "bugfix", name: "Bugfix", title: "Fix: ", notes: "Symptom:\nCause:\nAcceptance:\nProof:"),
        WorkboardTemplate(id: "docs", name: "Docs", title: "Docs: ", notes: "Page:\nChange:\nSource proof:"),
        WorkboardTemplate(id: "release", name: "Release", title: "Release: ", notes: "Scope:\nVerification:\nCloseout:"),
        WorkboardTemplate(id: "pr_review", name: "PR review", title: "Review PR ", notes: "Surface:\nRisks:\nProof:"),
        WorkboardTemplate(id: "plugin", name: "Plugin", title: "Plugin: ", notes: "Boundary:\nConfig/docs:\nTests:"),
    ]
}

// MARK: - Small pieces

/// An agent's face (the bot's own when HQ knows it, its initial otherwise).
struct WorkboardAgentFace: View {
    var agentId: String
    var bots: [Bot]
    var size: CGFloat = 18

    var body: some View {
        if let bot = bots.first(where: { $0.id == agentId }) {
            HeadImage(raw: bot.head, profile: bot.id, size: dp(size))
                .accessibilityHidden(true)
        } else {
            Text(String(agentId.prefix(1)).uppercased())
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: dp(size), height: dp(size))
                .background(OCColor.inset, in: Circle())
                .accessibilityHidden(true)
        }
    }
}

/// A small count or state on a card: a glyph (or a dot) and a few words.
struct WorkboardBadge: View {
    var text: String
    var systemImage: String?
    var tone: OCTone = .neutral
    var dot = false

    var body: some View {
        HStack(spacing: dp(4)) {
            if dot { OCDot(tone) }
            if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
            Text(text).lineLimit(1)
        }
        .font(Font.hq(.caption2))
        .foregroundStyle(tone == .neutral || dot ? Color.hqLabel2 : tone.color)
    }
}

/// A card's tag: a small filled pill (11 pt words), quieter than a state chip so the card's title leads.
struct WorkboardTag: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Font.hq(.caption2))
            .foregroundStyle(Color.hqLabel2)
            .lineLimit(1)
            .padding(.horizontal, dp(6))
            .padding(.vertical, dp(2))
            .background(OCColor.inset, in: Capsule())
    }
}

/// A card's priority as a word, no pill: small caps in the look ("HIGH" in amber), sentence case with it off.
struct WorkboardPriority: View {
    var priority: String
    var urgent: Bool

    var body: some View {
        let look = OCLook.on
        let word = OpenClawWorkboardModel.sentenceCase(priority)
        Text(look ? word.uppercased() : word)
            .font(Font.hq(.caption2, weight: urgent ? .semibold : .regular))
            .tracking(look ? 0.8 : 0)
            .foregroundStyle(urgent ? Color.hqOrange : Color.hqLabel2)
            .lineLimit(1)
            .accessibilityLabel("\(word) priority")
    }
}

/// The agent picker ("All agents"): in the tab row in a wide pane, the first row of Filters on a phone.
struct WorkboardAgentMenu: View {
    @Bindable var model: OpenClawWorkboardModel
    var bare: Bool

    var body: some View {
        Menu {
            Picker("Agent", selection: $model.selectedAgentFilter) {
                Text("All agents").tag("all")
                ForEach(model.availableAssignees, id: \.self) { agent in
                    Text(model.agentName(agent)).tag(agent)
                }
            }
        } label: {
            OCMenuLabel(text: model.selectedAgentFilter == "all" ? "All agents" : model.agentName(model.selectedAgentFilter),
                        systemImage: "person.2", bare: bare)
        }
        .accessibilityIdentifier("openclaw.workboard.agent")
    }
}

// MARK: - Columns

/// One column of the board: its name and count, a plus, then its tiles; an empty one marks where work can be dropped.
struct WorkboardColumn<Content: View>: View {
    var title: String
    var count: Int
    var emptyText: String
    var onAdd: (() -> Void)?
    var onDrop: ((String) -> Void)?
    @ViewBuilder var content: Content
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(spacing: dp(6)) {
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Text(count.formatted())
                    .font(Font.hq(.caption))
                    .monospacedDigit()
                    .foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
                if let onAdd {
                    Button(action: onAdd) {
                        Image(systemName: "plus")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(OCLook.on ? Color.hqLabel2 : OCColor.accentText)
                            .frame(minWidth: dp(24), minHeight: dp(24))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New card in \(title)")
                }
            }
            .accessibilityElement(children: .contain)
            content
            if count == 0 {
                WorkboardDropMark(text: emptyText)
            }
        }
        .padding(dp(10))
        .frame(maxWidth: .infinity, minHeight: dp(240), maxHeight: .infinity, alignment: .topLeading)
        .ocCardBack(fill: targeted ? OCColor.pressed : nil)
        .dropDestination(for: String.self) { items, _ in
            guard let onDrop, let token = items.first else { return false }
            onDrop(token)
            return true
        } isTargeted: { targeted = $0 }
    }
}

/// "Drop work here": the dashed mark in an empty column.
struct WorkboardDropMark: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel3)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(12))
            .overlay {
                RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
                    .strokeBorder(OCColor.strongEdge, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
    }
}

/// An empty column folded to a thin strip: its count, then its name down the side.
struct WorkboardCollapsedColumn: View {
    var title: String
    var count: Int
    var onDrop: ((String) -> Void)?
    @State private var targeted = false

    var body: some View {
        VStack(spacing: dp(10)) {
            Text(count.formatted())
                .font(Font.hq(.caption2))
                .monospacedDigit()
                .foregroundStyle(Color.hqLabel3)
            Text(title)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .fixedSize()
                .rotationEffect(.degrees(90))
                .frame(width: dp(34), height: dp(96))
        }
        .padding(.vertical, dp(12))
        .frame(width: dp(34))
        .frame(minHeight: dp(240), maxHeight: .infinity, alignment: .top)
        .ocCardBack(fill: targeted ? OCColor.pressed : nil)
        .dropDestination(for: String.self) { items, _ in
            guard let onDrop, let token = items.first else { return false }
            onDrop(token)
            return true
        } isTargeted: { targeted = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count)")
    }
}

/// A group's head in the stacked list: the name and count, and a plus.
struct WorkboardGroupHead: View {
    var title: String
    var count: Int
    var onAdd: (() -> Void)?

    var body: some View {
        HStack(spacing: dp(8)) {
            OCLabel(title, count: count)
            Spacer(minLength: 0)
            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(OCLook.on ? Color.hqLabel2 : OCColor.accentText)
                        .frame(minWidth: dp(32), minHeight: dp(24))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New card in \(title)")
            }
        }
        .padding(.top, dp(4))
    }
}

/// How wide each open column is: the pane shared out evenly, never narrower than a card reads well.
@MainActor private func workboardColumnWidth(pane: CGFloat, open: Int, folded: Int) -> CGFloat {
    let gaps = dp(8) * CGFloat(max(0, open + folded - 1))
    let room = pane - CGFloat(folded) * dp(34) - gaps
    guard open > 0, room > 0 else { return dp(220) }
    return max(dp(200), (room / CGFloat(open)).rounded(.down))
}

// MARK: - Cards board

struct WorkboardCardsBoard: View {
    @Bindable var model: OpenClawWorkboardModel
    var wide: Bool
    var boardWidth: CGFloat

    var body: some View {
        let cards = model.filteredCards
        if model.loading && model.cards.isEmpty {
            HQDelayedProgressView(label: "Loading workboard…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(32))
        } else if model.boardReadError != nil && model.cards.isEmpty {
            EmptyView()
        } else if cards.isEmpty && (!model.activeFilters.isEmpty || model.selectedStatus != "all") {
            OCEmpty("No cards match this view", systemImage: "magnifyingglass") {
                Button("Show all cards") {
                    model.clearFilters()
                    model.selectedStatus = "all"
                }.ocButton()
            }
        } else if cards.isEmpty {
            OCEmpty("No cards yet", message: "Queue work for an agent session.", systemImage: "rectangle.stack") {
                if model.canWrite {
                    Button("New card") { model.beginNewCard() }.ocButton(.primary)
                }
            }
        } else if wide && model.layout == .columns {
            columns(Dictionary(grouping: cards) { $0.status.lowercased() })
        } else if wide {
            flatList(cards)
        } else {
            groups(Dictionary(grouping: cards) { $0.status.lowercased() })
        }
    }

    private func columns(_ byStatus: [String: [OpenClawWorkboardModel.Card]]) -> some View {
        let statuses = model.boardStatuses.filter { model.emptyColumns != .hide || !(byStatus[$0.lowercased()] ?? []).isEmpty }
        let folded = model.emptyColumns == .collapse ? statuses.filter { (byStatus[$0.lowercased()] ?? []).isEmpty } : []
        let width = workboardColumnWidth(pane: boardWidth, open: statuses.count - folded.count, folded: folded.count)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: dp(8)) {
                ForEach(statuses, id: \.self) { status in
                    let cards = byStatus[status.lowercased()] ?? []
                    let name = OpenClawWorkboardModel.statusLabel(status)
                    if folded.contains(status) {
                        WorkboardCollapsedColumn(title: name, count: 0) { model.handleDrop($0, onStatus: status) }
                    } else {
                        WorkboardColumn(title: name, count: cards.count, emptyText: "Drop work here",
                                        onAdd: model.canWrite ? { model.beginNewCard(status: status) } : nil,
                                        onDrop: { model.handleDrop($0, onStatus: status) }) {
                            ForEach(cards) { card in
                                WorkboardCardView(model: model, card: card, form: .column)
                            }
                        }
                        .frame(width: width)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The web's List layout in a wide pane: every card in one flat list.
    private func flatList(_ cards: [OpenClawWorkboardModel.Card]) -> some View {
        LazyVStack(alignment: .leading, spacing: dp(8)) {
            ForEach(cards) { card in
                WorkboardCardView(model: model, card: card, form: .line, showsStatus: true)
            }
        }
    }

    /// A phone: one group per status, in status order; a status with no cards is left out.
    private func groups(_ byStatus: [String: [OpenClawWorkboardModel.Card]]) -> some View {
        LazyVStack(alignment: .leading, spacing: dp(8)) {
            ForEach(model.boardStatuses, id: \.self) { status in
                let cards = byStatus[status.lowercased()] ?? []
                if !cards.isEmpty {
                    WorkboardGroupHead(title: OpenClawWorkboardModel.statusLabel(status), count: cards.count,
                                       onAdd: model.canWrite ? { model.beginNewCard(status: status) } : nil)
                    ForEach(cards) { card in
                        WorkboardCardView(model: model, card: card, form: .line)
                    }
                }
            }
        }
    }
}

/// "3 selected": move the picked cards, archive or restore them.
struct WorkboardBulkBar: View {
    @Bindable var model: OpenClawWorkboardModel

    var body: some View {
        let count = model.selectedBulkCardIds.count
        OCCard {
            Text(count == 0 ? "Tap cards to select them." : (count == 1 ? "1 selected" : "\(count) selected"))
                .font(Font.hq(.subheadline, weight: .medium))
                .foregroundStyle(Color.hqLabel)
            OCFlowLayout(spacing: dp(8)) {
                Menu {
                    ForEach(model.statuses, id: \.self) { status in
                        Button(OpenClawWorkboardModel.statusLabel(status)) {
                            Task { await model.bulkMove(toStatus: status) }
                        }
                    }
                } label: {
                    OCMenuLabel(text: "Move to")
                }
                .disabled(model.busy || count == 0)
                Button("Archive") { Task { await model.bulkArchive(true) } }
                    .ocButton()
                    .disabled(model.busy || count == 0)
                Button("Restore") { Task { await model.bulkArchive(false) } }
                    .ocButton()
                    .disabled(model.busy || count == 0)
                Button("Done") {
                    model.bulkMode = false
                    model.selectedBulkCardIds.removeAll()
                }
                .ocButton(.ghost)
            }
        }
    }
}

// MARK: - Card

/// One card. `.column` is the tile in a board column (title, notes, tags, marks, then agent and age); `.line` is the
/// two-line form of the stacked list (title, then one line with agent, tags, marks and age).
struct WorkboardCardView: View {
    enum Form { case column, line }

    @Bindable var model: OpenClawWorkboardModel
    var card: OpenClawWorkboardModel.Card
    var form: Form
    var showsStatus = false

    private var selected: Bool { model.selectedCard?.id == card.id }
    private var picked: Bool { model.selectedBulkCardIds.contains(card.id) }
    private var roomy: Bool { model.density == .comfortable }

    var body: some View {
        Button {
            if model.bulkMode {
                model.toggleBulk(card)
            } else {
                model.conflictServerCard = nil
                model.selectedCard = card
            }
        } label: {
            HStack(alignment: .top, spacing: dp(10)) {
                if model.bulkMode {
                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                        .font(Font.hq(.body))
                        .foregroundStyle(picked ? OCColor.accentText : Color.hqLabel3)
                        .accessibilityHidden(true)
                }
                inside
            }
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(roomy ? 10 : 8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .ocCardBack(.control, fill: form == .column ? OCColor.inset : nil)
            .overlay {
                if selected && !model.bulkMode {
                    RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
                        .strokeBorder(OCColor.accent, lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .ocPress()
        .draggable("card:\(card.id)")
        .contextMenu { menu }
        .accessibilityIdentifier("openclaw.workboard.card.\(card.id)")
        .accessibilityAddTraits(model.bulkMode && picked ? .isSelected : [])
    }

    @ViewBuilder private var inside: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(card.title)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(form == .column ? 3 : 2)
                .multilineTextAlignment(.leading)
            if roomy, !card.notes.isEmpty {
                Text(card.notes)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(form == .column ? 2 : 1)
                    .multilineTextAlignment(.leading)
            }
            switch form {
            case .column:
                if !card.labels.isEmpty || isUrgent {
                    OCFlowLayout(spacing: dp(6)) { tags }
                }
                OCFlowLayout(spacing: dp(8)) { marks }
                HStack(spacing: dp(6)) {
                    agent
                    Spacer(minLength: dp(4))
                    ageText
                }
            case .line:
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    OCFlowLayout(spacing: dp(6)) {
                        agent
                        if showsStatus { OCChip(OpenClawWorkboardModel.statusLabel(card.status)) }
                        tags
                        marks
                    }
                    Spacer(minLength: dp(4))
                    ageText
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isUrgent: Bool { card.priority == "high" || card.priority == "urgent" }

    @ViewBuilder private var agent: some View {
        if let assignee = card.assignee, !assignee.isEmpty {
            HStack(spacing: dp(6)) {
                WorkboardAgentFace(agentId: assignee, bots: model.bots)
                Text(model.agentName(assignee))
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
        } else {
            WorkboardBadge(text: "Unassigned", systemImage: "person")
        }
    }

    @ViewBuilder private var tags: some View {
        ForEach(card.labels, id: \.self) { label in
            WorkboardTag(text: label)
        }
        if card.priority != "normal" && !card.priority.isEmpty {
            WorkboardPriority(priority: card.priority, urgent: isUrgent)
        }
    }

    @ViewBuilder private var marks: some View {
        let state = model.sessionState(card)
        if state.marks {
            let stale = state.title == "Stale" ? card.updatedAt.flatMap { WorkboardWords.span($0) } : nil
            WorkboardBadge(text: stale.map { "Stale · \($0)" } ?? state.title, tone: state.tone, dot: true)
        }
        if card.attemptCount > 0 {
            WorkboardBadge(text: "\(card.attemptCount)", systemImage: "arrow.triangle.2.circlepath")
                .accessibilityLabel("\(card.attemptCount) attempts")
        }
        if card.commentCount > 0 {
            WorkboardBadge(text: "\(card.commentCount)", systemImage: "bubble.left")
                .accessibilityLabel("\(card.commentCount) notes")
        }
        if !card.proofs.isEmpty {
            WorkboardBadge(text: "\(card.proofs.count)", systemImage: "checkmark", tone: .ok)
                .accessibilityLabel("\(card.proofs.count) proof")
        }
        if !card.links.isEmpty {
            WorkboardBadge(text: "\(card.links.count)", systemImage: "link")
                .accessibilityLabel("\(card.links.count) links")
        }
        if card.failureCount > 0 {
            WorkboardBadge(text: "\(card.failureCount) failed", systemImage: "exclamationmark.triangle", tone: .bad)
        }
        if model.isDoneWithoutEvidence(card) {
            WorkboardBadge(text: "no proof", systemImage: "clock", tone: .warn)
        }
        if card.archived {
            WorkboardBadge(text: "Archived", systemImage: "archivebox")
        }
    }

    @ViewBuilder private var ageText: some View {
        if let age = WorkboardWords.age(card.updatedAt ?? card.createdAt) {
            Text(age)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .fixedSize()
        }
    }

    @ViewBuilder private var menu: some View {
        Button {
            model.conflictServerCard = nil
            model.selectedCard = card
        } label: {
            Label("View details", systemImage: "rectangle.and.text.magnifyingglass")
        }
        if let key = card.sessionKey, !key.isEmpty {
            Button {
                model.openSession(key, agentId: card.assignee)
            } label: {
                Label("Open session", systemImage: "bubble.left")
            }
        }
        if model.canWrite {
            Menu {
                ForEach(model.statuses.filter { $0.lowercased() != card.status.lowercased() }, id: \.self) { status in
                    Button(OpenClawWorkboardModel.statusLabel(status)) {
                        Task { await model.moveCard(card, toStatus: status) }
                    }
                }
            } label: {
                Label("Move to", systemImage: "arrow.right")
            }
            Button {
                Task { await model.archiveCard(card, archived: !card.archived) }
            } label: {
                Label(card.archived ? "Restore from archive" : "Archive card", systemImage: "archivebox")
            }
        }
    }
}

// MARK: - Sessions board

struct WorkboardSessionsBoard: View {
    @Bindable var model: OpenClawWorkboardModel
    var wide: Bool
    var boardWidth: CGFloat

    var body: some View {
        if let warning = model.sessionsWarning {
            OCNotice(warning, tone: .warn)
        }
        if let error = model.sessionsReadError {
            OCNotice(error, tone: .bad) {
                Button("Try again") {
                    Task { await model.loadSessionsBoard(boardId: model.selectedBoardId) }
                }.ocButton()
            }
        }
        if model.sessionsLoading && model.sessionsColumns.isEmpty {
            HQDelayedProgressView(label: "Loading sessions…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(32))
        } else if model.sessionsReadError != nil && model.sessionsColumns.isEmpty {
            EmptyView()
        } else if model.sessionsColumns.isEmpty {
            OCEmpty("No columns on this board", message: "Add columns to sort this board's sessions.", systemImage: "rectangle.split.3x1") {
                if model.canWrite {
                    Button("Edit columns") { model.showSessionsColumnsSheet = true }.ocButton()
                }
            }
        } else if !model.activeFilters.isEmpty && model.sessionsColumns.allSatisfy({ model.visibleSessions(in: $0).isEmpty }) {
            OCEmpty("No matching sessions", systemImage: "magnifyingglass") {
                Button("Clear filters") { model.clearFilters() }.ocButton()
            }
        } else if wide && model.layout == .columns {
            if model.emptyColumns == .hide && model.sessionsColumns.allSatisfy({ $0.sessions.isEmpty }) {
                OCEmpty("All columns are empty", systemImage: "rectangle.split.3x1") {
                    Button("Show empty columns") { model.emptyColumns = .show }.ocButton()
                }
            } else {
                columns
            }
        } else {
            groups
        }
    }

    private var columns: some View {
        let all = model.sessionsColumns.filter { model.emptyColumns != .hide || !model.visibleSessions(in: $0).isEmpty }
        let folded = model.emptyColumns == .collapse ? Set(all.filter { model.visibleSessions(in: $0).isEmpty }.map(\.id)) : []
        let width = workboardColumnWidth(pane: boardWidth, open: all.count - folded.count, folded: folded.count)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: dp(8)) {
                ForEach(all) { column in
                    if folded.contains(column.id) {
                        WorkboardCollapsedColumn(title: column.label, count: 0) { model.handleDrop($0, onColumn: column.id) }
                    } else {
                        let tiles = model.visibleSessions(in: column)
                        WorkboardColumn(title: column.label, count: tiles.count,
                                        emptyText: column.description.isEmpty ? "Drop work here" : column.description,
                                        onAdd: nil, onDrop: { model.handleDrop($0, onColumn: column.id) }) {
                            ForEach(tiles) { tile in
                                WorkboardSessionTileView(model: model, tile: tile, column: column, inColumn: true)
                            }
                        }
                        .frame(width: width)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var groups: some View {
        LazyVStack(alignment: .leading, spacing: dp(8)) {
            ForEach(model.sessionsColumns) { column in
                let tiles = model.visibleSessions(in: column)
                WorkboardGroupHead(title: column.label, count: tiles.count)
                if tiles.isEmpty {
                    OCHint(column.description.isEmpty ? "No sessions in this column" : column.description)
                        .padding(.bottom, dp(4))
                } else {
                    ForEach(tiles) { tile in
                        WorkboardSessionTileView(model: model, tile: tile, column: column, inColumn: false)
                    }
                }
            }
        }
    }
}

/// A chat on a sessions board: its name, its last line, then the agent, whether it is running, a pin and its age.
struct WorkboardSessionTileView: View {
    @Bindable var model: OpenClawWorkboardModel
    var tile: OpenClawWorkboardModel.SessionTile
    var column: OpenClawWorkboardModel.SessionsColumn
    var inColumn: Bool

    private var running: Bool { tile.runState == "active" || tile.runState == "running" }

    private var runWord: String? {
        switch tile.runState.lowercased() {
        case "active", "running": "Running"
        case "failed": "Failed"
        case "idle", "": nil
        default: tile.runState.capitalized
        }
    }

    var body: some View {
        Button {
            model.openSession(tile.key, agentId: tile.agentId)
        } label: {
            VStack(alignment: .leading, spacing: dp(6)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                    Text(tile.title)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if tile.source == "operator" {
                        Image(systemName: "pin")
                            .font(Font.hq(.caption2))
                            .foregroundStyle(Color.hqLabel2)
                            .accessibilityLabel("Pinned")
                    }
                }
                if let headline = tile.headline, model.density == .comfortable {
                    Text(headline)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    OCFlowLayout(spacing: dp(6)) {
                        HStack(spacing: dp(6)) {
                            WorkboardAgentFace(agentId: tile.agentId, bots: model.bots)
                            Text(model.agentName(tile.agentId))
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                        if let runWord {
                            WorkboardBadge(text: runWord, tone: running ? .ok : (runWord == "Failed" ? .bad : .neutral), dot: true)
                        }
                        if let pr = tile.prSummary {
                            OCChip(pr, tone: .accent, systemImage: "arrow.triangle.pull")
                        }
                    }
                    Spacer(minLength: dp(4))
                    if let age = WorkboardWords.age(tile.lastActivityAt) {
                        Text(age)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                if !tile.reason.isEmpty, model.density == .comfortable {
                    Text(tile.reason)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel3)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .ocCardBack(.control, fill: inColumn ? OCColor.inset : nil)
            .contentShape(Rectangle())
        }
        .ocPress()
        .draggable("session:\(tile.key)")
        .contextMenu {
            Button {
                model.openSession(tile.key, agentId: tile.agentId)
            } label: {
                Label("Open session", systemImage: "bubble.left")
            }
            if model.canWrite {
                ForEach(model.sessionsColumns.filter { $0.id != column.id }) { target in
                    Button("Move to \(target.label)") {
                        Task { await model.moveSession(tile.key, toColumn: target.id) }
                    }
                }
            }
        }
    }
}

// MARK: - Filters

/// Filters: a popover in a wide pane, a sheet on a phone (where the agent picker is its first row). The card-only
/// groups hide on a sessions board, and Show sessions hides on a cards board.
struct WorkboardFiltersView: View {
    @Bindable var model: OpenClawWorkboardModel
    var wide: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if wide {
            groups
                .padding(dp(16))
                .frame(width: dp(320))
                .fixedSize(horizontal: false, vertical: true)
                .background(OCColor.page)
        } else {
            ScrollView {
                groups
                    .padding(.horizontal, OCLook.gutter(false))
                    .padding(.vertical, dp(16))
            }
            .background(OCColor.page.ignoresSafeArea())
        }
    }

    private var sessions: Bool { model.isSessionsBoardSelected }

    private var groups: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            HStack(spacing: dp(12)) {
                Text("Filters")
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button("Clear filters") { model.clearFilters() }
                    .buttonStyle(.plain)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(OCColor.accentText)
                    .disabled(model.activeFilters.isEmpty)
                if !wide {
                    Button("Done") { dismiss() }
                        .buttonStyle(.plain)
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(OCColor.accentText)
                }
            }
            if !wide, !sessions, !model.availableAssignees.isEmpty {
                group("Agent") { WorkboardAgentMenu(model: model, bare: false) }
            }
            if wide {
                group("Layout") {
                    OCSeg("Layout", options: [("Columns", OpenClawWorkboardModel.BoardLayout.columns), ("List", OpenClawWorkboardModel.BoardLayout.list)],
                          selection: $model.layout)
                }
            }
            group("Density") {
                OCSeg("Density", options: [("Comfortable", OpenClawWorkboardModel.Density.comfortable), ("Compact", OpenClawWorkboardModel.Density.compact)],
                      selection: $model.density)
            }
            if wide {
                group("Empty columns") {
                    OCSeg("Empty columns",
                          options: [("Show", OpenClawWorkboardModel.EmptyColumns.show), ("Collapse", OpenClawWorkboardModel.EmptyColumns.collapse),
                                    ("Hide", OpenClawWorkboardModel.EmptyColumns.hide)],
                          selection: $model.emptyColumns)
                }
            }
            if sessions {
                showSessions
            } else {
                cardGroups
            }
            if !sessions {
                Toggle(isOn: $model.showArchived) { switchName("Show archived") }
                    .ocSwitch()
            }
            if model.boards.contains(where: \.archived) {
                Toggle(isOn: $model.showArchivedBoards) { switchName("Show archived boards") }
                    .ocSwitch()
            }
        }
    }

    @ViewBuilder private var cardGroups: some View {
        group("Priority") {
            Menu {
                Picker("Priority", selection: $model.selectedPriority) {
                    Text("All priorities").tag("all")
                    ForEach(OpenClawWorkboardSupport.canonicalPriorities, id: \.self) { priority in
                        Text(priority.capitalized).tag(priority)
                    }
                }
            } label: {
                OCMenuLabel(text: model.selectedPriority == "all" ? "All priorities" : model.selectedPriority.capitalized)
            }
        }
        group("Needs attention") {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(OpenClawWorkboardModel.AttentionFilter.allCases) { kind in
                    attentionRow(kind)
                }
            }
        }
        group("Done cards") {
            OCSeg("Done cards", options: [("All time", OpenClawWorkboardModel.DonePeriod.all), ("Last 7 days", OpenClawWorkboardModel.DonePeriod.week)],
                  selection: $model.donePeriod)
        }
    }

    private func attentionRow(_ kind: OpenClawWorkboardModel.AttentionFilter) -> some View {
        let on = model.attention.contains(kind)
        return Button {
            if on { model.attention.remove(kind) } else { model.attention.insert(kind) }
        } label: {
            HStack(spacing: dp(10)) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .font(Font.hq(.body))
                    .foregroundStyle(on ? OCColor.accentText : Color.hqLabel3)
                    .accessibilityHidden(true)
                Text(kind.title)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                Spacer(minLength: 0)
                Text(model.attentionCount(kind).formatted())
                    .font(Font.hq(.footnote))
                    .monospacedDigit()
                    .foregroundStyle(Color.hqLabel2)
            }
            .frame(minHeight: dp(32))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// HQ's People filter: everyone, the chats you are in, or one person's.
    @ViewBuilder private var showSessions: some View {
        group("Show sessions") {
            if model.sessionsPeople.isEmpty {
                OCSeg("Show sessions", options: [("Everyone", "__all__"), ("Involving me", "__me__")],
                      selection: $model.sessionsPeopleFilter)
            } else {
                Menu {
                    Picker("Show sessions", selection: $model.sessionsPeopleFilter) {
                        Text("Everyone").tag("__all__")
                        Text("Involving me").tag("__me__")
                        ForEach(model.sessionsPeople, id: \.id) { person in
                            Text(person.label).tag(person.id)
                        }
                    }
                } label: {
                    OCMenuLabel(text: peopleWords)
                }
            }
        }
    }

    private var peopleWords: String {
        switch model.sessionsPeopleFilter {
        case "__all__": "Everyone"
        case "__me__": "Involving me"
        default: model.sessionsPeople.first { $0.id == model.sessionsPeopleFilter }?.label ?? model.sessionsPeopleFilter
        }
    }

    private func switchName(_ text: String) -> some View {
        Text(text).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel)
    }

    private func group<Control: View>(_ name: String, @ViewBuilder control: () -> Control) -> some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Text(name)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
            control()
        }
    }
}
