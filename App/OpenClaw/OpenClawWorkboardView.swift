// OpenClaw-native Workboard (Kanban Cards & Sessions Boards) backed by the bundled OpenClaw `workboard` plugin
// (`workboard.boards.*`, `workboard.cards.*`, `workboard.sessionsBoard.*`, and `plugins.setEnabled` for 1-tap enable).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawWorkboardScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawWorkboardModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Workboard", identifier: "openclaw.workboard.page", OpenClawWorkboardView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawWorkboardModel {
    struct Board: Identifiable, Hashable {
        var id: String
        var name: String
        var kind: String // "cards" or "sessions"
        var description: String
        var archived: Bool
        var color: String?
    }

    struct Comment: Identifiable, Hashable {
        var id: String
        var author: String
        var body: String
        var createdAt: String?
    }

    struct Card: Identifiable, Hashable {
        var id: String
        var boardId: String
        var title: String
        var notes: String
        var status: String
        var priority: String
        var assignee: String?
        var sessionKey: String?
        var updatedAt: Double?
        var archived: Bool
        var tags: [String]
        var comments: [Comment]
        var commentCount: Int
        var attemptCount: Int
        var failureCount: Int
    }

    struct SessionTile: Identifiable, Hashable {
        var id: String { key }
        var key: String
        var title: String
        var agentId: String
        var runState: String
        var reason: String
        var prSummary: String?
    }

    struct SessionsColumn: Identifiable, Hashable {
        var id: String
        var label: String
        var description: String
        var sessions: [SessionTile]
    }

    let client: any GatewayClient
    let account: GatewayAccount
    let bots: [Bot]

    var boards: [Board] = []
    var cards: [Card] = []
    var statuses: [String] = ["backlog", "todo", "in_progress", "review", "blocked", "done"]
    var selectedBoardId: String = "__all__"
    var selectedStatus: String = "all"
    var searchText = ""
    var showArchived = false

    // Sessions board state
    var sessionsColumns: [SessionsColumn] = []
    var sessionsLoading = false

    // Status & UI state
    var loading = false
    var pluginDisabled = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    // Sheets
    var showNewCardSheet = false
    var showNewBoardSheet = false
    var selectedCard: Card?

    // Draft new card
    var draftTitle = ""
    var draftNotes = ""
    var draftStatus = "todo"
    var draftPriority = "normal"
    var draftAssignee = ""
    var draftBoardId = ""

    // Draft new board
    var draftBoardName = ""
    var draftBoardKind = "cards"
    var draftBoardDescription = ""

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.bots = bots
    }

    var selectedBoard: Board? {
        boards.first { $0.id == selectedBoardId }
    }

    var isSessionsBoardSelected: Bool {
        selectedBoard?.kind == "sessions"
    }

    var filteredCards: [Card] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cards.filter { c in
            if !showArchived && c.archived { return false }
            if selectedBoardId != "__all__" && c.boardId != selectedBoardId { return false }
            if selectedStatus != "all" && c.status.lowercased() != selectedStatus.lowercased() { return false }
            if !q.isEmpty {
                let hay = "\(c.title) \(c.notes) \(c.assignee ?? "") \(c.tags.joined(separator: " "))".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    func countForStatus(_ status: String) -> Int {
        cards.filter { c in
            if !showArchived && c.archived { return false }
            if selectedBoardId != "__all__" && c.boardId != selectedBoardId { return false }
            if status == "all" { return true }
            return c.status.lowercased() == status.lowercased()
        }.count
    }

    func load(refreshDiagnostics: Bool = false) async {
        loading = true
        errorMessage = nil
        pluginDisabled = false
        defer { loading = false }

        if refreshDiagnostics {
            _ = try? await client.call("workboard.cards.diagnostics.refresh", .object([:]), timeout: .seconds(12))
        }

        do {
            let res = try await client.call("workboard.cards.list", .object([:]), timeout: .seconds(15))
            applyCardsListPayload(res)
            if selectedBoard?.kind == "sessions" {
                await loadSessionsBoard(boardId: selectedBoardId)
            }
        } catch {
            let msg = OpenClawErrors.message(for: error)
            let lower = msg.lowercased()
            if lower.contains("unknown method") || lower.contains("not found") || lower.contains("disabled") || lower.contains("unavailable") || lower.contains("workboard") {
                pluginDisabled = true
            }
            errorMessage = msg
        }
    }

    func enableWorkboardPlugin() async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            _ = try await client.call("plugins.setEnabled", .object([
                "id": .string("workboard"),
                "enabled": .bool(true),
            ]), timeout: .seconds(20))
            banner = "Enabled Workboard plugin. Loading boards…"
            pluginDisabled = false
            try? await Task.sleep(for: .milliseconds(800))
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadSessionsBoard(boardId: String) async {
        sessionsLoading = true
        defer { sessionsLoading = false }
        do {
            let res = try await client.call("workboard.sessionsBoard.read", .object([
                "boardId": .string(boardId),
                "view": .object(["includeAll": .bool(true)]),
            ]), timeout: .seconds(15))
            let rawCols = res["columns"]?.array ?? res["board"]?["columns"]?.array ?? []
            sessionsColumns = rawCols.compactMap { col in
                guard let id = col["id"]?.string, !id.isEmpty else { return nil }
                let label = col["label"]?.string ?? id
                let desc = col["description"]?.string ?? ""
                let rawSessions = col["sessions"]?.array ?? col["items"]?.array ?? []
                let tiles: [SessionTile] = rawSessions.compactMap { s in
                    guard let key = s["key"]?.string ?? s["sessionKey"]?.string, !key.isEmpty else { return nil }
                    let title = s["label"]?.string ?? s["derivedTitle"]?.string ?? key
                    let agentId = s["agentId"]?.string ?? "main"
                    let run = s["run"]?.string ?? s["status"]?.string ?? "idle"
                    let reason = s["reason"]?.string ?? ""
                    let prs = s["pullRequests"]?.array ?? []
                    let prText: String? = prs.isEmpty ? nil : prs.compactMap { pr -> String? in
                        guard let num = pr["number"]?.int else { return nil }
                        let st = pr["state"]?.string ?? ""
                        return st.isEmpty ? "#\(num)" : "#\(num) (\(st))"
                    }.joined(separator: ", ")
                    return SessionTile(key: key, title: title, agentId: agentId, runState: run, reason: reason, prSummary: prText)
                }
                return SessionsColumn(id: id, label: label, description: desc, sessions: tiles)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func moveSession(_ sessionKey: String, toColumn columnId: String) async {
        guard selectedBoard?.kind == "sessions" else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.call("workboard.sessionsBoard.move", .object([
                "boardId": .string(selectedBoardId),
                "sessionKey": .string(sessionKey),
                "columnId": .string(columnId),
            ]), timeout: .seconds(12))
            banner = "Moved session to column."
            await loadSessionsBoard(boardId: selectedBoardId)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func createBoard() async {
        let name = draftBoardName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let slug = name.lowercased()
                .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let id = slug.isEmpty ? "board-\(UUID().uuidString.prefix(6).lowercased())" : slug
            var params: [String: JSONValue] = [
                "id": .string(id),
                "name": .string(name),
                "kind": .string(draftBoardKind),
            ]
            let desc = draftBoardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            if !desc.isEmpty { params["description"] = .string(desc) }
            _ = try await client.call("workboard.boards.upsert", .object(params), timeout: .seconds(15))
            draftBoardName = ""
            draftBoardDescription = ""
            showNewBoardSheet = false
            banner = "Created board \"\(name)\"."
            await load()
            selectedBoardId = id
            if draftBoardKind == "sessions" {
                await loadSessionsBoard(boardId: id)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func createCard() async {
        let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var params: [String: JSONValue] = [
                "title": .string(title),
                "status": .string(draftStatus),
                "priority": .string(draftPriority),
            ]
            let notes = draftNotes.trimmingCharacters(in: .whitespacesAndNewlines)
            if !notes.isEmpty { params["notes"] = .string(notes) }
            let assignee = draftAssignee.trimmingCharacters(in: .whitespacesAndNewlines)
            if !assignee.isEmpty { params["agentId"] = .string(assignee) }
            let bId = !draftBoardId.isEmpty ? draftBoardId : (selectedBoardId != "__all__" ? selectedBoardId : (boards.first(where: { $0.kind != "sessions" })?.id ?? ""))
            if !bId.isEmpty { params["boardId"] = .string(bId) }
            _ = try await client.call("workboard.cards.create", .object(params), timeout: .seconds(15))
            draftTitle = ""
            draftNotes = ""
            showNewCardSheet = false
            banner = "Created card \"\(title)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func dispatchReady() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var params: [String: JSONValue] = [:]
            if selectedBoardId != "__all__" { params["boardId"] = .string(selectedBoardId) }
            let res = try await client.call("workboard.cards.dispatch", .object(params), timeout: .seconds(25))
            let dispatched = res["dispatched"]?.int ?? res["started"]?.array?.count ?? res["count"]?.int ?? 0
            banner = dispatched > 0 ? "Dispatched \(dispatched) ready card(s)." : "Dispatch checked (no ready cards started)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func startCard(_ card: Card) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.call("workboard.cards.start", .object(["id": .string(card.id)]), timeout: .seconds(25))
            banner = "Started \"\(card.title)\"."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func moveCard(_ card: Card, toStatus status: String) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var params: [String: JSONValue] = [
                "id": .string(card.id),
                "status": .string(status),
            ]
            if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
            _ = try await client.call("workboard.cards.move", .object(params), timeout: .seconds(15))
            banner = "Moved \"\(card.title)\" to \(Self.statusLabel(status))."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func updateCard(_ card: Card, title: String, notes: String, priority: String, assignee: String) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var patch: [String: JSONValue] = [
                "title": .string(title.trimmingCharacters(in: .whitespacesAndNewlines)),
                "notes": .string(notes),
                "priority": .string(priority),
            ]
            let a = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
            patch["agentId"] = a.isEmpty ? .null : .string(a)
            var params: [String: JSONValue] = [
                "id": .string(card.id),
                "patch": .object(patch),
            ]
            if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
            _ = try await client.call("workboard.cards.update", .object(params), timeout: .seconds(15))
            banner = "Saved card edits."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func addComment(to card: Card, body: String) async {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.call("workboard.cards.comment", .object([
                "id": .string(card.id),
                "body": .string(trimmed),
            ]), timeout: .seconds(15))
            banner = "Added comment."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func archiveCard(_ card: Card, archived: Bool) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var params: [String: JSONValue] = [
                "id": .string(card.id),
                "archived": .bool(archived),
            ]
            if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
            _ = try await client.call("workboard.cards.archive", .object(params), timeout: .seconds(15))
            banner = archived ? "Archived card." : "Restored card."
            selectedCard = nil
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func deleteCard(_ card: Card) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var params: [String: JSONValue] = ["id": .string(card.id)]
            if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
            _ = try await client.call("workboard.cards.delete", .object(params), timeout: .seconds(15))
            banner = "Deleted card."
            selectedCard = nil
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyCardsListPayload(_ res: JSONValue) {
        let rawBoards = res["boards"]?.array ?? []
        boards = rawBoards.compactMap { b in
            guard let id = b["id"]?.string, !id.isEmpty else { return nil }
            let name = b["name"]?.string ?? id
            let kind = b["kind"]?.string ?? "cards"
            let desc = b["description"]?.string ?? ""
            let archived = b["archived"]?.bool ?? false
            let color = b["color"]?.string ?? b["appearance"]?["color"]?.string
            return Board(id: id, name: name, kind: kind, description: desc, archived: archived, color: color)
        }

        if let rawStatuses = res["statuses"]?.array {
            let parsed = rawStatuses.compactMap { $0.string ?? $0["id"]?.string }
            if !parsed.isEmpty { statuses = parsed }
        }

        let rawCards = res["cards"]?.array ?? []
        cards = rawCards.compactMap { c in
            guard let id = c["id"]?.string, !id.isEmpty else { return nil }
            let boardId = c["boardId"]?.string ?? ""
            let title = c["title"]?.string ?? id
            let notes = c["notes"]?.string ?? c["description"]?.string ?? ""
            let status = c["status"]?.string ?? "todo"
            let priority = c["priority"]?.string ?? "normal"
            let assignee = c["agentId"]?.string ?? c["assignee"]?.string
            let sessionKey = c["sessionKey"]?.string ?? c["metadata"]?["sessionKey"]?.string
            let updatedAt = c["updatedAt"]?.double
            let archived = c["archived"]?.bool ?? false
            let tags = (c["tags"]?.array ?? []).compactMap(\.string)
            let rawComments = c["comments"]?.array ?? []
            let comments: [Comment] = rawComments.enumerated().compactMap { idx, cm in
                let body = cm["body"]?.string ?? cm["text"]?.string ?? ""
                guard !body.isEmpty else { return nil }
                let cid = cm["id"]?.string ?? "\(id)-c-\(idx)"
                let author = cm["author"]?.string ?? cm["actor"]?.string ?? "agent"
                let created = cm["createdAt"]?.string
                return Comment(id: cid, author: author, body: body, createdAt: created)
            }
            let commentCount = c["commentCount"]?.int ?? comments.count
            let attempts = c["attemptCount"]?.int ?? c["attempts"]?.int ?? 0
            let failures = c["failureCount"]?.int ?? c["failures"]?.int ?? 0
            return Card(
                id: id,
                boardId: boardId,
                title: title,
                notes: notes,
                status: status,
                priority: priority,
                assignee: assignee,
                sessionKey: sessionKey,
                updatedAt: updatedAt,
                archived: archived,
                tags: tags,
                comments: comments,
                commentCount: commentCount,
                attemptCount: attempts,
                failureCount: failures
            )
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "all": "All"
        case "backlog": "Backlog"
        case "todo": "To Do"
        case "in_progress", "in-progress", "active": "In Progress"
        case "review": "Review"
        case "blocked": "Blocked"
        case "scheduled": "Scheduled"
        case "done", "completed": "Done"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func statusTint(_ status: String) -> Color {
        switch status.lowercased() {
        case "in_progress", "in-progress", "active": .blue
        case "review": .purple
        case "blocked": .red
        case "done", "completed": .green
        case "scheduled": .orange
        default: Color.hqLabel2
        }
    }
}

struct OpenClawWorkboardView: View {
    @Bindable var model: OpenClawWorkboardModel

    var body: some View {
        List {
            if let banner = model.banner {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(banner)
                            .font(Font.hqSystem(.footnote))
                    }
                }
            }

            if model.pluginDisabled {
                Section("Workboard Plugin") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Workboard is bundled with OpenClaw but disabled on this gateway.")
                            .font(Font.hqSystem(.subheadline))
                        Text("Enable the Workboard plugin to manage Kanban cards, agent dispatch, and rule-based Sessions boards.")
                            .font(Font.hqSystem(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                        Button {
                            Task { await model.enableWorkboardPlugin() }
                        } label: {
                            Label(model.busy ? "Enabling…" : "Enable Workboard Plugin", systemImage: "power.circle.fill")
                        }
                        .disabled(model.busy)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                if let err = model.errorMessage {
                    Section {
                        Text(err)
                            .font(Font.hqSystem(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                boardControlsSection

                if model.isSessionsBoardSelected {
                    sessionsBoardSections
                } else {
                    cardsBoardSections
                }
            }
        }
        .hqGroupedPage()
        .searchable(text: $model.searchText, prompt: "Filter cards")
        .refreshable { await model.load(refreshDiagnostics: true) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.load(refreshDiagnostics: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.loading)
            }
        }
        .sheet(isPresented: $model.showNewCardSheet) {
            OpenClawNewWorkboardCardSheet(model: model)
        }
        .sheet(isPresented: $model.showNewBoardSheet) {
            OpenClawNewWorkboardBoardSheet(model: model)
        }
        .sheet(item: $model.selectedCard) { card in
            OpenClawWorkboardCardDetailSheet(model: model, card: card)
        }
    }

    @ViewBuilder
    private var boardControlsSection: some View {
        let activeBoards = model.boards.filter { !$0.archived }
        let activeCount = model.cards.filter { !$0.archived }.count
        Section {
            Picker("Board", selection: $model.selectedBoardId) {
                Text("All Cards Boards (\(activeCount))").tag("__all__")
                ForEach(activeBoards) { board in
                    let suffix = board.kind == "sessions" ? " (Sessions)" : ""
                    Text("\(board.name)\(suffix)").tag(board.id)
                }
            }
            .onChange(of: model.selectedBoardId) { _, next in
                if model.boards.first(where: { $0.id == next })?.kind == "sessions" {
                    Task { await model.loadSessionsBoard(boardId: next) }
                }
            }

            HStack(spacing: 12) {
                Button {
                    model.draftBoardId = model.selectedBoardId == "__all__" ? "" : model.selectedBoardId
                    model.showNewCardSheet = true
                } label: {
                    Label("New Card", systemImage: "plus.rectangle.on.rectangle")
                }
                .disabled(model.busy || model.isSessionsBoardSelected)

                Spacer()

                Button {
                    model.showNewBoardSheet = true
                } label: {
                    Label("New Board", systemImage: "rectangle.stack.badge.plus")
                }
                .disabled(model.busy)
            }

            if !model.isSessionsBoardSelected {
                Button {
                    Task { await model.dispatchReady() }
                } label: {
                    Label(model.busy ? "Dispatching…" : "Dispatch Ready Cards", systemImage: "paperplane.fill")
                }
                .disabled(model.busy)
            }
        }
    }

    @ViewBuilder
    private var cardsBoardSections: some View {
        Section("Columns") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    statusChip("all", label: "All", count: model.countForStatus("all"))
                    ForEach(model.statuses, id: \.self) { st in
                        statusChip(st, label: OpenClawWorkboardModel.statusLabel(st), count: model.countForStatus(st))
                    }
                }
                .padding(.vertical, 4)
            }
            Toggle("Show Archived", isOn: $model.showArchived)
        }

        Section("Cards (\(model.filteredCards.count))") {
            if model.loading && model.cards.isEmpty {
                ProgressView("Loading workboard…")
            } else if model.filteredCards.isEmpty {
                Text("No cards match the current filter.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.filteredCards) { card in
                    cardRow(card)
                }
            }
        }
    }

    private func cardRow(_ card: OpenClawWorkboardModel.Card) -> some View {
        Button {
            model.selectedCard = card
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(card.title)
                        .font(Font.hqSystem(.body, weight: .medium))
                        .foregroundStyle(Color.hqLabel)
                    Spacer()
                    Text(OpenClawWorkboardModel.statusLabel(card.status))
                        .font(Font.hqSystem(.caption, weight: .semibold))
                        .foregroundStyle(OpenClawWorkboardModel.statusTint(card.status))
                }
                if !card.notes.isEmpty {
                    Text(card.notes)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                }
                cardMetaRow(card)
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private func cardMetaRow(_ card: OpenClawWorkboardModel.Card) -> some View {
        HStack(spacing: 10) {
            if let assignee = card.assignee, !assignee.isEmpty {
                Label(assignee, systemImage: "person.fill")
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
            if card.priority != "normal" && !card.priority.isEmpty {
                let urgent = card.priority == "high" || card.priority == "urgent"
                Text(card.priority.uppercased())
                    .font(Font.hqSystem(.caption, weight: .semibold))
                    .foregroundStyle(urgent ? Color.hqOrange : Color.hqLabel2)
            }
            if card.commentCount > 0 {
                Label("\(card.commentCount)", systemImage: "bubble.left")
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
            if card.failureCount > 0 {
                Label("\(card.failureCount) failed", systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqRed)
            }
        }
    }

    @ViewBuilder
    private var sessionsBoardSections: some View {
        if model.sessionsLoading && model.sessionsColumns.isEmpty {
            Section {
                ProgressView("Loading sessions board…")
            }
        } else if model.sessionsColumns.isEmpty {
            Section {
                Text("No columns configured on this Sessions board.")
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            ForEach(model.sessionsColumns) { col in
                Section("\(col.label) (\(col.sessions.count))") {
                    if col.sessions.isEmpty {
                        Text(col.description.isEmpty ? "No sessions in this column." : col.description)
                            .font(Font.hqSystem(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(col.sessions) { tile in
                            sessionTileRow(tile, in: col)
                        }
                    }
                }
            }
        }
    }

    private func sessionTileRow(_ tile: OpenClawWorkboardModel.SessionTile, in col: OpenClawWorkboardModel.SessionsColumn) -> some View {
        let isRunning = tile.runState == "active" || tile.runState == "running"
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(tile.title)
                    .font(Font.hqSystem(.body, weight: .medium))
                Spacer()
                Text(tile.runState)
                    .font(Font.hqSystem(.caption, weight: .semibold))
                    .foregroundStyle(isRunning ? Color.accentColor : Color.hqLabel2)
            }
            HStack(spacing: 8) {
                Text(tile.agentId)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                if let pr = tile.prSummary {
                    Text(pr)
                        .font(Font.hqSystem(.caption))
                        .foregroundStyle(.purple)
                }
            }
            if !tile.reason.isEmpty {
                Text(tile.reason)
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .contextMenu {
            ForEach(model.sessionsColumns.filter { $0.id != col.id }) { target in
                Button("Move to \(target.label)") {
                    Task { await model.moveSession(tile.key, toColumn: target.id) }
                }
            }
        }
    }

    private func statusChip(_ id: String, label: String, count: Int) -> some View {
        let selected = model.selectedStatus == id
        return Button {
            model.selectedStatus = id
        } label: {
            Text("\(label) (\(count))")
                .font(Font.hqSystem(.caption, weight: selected ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(selected ? Color.accentColor.opacity(0.18) : Color.hqLabel2.opacity(0.12))
                .foregroundStyle(selected ? Color.accentColor : Color.hqLabel)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct OpenClawNewWorkboardCardSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Card") {
                    TextField("Title", text: $model.draftTitle)
                    TextField("Notes / Spec", text: $model.draftNotes, axis: .vertical)
                        .lineLimit(3...8)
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
                        Text("Low").tag("low")
                        Text("Normal").tag("normal")
                        Text("High").tag("high")
                        Text("Urgent").tag("urgent")
                    }
                    TextField("Agent ID (optional)", text: $model.draftAssignee)
                        .autocorrectionDisabled()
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

private struct OpenClawNewWorkboardBoardSheet: View {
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

private struct OpenClawWorkboardCardDetailSheet: View {
    @Bindable var model: OpenClawWorkboardModel
    let card: OpenClawWorkboardModel.Card
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var notes: String
    @State private var priority: String
    @State private var assignee: String
    @State private var newComment = ""

    init(model: OpenClawWorkboardModel, card: OpenClawWorkboardModel.Card) {
        self.model = model
        self.card = card
        _title = State(initialValue: card.title)
        _notes = State(initialValue: card.notes)
        _priority = State(initialValue: card.priority)
        _assignee = State(initialValue: card.assignee ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Actions") {
                    Button {
                        Task { await model.startCard(card) }
                    } label: {
                        Label("Start / Run Card on Agent", systemImage: "play.fill")
                    }
                    .disabled(model.busy)

                    Picker("Move Column", selection: Binding(
                        get: { card.status },
                        set: { next in Task { await model.moveCard(card, toStatus: next) } }
                    )) {
                        ForEach(model.statuses, id: \.self) { st in
                            Text(OpenClawWorkboardModel.statusLabel(st)).tag(st)
                        }
                    }
                }

                Section("Details") {
                    TextField("Title", text: $title)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...10)
                    Picker("Priority", selection: $priority) {
                        Text("Low").tag("low")
                        Text("Normal").tag("normal")
                        Text("High").tag("high")
                        Text("Urgent").tag("urgent")
                    }
                    TextField("Agent ID", text: $assignee)
                        .autocorrectionDisabled()
                    Button("Save Changes") {
                        Task { await model.updateCard(card, title: title, notes: notes, priority: priority, assignee: assignee) }
                    }
                    .disabled(model.busy)
                }

                if let key = card.sessionKey, !key.isEmpty {
                    Section("Linked Session") {
                        Text(key)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }

                Section("Comments (\(card.comments.count))") {
                    ForEach(card.comments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(comment.author)
                                .font(Font.hqSystem(.caption, weight: .semibold))
                                .foregroundStyle(Color.hqLabel2)
                            Text(comment.body)
                                .font(Font.hqSystem(.footnote))
                        }
                    }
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

                Section {
                    Button(card.archived ? "Unarchive Card" : "Archive Card") {
                        Task { await model.archiveCard(card, archived: !card.archived) }
                    }
                    .disabled(model.busy)

                    Button("Delete Card", role: .destructive) {
                        Task { await model.deleteCard(card) }
                    }
                    .disabled(model.busy)
                }
            }
            .hqGroupedPage()
            .navigationTitle("Card")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
