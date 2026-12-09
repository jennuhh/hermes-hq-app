// Workboard creation, board edit/archive/delete, sessions-board column editor, and rich card detail sheets.

import SwiftUI

struct OpenClawNewWorkboardCardSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Card") {
                    TextField("Title", text: $model.draftTitle)
                    TextField("Notes / Spec", text: $model.draftNotes, axis: .vertical)
                        .lineLimit(3...8)
                    TextField("Labels (comma-separated)", text: $model.draftLabels)
                        .autocorrectionDisabled()
                }
                Section("Placement") {
                    if !model.boards.isEmpty {
                        Picker("Board", selection: $model.draftBoardId) {
                            Text("Default").tag("")
                            ForEach(model.boards.filter { $0.kind != "sessions" && !$0.archived }) { b in
                                Text(b.name).tag(b.id)
                            }
                        }
                    }
                    Picker("Status", selection: $model.draftStatus) {
                        ForEach(model.statuses, id: \.self) { st in
                            Text(OpenClawWorkboardModel.statusLabel(st)).tag(st)
                        }
                    }
                    Picker("Priority", selection: $model.draftPriority) {
                        ForEach(OpenClawWorkboardSupport.canonicalPriorities, id: \.self) { p in
                            Text(p.capitalized).tag(p)
                        }
                    }
                    TextField("Agent ID (optional)", text: $model.draftAssignee)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .hqGroupedPage()
            .navigationTitle("New Workboard Card")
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
        }
    }
}

struct OpenClawNewWorkboardBoardSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Board") {
                    TextField("Board Name", text: $model.draftBoardName)
                    Picker("Kind", selection: $model.draftBoardKind) {
                        Text("Cards Board").tag("cards")
                        Text("Sessions Board").tag("sessions")
                    }
                    TextField("Description (optional)", text: $model.draftBoardDescription, axis: .vertical)
                        .lineLimit(2...5)
                    TextField("Accent Color (optional, e.g. #ff9f0a)", text: $model.draftBoardColor)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .hqGroupedPage()
            .navigationTitle("New Board")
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
            Form {
                Section("Board Settings") {
                    LabeledContent("ID", value: board.id)
                    LabeledContent("Kind", value: board.kind.capitalized)
                    TextField("Name", text: $name)
                    TextField("Description", text: $description, axis: .vertical).lineLimit(2...5)
                    TextField("Color (blank to clear)", text: $color)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if let job = board.automationJobId {
                        LabeledContent("Automation Job", value: job)
                    }
                }
                Section {
                    Button(board.archived ? "Restore Board" : "Archive Board") {
                        Task { await model.archiveBoard(board, archived: !board.archived) }
                    }
                    .disabled(model.busy)

                    if board.id != "default" {
                        Button("Delete Board", role: .destructive) {
                            confirmDelete = true
                        }
                        .disabled(model.busy)
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Edit Board")
            .confirmationDialog("Delete \"\(board.name)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Board", role: .destructive) {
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
            List {
                ForEach($columns) { $col in
                    Section(col.id) {
                        TextField("Label", text: $col.label)
                        TextField("Description", text: $col.description)
                    }
                }
                .onMove { from, to in
                    columns.move(fromOffsets: from, toOffset: to)
                }
            }
            .hqGroupedPage()
            .navigationTitle("Sessions Columns")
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
}

struct OpenClawWorkboardCardDetailSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    let card: OpenClawWorkboardModel.Card
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var notes: String
    @State private var priority: String
    @State private var assignee: String
    @State private var labelsText: String
    @State private var newComment = ""
    @State private var startModelOverride = ""
    @State private var proofLabel = ""
    @State private var proofCommand = ""
    @State private var proofURL = ""
    @State private var proofNote = ""
    @State private var dependencyParentId = ""
    @State private var attachments: [String] = []
    @State private var confirmDelete = false

    init(model: OpenClawWorkboardModel, card: OpenClawWorkboardModel.Card) {
        self.model = model
        self.card = card
        _title = State(initialValue: card.title)
        _notes = State(initialValue: card.notes)
        _priority = State(initialValue: card.priority)
        _assignee = State(initialValue: card.assignee ?? "")
        _labelsText = State(initialValue: card.labels.joined(separator: ", "))
    }

    private var parsedLabels: [String] {
        labelsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func syncFromCard(_ c: OpenClawWorkboardModel.Card) {
        title = c.title
        notes = c.notes
        priority = c.priority
        assignee = c.assignee ?? ""
        labelsText = c.labels.joined(separator: ", ")
    }

    var body: some View {
        NavigationStack {
            Form {
                if let conflict = model.conflictServerCard {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Card Updated Remotely", systemImage: "exclamationmark.triangle.fill")
                                .font(Font.hq(.subheadline).weight(.semibold))
                                .foregroundStyle(Color.hqOrange)
                            Text("Another client updated this card before your save. Reload the latest version or force overwrite.")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                            HStack(spacing: 12) {
                                Button("Reload Latest") {
                                    syncFromCard(conflict)
                                    model.conflictServerCard = nil
                                    Task { await model.load() }
                                }
                                .buttonStyle(.bordered)
                                Button("Overwrite", role: .destructive) {
                                    Task {
                                        await model.updateCard(
                                            card,
                                            title: title,
                                            notes: notes,
                                            priority: priority,
                                            assignee: assignee,
                                            labels: parsedLabels,
                                            forceOverwrite: true
                                        )
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }

                Section("Actions") {
                    if card.status.lowercased() == "running" {
                        Button(role: .destructive) {
                            Task { await model.stopCard(card) }
                        } label: {
                            Label("Stop Running Card", systemImage: "stop.fill")
                        }
                        .disabled(model.busy || !model.canWrite)
                    } else {
                        TextField("Model override (optional, e.g. claude-sonnet-4-6)", text: $startModelOverride)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button {
                            Task { await model.startCard(card, model: startModelOverride.isEmpty ? nil : startModelOverride) }
                        } label: {
                            Label("Start / Run Card on Agent", systemImage: "play.fill")
                        }
                        .disabled(model.busy || !model.canWrite || !model.canStartCard(card))
                    }

                    Picker("Move Column", selection: Binding(
                        get: { card.status },
                        set: { next in Task { await model.moveCard(card, toStatus: next) } }
                    )) {
                        ForEach(model.statuses, id: \.self) { st in
                            Text(OpenClawWorkboardModel.statusLabel(st)).tag(st)
                        }
                    }
                    .disabled(model.busy || !model.canWrite)
                }

                Section("Details") {
                    TextField("Title", text: $title)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...10)
                    Picker("Priority", selection: $priority) {
                        ForEach(OpenClawWorkboardSupport.canonicalPriorities, id: \.self) { p in
                            Text(p.capitalized).tag(p)
                        }
                    }
                    TextField("Agent ID", text: $assignee)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Labels (comma-separated)", text: $labelsText)
                        .autocorrectionDisabled()
                    Button("Save Changes") {
                        Task {
                            await model.updateCard(
                                card,
                                title: title,
                                notes: notes,
                                priority: priority,
                                assignee: assignee,
                                labels: parsedLabels
                            )
                        }
                    }
                    .disabled(model.busy || !model.canWrite)
                }

                if let key = card.sessionKey, !key.isEmpty {
                    Section("Linked Session") {
                        Text(key)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Button {
                            dismiss()
                            model.openSession(key, agentId: card.assignee)
                        } label: {
                            Label("Open Session in Chat", systemImage: "bubble.left.and.text.bubble.right")
                        }
                    }
                }

                if card.attemptCount > 0 || card.failureCount > 0 || !card.diagnostics.isEmpty || card.hasClaim {
                    Section("Execution & Diagnostics") {
                        LabeledContent("Attempts", value: "\(card.attemptCount)")
                        LabeledContent("Failures", value: "\(card.failureCount)")
                        if let owner = card.claimOwner {
                            LabeledContent("Active Claim", value: owner)
                        }
                        ForEach(card.diagnostics) { d in
                            Label(d.message, systemImage: "exclamationmark.triangle")
                                .font(Font.hq(.caption))
                                .foregroundStyle(d.severity == "error" ? Color.hqRed : Color.hqOrange)
                        }
                    }
                }

                Section("Proof & Verification (\(card.proofs.count))") {
                    ForEach(card.proofs) { pf in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(pf.label).font(Font.hq(.subheadline).weight(.medium))
                                Spacer()
                                Text(pf.status).font(Font.hq(.caption)).foregroundStyle(Color.hqGreen)
                            }
                            if let cmd = pf.command {
                                Text(cmd).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                            }
                            if let note = pf.note {
                                Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                    }
                    if model.canWrite {
                        TextField("Proof label (e.g. Unit tests)", text: $proofLabel)
                        TextField("Command (optional)", text: $proofCommand)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .autocorrectionDisabled()
                        TextField("URL or note (optional)", text: $proofNote)
                        Button("Record Proof") {
                            let l = proofLabel; let c = proofCommand; let u = proofURL; let n = proofNote
                            proofLabel = ""; proofCommand = ""; proofURL = ""; proofNote = ""
                            Task { await model.addProof(to: card, label: l, command: c, url: u, note: n) }
                        }
                        .disabled(proofLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                    }
                }

                Section("Links & Dependencies (\(card.links.count))") {
                    ForEach(card.links) { lk in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lk.title ?? lk.targetCardId ?? lk.url ?? lk.type)
                                .font(Font.hq(.footnote).weight(.medium))
                            Text(lk.type).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    if model.canWrite {
                        let otherCards = model.cards.filter { $0.id != card.id && !$0.archived }
                        if !otherCards.isEmpty {
                            Picker("Depends on Card", selection: $dependencyParentId) {
                                Text("Select parent card…").tag("")
                                ForEach(otherCards) { other in
                                    Text(other.title).tag(other.id)
                                }
                            }
                            Button("Link Dependency") {
                                let pid = dependencyParentId
                                dependencyParentId = ""
                                Task { await model.linkDependency(parentId: pid, childId: card.id) }
                            }
                            .disabled(dependencyParentId.isEmpty || model.busy)
                        }
                    }
                }

                if !attachments.isEmpty {
                    Section("Attachments (\(attachments.count))") {
                        ForEach(attachments, id: \.self) { name in
                            Label(name, systemImage: "paperclip")
                                .font(Font.hq(.footnote))
                        }
                    }
                }

                Section("Comments (\(card.comments.count))") {
                    ForEach(card.comments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(comment.author)
                                    .font(Font.hqSystem(.caption, weight: .semibold))
                                    .foregroundStyle(Color.hqLabel2)
                                Spacer()
                                if let ms = comment.createdAtMs, ms > 0 {
                                    Text(Date(timeIntervalSince1970: ms / 1000.0).formatted(date: .abbreviated, time: .shortened))
                                        .font(Font.hqSystem(.caption2))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                            }
                            Text(comment.body)
                                .font(Font.hqSystem(.footnote))
                                .textSelection(.enabled)
                        }
                    }
                    if model.canWrite {
                        HStack(spacing: 8) {
                            TextField("Add comment…", text: $newComment)
                            Button("Post") {
                                let body = newComment
                                newComment = ""
                                Task { await model.addComment(to: card, body: body) }
                            }
                            .disabled(newComment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                        }
                    }
                }

                if model.canWrite {
                    Section {
                        Button(card.archived ? "Unarchive Card" : "Archive Card") {
                            Task { await model.archiveCard(card, archived: !card.archived) }
                        }
                        .disabled(model.busy)

                        Button("Delete Card", role: .destructive) {
                            confirmDelete = true
                        }
                        .disabled(model.busy)
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Card")
            .onChange(of: card.updatedAt) { _, _ in
                if model.conflictServerCard == nil {
                    syncFromCard(card)
                }
            }
            .task(id: card.id) {
                if let res = try? await model.client.openClawNativeRequest("workboard.cards.attachments.list", params: .object(["id": .string(card.id)]), timeout: .seconds(10)) {
                    attachments = (res["attachments"]?.array ?? []).compactMap { RosterText.trimmed($0["fileName"]) ?? RosterText.trimmed($0["id"]) }
                }
            }
            .confirmationDialog("Delete \"\(card.title)\"?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Card", role: .destructive) {
                    Task { await model.deleteCard(card) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
