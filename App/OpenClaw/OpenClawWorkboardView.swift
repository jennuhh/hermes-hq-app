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
        let page = MorePageController(title: OpenClawPageTitle.workboard, identifier: "openclaw.workboard.page", OpenClawWorkboardView(model: model))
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

    /// "Needs attention" in Filters: any of the ticked ones lets a card through (none ticked: every card).
    enum AttentionFilter: String, CaseIterable, Identifiable {
        case stale
        case missingProof
        case failures
        var id: String { rawValue }

        var title: String {
            switch self {
            case .stale: "No recent activity"
            case .missingProof: "Done without evidence"
            case .failures: "Failed runs"
            }
        }
    }

    enum BoardLayout: String { case columns, list }
    enum Density: String { case comfortable, compact }
    enum EmptyColumns: String { case show, collapse, hide }
    enum DonePeriod: String { case all, week }

    /// One line of a card's history (`events[]` on the card: `kind`, `at`, `toStatus`).
    struct CardEvent: Identifiable, Hashable {
        var id: String
        var kind: String
        var at: Double?
        var toStatus: String?
    }

    struct CardAttempt: Identifiable, Hashable {
        var id: String
        var status: String?
        var startedAt: Double?
    }

    /// What the card detail and the filters read from a card beyond `OpenClawWorkboardSupport.Card`.
    struct CardExtras: Hashable {
        var events: [CardEvent] = []
        var attempts: [CardAttempt] = []
        var stale = false
        var staleReason: String?
        var lastHeartbeatAt: Double?
        var workerLogs: [String] = []
        var artifactCount = 0
        var attachmentCount = 0
        var completedAt: Double?
    }

    struct SessionState: Equatable {
        var title: String
        var detail: String
        var tone: OCTone
        /// Worth a mark on the card (a plain linked session is not).
        var marks: Bool
    }

    struct ActiveFilter: Identifiable, Hashable {
        var id: String
        var label: String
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
    var attention: Set<AttentionFilter> = []
    var layout: BoardLayout = .columns
    var density: Density = .comfortable
    var emptyColumns: EmptyColumns = .collapse
    var donePeriod: DonePeriod = .all
    var extras: [String: CardExtras] = [:]
    var sessionChoices: [(key: String, label: String)] = []
    var searchText = ""
    var showArchived = false
    var showArchivedBoards = false

    // Bulk multi-select
    var bulkMode = false
    var selectedBulkCardIds: Set<String> = []

    // Sessions board state
    var sessionsColumns: [SessionsColumn] = []
    private var sessionsScope: (board: String, person: String)?
    private var sessionsRead: UUID?
    var sessionsReadError: String?
    var boardReadError: String?
    var sessionsPeople: [(id: String, label: String)] = []
    var sessionsPeopleFilter: String = "__all__" // __all__ | __me__ | <profileId>
    var sessionsWarning: String?
    var sessionsAgentKey: String?
    var sessionsLoading = false

    // Status & UI state
    private var boardRead: UUID?
    var loading: Bool { boardRead != nil }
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
    var draftTemplateId = ""
    var draftSessionKey = ""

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
        cardsMatching(status: selectedStatus)
    }

    private func cardsMatching(status: String) -> [Card] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let weekAgo = Date().timeIntervalSince1970 * 1000 - 7 * 24 * 3600 * 1000
        return cards.filter { c in
            if !passesBase(c) { return false }
            if status != "all" && c.status.lowercased() != status.lowercased() { return false }
            if !attention.isEmpty && !attention.contains(where: { needsAttention(c, $0) }) { return false }
            if donePeriod == .week, c.status.lowercased() == "done",
               let stamp = extras[c.id]?.completedAt ?? c.updatedAt, stamp < weekAgo { return false }
            if !q.isEmpty {
                let hay = "\(c.title) \(c.notes) \(c.assignee ?? "") \(c.labels.joined(separator: " "))".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    /// The board, archive, priority and agent filters (the ones every count on the page shares).
    private func passesBase(_ c: Card) -> Bool {
        if !showArchived && c.archived { return false }
        if selectedBoardId != "__all__" && c.boardId != selectedBoardId { return false }
        if selectedPriority != "all" && c.priority.lowercased() != selectedPriority.lowercased() { return false }
        if selectedAgentFilter != "all" && (c.assignee ?? "") != selectedAgentFilter { return false }
        return true
    }

    func needsAttention(_ c: Card, _ kind: AttentionFilter) -> Bool {
        switch kind {
        case .stale: return extras[c.id]?.stale == true
        case .missingProof: return isDoneWithoutEvidence(c)
        case .failures: return c.failureCount > 0 || !c.diagnostics.isEmpty
        }
    }

    /// The web's "Done without evidence": a finished card with no proof, artifact or attachment.
    func isDoneWithoutEvidence(_ c: Card) -> Bool {
        guard c.status.lowercased() == "done", c.proofs.isEmpty else { return false }
        let more = extras[c.id]
        return (more?.artifactCount ?? 0) == 0 && (more?.attachmentCount ?? 0) == 0
    }

    func attentionCount(_ kind: AttentionFilter) -> Int {
        cards.filter { passesBase($0) && needsAttention($0, kind) }.count
    }

    func countForStatus(_ status: String) -> Int {
        cardsMatching(status: status).count
    }

    func visibleSessions(in column: SessionsColumn) -> [OpenClawWorkboardSupport.SessionTile] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return column.sessions }
        return column.sessions.filter {
            "\($0.title) \($0.agentId) \($0.headline ?? "")".lowercased().contains(query)
        }
    }

    /// The columns (or groups) the board draws: the chosen status, or every status in the gateway's order, then any
    /// status a card carries that the list does not name.
    var boardStatuses: [String] {
        if selectedStatus != "all" { return [selectedStatus] }
        var out = statuses
        let known = Set(statuses.map { $0.lowercased() })
        var seen = Set<String>()
        for c in cards where !known.contains(c.status.lowercased()) && seen.insert(c.status.lowercased()).inserted {
            out.append(c.status)
        }
        return out
    }

    func agentName(_ id: String) -> String {
        bots.first { $0.id == id }?.name ?? id
    }

    func sessionState(_ card: Card) -> SessionState {
        let run = (card.executionStatus ?? "").lowercased()
        if extras[card.id]?.stale == true {
            return SessionState(title: "Stale", detail: "No recent session activity", tone: .warn, marks: true)
        }
        guard let key = card.sessionKey, !key.isEmpty else {
            return SessionState(title: "No session", detail: "Start or link a session", tone: .neutral,
                                marks: card.status.lowercased() == "ready")
        }
        if card.status.lowercased() == "running" || run == "running" || run == "active" {
            return SessionState(title: "Running", detail: "Active run in progress", tone: .ok, marks: true)
        }
        switch run {
        case "failed", "killed", "timeout":
            return SessionState(title: "Failed", detail: "Open the session to review the failure", tone: .bad, marks: true)
        case "done", "succeeded", "completed":
            return SessionState(title: "Completed", detail: "Run completed", tone: .ok, marks: true)
        case "stopped", "cancelled":
            return SessionState(title: "Stopped", detail: "The run was stopped", tone: .neutral, marks: true)
        case "queued":
            return SessionState(title: "Queued", detail: "Waiting for an agent", tone: .neutral, marks: true)
        default:
            return SessionState(title: "Linked", detail: "No active run", tone: .neutral, marks: false)
        }
    }

    // MARK: Filters

    var activeFilters: [ActiveFilter] {
        var out: [ActiveFilter] = []
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { out.append(ActiveFilter(id: "query", label: "Search: \u{201C}\(q)\u{201D}")) }
        if isSessionsBoardSelected {
            if sessionsPeopleFilter == "__me__" {
                out.append(ActiveFilter(id: "people", label: "Show sessions: Involving me"))
            } else if sessionsPeopleFilter != "__all__" {
                let name = sessionsPeople.first { $0.id == sessionsPeopleFilter }?.label ?? sessionsPeopleFilter
                out.append(ActiveFilter(id: "people", label: "Show sessions: \(name)"))
            }
            return out
        }
        if selectedAgentFilter != "all" { out.append(ActiveFilter(id: "agent", label: "Agent: \(agentName(selectedAgentFilter))")) }
        if selectedPriority != "all" { out.append(ActiveFilter(id: "priority", label: "Priority: \(selectedPriority.capitalized)")) }
        for kind in AttentionFilter.allCases where attention.contains(kind) {
            out.append(ActiveFilter(id: "attention.\(kind.rawValue)", label: "Needs attention: \(kind.title)"))
        }
        if donePeriod == .week { out.append(ActiveFilter(id: "done", label: "Done cards: Last 7 days")) }
        if showArchived { out.append(ActiveFilter(id: "archived", label: "Include archived")) }
        return out
    }

    /// The number beside "Filters" (the search has its own field).
    var filterCount: Int { activeFilters.filter { $0.id != "query" }.count }

    func clearFilter(_ id: String) {
        switch id {
        case "query": searchText = ""
        case "people": sessionsPeopleFilter = "__all__"
        case "agent": selectedAgentFilter = "all"
        case "priority": selectedPriority = "all"
        case "done": donePeriod = .all
        case "archived": showArchived = false
        default:
            if let kind = AttentionFilter.allCases.first(where: { "attention.\($0.rawValue)" == id }) { attention.remove(kind) }
        }
    }

    func clearFilters() {
        searchText = ""
        if isSessionsBoardSelected {
            sessionsPeopleFilter = "__all__"
            return
        }
        selectedAgentFilter = "all"
        selectedPriority = "all"
        attention.removeAll()
        donePeriod = .all
        showArchived = false
    }

    // MARK: View choices, kept per board

    private func prefsKey(_ field: String) -> String { "openclaw.workboard.\(field).\(selectedBoardId)" }

    /// Layout, density, empty columns and the Done period, as one value the page watches to save them.
    var viewChoices: String { "\(layout.rawValue)|\(density.rawValue)|\(emptyColumns.rawValue)|\(donePeriod.rawValue)" }

    func loadViewChoices() {
        let store = UserDefaults.standard
        layout = store.string(forKey: prefsKey("layout")).flatMap(BoardLayout.init(rawValue:)) ?? .columns
        density = store.string(forKey: prefsKey("density")).flatMap(Density.init(rawValue:)) ?? .comfortable
        emptyColumns = store.string(forKey: prefsKey("emptyColumns")).flatMap(EmptyColumns.init(rawValue:)) ?? .collapse
        donePeriod = store.string(forKey: prefsKey("donePeriod")).flatMap(DonePeriod.init(rawValue:)) ?? .all
    }

    func saveViewChoices() {
        let store = UserDefaults.standard
        store.set(layout.rawValue, forKey: prefsKey("layout"))
        store.set(density.rawValue, forKey: prefsKey("density"))
        store.set(emptyColumns.rawValue, forKey: prefsKey("emptyColumns"))
        store.set(donePeriod.rawValue, forKey: prefsKey("donePeriod"))
    }

    func beginNewCard(status: String? = nil) {
        draftBoardId = selectedBoardId == "__all__" ? "" : selectedBoardId
        if let status { draftStatus = status }
        showNewCardSheet = true
    }

    func toggleBulk(_ card: Card) {
        if selectedBulkCardIds.contains(card.id) { selectedBulkCardIds.remove(card.id) } else { selectedBulkCardIds.insert(card.id) }
    }

    func handleDrop(_ token: String, onStatus status: String) {
        guard canWrite, token.hasPrefix("card:") else { return }
        let id = String(token.dropFirst(5))
        guard let card = cards.first(where: { $0.id == id }), card.status.lowercased() != status.lowercased() else { return }
        Task { await moveCard(card, toStatus: status) }
    }

    func handleDrop(_ token: String, onColumn columnId: String) {
        guard canWrite, token.hasPrefix("session:") else { return }
        let key = String(token.dropFirst(8))
        guard !sessionsColumns.contains(where: { $0.id == columnId && $0.sessions.contains { $0.key == key } }) else { return }
        Task { await moveSession(key, toColumn: columnId) }
    }

    /// Sessions a new card can be handed to (`sessions.list`), read once when the New card sheet opens.
    func loadSessionChoices() async {
        guard sessionChoices.isEmpty,
              let res = try? await client.openClawNativeRequest("sessions.list", params: .object([
                  "rowMode": .string("compact"), "limit": .number(30), "includeDerivedTitles": true,
              ]), timeout: .seconds(10)) else { return }
        sessionChoices = (res["sessions"]?.array ?? []).compactMap { s in
            guard let key = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]) else { return nil }
            return (key: key, label: OpenClawActivitySupport.sessionTitle(s, key: key))
        }
    }

    func openSession(_ sessionKey: String, agentId: String? = nil) {
        guard !sessionKey.isEmpty else { return }
        NotificationHub.shared.openChat?(sessionKey, agentId)
    }

    // MARK: Loading

    func load(refreshDiagnostics: Bool = false) async {
        let id = UUID()
        boardRead = id
        errorMessage = nil
        boardReadError = nil
        pluginDisabled = false
        defer { if boardRead == id { boardRead = nil } }

        if let h = handshake, h.isPopulated, !h.supportsMethod("workboard.cards.list") {
            pluginDisabled = true
            return
        }

        if refreshDiagnostics, canWrite {
            _ = try? await client.openClawNativeRequest("workboard.cards.diagnostics.refresh", params: .object([:]), timeout: .seconds(12))
        }

        do {
            let res = try await client.openClawNativeRequest("workboard.cards.list", params: .object([:]), timeout: .seconds(15))
            guard boardRead == id, !Task.isCancelled else { return }
            guard res["cards"]?.array != nil, res["boards"]?.array != nil else {
                throw MenusError("OpenClaw returned an incomplete workboard. Try refreshing.")
            }
            applyCardsListPayload(res)
            if selectedBoard?.kind == "sessions" {
                await loadSessionsBoard(boardId: selectedBoardId)
            }
        } catch {
            guard boardRead == id, !Task.isCancelled else { return }
            if OpenClawErrors.isUnknownMethod(error) || OpenClawErrors.code(for: error) == "PLUGIN_DISABLED" {
                pluginDisabled = true
            } else {
                boardReadError = OpenClawErrors.message(for: error)
            }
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
        guard selectedBoardId == boardId else { return }
        let id = UUID()
        sessionsRead = id
        sessionsLoading = true
        sessionsReadError = nil
        sessionsWarning = nil
        let person = sessionsPeopleFilter
        if sessionsScope?.board != boardId { sessionsPeople = [] }
        if sessionsScope?.board != boardId || sessionsScope?.person != person {
            sessionsColumns = []
            sessionsAgentKey = nil
            sessionsScope = (boardId, sessionsPeopleFilter)
        }
        defer { if sessionsRead == id { sessionsLoading = false } }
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
            guard sessionsRead == id, selectedBoardId == boardId, sessionsPeopleFilter == person, !Task.isCancelled else { return }
            let snap = OpenClawWorkboardSupport.parseSessionsBoard(res)
            guard (res["board"]?["id"]?.string ?? boardId) == boardId, res["sessions"]?.array != nil, !snap.columns.isEmpty else {
                throw MenusError("OpenClaw returned an incomplete Sessions board. Try refreshing.")
            }
            sessionsColumns = snap.columns
            sessionsPeople = snap.people
            sessionsWarning = snap.warning
            sessionsAgentKey = snap.agentSessionKey
        } catch {
            guard sessionsRead == id, selectedBoardId == boardId, sessionsPeopleFilter == person, !Task.isCancelled else { return }
            sessionsReadError = OpenClawErrors.message(for: error)
        }
    }

    func moveSession(_ sessionKey: String, toColumn columnId: String) async {
        guard let board = selectedBoard, board.kind == "sessions" else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.sessionsBoard.move", params: .object([
                "boardId": .string(board.id),
                "sessionKey": .string(sessionKey),
                "columnId": .string(columnId),
            ]), timeout: .seconds(15))
            guard selectedBoardId == board.id else { return }
            // move returns a fresh read with no view arguments. Respect the selected
            // person and restore the people picker with a scoped read.
            banner = "Moved session to column."
            await loadSessionsBoard(boardId: board.id)
        } catch {
            guard selectedBoardId == board.id else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveSessionsBoardColumns(_ updatedColumns: [SessionsColumn]) async {
        guard let board = selectedBoard, board.kind == "sessions" else { return }
        guard updatedColumns.allSatisfy({ column in
            (1...60).contains(column.label.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count) &&
                (1...400).contains(column.description.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count)
        }) else {
            errorMessage = "Each column needs a label of up to 60 characters and a description of up to 400."
            return
        }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("workboard.sessionsBoard.update", params: .object([
                "boardId": .string(board.id),
                "patch": .object(["columns": .array(updatedColumns.map(\.updatePayload))]),
            ]), timeout: .seconds(15))
            guard selectedBoardId == board.id else { return }
            showSessionsColumnsSheet = false
            banner = "Updated Sessions board columns."
            await loadSessionsBoard(boardId: board.id)
        } catch {
            guard selectedBoardId == board.id else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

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
        if !draftSessionKey.isEmpty { params["sessionKey"] = .string(draftSessionKey) }
        if !draftTemplateId.isEmpty { params["templateId"] = .string(draftTemplateId) }
        do {
            _ = try await client.openClawNativeRequest("workboard.cards.create", params: .object(params), timeout: .seconds(15))
            draftTitle = ""
            draftNotes = ""
            draftLabels = ""
            draftTemplateId = ""
            draftSessionKey = ""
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
            refreshOpenCard(card.id)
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
            refreshOpenCard(card.id)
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
            refreshOpenCard(card.id)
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
            refreshOpenCard(card.id)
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
            refreshOpenCard(card.id)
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
            refreshOpenCard(card.id)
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

    /// Keeps the open card current after a write, without opening a card that was closed (or never opened: a move
    /// from a board's context menu or a drag must not open the card's details).
    private func refreshOpenCard(_ id: String) {
        guard selectedCard?.id == id else { return }
        selectedCard = cards.first { $0.id == id }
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
        let rawCards = res["cards"]?.array ?? []
        cards = rawCards.compactMap(OpenClawWorkboardSupport.parseCard)
        var more: [String: CardExtras] = [:]
        for raw in rawCards {
            guard let id = raw["id"]?.string, !id.isEmpty else { continue }
            more[id] = Self.parseExtras(raw, id: id)
        }
        extras = more
        if selectedBoardId != "__all__" && selectedBoard == nil { selectedBoardId = "__all__" }
        selectedBulkCardIds.formIntersection(cards.map(\.id))
        if let sel = selectedCard { refreshOpenCard(sel.id) }
    }

    private static func parseExtras(_ raw: JSONValue, id: String) -> CardExtras {
        let meta = raw["metadata"]
        var out = CardExtras()
        out.events = (raw["events"]?.array ?? []).enumerated().compactMap { index, event in
            guard let kind = event["kind"]?.string, !kind.isEmpty else { return nil }
            return CardEvent(id: "\(id)-e-\(index)", kind: kind, at: event["at"]?.double, toStatus: RosterText.trimmed(event["toStatus"]))
        }
        out.attempts = (meta?["attempts"]?.array ?? []).enumerated().map { index, attempt in
            CardAttempt(id: "\(id)-a-\(index)", status: RosterText.trimmed(attempt["status"]), startedAt: attempt["startedAt"]?.double)
        }
        if let stale = meta?["stale"], stale.object != nil {
            out.stale = true
            out.staleReason = RosterText.trimmed(stale["reason"])
        }
        out.lastHeartbeatAt = meta?["claim"]?["lastHeartbeatAt"]?.double
        out.workerLogs = (meta?["workerLogs"]?.array ?? []).compactMap { log in
            guard let message = RosterText.trimmed(log["message"]) else { return nil }
            return "\(log["level"]?.string ?? "info"): \(message)"
        }
        out.artifactCount = meta?["artifacts"]?.array?.count ?? 0
        out.attachmentCount = meta?["attachments"]?.array?.count ?? 0
        out.completedAt = raw["completedAt"]?.double
        return out
    }

    static func eventLabel(_ event: CardEvent) -> String {
        switch event.kind {
        case "created": "Created"
        case "edited": "Edited"
        case "moved": event.toStatus.map { "Moved to \(statusLabel($0))" } ?? "Moved"
        case "linked": "Linked session"
        case "specified": "Specified"
        case "decomposed": "Decomposed"
        case "claimed": "Claimed"
        case "heartbeat": "Heartbeat"
        case "execution_updated": "Agent updated"
        case "attempt_started": "Attempt started"
        case "attempt_updated": "Attempt updated"
        case "comment_added": "Comment added"
        case "link_added": "Link added"
        case "proof_added": "Proof added"
        case "artifact_added": "Artifact added"
        case "attachment_added": "Attachment added"
        case "diagnostic": "Diagnostic"
        case "notification": "Notification"
        case "dispatch": "Dispatch"
        case "orchestration": "Orchestration"
        case "protocol_violation": "Protocol violation"
        case "archived": "Archived"
        case "unarchived": "Unarchived"
        case "stale": "Stale session"
        default: event.kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    static func statusLabel(_ status: String) -> String {
        switch status.lowercased() {
        case "all": "All"
        case "triage": "Triage"
        case "backlog": "Backlog"
        case "todo": "Todo"
        case "scheduled": "Scheduled"
        case "ready": "Ready"
        case "running": "Running"
        case "review": "Review"
        case "blocked": "Blocked"
        case "in_progress", "in-progress": "In progress"
        case "done", "completed": "Done"
        default: sentenceCase(status.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " "))
        }
    }

    /// "in review" as "In review": section names are sentence case in both looks (the look's small caps uppercase it).
    static func sentenceCase(_ words: String) -> String {
        let lower = words.lowercased()
        guard let first = lower.first else { return lower }
        return first.uppercased() + lower.dropFirst()
    }
}

// MARK: - Page

/// The Workboard page: the head (title, board, actions), the status tabs and filters, then the board itself as
/// columns in a wide pane and as stacked groups on a phone. A card opens beside the board in a wide pane and as a
/// sheet on a phone.
struct OpenClawWorkboardView: View {
    @Bindable var model: OpenClawWorkboardModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var searchOpen = false
    @State private var showFilters = false
    @State private var boardWidth: CGFloat = 0

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        content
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
            .sheet(item: sheetCard) { card in
                OpenClawWorkboardCardDetailSheet(model: model, card: card)
            }
    }

    /// The open card as a sheet: a phone only (a wide pane shows it beside the board).
    private var sheetCard: Binding<OpenClawWorkboardModel.Card?> {
        Binding(
            get: { wide ? nil : model.selectedCard },
            set: { if !wide { model.selectedCard = $0 } }
        )
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 0) {
            page
            if wide, let card = model.selectedCard {
                OpenClawWorkboardCardDetailView(model: model, card: card, panel: true) { model.selectedCard = nil }
                    .id(card.id)
                    .frame(width: dp(400))
                    .ocCardBack()
                    .padding(.trailing, OCLook.gutter(true))
                    .padding(.vertical, dp(20))
            }
        }
        .background(OCColor.page.ignoresSafeArea())
        .onOpenClawEvents(client: model.client, matching: ["plugin.workboard.changed"]) { _ in
            // Avoid interrupting active modal edits while keeping live updates responsive.
            if !model.showNewCardSheet && !model.showNewBoardSheet && model.editingBoard == nil && !model.showSessionsColumnsSheet {
                await model.load()
            }
        }
        .onChange(of: model.selectedBoardId) { _, next in
            model.selectedBulkCardIds.removeAll()
            model.loadViewChoices()
            if model.boards.first(where: { $0.id == next })?.kind == "sessions" {
                Task { await model.loadSessionsBoard(boardId: next) }
            }
        }
        .onChange(of: model.sessionsPeopleFilter) { _, _ in
            guard model.isSessionsBoardSelected else { return }
            Task { await model.loadSessionsBoard(boardId: model.selectedBoardId) }
        }
        .onChange(of: model.viewChoices) { _, _ in model.saveViewChoices() }
        .onAppear { model.loadViewChoices() }
        .toolbar {
            if !wide {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.load(refreshDiagnostics: true) }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.loading)
                    .accessibilityLabel("Refresh")
                    .ocBarGlyph()
                }
                .ocBarItem()
            }
            ToolbarItem(placement: .primaryAction) {
                WorkboardMoreMenu(model: model).ocBarGlyph()
            }
            .ocBarItem()
        }
    }

    private var page: some View {
        OCPage(maxWidth: .infinity) {
            WorkboardHead(model: model, wide: wide)
            if let banner = model.banner {
                OCNotice(banner, tone: .ok)
            }
            if model.pluginDisabled {
                disabledCard
            } else {
                if let err = model.boardReadError {
                    OCNotice(err, tone: .bad) {
                        Button("Try again") { Task { await model.load() } }.ocButton()
                    }
                }
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                toolsRow
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boardWidth = $0 }
                if searchOpen || !model.searchText.isEmpty {
                    OCSearchField(model.isSessionsBoardSelected ? "Filter sessions" : "Filter cards", text: $model.searchText)
                }
                if !model.activeFilters.isEmpty {
                    filterChips
                }
                if model.isSessionsBoardSelected {
                    WorkboardSessionsBoard(model: model, wide: wide, boardWidth: boardWidth)
                } else {
                    if model.bulkMode { WorkboardBulkBar(model: model) }
                    WorkboardCardsBoard(model: model, wide: wide, boardWidth: boardWidth)
                }
            }
        }
        .refreshable { await model.load(refreshDiagnostics: true) }
    }

    /// The gateway ships Workboard switched off: say so and offer to switch it on.
    private var disabledCard: some View {
        OCSection("Workboard plugin") {
            OCCard {
                Text("Workboard is bundled with OpenClaw but disabled on this gateway.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                OCHint("Enable the Workboard plugin to manage Kanban cards, agent dispatch, and rule-based Sessions boards.")
                if model.isAdmin {
                    Button {
                        Task { await model.enableWorkboardPlugin() }
                    } label: {
                        Label(model.busy ? "Enabling…" : "Enable Workboard plugin", systemImage: "power.circle.fill")
                    }
                    .ocButton(.primary)
                    .disabled(model.busy)
                } else {
                    Text("Enabling plugins requires operator.admin access.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }
            }
        }
    }

    // MARK: Tabs, search, filters

    @ViewBuilder private var toolsRow: some View {
        if model.isSessionsBoardSelected {
            HStack(spacing: dp(12)) {
                Text(sessionsSummary)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                searchButton
                filtersButton
            }
        } else if wide {
            HStack(spacing: dp(12)) {
                OCTabs(["all"] + model.statuses, selection: $model.selectedStatus, identifier: "openclaw.workboard.status") {
                    $0 == "all" ? "All" : OpenClawWorkboardModel.statusLabel($0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                searchButton
                WorkboardAgentMenu(model: model, bare: true)
                filtersButton
            }
        } else {
            HStack(spacing: dp(10)) {
                statusMenu
                Text(cardCountWords)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                Spacer(minLength: 0)
                searchButton
                filtersButton
            }
        }
    }

    private var cardCountWords: String {
        let count = model.filteredCards.count
        return count == 1 ? "1 card" : "\(count) cards"
    }

    private var sessionsSummary: String {
        let sessions = model.sessionsColumns.reduce(0) { $0 + model.visibleSessions(in: $1).count }
        let columns = model.sessionsColumns.count
        return "\(sessions) \(sessions == 1 ? "session" : "sessions") in \(columns) \(columns == 1 ? "column" : "columns")"
    }

    /// The status tabs folded into one menu on a phone ("All work", as on the web).
    private var statusMenu: some View {
        Menu {
            Picker("Status", selection: $model.selectedStatus) {
                Text("All work (\(model.countForStatus("all")))").tag("all")
                ForEach(model.statuses, id: \.self) { status in
                    Text("\(OpenClawWorkboardModel.statusLabel(status)) (\(model.countForStatus(status)))").tag(status)
                }
            }
        } label: {
            HStack(spacing: dp(6)) {
                Text(model.selectedStatus == "all" ? "All work" : OpenClawWorkboardModel.statusLabel(model.selectedStatus))
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(Font.hq(.caption2, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("openclaw.workboard.status")
    }

    private var searchButton: some View {
        Button {
            if searchOpen { model.searchText = "" }
            searchOpen.toggle()
        } label: {
            Image(systemName: "magnifyingglass")
                .font(Font.hq(.subheadline))
                .foregroundStyle(searchOpen || !model.searchText.isEmpty ? OCColor.accentText : Color.hqLabel2)
                .frame(minWidth: dp(32), minHeight: dp(32))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.isSessionsBoardSelected ? "Filter sessions" : "Filter cards")
    }

    private var filtersButton: some View {
        Button {
            showFilters = true
        } label: {
            HStack(spacing: dp(6)) {
                Image(systemName: "line.3.horizontal.decrease").accessibilityHidden(true)
                Text(model.filterCount > 0 ? "Filters · \(model.filterCount)" : "Filters").lineLimit(1)
            }
            .font(Font.hq(.footnote, weight: .medium))
            // The accent with the look off (iOS's tint on a control); grey in the look until a filter is on.
            .foregroundStyle(model.filterCount > 0 || !OCLook.on ? OCColor.accentText : Color.hqLabel2)
            .frame(minHeight: dp(32))
            .contentShape(Rectangle())
            .ocTapRoom(drawn: dp(32))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("openclaw.workboard.filters")
        .popover(isPresented: $showFilters) {
            WorkboardFiltersView(model: model, wide: wide)
        }
    }

    private var filterChips: some View {
        OCChipFlow {
            ForEach(model.activeFilters) { filter in
                Button {
                    model.clearFilter(filter.id)
                } label: {
                    OCChip(filter.label, systemImage: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove filter: \(filter.label)")
            }
            Button("Clear filters") {
                model.clearFilters()
                searchOpen = false
            }
            .buttonStyle(.plain)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
            .padding(.horizontal, dp(4))
            .padding(.vertical, dp(4))
        }
    }
}

// MARK: - Head

/// The board picker, then the board's actions: New board, Start agents and New card on a cards
/// board; Edit columns, Edit board and Open board agent on a sessions board.
private struct WorkboardHead: View {
    @Bindable var model: OpenClawWorkboardModel
    var wide: Bool

    var body: some View {
        if wide {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(12)) {
                    boardMenu
                    Spacer(minLength: dp(8))
                    actions(icons: false)
                    refresh
                }
                stacked
            }
        } else {
            stacked
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            HStack(spacing: dp(10)) {
                OCLabel("Board")
                Spacer(minLength: 0)
                boardMenu
            }
            HStack(spacing: dp(8)) {
                actions(icons: true)
                if wide { refresh }
            }
        }
    }

    private var boardWords: String {
        guard let board = model.selectedBoard else { return "All boards" }
        return board.name
    }

    private var boardDetail: String? {
        guard wide else { return nil }
        guard let board = model.selectedBoard else {
            let active = model.cards.filter { !$0.archived }.count
            return "\(active) active · \(model.cards.count) total"
        }
        if board.kind == "sessions" { return "Sessions board" }
        return "\(board.activeCount) active · \(board.totalCount) total"
    }

    private var boardMenu: some View {
        Menu {
            Picker("Board", selection: $model.selectedBoardId) {
                Text("All boards (\(model.cards.filter { !$0.archived }.count))").tag("__all__")
                ForEach(model.visibleBoards) { board in
                    let kind = board.kind == "sessions" ? "Sessions board" : "\(board.activeCount) active · \(board.totalCount) total"
                    Text("\(board.name) · \(kind)\(board.archived ? " · Archived" : "")").tag(board.id)
                }
            }
            if model.canWrite {
                Divider()
                Button {
                    model.showNewBoardSheet = true
                } label: {
                    Label("New board", systemImage: "plus")
                }
                .disabled(model.busy)
            }
        } label: {
            OCMenuLabel(text: boardDetail.map { "\(boardWords) · \($0)" } ?? boardWords, systemImage: "rectangle.split.3x1")
        }
        .accessibilityIdentifier("openclaw.workboard.board")
        .accessibilityLabel("Board, \(boardWords)")
    }

    @ViewBuilder private func actions(icons: Bool) -> some View {
        if model.isSessionsBoardSelected {
            if let board = model.selectedBoard, model.canWrite {
                Button {
                    model.showSessionsColumnsSheet = true
                } label: {
                    if icons { Image(systemName: "rectangle.split.3x1") } else { Label("Edit columns", systemImage: "rectangle.split.3x1") }
                }
                .ocButton(.secondary, iconOnly: icons)
                .disabled(model.busy || model.sessionsLoading || model.sessionsColumns.isEmpty)
                .accessibilityLabel("Edit columns")
                Button {
                    model.editingBoard = board
                } label: {
                    if icons { Image(systemName: "pencil") } else { Label("Edit board", systemImage: "pencil") }
                }
                .ocButton(.secondary, iconOnly: icons)
                .disabled(model.busy)
                .accessibilityLabel("Edit board")
            }
            Button {
                if let key = model.sessionsAgentKey { model.openSession(key) }
            } label: {
                Label("Open board agent", systemImage: "bubble.left")
            }
            .ocButton(.primary, fullWidth: icons)
            .disabled(model.sessionsAgentKey == nil)
        } else {
            Button {
                model.showNewBoardSheet = true
            } label: {
                Label("New board", systemImage: "plus")
            }
            .ocButton()
            .disabled(model.busy || !model.canWrite)
            if model.canWrite {
                Button {
                    Task { await model.dispatchReady() }
                } label: {
                    if icons { Image(systemName: "play") } else { Label(model.busy ? "Starting…" : "Start agents", systemImage: "play") }
                }
                .ocButton(.secondary, iconOnly: icons)
                .disabled(model.busy)
                .accessibilityLabel("Start agents")
            }
            Button {
                model.beginNewCard()
            } label: {
                Label("New card", systemImage: "plus")
            }
            .ocButton(.primary, fullWidth: icons)
            .disabled(model.busy || !model.canWrite)
            .accessibilityIdentifier("openclaw.workboard.newCard")
        }
    }

    private var refresh: some View {
        Button {
            Task { await model.load(refreshDiagnostics: true) }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .ocButton(.secondary, iconOnly: true)
        .disabled(model.loading)
        .accessibilityLabel("Refresh")
    }
}

/// The ••• menu: select cards, edit the board and its columns, and the two archive switches.
private struct WorkboardMoreMenu: View {
    @Bindable var model: OpenClawWorkboardModel

    var body: some View {
        Menu {
            if !model.isSessionsBoardSelected, model.canWrite, !model.pluginDisabled {
                Button {
                    model.bulkMode.toggle()
                    if !model.bulkMode { model.selectedBulkCardIds.removeAll() }
                } label: {
                    Label(model.bulkMode ? "Done selecting" : "Select cards", systemImage: "checkmark.circle")
                }
            }
            if let board = model.selectedBoard, model.canWrite {
                Button {
                    model.editingBoard = board
                } label: {
                    Label("Edit board", systemImage: "pencil")
                }
                .disabled(model.busy)
                if board.kind == "sessions" {
                    Button {
                        model.showSessionsColumnsSheet = true
                    } label: {
                        Label("Edit columns", systemImage: "rectangle.split.3x1")
                    }
                    .disabled(model.busy || model.sessionsLoading || model.sessionsColumns.isEmpty)
                }
            }
            Divider()
            Toggle("Show archived cards", isOn: $model.showArchived)
            if model.boards.contains(where: \.archived) {
                Toggle("Show archived boards", isOn: $model.showArchivedBoards)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("openclaw.workboard.more")
    }
}
