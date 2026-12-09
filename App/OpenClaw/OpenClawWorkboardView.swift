// OpenClaw-native Workboard (Kanban Cards & Sessions Boards) backed by the bundled OpenClaw `workboard` plugin
// (`workboard.boards.*`, `workboard.cards.*`, `workboard.sessionsBoard.*`, `plugins.setEnabled`, and live
// `plugin.workboard.changed` WS updates).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawWorkboardScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawWorkboardModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Workboard", identifier: "openclaw.workboard.page", OpenClawWorkboardView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load(refreshDiagnostics: true) } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawWorkboardModel {
    typealias Board = OpenClawWorkboardSupport.BoardSummary
    typealias Comment = OpenClawWorkboardSupport.CardComment
    typealias Card = OpenClawWorkboardSupport.Card
    typealias SessionTile = OpenClawWorkboardSupport.SessionTile
    typealias SessionsColumn = OpenClawWorkboardSupport.SessionsColumn

    enum AttentionFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case failures = "Failed"
        case missingProof = "No Proof"
        var id: String { rawValue }
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored let bots: [Bot]

    var boards: [Board] = []
    var cards: [Card] = []
    var statuses: [String] = OpenClawWorkboardSupport.canonicalStatuses
    var selectedBoardId: String = "__all__"
    var selectedStatus: String = "all"
    var selectedPriority: String = "all"
    var selectedAgentFilter: String = "all"
    var attentionFilter: AttentionFilter = .all
    var searchText = ""
    var showArchived = false
    var showArchivedBoards = false

    // Bulk multi-select
    var bulkMode = false
    var selectedBulkCardIds: Set<String> = []

    // Sessions board state
    var sessionsColumns: [SessionsColumn] = []
    var sessionsPeople: [(id: String, label: String)] = []
    var sessionsPeopleFilter: String = "__all__" // __all__ | __me__ | <profileId>
    var sessionsWarning: String?
    var sessionsAgentKey: String?
    var sessionsLoading = false

    // Status & UI state
    var loading = false
    var pluginDisabled = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    // Conflict recovery state
    var conflictServerCard: Card?

    // Sheets
    var showNewCardSheet = false
    var showNewBoardSheet = false
    var editingBoard: Board?
    var showSessionsColumnsSheet = false
    var selectedCard: Card?

    // Draft new card
    var draftTitle = ""
    var draftNotes = ""
    var draftStatus = "todo"
    var draftPriority = "normal"
    var draftAssignee = ""
    var draftLabels = ""
    var draftBoardId = ""

    // Draft new/edit board
    var draftBoardName = ""
    var draftBoardKind = "cards"
    var draftBoardDescription = ""
    var draftBoardColor = ""

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.bots = bots
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "plugins.setEnabled")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "workboard.cards.update")
    }

    var selectedBoard: Board? {
        boards.first { $0.id == selectedBoardId }
    }

    var isSessionsBoardSelected: Bool {
        selectedBoard?.kind == "sessions"
    }

    var visibleBoards: [Board] {
        showArchivedBoards ? boards : boards.filter { !$0.archived }
    }

    var availableAssignees: [String] {
        var set = Set(bots.map(\.id))
        for c in cards {
            if let a = c.assignee, !a.isEmpty { set.insert(a) }
        }
        return set.sorted()
    }

    var filteredCards: [Card] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return cards.filter { c in
            if !showArchived && c.archived { return false }
            if selectedBoardId != "__all__" && c.boardId != selectedBoardId { return false }
            if selectedStatus != "all" && c.status.lowercased() != selectedStatus.lowercased() { return false }
            if selectedPriority != "all" && c.priority.lowercased() != selectedPriority.lowercased() { return false }
            if selectedAgentFilter != "all" && (c.assignee ?? "") != selectedAgentFilter { return false }
            switch attentionFilter {
            case .all: break
            case .failures: if c.failureCount == 0 && c.diagnostics.isEmpty { return false }
            case .missingProof: if !c.proofs.isEmpty { return false }
            }
            if !q.isEmpty {
                let hay = "\(c.title) \(c.notes) \(c.assignee ?? "") \(c.labels.joined(separator: " "))".lowercased()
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

    func openSession(_ sessionKey: String, agentId: String? = nil) {
        guard !sessionKey.isEmpty else { return }
        NotificationHub.shared.openChat?(sessionKey, agentId)
    }

    // MARK: Loading

    func load(refreshDiagnostics: Bool = false) async {
        loading = true
        errorMessage = nil
        pluginDisabled = false
        defer { loading = false }

        if let h = handshake, h.isPopulated, !h.supportsMethod("workboard.cards.list") {
            pluginDisabled = true
            return
        }

        if refreshDiagnostics, canWrite {
            _ = try? await client.openClawNativeRequest("workboard.cards.diagnostics.refresh", params: .object([:]), timeout: .seconds(12))
        }

        do {
            let res = try await client.openClawNativeRequest("workboard.cards.list", params: .object([:]), timeout: .seconds(15))
            applyCardsListPayload(res)
            if selectedBoard?.kind == "sessions" {
                await loadSessionsBoard(boardId: selectedBoardId)
            }
        } catch {
            if OpenClawErrors.isUnknownMethod(error) || OpenClawErrors.code(for: error) == "PLUGIN_DISABLED" {
                pluginDisabled = true
            }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func enableWorkboardPlugin() async {
        guard isAdmin else {
            errorMessage = "Enabling the Workboard plugin requires operator.admin scope."
            return
        }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("plugins.setEnabled", params: .object([
                "pluginId": .string("workboard"),
                "enabled": .bool(true),
            ]), timeout: .seconds(25))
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
        sessionsWarning = nil
        defer { sessionsLoading = false }
        let involvingMe = (sessionsPeopleFilter == "__me__")
        let profileId: String? = (sessionsPeopleFilter != "__all__" && sessionsPeopleFilter != "__me__") ? sessionsPeopleFilter : nil
        let params = OpenClawWorkboardSupport.sessionsBoardReadParams(
            boardId: boardId,
            includePeople: true,
            involvingMe: involvingMe,
            involvingProfileId: profileId
        )
        do {
            let res = try await client.openClawNativeRequest("workboard.sessionsBoard.read", params: params, timeout: .seconds(15))
            let snap = OpenClawWorkboardSupport.parseSessionsBoard(res)
            sessionsColumns = snap.columns
            sessionsPeople = snap.people
            sessionsWarning = snap.warning
            sessionsAgentKey = snap.agentSessionKey
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func moveSession(_ sessionKey: String, toColumn columnId: String) async {
        guard selectedBoard?.kind == "sessions" else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("workboard.sessionsBoard.move", params: .object([
                "boardId": .string(selectedBoardId),
                "sessionKey": .string(sessionKey),
                "columnId": .string(columnId),
            ]), timeout: .seconds(15))
            let snap = OpenClawWorkboardSupport.parseSessionsBoard(res)
            if !snap.columns.isEmpty {
                sessionsColumns = snap.columns
                sessionsWarning = snap.warning
            } else {
                await loadSessionsBoard(boardId: selectedBoardId)
            }
            banner = "Moved session to column."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveSessionsBoardColumns(_ updatedColumns: [SessionsColumn]) async {
        guard selectedBoard?.kind == "sessions" else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        let colJSON: [JSONValue] = updatedColumns.map { col in
            var obj: [String: JSONValue] = [
                "id": .string(col.id),
                "label": .string(col.label),
            ]
            if !col.description.isEmpty { obj["description"] = .string(col.description) }
            if let c = col.color, !c.isEmpty { obj["color"] = .string(c) }
            return .object(obj)
        }
        do {
            _ = try await client.openClawNativeRequest("workboard.sessionsBoard.update", params: .object([
                "boardId": .string(selectedBoardId),
                "patch": .object(["columns": .array(colJSON)]),
            ]), timeout: .seconds(15))
            showSessionsColumnsSheet = false
            banner = "Updated Sessions board columns."
            await loadSessionsBoard(boardId: selectedBoardId)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Board CRUD

    func createBoard() async {
        let name = draftBoardName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        let existingIds = Set(boards.map(\.id))
        let id = OpenClawWorkboardSupport.uniqueBoardId(fromName: name, existingIds: existingIds)
        var params: [String: JSONValue] = [
            "id": .string(id),
            "name": .string(name),
            "kind": .string(draftBoardKind),
        ]
        let desc = draftBoardDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { params["description"] = .string(desc) }
        let color = draftBoardColor.trimmingCharacters(in: .whitespacesAndNewlines)
        if !color.isEmpty { params["color"] = .string(color) }
        do {
            _ = try await client.openClawNativeRequest("workboard.boards.upsert", params: .object(params), timeout: .seconds(15))
            let createdKind = draftBoardKind
            draftBoardName = ""
            draftBoardDescription = ""
            draftBoardColor = ""
            showNewBoardSheet = false
            banner = "Created board \"\(name)\"."
            await load()
            selectedBoardId = id
            if createdKind == "sessions" {
                await loadSessionsBoard(boardId: id)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func updateBoard(_ board: Board, name: String, description: String, color: String) async {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "id": .string(board.id),
            "name": .string(trimmedName),
            "description": .string(description.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        let trimmedColor = color.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedColor.isEmpty {
            params["clearAppearance"] = .bool(true)
        } else {
            params["color"] = .string(trimmedColor)
        }
        do {
            _ = try await client.openClawNativeRequest("workboard.boards.upsert", params: .object(params), timeout: .seconds(15))
            editingBoard = nil
            banner = "Updated board \"\(trimmedName)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func archiveBoard(_ board: Board, archived: Bool) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.boards.archive", params: .object([
                "id": .string(board.id),
                "archived": .bool(archived),
            ]), timeout: .seconds(15))
            editingBoard = nil
            if archived && selectedBoardId == board.id { selectedBoardId = "__all__" }
            banner = archived ? "Archived board \"\(board.name)\"." : "Restored board \"\(board.name)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func deleteBoard(_ board: Board) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.boards.delete", params: .object([
                "id": .string(board.id),
            ]), timeout: .seconds(15))
            editingBoard = nil
            if selectedBoardId == board.id { selectedBoardId = "__all__" }
            banner = "Deleted board \"\(board.name)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Card Actions

    func createCard() async {
        let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "title": .string(title),
            "status": .string(draftStatus),
            "priority": .string(draftPriority),
        ]
        let notes = draftNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { params["notes"] = .string(notes) }
        let assignee = draftAssignee.trimmingCharacters(in: .whitespacesAndNewlines)
        if !assignee.isEmpty { params["agentId"] = .string(assignee) }
        let parsedLabels = draftLabels.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if !parsedLabels.isEmpty { params["labels"] = .array(parsedLabels.map(JSONValue.string)) }
        let bId = !draftBoardId.isEmpty ? draftBoardId : (selectedBoardId != "__all__" ? selectedBoardId : (boards.first(where: { $0.kind != "sessions" && !$0.archived })?.id ?? ""))
        if !bId.isEmpty { params["boardId"] = .string(bId) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.create", params: .object(params), timeout: .seconds(15))
            draftTitle = ""
            draftNotes = ""
            draftLabels = ""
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
        var params: [String: JSONValue] = [:]
        if selectedBoardId != "__all__" { params["boardId"] = .string(selectedBoardId) }
        do {
            let res = try await client.openClawNativeRequest("workboard.cards.dispatch", params: .object(params), timeout: .seconds(30))
            banner = OpenClawWorkboardSupport.formatDispatchBanner(res)
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func canStartCard(_ card: Card) -> Bool {
        let st = card.status.lowercased()
        if st == "running" || st == "done" || st == "scheduled" || card.archived { return false }
        if card.hasClaim { return false }
        return true
    }

    func startCard(_ card: Card, provider: String? = nil, model: String? = nil) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = ["id": .string(card.id)]
        if let p = provider?.trimmingCharacters(in: .whitespacesAndNewlines), !p.isEmpty { params["provider"] = .string(p) }
        if let m = model?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty { params["model"] = .string(m) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.start", params: .object(params), timeout: .seconds(30))
            banner = "Started \"\(card.title)\"."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func stopCard(_ card: Card) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            if let key = card.sessionKey, !key.isEmpty {
                var abortParams: [String: JSONValue] = ["sessionKey": .string(key)]
                if let rid = card.runId, !rid.isEmpty { abortParams["runId"] = .string(rid) }
                _ = try? await client.openClawNativeRequest("chat.abort", params: .object(abortParams), timeout: .seconds(15))
            }
            var params: [String: JSONValue] = [
                "id": .string(card.id),
                "status": .string("review"),
            ]
            if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
            _ = try await client.openClawNativeRequest("workboard.cards.move", params: .object(params), timeout: .seconds(15))
            banner = "Stopped \"\(card.title)\" and moved to Review."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            handleCardMutationError(error)
        }
    }

    func moveCard(_ card: Card, toStatus status: String, forceOverwrite: Bool = false) async {
        busy = true
        errorMessage = nil
        conflictServerCard = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "id": .string(card.id),
            "status": .string(status),
        ]
        if !forceOverwrite, let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.move", params: .object(params), timeout: .seconds(15))
            banner = "Moved \"\(card.title)\" to \(Self.statusLabel(status))."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            handleCardMutationError(error)
        }
    }

    func updateCard(_ card: Card, title: String, notes: String, priority: String, assignee: String, labels: [String], forceOverwrite: Bool = false) async {
        busy = true
        errorMessage = nil
        conflictServerCard = nil
        defer { busy = false }
        var patch: [String: JSONValue] = [
            "title": .string(title.trimmingCharacters(in: .whitespacesAndNewlines)),
            "notes": .string(notes),
            "priority": .string(priority),
            "labels": .array(labels.map(JSONValue.string)),
        ]
        let a = assignee.trimmingCharacters(in: .whitespacesAndNewlines)
        patch["agentId"] = a.isEmpty ? .null : .string(a)
        var params: [String: JSONValue] = [
            "id": .string(card.id),
            "patch": .object(patch),
        ]
        if !forceOverwrite, let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.update", params: .object(params), timeout: .seconds(15))
            banner = "Saved card edits."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            handleCardMutationError(error)
        }
    }

    func addComment(to card: Card, body: String) async {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.comment", params: .object([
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

    func addProof(to card: Card, label: String, command: String, url: String, note: String) async {
        let trimmedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLabel.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "id": .string(card.id),
            "label": .string(trimmedLabel),
            "status": .string("passed"),
        ]
        let cmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cmd.isEmpty { params["command"] = .string(cmd) }
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !u.isEmpty { params["url"] = .string(u) }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !n.isEmpty { params["note"] = .string(n) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.proof", params: .object(params), timeout: .seconds(15))
            banner = "Added proof entry."
            await load()
            selectedCard = cards.first { $0.id == card.id }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func linkDependency(parentId: String, childId: String) async {
        guard !parentId.isEmpty, !childId.isEmpty, parentId != childId else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.linkDependency", params: .object([
                "parentId": .string(parentId),
                "childId": .string(childId),
            ]), timeout: .seconds(15))
            banner = "Linked card dependency."
            await load()
            if let sel = selectedCard { selectedCard = cards.first { $0.id == sel.id } }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func archiveCard(_ card: Card, archived: Bool) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "id": .string(card.id),
            "archived": .bool(archived),
        ]
        if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.archive", params: .object(params), timeout: .seconds(15))
            banner = archived ? "Archived card." : "Restored card."
            selectedCard = nil
            await load()
        } catch {
            handleCardMutationError(error)
        }
    }

    func deleteCard(_ card: Card) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = ["id": .string(card.id)]
        if let ts = card.updatedAt { params["expectedUpdatedAt"] = .number(ts) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.delete", params: .object(params), timeout: .seconds(15))
            banner = "Deleted card."
            selectedCard = nil
            await load()
        } catch {
            handleCardMutationError(error)
        }
    }

    func bulkMove(toStatus status: String) async {
        let ids = Array(selectedBulkCardIds)
        guard !ids.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.bulk", params: .object([
                "ids": .array(ids.map(JSONValue.string)),
                "patch": .object(["status": .string(status)]),
            ]), timeout: .seconds(20))
            banner = "Moved \(ids.count) card(s) to \(Self.statusLabel(status))."
            selectedBulkCardIds.removeAll()
            bulkMode = false
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func bulkArchive(_ archived: Bool) async {
        let ids = Array(selectedBulkCardIds)
        guard !ids.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.bulk", params: .object([
                "ids": .array(ids.map(JSONValue.string)),
                "archived": .bool(archived),
            ]), timeout: .seconds(20))
            banner = archived ? "Archived \(ids.count) card(s)." : "Restored \(ids.count) card(s)."
            selectedBulkCardIds.removeAll()
            bulkMode = false
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func handleCardMutationError(_ error: Error) {
        if OpenClawWorkboardSupport.isCardConflict(error) {
            conflictServerCard = OpenClawWorkboardSupport.conflictCard(from: error)
            errorMessage = "Card changed on the gateway while editing. Reload the latest version or overwrite."
        } else {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyCardsListPayload(_ res: JSONValue) {
        boards = OpenClawWorkboardSupport.parseBoards(res["boards"]?.array ?? [])
        if let rawStatuses = res["statuses"]?.array {
            let parsed = rawStatuses.compactMap { $0.string ?? $0["id"]?.string }
            if !parsed.isEmpty { statuses = parsed }
        }
        cards = (res["cards"]?.array ?? []).compactMap(OpenClawWorkboardSupport.parseCard)
        if let sel = selectedCard, let refreshed = cards.first(where: { $0.id == sel.id }) {
            selectedCard = refreshed
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "all": "All"
        case "triage": "Triage"
        case "backlog": "Backlog"
        case "todo": "To Do"
        case "scheduled": "Scheduled"
        case "ready": "Ready"
        case "running": "Running"
        case "review": "Review"
        case "blocked": "Blocked"
        case "done", "completed": "Done"
        default: status.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func statusTint(_ status: String) -> Color {
        switch status.lowercased() {
        case "triage": .teal
        case "ready": .cyan
        case "running": .blue
        case "review": .purple
        case "blocked": Color.hqRed
        case "done", "completed": Color.hqGreen
        case "scheduled": Color.hqOrange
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
                            .foregroundStyle(Color.hqGreen)
                        Text(banner)
                            .font(Font.hqSystem(.footnote))
                    }
                }
            }

            if model.pluginDisabled {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Workboard is bundled with OpenClaw but disabled on this gateway.")
                            .font(Font.hqSystem(.subheadline))
                        Text("Enable the Workboard plugin to manage Kanban cards, agent dispatch, and rule-based Sessions boards.")
                            .font(Font.hqSystem(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                        if model.isAdmin {
                            Button {
                                Task { await model.enableWorkboardPlugin() }
                            } label: {
                                Label(model.busy ? "Enabling…" : "Enable Workboard Plugin", systemImage: "power.circle.fill")
                            }
                            .disabled(model.busy)
                        } else {
                            Text("Enabling plugins requires operator.admin access.")
                                .font(Font.hqSystem(.caption))
                                .foregroundStyle(Color.hqOrange)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    HQSectionLabel { Text("Workboard Plugin") }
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
        .onOpenClawEvents(client: model.client, matching: ["plugin.workboard.changed"]) { _ in
            // Avoid interrupting active modal edits while keeping live updates responsive.
            if !model.showNewCardSheet && !model.showNewBoardSheet && model.editingBoard == nil && !model.showSessionsColumnsSheet {
                await model.load()
            }
        }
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
        .sheet(item: $model.editingBoard) { board in
            OpenClawEditWorkboardBoardSheet(model: model, board: board)
        }
        .sheet(isPresented: $model.showSessionsColumnsSheet) {
            OpenClawSessionsColumnsEditorSheet(model: model)
        }
        .sheet(item: $model.selectedCard) { card in
            OpenClawWorkboardCardDetailSheet(model: model, card: card)
        }
    }

    @ViewBuilder
    private var boardControlsSection: some View {
        let activeCount = model.cards.filter { !$0.archived }.count
        Section {
            Picker("Board", selection: $model.selectedBoardId) {
                Text("All Cards Boards (\(activeCount))").tag("__all__")
                ForEach(model.visibleBoards) { board in
                    let kindTag = board.kind == "sessions" ? " (Sessions)" : " (\(board.activeCount)/\(board.totalCount))"
                    let archTag = board.archived ? " [Archived]" : ""
                    Text("\(board.name)\(kindTag)\(archTag)").tag(board.id)
                }
            }
            .onChange(of: model.selectedBoardId) { _, next in
                model.selectedBulkCardIds.removeAll()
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
                .disabled(model.busy || model.isSessionsBoardSelected || !model.canWrite)

                Spacer()

                Button {
                    model.showNewBoardSheet = true
                } label: {
                    Label("New Board", systemImage: "rectangle.stack.badge.plus")
                }
                .disabled(model.busy || !model.canWrite)
            }

            if let board = model.selectedBoard, model.canWrite {
                HStack(spacing: 12) {
                    Button {
                        model.editingBoard = board
                    } label: {
                        Label("Edit Board", systemImage: "slider.horizontal.3")
                    }
                    .disabled(model.busy)

                    if board.kind == "sessions" {
                        Spacer()
                        Button {
                            model.showSessionsColumnsSheet = true
                        } label: {
                            Label("Edit Columns", systemImage: "rectangle.split.3x1")
                        }
                        .disabled(model.busy)
                    }
                }
            }

            if !model.isSessionsBoardSelected, model.canWrite {
                HStack(spacing: 12) {
                    Button {
                        Task { await model.dispatchReady() }
                    } label: {
                        Label(model.busy ? "Dispatching…" : "Dispatch Ready Cards", systemImage: "paperplane.fill")
                    }
                    .disabled(model.busy)

                    Spacer()

                    Button(model.bulkMode ? "Done Selecting" : "Bulk Select") {
                        model.bulkMode.toggle()
                        if !model.bulkMode { model.selectedBulkCardIds.removeAll() }
                    }
                    .font(Font.hqSystem(.footnote))
                }
            }
        }
    }

    @ViewBuilder
    private var cardsBoardSections: some View {
        Section("Filters") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    statusChip("all", label: "All", count: model.countForStatus("all"))
                    ForEach(model.statuses, id: \.self) { st in
                        statusChip(st, label: OpenClawWorkboardModel.statusLabel(st), count: model.countForStatus(st))
                    }
                }
                .padding(.vertical, 4)
            }

            Picker("Priority", selection: $model.selectedPriority) {
                Text("All Priorities").tag("all")
                ForEach(OpenClawWorkboardSupport.canonicalPriorities, id: \.self) { p in
                    Text(p.capitalized).tag(p)
                }
            }

            if !model.availableAssignees.isEmpty {
                Picker("Agent", selection: $model.selectedAgentFilter) {
                    Text("All Agents").tag("all")
                    ForEach(model.availableAssignees, id: \.self) { a in
                        Text(a).tag(a)
                    }
                }
            }

            HQSegmentedPicker(
                "Attention",
                options: OpenClawWorkboardModel.AttentionFilter.allCases.map { ($0.rawValue, $0) },
                selection: $model.attentionFilter
            )
            .labelsHidden()

            Toggle("Show Archived Cards", isOn: $model.showArchived)
            if model.boards.contains(where: \.archived) {
                Toggle("Show Archived Boards", isOn: $model.showArchivedBoards)
            }
        }

        if model.bulkMode && !model.selectedBulkCardIds.isEmpty {
            Section("Bulk Actions (\(model.selectedBulkCardIds.count) selected)") {
                HStack(spacing: 12) {
                    Menu("Move to…") {
                        ForEach(model.statuses, id: \.self) { st in
                            Button(OpenClawWorkboardModel.statusLabel(st)) {
                                Task { await model.bulkMove(toStatus: st) }
                            }
                        }
                    }
                    .disabled(model.busy)

                    Spacer()

                    Button("Archive") {
                        Task { await model.bulkArchive(true) }
                    }
                    .disabled(model.busy)

                    Button("Restore") {
                        Task { await model.bulkArchive(false) }
                    }
                    .disabled(model.busy)
                }
            }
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
        let isSelected = model.selectedBulkCardIds.contains(card.id)
        return Button {
            if model.bulkMode {
                if isSelected { model.selectedBulkCardIds.remove(card.id) }
                else { model.selectedBulkCardIds.insert(card.id) }
            } else {
                model.conflictServerCard = nil
                model.selectedCard = card
            }
        } label: {
            HStack(spacing: 10) {
                if model.bulkMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.hqTint : Color.hqLabel3)
                }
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
                    if !card.labels.isEmpty {
                        Text(card.labels.map { "#\($0)" }.joined(separator: " "))
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqTint)
                    }
                    cardMetaRow(card)
                }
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
            if card.attemptCount > 0 {
                Label("\(card.attemptCount) runs", systemImage: "arrow.triangle.2.circlepath")
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
            if card.failureCount > 0 {
                Label("\(card.failureCount) failed", systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqRed)
            }
            if card.archived {
                Text("ARCHIVED")
                    .font(Font.hqSystem(.caption2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
            }
        }
    }

    @ViewBuilder
    private var sessionsBoardSections: some View {
        Section("People Filter") {
            Picker("Show Sessions", selection: $model.sessionsPeopleFilter) {
                Text("Everyone").tag("__all__")
                Text("Involving Me").tag("__me__")
                ForEach(model.sessionsPeople, id: \.id) { p in
                    Text(p.label).tag(p.id)
                }
            }
            .onChange(of: model.sessionsPeopleFilter) { _, _ in
                Task { await model.loadSessionsBoard(boardId: model.selectedBoardId) }
            }

            if let warn = model.sessionsWarning {
                Label(warn, systemImage: "exclamationmark.triangle")
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqOrange)
            }

            if let agentKey = model.sessionsAgentKey {
                Button {
                    model.openSession(agentKey)
                } label: {
                    Label("Open Board Agent Session", systemImage: "bubble.left.and.text.bubble.right")
                }
            }
        }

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
        return Button {
            model.openSession(tile.key, agentId: tile.agentId)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(tile.title)
                        .font(Font.hqSystem(.body, weight: .medium))
                        .foregroundStyle(Color.hqLabel)
                    Spacer()
                    Text(tile.runState)
                        .font(Font.hqSystem(.caption, weight: .semibold))
                        .foregroundStyle(isRunning ? Color.hqTint : Color.hqLabel2)
                }
                if let headline = tile.headline {
                    Text(headline)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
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
                    if tile.source == "operator" {
                        Text("Pinned")
                            .font(Font.hqSystem(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqOrange)
                    }
                }
                if !tile.reason.isEmpty {
                    Text(tile.reason)
                        .font(Font.hqSystem(.caption))
                        .foregroundStyle(Color.hqLabel3)
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                model.openSession(tile.key, agentId: tile.agentId)
            } label: {
                Label("Open Session", systemImage: "bubble.left")
            }
            if model.canWrite {
                ForEach(model.sessionsColumns.filter { $0.id != col.id }) { target in
                    Button("Move to \(target.label)") {
                        Task { await model.moveSession(tile.key, toColumn: target.id) }
                    }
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
                .background(selected ? Color.hqTint.opacity(0.18) : Color.hqFill3)
                .foregroundStyle(selected ? Color.hqTint : Color.hqLabel)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
