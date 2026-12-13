// Workboard creation, board edit/archive/delete, sessions-board column editor, and the card details (a sheet on a
// phone, a panel beside the board in a wide pane).

import SwiftUI

// MARK: - Shared pieces

/// A menu's label drawn as a field as wide as its column: the pick (an agent's face before it), then the up-down mark.
private struct WorkboardPickField: View {
    var text: String
    var agentId: String?
    var bots: [Bot] = []
    var dim = false

    var body: some View {
        HStack(spacing: dp(8)) {
            if let agentId, !agentId.isEmpty { WorkboardAgentFace(agentId: agentId, bots: bots) }
            Text(text)
                .foregroundStyle(dim ? Color.hqLabel2 : Color.hqLabel)
                .lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .ocField()
        .contentShape(Rectangle())
    }
}

private extension View {
    /// A text field of several lines as one of the page's fields.
    func workboardTextArea() -> some View {
        self.padding(.vertical, dp(8)).ocField()
    }
}

// MARK: - New card

struct OpenClawNewWorkboardCardSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.dismiss) private var dismiss

    private var boards: [OpenClawWorkboardModel.Board] {
        model.boards.filter { $0.kind != "sessions" && !$0.archived }
    }

    private var draftLabels: [String] {
        model.draftLabels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// Labels other cards already carry, most used first, without the ones typed here.
    private var suggestions: [String] {
        var counts: [String: Int] = [:]
        for card in model.cards { for label in card.labels { counts[label, default: 0] += 1 } }
        let taken = Set(draftLabels.map { $0.lowercased() })
        return counts.filter { !taken.contains($0.key.lowercased()) }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(8).map(\.key)
    }

    var body: some View {
        NavigationStack {
            OCPage {
                OCHint("Queue work for an agent session.")
                templates
                OCFieldGroup("Title") {
                    TextField("Title", text: $model.draftTitle)
                        .ocField()
                        .accessibilityIdentifier("openclaw.workboard.newCard.title")
                }
                OCFieldGroup("Notes") {
                    TextField("Notes, acceptance criteria, links", text: $model.draftNotes, axis: .vertical)
                        .lineLimit(4...10)
                        .workboardTextArea()
                }
                HStack(alignment: .top, spacing: dp(12)) {
                    if !boards.isEmpty { boardField }
                    statusField
                }
                HStack(alignment: .top, spacing: dp(12)) {
                    priorityField
                    agentField
                }
                sessionField
                OCFieldGroup("Labels") {
                    TextField("e.g. ui, docs", text: $model.draftLabels)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField()
                }
                if !suggestions.isEmpty { suggestionChips }
            }
            .navigationTitle("New card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await model.createCard() }
                    }
                    .disabled(model.draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
            .task { await model.loadSessionChoices() }
        }
    }

    private var templates: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCLabel("Card templates")
            OCChipFlow {
                ForEach(WorkboardTemplate.all) { template in
                    let on = model.draftTemplateId == template.id
                    Button {
                        pick(template)
                    } label: {
                        OCChip(template.name, tone: on ? .accent : .neutral)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    /// A template fills the title and the notes, unless something else was already typed there.
    private func pick(_ template: WorkboardTemplate) {
        let starts = Set(WorkboardTemplate.all.map(\.title))
        let bodies = Set(WorkboardTemplate.all.map(\.notes))
        if model.draftTemplateId == template.id {
            model.draftTemplateId = ""
            if model.draftTitle == template.title { model.draftTitle = "" }
            if model.draftNotes == template.notes { model.draftNotes = "" }
            return
        }
        model.draftTemplateId = template.id
        if model.draftTitle.isEmpty || starts.contains(model.draftTitle) { model.draftTitle = template.title }
        if model.draftNotes.isEmpty || bodies.contains(model.draftNotes) { model.draftNotes = template.notes }
    }

    private var boardField: some View {
        OCFieldGroup("Board") {
            Menu {
                Picker("Board", selection: $model.draftBoardId) {
                    Text("Default board").tag("")
                    ForEach(boards) { board in
                        Text(board.name).tag(board.id)
                    }
                }
            } label: {
                WorkboardPickField(text: boards.first { $0.id == model.draftBoardId }?.name ?? "Default board")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusField: some View {
        OCFieldGroup("Status") {
            Menu {
                Picker("Status", selection: $model.draftStatus) {
                    ForEach(model.statuses, id: \.self) { status in
                        Text(OpenClawWorkboardModel.statusLabel(status)).tag(status)
                    }
                }
            } label: {
                WorkboardPickField(text: OpenClawWorkboardModel.statusLabel(model.draftStatus))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var priorityField: some View {
        OCFieldGroup("Priority") {
            Menu {
                Picker("Priority", selection: $model.draftPriority) {
                    ForEach(OpenClawWorkboardSupport.canonicalPriorities, id: \.self) { priority in
                        Text(priority.capitalized).tag(priority)
                    }
                }
            } label: {
                WorkboardPickField(text: model.draftPriority.capitalized)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var agentField: some View {
        OCFieldGroup("Agent") {
            Menu {
                Picker("Agent", selection: $model.draftAssignee) {
                    Text("Unassigned").tag("")
                    ForEach(model.availableAssignees, id: \.self) { agent in
                        Text(model.agentName(agent)).tag(agent)
                    }
                }
            } label: {
                WorkboardPickField(text: model.draftAssignee.isEmpty ? "Unassigned" : model.agentName(model.draftAssignee),
                                   agentId: model.draftAssignee, bots: model.bots, dim: model.draftAssignee.isEmpty)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sessionField: some View {
        OCFieldGroup("Session") {
            Menu {
                Picker("Session", selection: $model.draftSessionKey) {
                    Text("No session yet").tag("")
                    ForEach(model.sessionChoices, id: \.key) { choice in
                        Text(choice.label).tag(choice.key)
                    }
                }
            } label: {
                WorkboardPickField(text: model.sessionChoices.first { $0.key == model.draftSessionKey }?.label ?? "No session yet",
                                   dim: model.draftSessionKey.isEmpty)
            }
        }
    }

    private var suggestionChips: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text("Suggestions")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
            OCChipFlow {
                ForEach(suggestions, id: \.self) { label in
                    Button {
                        model.draftLabels = (draftLabels + [label]).joined(separator: ", ")
                    } label: {
                        OCChip(label)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add label \(label)")
                }
            }
        }
    }
}

// MARK: - Boards

struct OpenClawNewWorkboardBoardSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OCPage {
                OCFieldGroup("Name") {
                    TextField("Board name", text: $model.draftBoardName).ocField()
                }
                OCFieldGroup("Board kind") {
                    OCSeg("Board kind", options: [("Cards board", "cards"), ("Sessions board", "sessions")],
                          selection: $model.draftBoardKind)
                }
                OCFieldGroup("Description") {
                    TextField("Optional", text: $model.draftBoardDescription, axis: .vertical)
                        .lineLimit(2...5)
                        .workboardTextArea()
                }
                OCFieldGroup("Accent color", hint: "Optional, for example #ff9f0a.") {
                    TextField("#ff9f0a", text: $model.draftBoardColor)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField(mono: true)
                }
            }
            .navigationTitle("New board")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await model.createBoard() }
                    }
                    .disabled(model.draftBoardName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
    }
}

struct OpenClawEditWorkboardBoardSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    let board: OpenClawWorkboardModel.Board
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var description: String
    @State private var color: String
    @State private var confirmDelete = false

    init(model: OpenClawWorkboardModel, board: OpenClawWorkboardModel.Board) {
        self.model = model
        self.board = board
        _name = State(initialValue: board.name)
        _description = State(initialValue: board.description)
        _color = State(initialValue: board.color ?? "")
    }

    var body: some View {
        NavigationStack {
            OCPage {
                OCRows {
                    OCRow("ID", value: board.id, monoValue: true)
                    OCRow("Kind", value: board.kind == "sessions" ? "Sessions board" : "Cards board")
                    if let job = board.automationJobId {
                        OCRow("Automation job", value: job, monoValue: true)
                    }
                }
                OCFieldGroup("Name") {
                    TextField("Name", text: $name).ocField()
                }
                OCFieldGroup("Description") {
                    TextField("Optional", text: $description, axis: .vertical)
                        .lineLimit(2...5)
                        .workboardTextArea()
                }
                OCFieldGroup("Accent color", hint: "Leave blank to clear it.") {
                    TextField("#ff9f0a", text: $color)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField(mono: true)
                }
                OCFlowLayout(spacing: dp(8)) {
                    Button(board.archived ? "Restore board" : "Archive board") {
                        Task { await model.archiveBoard(board, archived: !board.archived) }
                    }
                    .ocButton()
                    .disabled(model.busy)
                    if board.id != "default" {
                        Button("Delete board") { confirmDelete = true }
                            .ocButton(.danger)
                            .disabled(model.busy)
                    }
                }
                .padding(.top, dp(4))
            }
            .navigationTitle("Edit board")
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete \"\(board.name)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete board", role: .destructive) {
                    Task { await model.deleteBoard(board) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await model.updateBoard(board, name: name, description: description, color: color) }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
    }
}

struct OpenClawSessionsColumnsEditorSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.dismiss) private var dismiss

    @State private var columns: [OpenClawWorkboardModel.SessionsColumn] = []

    var body: some View {
        NavigationStack {
            OCPage {
                OCHint("Each column needs a label and a description. Use the arrows to change their order.")
                if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                ForEach($columns) { $column in
                    columnCard($column)
                }
            }
            .navigationTitle("Edit columns")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                columns = model.sessionsColumns
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { await model.saveSessionsBoardColumns(columns) }
                    }
                    .disabled(model.busy || columns.isEmpty)
                }
            }
        }
    }

    private func columnCard(_ column: Binding<OpenClawWorkboardModel.SessionsColumn>) -> some View {
        let id = column.wrappedValue.id
        let index = columns.firstIndex { $0.id == id } ?? 0
        return OCCard {
            HStack(spacing: dp(8)) {
                Text(id)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    move(id, by: -1)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .ocButton(.secondary, iconOnly: true)
                .disabled(index == 0)
                .accessibilityLabel("Move up")
                Button {
                    move(id, by: 1)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .ocButton(.secondary, iconOnly: true)
                .disabled(index >= columns.count - 1)
                .accessibilityLabel("Move down")
            }
            OCFieldGroup("Column label") {
                TextField("Label", text: column.label).ocField()
            }
            OCFieldGroup("Description") {
                TextField("Description", text: column.description).ocField()
            }
        }
    }

    private func move(_ id: String, by step: Int) {
        guard let index = columns.firstIndex(where: { $0.id == id }) else { return }
        let target = index + step
        guard columns.indices.contains(target) else { return }
        if HQMotion.reduced {
            columns.swapAt(index, target)
        } else {
            withAnimation(.easeOut(duration: HQMotion.fade)) { columns.swapAt(index, target) }
        }
    }
}

// MARK: - Card details

/// The card as a sheet (a phone): Done at the left, the ••• menu at the right.
struct OpenClawWorkboardCardDetailSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    let card: OpenClawWorkboardModel.Card
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OpenClawWorkboardCardDetailView(model: model, card: card, panel: false) { dismiss() }
                .navigationTitle("Card details")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Card details: the state and the title, then four tabs (Overview, Activity, Session, Details). Menus save as soon
/// as they change; the title, notes and labels save when their field is left.
struct OpenClawWorkboardCardDetailView: View {
    enum Pane: String, CaseIterable, Hashable {
        case overview, activity, session, details
        var title: String { rawValue.capitalized }
    }

    enum Field: Hashable { case title, notes, labels }

    @Bindable var model: OpenClawWorkboardModel
    private let seed: OpenClawWorkboardModel.Card
    private let panel: Bool
    private let close: () -> Void

    @State private var tab: Pane = .overview
    @State private var title: String
    @State private var notes: String
    @State private var labelsText: String
    @State private var newComment = ""
    @State private var startModelOverride = ""
    @State private var showOtherWays = false
    @State private var showProofFields = false
    @State private var proofLabel = ""
    @State private var proofCommand = ""
    @State private var proofURL = ""
    @State private var proofNote = ""
    @State private var attachments: [String] = []
    @State private var confirmDelete = false
    @State private var closing = false
    @FocusState private var focus: Field?

    init(model: OpenClawWorkboardModel, card: OpenClawWorkboardModel.Card, panel: Bool, close: @escaping () -> Void) {
        self.model = model
        self.seed = card
        self.panel = panel
        self.close = close
        _title = State(initialValue: card.title)
        _notes = State(initialValue: card.notes)
        _labelsText = State(initialValue: card.labels.joined(separator: ", "))
    }

    /// The card as the gateway has it now (the one this view opened with until the next read).
    private var card: OpenClawWorkboardModel.Card {
        model.cards.first { $0.id == seed.id } ?? seed
    }

    private var extras: OpenClawWorkboardModel.CardExtras {
        model.extras[seed.id] ?? OpenClawWorkboardModel.CardExtras()
    }

    private var parsedLabels: [String] {
        labelsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private var dirty: Bool {
        title != card.title || notes != card.notes || parsedLabels != card.labels
    }

    private func syncFromCard(_ c: OpenClawWorkboardModel.Card) {
        title = c.title
        notes = c.notes
        labelsText = c.labels.joined(separator: ", ")
    }

    /// Saves the card with what the fields hold, and the given priority or agent when a menu changed one.
    private func save(priority: String? = nil, assignee: String? = nil, force: Bool = false) {
        guard model.canWrite else { return }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = card.title }
        let now = card
        Task {
            await model.updateCard(now, title: title, notes: notes, priority: priority ?? now.priority,
                                   assignee: assignee ?? now.assignee ?? "", labels: parsedLabels, forceOverwrite: force)
        }
    }

    /// Closing keeps typed edits: save once here (the focus change that closing causes then skips its own save).
    private func saveBeforeClosing() {
        closing = true
        if dirty, model.canWrite, model.conflictServerCard == nil { save() }
    }

    var body: some View {
        VStack(spacing: 0) {
            if panel { panelBar }
            ScrollView {
                VStack(alignment: .leading, spacing: dp(14)) {
                    if let conflict = model.conflictServerCard { conflictBanner(conflict) }
                    if let err = model.errorMessage, panel == false, model.conflictServerCard == nil {
                        OCNotice(err, tone: .bad)
                    }
                    header
                    OCTabs(Pane.allCases, selection: $tab, identifier: "openclaw.workboard.detail.tabs") { $0.title }
                    switch tab {
                    case .overview: overview
                    case .activity: activity
                    case .session: sessionTab
                    case .details: details
                    }
                }
                .padding(.horizontal, dp(16))
                .padding(.top, dp(panel ? 4 : 12))
                .padding(.bottom, dp(28))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(panel ? Color.clear : OCColor.page)
        .tint(OCColor.accentText)
        .toolbar {
            if !panel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        // Leaving the sheet keeps typed edits, as closing the panel does.
                        saveBeforeClosing()
                        close()
                    }
                }
                ToolbarItem(placement: .primaryAction) { actionsMenu }
            }
        }
        .onChange(of: card.updatedAt) { _, _ in
            if model.conflictServerCard == nil, focus == nil { syncFromCard(card) }
        }
        .onChange(of: focus) { old, _ in
            if old != nil, !closing, dirty, model.conflictServerCard == nil { save() }
        }
        .task(id: seed.id) {
            if let res = try? await model.client.openClawNativeRequest("workboard.cards.attachments.list", params: .object(["id": .string(seed.id)]), timeout: .seconds(10)) {
                attachments = (res["attachments"]?.array ?? []).compactMap { RosterText.trimmed($0["fileName"]) ?? RosterText.trimmed($0["id"]) }
            }
        }
        .confirmationDialog("Delete \"\(card.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete card", role: .destructive) {
                Task { await model.deleteCard(card) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Bars

    private var panelBar: some View {
        HStack(spacing: dp(12)) {
            Text("Card details")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            actionsMenu
            Button {
                saveBeforeClosing()
                close()
            } label: {
                Image(systemName: "xmark")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(minWidth: dp(28), minHeight: dp(28))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
    }

    /// ••• : archive or restore the card, or delete it (after the same confirm as before).
    private var actionsMenu: some View {
        Menu {
            if model.canWrite {
                Button {
                    Task { await model.archiveCard(card, archived: !card.archived) }
                } label: {
                    Label(card.archived ? "Restore from archive" : "Archive card", systemImage: "archivebox")
                }
                .disabled(model.busy)
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Label("Delete card", systemImage: "trash")
                }
                .disabled(model.busy)
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .frame(minWidth: dp(28), minHeight: dp(28))
                .contentShape(Rectangle())
        }
        .disabled(!model.canWrite)
        .accessibilityLabel("Card actions")
    }

    private func conflictBanner(_ conflict: OpenClawWorkboardModel.Card) -> some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCNotice("Card updated remotely. Another client updated this card before your save. Reload the latest version or overwrite it.",
                     tone: .warn)
            HStack(spacing: dp(8)) {
                Button("Reload latest") {
                    syncFromCard(conflict)
                    model.conflictServerCard = nil
                    Task { await model.load() }
                }
                .ocButton()
                Button("Overwrite") { save(force: true) }
                    .ocButton(.danger)
            }
        }
    }

    // MARK: Header

    private var header: some View {
        let state = model.sessionState(card)
        return VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(6)) {
                OCFlowLayout(spacing: dp(6)) {
                    OCChip(state.title, tone: state.tone, dot: true)
                    if let template = card.templateId { OCChip(WorkboardWords.templateName(template)) }
                    if card.archived { OCChip("Archived") }
                }
                Spacer(minLength: dp(4))
                if let age = WorkboardWords.age(card.updatedAt) {
                    Text("Updated: \(age)")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            TextField("Title", text: $title)
                .textFieldStyle(.plain)
                .font(Font.hq(.title3, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .focused($focus, equals: .title)
                .submitLabel(.done)
                .onSubmit { focus = nil }
                .disabled(!model.canWrite)
                .accessibilityIdentifier("openclaw.workboard.detail.title")
        }
    }

    // MARK: Overview

    @ViewBuilder private var overview: some View {
        OCFieldGroup("Notes") {
            TextField("Add description", text: $notes, axis: .vertical)
                .lineLimit(2...10)
                .focused($focus, equals: .notes)
                .disabled(!model.canWrite)
                .workboardTextArea()
        }
        if dirty, model.canWrite, model.conflictServerCard == nil {
            Button("Save changes") {
                if focus != nil { focus = nil } else { save() }
            }
            .ocButton()
            .disabled(model.busy)
        }
        OCSection("Properties") { properties }
        OCSection("Session") { sessionBox }
        OCSection("Proof", count: card.proofs.count) { proofCard }
        OCSection("Operator notes", count: card.comments.count) { notesCard }
    }

    private var properties: some View {
        OCRows {
            statusRow
            priorityRow
            agentRow
            labelsRow
            dependencies
        }
    }

    private var statusRow: some View {
        OCRow("Status", trailing: {
            Menu {
                Picker("Status", selection: Binding(
                    get: { card.status },
                    set: { next in
                        let now = card
                        Task { await model.moveCard(now, toStatus: next) }
                    }
                )) {
                    ForEach(model.statuses, id: \.self) { status in
                        Text(OpenClawWorkboardModel.statusLabel(status)).tag(status)
                    }
                }
            } label: {
                OCMenuLabel(text: OpenClawWorkboardModel.statusLabel(card.status), bare: true)
            }
            .disabled(model.busy || !model.canWrite)
        })
    }

    private var priorityRow: some View {
        OCRow("Priority", trailing: {
            Menu {
                Picker("Priority", selection: Binding(get: { card.priority }, set: { save(priority: $0) })) {
                    ForEach(OpenClawWorkboardSupport.canonicalPriorities, id: \.self) { priority in
                        Text(priority.capitalized).tag(priority)
                    }
                }
            } label: {
                OCMenuLabel(text: card.priority.capitalized, bare: true)
            }
            .disabled(model.busy || !model.canWrite)
        })
    }

    private var agentRow: some View {
        OCRow("Agent", trailing: {
            Menu {
                Picker("Agent", selection: Binding(get: { card.assignee ?? "" }, set: { save(assignee: $0) })) {
                    Text("Unassigned").tag("")
                    ForEach(model.availableAssignees, id: \.self) { agent in
                        Text(model.agentName(agent)).tag(agent)
                    }
                }
            } label: {
                HStack(spacing: dp(6)) {
                    if let agent = card.assignee, !agent.isEmpty { WorkboardAgentFace(agentId: agent, bots: model.bots) }
                    OCMenuLabel(text: (card.assignee ?? "").isEmpty ? "Unassigned" : model.agentName(card.assignee ?? ""), bare: true)
                }
            }
            .disabled(model.busy || !model.canWrite)
        })
    }

    private var labelsRow: some View {
        OCRow("Labels", trailing: {
            TextField("Add labels", text: $labelsText)
                .textFieldStyle(.plain)
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel)
                .multilineTextAlignment(.trailing)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($focus, equals: .labels)
                .submitLabel(.done)
                .onSubmit { focus = nil }
                .disabled(!model.canWrite)
                .frame(maxWidth: .infinity)
        })
    }

    /// The cards this one waits on, and "+ Link dependency" (the Depends on Card picker).
    private var dependencies: some View {
        let parents = card.links.filter { $0.type == "parent" }
        let others = model.cards.filter { $0.id != card.id && !$0.archived }
        return VStack(alignment: .leading, spacing: dp(8)) {
            Text("Dependencies")
                .font(OCLook.rowTitle)
                .foregroundStyle(Color.hqLabel)
            ForEach(parents) { link in
                let target = model.cards.first { $0.id == link.targetCardId }
                HStack(spacing: dp(8)) {
                    Text(target?.title ?? link.title ?? link.targetCardId ?? link.type)
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(2)
                    if let target {
                        OCChip(OpenClawWorkboardModel.statusLabel(target.status), tone: target.status.lowercased() == "done" ? .ok : .neutral)
                    }
                }
            }
            if model.canWrite, !others.isEmpty {
                Menu {
                    ForEach(others) { other in
                        Button(other.title) {
                            Task { await model.linkDependency(parentId: other.id, childId: card.id) }
                        }
                    }
                } label: {
                    Label("Link dependency", systemImage: "plus")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(OCColor.accentText)
                        .contentShape(Rectangle())
                }
                .disabled(model.busy)
                .accessibilityLabel("Link dependency, depends on card")
            } else if parents.isEmpty {
                Text("None")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Session

    private var isRunning: Bool { card.status.lowercased() == "running" }

    private func start() {
        let typed = startModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = card
        Task {
            // "provider/model" as the web sends it; a bare name goes as the model alone.
            if let slash = typed.firstIndex(of: "/"), slash != typed.startIndex {
                await model.startCard(now, provider: String(typed[..<slash]), model: String(typed[typed.index(after: slash)...]))
            } else {
                await model.startCard(now, model: typed.isEmpty ? nil : typed)
            }
        }
    }

    private var sessionBox: some View {
        OCCard {
            sessionStateLine
            sessionButtons
            if showOtherWays, !isRunning { otherWaysFields }
        }
    }

    private var sessionStateLine: some View {
        let state = model.sessionState(card)
        return HStack(alignment: .top, spacing: dp(10)) {
            OCDot(state.tone).padding(.top, dp(6))
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(state.title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                Text(extras.staleReason ?? state.detail)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if card.attemptCount > 0 {
                    Text("Attempt \(card.attemptCount)")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isRunning {
                Button {
                    let now = card
                    Task { await model.stopCard(now) }
                } label: {
                    Label("Stop session", systemImage: "stop")
                }
                .ocButton()
                .disabled(model.busy || !model.canWrite)
            } else {
                Button {
                    start()
                } label: {
                    Label("Start agent", systemImage: "play")
                }
                .ocButton(.primary)
                .disabled(model.busy || !model.canWrite || !model.canStartCard(card))
            }
        }
    }

    private var sessionButtons: some View {
        HStack(spacing: dp(8)) {
            if let key = card.sessionKey, !key.isEmpty {
                Button {
                    let agent = card.assignee
                    if !panel { close() }
                    model.openSession(key, agentId: agent)
                } label: {
                    Label("Open session", systemImage: "bubble.left")
                }
                .ocButton(.secondary, fullWidth: true)
            }
            if !isRunning {
                Button {
                    if HQMotion.reduced { showOtherWays.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { showOtherWays.toggle() } }
                } label: {
                    HStack(spacing: dp(6)) {
                        Text("Other ways to start")
                        Image(systemName: showOtherWays ? "chevron.up" : "chevron.down")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                }
                .ocButton(.secondary, fullWidth: true)
                .accessibilityValue(showOtherWays ? "Open" : "Closed")
            }
        }
    }

    @ViewBuilder private var otherWaysFields: some View {
        OCFieldGroup("Model", hint: "Optional. Run this card on another model, as provider/model or a model name.") {
            TextField("provider/model", text: $startModelOverride)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .ocField(mono: true)
        }
        Button("Run automatically") { start() }
            .ocButton(.outline)
            .disabled(model.busy || !model.canWrite || !model.canStartCard(card))
    }

    @ViewBuilder private var sessionTab: some View {
        OCSection("Session") { sessionBox }
        if let key = card.sessionKey, !key.isEmpty {
            OCSection("Linked session") { OCCode(key) }
        }
        if !extras.attempts.isEmpty {
            OCSection("Attempts", count: extras.attempts.count) {
                OCRows {
                    ForEach(Array(extras.attempts.enumerated()), id: \.element.id) { index, attempt in
                        OCRow("Attempt \(index + 1)", subtitle: attempt.status?.capitalized, value: WorkboardWords.stamp(attempt.startedAt))
                    }
                }
            }
        }
    }

    // MARK: Proof

    private var proofCard: some View {
        OCRows {
            ForEach(card.proofs) { proof in
                OCRow(proof.label, subtitle: [proof.command, proof.url, proof.note].compactMap { $0 }.joined(separator: "\n")) {
                    OCRowIcon(systemName: proof.status.lowercased() == "passed" ? "checkmark" : "paperclip",
                              tone: WorkboardWords.proofTone(proof.status))
                } trailing: {
                    OCChip(WorkboardWords.proofWord(proof.status), tone: WorkboardWords.proofTone(proof.status))
                }
            }
            if model.canWrite {
                Button {
                    if HQMotion.reduced { showProofFields.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { showProofFields.toggle() } }
                } label: {
                    OCRow("Record proof", value: showProofFields ? nil : "label, command, URL or note", titleTone: .accent, leading: {
                        OCRowIcon(systemName: "plus")
                    })
                }
                .ocPress()
                .accessibilityValue(showProofFields ? "Open" : "Closed")
                if showProofFields { proofFields }
            } else if card.proofs.isEmpty {
                OCRow("No proof yet")
            }
        }
    }

    private var proofFields: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            TextField("Label, for example Unit tests", text: $proofLabel).ocField()
            TextField("Command (optional)", text: $proofCommand)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .ocField(mono: true)
            TextField("URL (optional)", text: $proofURL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .ocField()
            TextField("Note (optional)", text: $proofNote).ocField()
            Button("Record proof") {
                let l = proofLabel; let c = proofCommand; let u = proofURL; let n = proofNote
                proofLabel = ""; proofCommand = ""; proofURL = ""; proofNote = ""
                showProofFields = false
                let now = card
                Task { await model.addProof(to: now, label: l, command: c, url: u, note: n) }
            }
            .ocButton()
            .disabled(proofLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }

    // MARK: Operator notes

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            if card.comments.isEmpty {
                OCHint("No operator notes yet.")
            }
            ForEach(card.comments) { comment in
                HStack(alignment: .top, spacing: dp(8)) {
                    WorkboardAgentFace(agentId: comment.author, bots: model.bots)
                    Text("\(Text(comment.author).fontWeight(.semibold))  \(comment.body)")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let age = WorkboardWords.age(comment.createdAtMs) {
                        Text(age)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            if model.canWrite {
                HStack(spacing: dp(8)) {
                    TextField(panel ? "Add a decision, blocker, or proof note..." : "Add a note…", text: $newComment)
                        .ocField()
                    Button("Add note") {
                        let body = newComment
                        newComment = ""
                        let now = card
                        Task { await model.addComment(to: now, body: body) }
                    }
                    .ocButton()
                    .disabled(newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
    }

    // MARK: Activity

    @ViewBuilder private var activity: some View {
        let events = extras.events.reversed()
        if events.isEmpty && card.comments.isEmpty {
            OCEmpty("No activity yet", message: "Moves, attempts, proof and notes show here.")
        } else if events.isEmpty {
            // A gateway that sends no events: the notes still make a history.
            OCSection("Card events") {
                OCRows {
                    ForEach(card.comments.reversed()) { comment in
                        OCRow("Comment added", subtitle: comment.body, value: WorkboardWords.stamp(comment.createdAtMs))
                    }
                    if let created = WorkboardWords.stamp(card.createdAt) {
                        OCRow("Created", value: created)
                    }
                }
            }
        } else {
            OCSection("Card events") {
                OCRows {
                    ForEach(Array(events)) { event in
                        OCRow(OpenClawWorkboardModel.eventLabel(event), value: WorkboardWords.stamp(event.at))
                    }
                }
            }
        }
    }

    // MARK: Details

    @ViewBuilder private var details: some View {
        OCSection("Technical details") {
            OCRows {
                if let template = card.templateId { OCRow("Template", value: WorkboardWords.templateName(template)) }
                OCRow("Attempts", value: "\(card.attemptCount)")
                OCRow("Failed attempts", value: "\(card.failureCount)")
                if let owner = card.claimOwner { OCRow("Claim owner", value: owner, monoValue: true) }
                if let beat = WorkboardWords.stamp(extras.lastHeartbeatAt) { OCRow("Last heartbeat", value: beat) }
                OCRow("Board", value: model.boards.first { $0.id == card.boardId }?.name ?? card.boardId)
                if let workspace = card.workspace { OCRow("Workspace", value: workspace, monoValue: true) }
                if let run = card.runId { OCRow("Run", value: run, monoValue: true) }
                if let updated = WorkboardWords.stamp(card.updatedAt) { OCRow("Updated", value: updated) }
            }
        }
        if !card.diagnostics.isEmpty {
            OCSection("Diagnostics", count: card.diagnostics.count) {
                OCRows {
                    ForEach(card.diagnostics) { diagnostic in
                        OCRow(diagnostic.message, leading: {
                            OCRowIcon(systemName: "exclamationmark.triangle", tone: diagnostic.severity == "error" ? .bad : .warn)
                        })
                    }
                }
            }
        }
        if !card.links.isEmpty {
            OCSection("Links", count: card.links.count) {
                OCRows {
                    ForEach(card.links) { link in
                        OCRow(link.title ?? link.targetCardId ?? link.url ?? link.type, subtitle: link.type)
                    }
                }
            }
        }
        if !attachments.isEmpty {
            OCSection("Attachments", count: attachments.count) {
                OCRows {
                    ForEach(attachments, id: \.self) { name in
                        OCRow(name, leading: { OCRowIcon(systemName: "paperclip", tone: .neutral) })
                    }
                }
            }
        }
        if !extras.workerLogs.isEmpty {
            OCSection("Worker logs") {
                OCCode(extras.workerLogs.joined(separator: "\n"), lineLimit: 40)
            }
        }
    }
}
