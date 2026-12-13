// OpenClaw-native Dashboards & Session Progress Cards (`sessions.list(hasBoard:true)`, `board.*`, `progressCard.*`,
// live `board.changed`/`board.command`/`progressCard.changed` WS updates, and isolated `OpenClawWidgetSurfaceView`).
// [openclaw-look] Two pages from the look kit: the gallery (cards, one per task with a dashboard) and the board it
// opens (tabs, widgets, permissions, the progress card; a side panel in a wide window).

import Charts
import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawDashboardsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawDashboardsModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.dashboards, identifier: "openclaw.dashboards.page", OpenClawDashboardsView(model: model))
        page.retained = [model]
        model.host = page
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawDashboardsModel {
    enum SortMode: String, CaseIterable, Identifiable {
        case recent = "Recently updated"
        case title = "Title A–Z"
        var id: String { rawValue }
    }

    struct DashboardSession: Identifiable, Hashable {
        var id: String { sessionKey }
        var sessionKey: String
        var title: String
        var agentId: String
        var author: String
        var status: String
        var updatedAtMs: Double
        var archived: Bool
        var lastMessagePreview: String = ""
    }

    struct BoardTab: Identifiable, Hashable {
        var id: String { tabId }
        var tabId: String
        var title: String
        var position: Int
        var chatDock: String
    }

    struct WidgetItem: Identifiable, Hashable {
        var id: String { "\(name)-\(instanceId ?? "r\(revision)")" }
        var name: String
        var tabId: String
        var title: String
        var contentKind: String
        var kindLabel: String?
        var pluginKind: String?
        var sizeW: Int
        var sizeH: Int
        var position: Int
        var grantState: String
        var revision: Int
        var instanceId: String?
        var declaredSummary: [String]
        var declaredTools: [String]
        var declaredNetOrigins: [String]
        var frameUrl: String?
        var viewTicket: String?
        var viewTicketTtlMs: Int?
        var viewGeneration: String?
        var sandboxUrl: String?
        var sandboxOrigin: String?
        var sandboxPort: Int?
        var props: JSONValue?
        var presentation: String?
        var heightMode: String?
        var blocks: [JSONValue] { props?["blocks"]?.array ?? [] }
    }

    struct ProgressStep: Identifiable, Hashable {
        var id: String { "\(index)-\(step)" }
        var index: Int
        var step: String
        var status: String // pending | in_progress | completed
    }

    struct ProgressCardState: Equatable {
        var revision: Int
        var updatedAtMs: Double
        var markdown: String
        var steps: [ProgressStep]
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    /// The gallery's page: an opened dashboard is pushed from it.
    @ObservationIgnored weak var host: UIViewController?

    /// What a gallery card draws above its name: read once per task from its board.
    struct GalleryPreview: Hashable {
        struct Stat: Hashable {
            var label: String
            var value: String
        }

        var title: String
        var text: String
        var widgetCount: Int
        var tabCount: Int
        /// The first tab's first two figures ("Days planned 6 / 9"), as the web's preview shows them.
        var stats: [Stat] = []
        /// The first tab's first chart, as bars (when it has no figures).
        var bars: [Double] = []
    }

    var previews: [String: GalleryPreview] = [:]
    private(set) var previewGeneration = 0
    private(set) var previewFailures: Set<String> = []
    @ObservationIgnored private var previewReads: [String: UUID] = [:]

    // Gallery discovery
    var sessions: [DashboardSession] = []
    var gallerySearch = ""
    var authorFilter = "all"
    var sortMode: SortMode = .recent
    var nextOffset: Int?
    var hasMoreSessions = false

    // Active session board
    var selectedSessionKey = ""
    var boardRevision = 0
    var tabs: [BoardTab] = []
    var selectedTabId = ""
    var widgets: [WidgetItem] = []
    /// Widgets the person folded away with "Hide widget" (a widget with a live view draws it unless it is here).
    var hiddenWidgetIds: Set<String> = []

    // Progress card for active session
    var progressCard: ProgressCardState?
    var progressCardSupported = true
    private var progressRead: UUID?
    var progressLoading: Bool { progressRead != nil }
    private(set) var progressError: String?
    private struct LinkedCard {
        var read: UUID?
        var card: ProgressCardState?
        var error: String?
    }
    private var linkedCards: [String: LinkedCard] = [:]
    var showEditProgressSheet = false
    var draftProgressMarkdown = ""

    // CRUD sheets
    var showNewTabSheet = false
    var draftTabTitle = ""
    var renamingTab: BoardTab?
    var renameTabTitle = ""
    var showAddWidgetSheet = false
    var draftWidgetName = ""
    var draftWidgetTitle = ""
    var draftWidgetHTML = ""

    var loading = false
    var loadingMore = false
    var galleryError: String?
    var boardError: String?
    private var boardRead: UUID?
    private var writing = false
    var busy: Bool { writing || boardRead != nil }
    var banner: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var canApproveWidgets: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.approvals", method: "board.widget.grant")
    }

    var canWriteBoard: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "board.update")
    }

    var selectedSession: DashboardSession? {
        sessions.first { $0.sessionKey == selectedSessionKey }
    }

    var availableAuthors: [String] {
        Array(Set(sessions.map(\.author).filter { !$0.isEmpty })).sorted()
    }

    var filteredSessions: [DashboardSession] {
        let q = gallerySearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = sessions.filter { s in
            if authorFilter != "all" && s.author != authorFilter { return false }
            if !q.isEmpty {
                let hay = "\(s.title) \(s.agentId) \(s.author) \(s.sessionKey) \(s.lastMessagePreview)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        switch sortMode {
        case .recent:
            return list.sorted { $0.updatedAtMs > $1.updatedAtMs }
        case .title:
            return list.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }

    var activeTabWidgets: [WidgetItem] {
        if selectedTabId.isEmpty || tabs.isEmpty { return widgets }
        return widgets.filter { $0.tabId == selectedTabId }
    }

    func openSelectedSessionInChat() {
        guard !selectedSessionKey.isEmpty else { return }
        NotificationHub.shared.openChat?(selectedSessionKey, selectedSession?.agentId)
    }

    func openSessionInChat(_ session: DashboardSession) {
        NotificationHub.shared.openChat?(session.sessionKey, session.agentId)
    }

    /// Opens one task's dashboard: the board page, pushed over the gallery.
    func openBoard(_ session: DashboardSession) {
        boardError = nil
        banner = nil
        errorMessage = nil
        if selectedSessionKey != session.sessionKey {
            selectedSessionKey = session.sessionKey
            boardRead = nil
            boardRevision = 0
            progressRead = nil
            progressError = nil
            linkedCards.removeAll()
            progressCardSupported = true
            draftProgressMarkdown = ""
            draftWidgetName = ""
            draftWidgetTitle = ""
            draftWidgetHTML = ""
            draftTabTitle = ""
            renameTabTitle = ""
            renamingTab = nil
            hiddenWidgetIds.removeAll()
            tabs = []
            widgets = []
            selectedTabId = ""
            progressCard = nil
        }
        Task { await reloadBoard() }
        let page = MorePageController(title: session.title, identifier: "openclaw.dashboards.board",
                                      OpenClawDashboardBoardView(model: self))
        page.retained = [self]
        page.keyRefresh = { [weak self] in Task { await self?.reloadBoard() } }
        host?.show(page, sender: nil)
    }

    func reloadBoard() async {
        guard !selectedSessionKey.isEmpty else { return }
        let key = selectedSessionKey
        async let progress: Void = loadProgressCard(sessionKey: key)
        await loadBoard(sessionKey: key)
        await progress
    }

    /// Keep only preview values. Live view tickets are short-lived and are fetched when opening a board.
    func loadPreview(for session: DashboardSession) async {
        let key = session.sessionKey
        // A cell can reappear while its cancelled read is still winding down.
        // Its new request supersedes that read and only the newest response may publish.
        guard !Task.isCancelled, previews[key] == nil else { return }
        let id = UUID()
        previewReads[key] = id
        previewFailures.remove(key)
        defer { if previewReads[key] == id { previewReads[key] = nil } }
        do {
            let snapshot = try await readBoard(sessionKey: key, agentId: session.agentId)
            guard previewReads[key] == id, !Task.isCancelled else { return }
            previews[key] = snapshot.preview
        } catch {
            guard previewReads[key] == id, !Task.isCancelled else { return }
            previewFailures.insert(key)
        }
    }

    func handleGalleryEvent(_ event: OpenClawServerEvent) async {
        guard event.name == "board.changed" else { return }
        guard let key = RosterText.trimmed(event.payload["sessionKey"]),
              let session = sessions.first(where: { Self.matches(.string(key), sessionKey: $0.sessionKey, agentId: $0.agentId) }) else {
            // A task may have acquired its first dashboard.
            await load()
            return
        }
        previewReads[session.id] = nil
        previews[session.id] = nil
        await loadPreview(for: session)
    }

    // MARK: Loading

    func load(appendSessions: Bool = false) async {
        guard !loading, !appendSessions || nextOffset != nil else { return }
        loading = true
        loadingMore = appendSessions
        galleryError = nil
        defer {
            loading = false
            loadingMore = false
        }

        var params: [String: JSONValue] = [
            "hasBoard": .bool(true),
            "archived": .string("all"),
            "rowMode": .string("compact"),
            "includeDerivedTitles": true,
            "includeLastMessage": true,
            "limit": .number(Double(appendSessions ? 50 : max(50, sessions.count))),
        ]
        if appendSessions, let off = nextOffset {
            params["offset"] = .number(Double(off))
        }

        do {
            let res = try await client.openClawNativeRequest("sessions.list", params: .object(params), timeout: .seconds(15))
            try Task.checkCancellation()
            guard let raw = res["sessions"]?.array else { throw MenusError("OpenClaw didn’t return a dashboard list.") }
            let fallback = OpenClawTranslation.agentId(fromSessionKey: client.openClawDefaultSessionKey)
            var seen: Set<String> = appendSessions ? Set(sessions.map(\.sessionKey)) : []
            let parsed: [DashboardSession] = raw.compactMap { row in
                guard let session = DashboardSession.parse(row, defaultAgentId: fallback),
                      seen.insert(session.id).inserted else { return nil }
                return session
            }
            let start = appendSessions ? nextOffset ?? 0 : 0
            let offset = res["nextOffset"]?.int ?? start + raw.count
            let more = res["hasMore"]?.bool ?? res["total"]?.int.map { offset < $0 } ?? false
            hasMoreSessions = more && offset > start
            nextOffset = hasMoreSessions ? offset : nil
            if appendSessions {
                sessions.append(contentsOf: parsed)
            } else {
                sessions = parsed
                previewReads.removeAll()
                previewFailures.removeAll()
                previews.removeAll()
                previewGeneration += 1
                if !availableAuthors.contains(authorFilter) { authorFilter = "all" }
            }

            // Gallery previews load on demand. Only opening a task should load its
            // full board and progress card or change the board selection.
        } catch {
            guard !Task.isCancelled else { return }
            galleryError = OpenClawErrors.message(for: error)
        }
    }

    private func readBoard(sessionKey: String, agentId: String?) async throws -> BoardSnapshot {
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        let reply = try await client.openClawNativeRequest("board.get", params: .object(params), timeout: .seconds(15))
        return try BoardSnapshot(reply, sessionKey: sessionKey, agentId: agentId)
    }

    func loadBoard(sessionKey: String) async {
        guard !sessionKey.isEmpty, sessionKey == selectedSessionKey else { return }
        let id = UUID()
        boardRead = id
        boardError = nil
        defer { if boardRead == id { boardRead = nil } }
        do {
            let snapshot = try await readBoard(sessionKey: sessionKey, agentId: selectedSession?.agentId)
            guard boardRead == id, sessionKey == selectedSessionKey, !Task.isCancelled else { return }
            applyBoardSnapshot(snapshot)
            boardRead = nil
            await refreshLinkedProgress()
        } catch {
            guard boardRead == id, sessionKey == selectedSessionKey, !Task.isCancelled else { return }
            boardError = OpenClawErrors.message(for: error)
        }
    }

    private func applyBoardSnapshot(_ snapshot: BoardSnapshot) {
        guard snapshot.revision >= boardRevision else { return }
        boardRevision = snapshot.revision
        tabs = snapshot.tabs
        widgets = snapshot.widgets
        previewReads[selectedSessionKey] = nil
        previewFailures.remove(selectedSessionKey)
        previews[selectedSessionKey] = snapshot.preview
        if !tabs.contains(where: { $0.tabId == selectedTabId }) {
            selectedTabId = snapshot.initialTabId
        }
    }

    /// Mutation replies omit view tickets. Only board.get can supply a usable live frame after a write.
    private func applyMutation(_ response: JSONValue, sessionKey: String) async throws {
        guard sessionKey == selectedSessionKey else { return }
        let snapshot = try BoardSnapshot(response, sessionKey: sessionKey, agentId: selectedSession?.agentId)
        if snapshot.revision < boardRevision { return }
        boardRead = nil
        applyBoardSnapshot(snapshot)
        if widgets.contains(where: { widget in
            (widget.grantState == "none" || widget.grantState == "granted") && widget.viewTicket == nil &&
                widget.blocks.isEmpty && widget.pluginKind != "session:website" && widget.pluginKind != "session:progress"
        }) {
            await loadBoard(sessionKey: sessionKey)
        } else {
            await refreshLinkedProgress()
        }
    }

    // MARK: Widget Grant & Board CRUD

    func grantWidget(_ widget: WidgetItem, allow: Bool) async {
        guard canApproveWidgets else {
            errorMessage = "Granting widget capabilities requires operator.approvals scope."
            return
        }
        let built = OpenClawDashboardsSupport.buildGrantParams(
            sessionKey: selectedSessionKey,
            agentId: selectedSession?.agentId,
            widgetName: widget.name,
            allow: allow,
            revision: widget.revision,
            instanceId: widget.instanceId
        )
        switch built {
        case .failure(let err):
            errorMessage = err.message
            return
        case .success(let params):
            let key = selectedSessionKey
            writing = true
            errorMessage = nil
            banner = nil
            defer { writing = false }
            do {
                let snap = try await client.openClawNativeRequest("board.widget.grant", params: params, timeout: .seconds(15))
                try await applyMutation(snap, sessionKey: key)
                guard key == selectedSessionKey else { return }
                banner = allow ? "Granted widget \"\(widget.title)\"." : "Rejected widget \"\(widget.title)\"."
            } catch {
                guard key == selectedSessionKey else { return }
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func applyBoardOps(_ ops: [JSONValue], successMessage: String) async {
        guard !selectedSessionKey.isEmpty, !ops.isEmpty else { return }
        let key = selectedSessionKey
        writing = true
        errorMessage = nil
        banner = nil
        defer { writing = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "ops": .array(ops),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        do {
            let snap = try await client.openClawNativeRequest("board.update", params: .object(params), timeout: .seconds(15))
            try await applyMutation(snap, sessionKey: key)
            guard key == selectedSessionKey else { return }
            banner = successMessage
        } catch {
            guard key == selectedSessionKey else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func createTab() async {
        let title = draftTabTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        let tabId = OpenClawDashboardsSupport.makeTabId(fromTitle: title, existing: Set(tabs.map(\.tabId)))
        let op: JSONValue = .object([
            "kind": .string("tab_create"),
            "tabId": .string(tabId),
            "title": .string(String(title.prefix(80))),
        ])
        let key = selectedSessionKey
        await applyBoardOps([op], successMessage: "Created tab \"\(title)\".")
        if key == selectedSessionKey && errorMessage == nil && tabs.contains(where: { $0.tabId == tabId }) {
            draftTabTitle = ""
            showNewTabSheet = false
            selectedTabId = tabId
        }
    }

    func renameTab(_ tab: BoardTab, newTitle: String) async {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let op: JSONValue = .object([
            "kind": .string("tab_update"),
            "tabId": .string(tab.tabId),
            "title": .string(String(trimmed.prefix(80))),
        ])
        let key = selectedSessionKey
        await applyBoardOps([op], successMessage: "Renamed tab to \"\(trimmed)\".")
        if key == selectedSessionKey && errorMessage == nil { renamingTab = nil }
    }

    func deleteTab(_ tab: BoardTab) async {
        let op: JSONValue = .object([
            "kind": .string("tab_delete"),
            "tabId": .string(tab.tabId),
        ])
        await applyBoardOps([op], successMessage: "Deleted tab \"\(tab.title)\".")
    }

    func moveWidget(_ widget: WidgetItem, toTab tabId: String) async {
        let op: JSONValue = .object([
            "kind": .string("widget_move"),
            "name": .string(widget.name),
            "tabId": .string(tabId),
        ])
        await applyBoardOps([op], successMessage: "Moved \"\(widget.title)\" to tab.")
    }

    func resizeWidget(_ widget: WidgetItem, sizeW: Int, sizeH: Int) async {
        let op: JSONValue = .object([
            "kind": .string("widget_resize"),
            "name": .string(widget.name),
            "sizeW": .number(Double(min(12, max(1, sizeW)))),
            "sizeH": .number(Double(min(20, max(1, sizeH)))),
        ])
        await applyBoardOps([op], successMessage: "Resized \"\(widget.title)\".")
    }

    func removeWidget(_ widget: WidgetItem) async {
        let op: JSONValue = .object([
            "kind": .string("widget_remove"),
            "name": .string(widget.name),
        ])
        await applyBoardOps([op], successMessage: "Removed widget \"\(widget.title)\".")
    }

    func putHTMLWidget() async {
        guard !selectedSessionKey.isEmpty else { return }
        let rawName = draftWidgetName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "[^a-z0-9._-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".-_"))
        let name = rawName.isEmpty ? "widget-\(UUID().uuidString.prefix(6).lowercased())" : String(rawName.prefix(64))
        let html = draftWidgetHTML.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !html.isEmpty else { return }
        let key = selectedSessionKey
        writing = true
        errorMessage = nil
        defer { writing = false }

        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "name": .string(name),
            "content": .object(["kind": .string("html"), "html": .string(html)]),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        let t = draftWidgetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { params["title"] = .string(String(t.prefix(80))) }
        if !selectedTabId.isEmpty {
            params["placement"] = .object(["tabId": .string(selectedTabId)])
        }
        do {
            let snap = try await client.openClawNativeRequest("board.widget.put", params: .object(params), timeout: .seconds(20))
            try await applyMutation(snap, sessionKey: key)
            guard key == selectedSessionKey else { return }
            draftWidgetName = ""
            draftWidgetTitle = ""
            draftWidgetHTML = ""
            showAddWidgetSheet = false
            banner = "Added widget \"\(t.isEmpty ? name : t)\"."
        } catch {
            guard key == selectedSessionKey else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Progress Card (`progressCard.{get,put,refresh}`)

    func loadProgressCard(sessionKey: String) async {
        guard !sessionKey.isEmpty, sessionKey == selectedSessionKey else { return }
        let id = UUID()
        progressRead = id
        progressError = nil
        defer { if progressRead == id { progressRead = nil } }
        if let h = handshake, h.isPopulated, !h.supportsMethod("progressCard.get") {
            progressCardSupported = false
            progressCard = nil
            return
        }
        do {
            let card = try await readProgress(sessionKey: sessionKey, agentId: selectedSession?.agentId)
            guard progressRead == id, sessionKey == selectedSessionKey, !Task.isCancelled else { return }
            progressCardSupported = true
            progressCard = card
        } catch {
            guard progressRead == id, sessionKey == selectedSessionKey, !Task.isCancelled else { return }
            if OpenClawErrors.isUnknownMethod(error) {
                progressCardSupported = false
                progressCard = nil
            } else {
                progressError = OpenClawErrors.message(for: error)
            }
        }
    }

    func refreshProgressCard() async {
        guard !selectedSessionKey.isEmpty else { return }
        let key = selectedSessionKey
        writing = true
        errorMessage = nil
        defer { writing = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "idempotencyKey": .string(UUID().uuidString),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        do {
            _ = try await client.openClawNativeRequest("progressCard.refresh", params: .object(params), timeout: .seconds(20))
            guard key == selectedSessionKey else { return }
            banner = "Requested Progress Card refresh."
            await loadProgressCard(sessionKey: selectedSessionKey)
        } catch {
            guard key == selectedSessionKey else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveProgressCardMarkdown() async {
        guard !selectedSessionKey.isEmpty else { return }
        let key = selectedSessionKey
        writing = true
        errorMessage = nil
        defer { writing = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "markdown": .string(draftProgressMarkdown),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        // progressCard.put replaces the entire card, even when editing just its notes.
        if let steps = progressCard?.steps, !steps.isEmpty {
            params["plan"] = .array(steps.map { ["step": .string($0.step), "status": .string($0.status)] })
        }
        if let rev = progressCard?.revision, rev >= 1 {
            params["expectedRevision"] = .number(Double(rev))
        }
        do {
            let res = try await client.openClawNativeRequest("progressCard.put", params: .object(params), timeout: .seconds(15))
            guard key == selectedSessionKey else { return }
            progressRead = nil
            progressCard = try Self.checkedProgress(res, sessionKey: key, agentId: selectedSession?.agentId)
            progressError = nil
            showEditProgressSheet = false
            banner = "Updated Progress Card."
        } catch {
            guard key == selectedSessionKey else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func readProgress(sessionKey: String, agentId: String?) async throws -> ProgressCardState? {
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        let reply = try await client.openClawNativeRequest("progressCard.get", params: .object(params), timeout: .seconds(12))
        return try Self.checkedProgress(reply, sessionKey: sessionKey, agentId: agentId)
    }

    private static func checkedProgress(_ reply: JSONValue, sessionKey: String, agentId: String?) throws -> ProgressCardState? {
        guard let card = reply["card"], card.isNull || card.object != nil,
              matches(card["sessionKey"], sessionKey: sessionKey, agentId: agentId) else {
            throw MenusError("OpenClaw didn’t return this dashboard’s progress. Try refreshing.")
        }
        return progressCardState(from: reply)
    }

    // A session:progress widget can point at a different task. Its state and events must
    // never replace the editable progress card for the board's own session.
    private func linkedKey(_ widget: WidgetItem) -> String? {
        guard widget.pluginKind == "session:progress",
              let key = RosterText.trimmed(widget.props?["sessionKey"]),
              !Self.matches(.string(key), sessionKey: selectedSessionKey, agentId: selectedSession?.agentId) else { return nil }
        return key
    }

    func linksOtherProgress(_ widget: WidgetItem) -> Bool { linkedKey(widget) != nil }

    func linkedProgress(for widget: WidgetItem) -> ProgressCardState? {
        linkedKey(widget).flatMap { linkedCards[$0]?.card }
    }

    func linkedProgressError(for widget: WidgetItem) -> String? {
        linkedKey(widget).flatMap { linkedCards[$0]?.error }
    }

    func linkedProgressLoading(for widget: WidgetItem) -> Bool {
        guard let key = linkedKey(widget) else { return false }
        return linkedCards[key] == nil || linkedCards[key]?.read != nil
    }

    private func linkedAgent(_ key: String) -> String {
        let fallback = selectedSession?.agentId ?? OpenClawTranslation.agentId(fromSessionKey: selectedSessionKey)
        return OpenClawTranslation.agentId(fromSessionKey: key, fallback: fallback)
    }

    private func refreshLinkedProgress() async {
        let keys = Set(widgets.compactMap { linkedKey($0) })
        linkedCards = linkedCards.filter { keys.contains($0.key) }
        guard !keys.isEmpty else { return }
        await withChildTasks(of: Void.self) { group in
            for (index, key) in keys.enumerated() {
                if index >= 4 { _ = await group.next() }
                guard !Task.isCancelled else { return }
                group.addTask { await self.readLinkedProgress(key) }
            }
        }
    }

    private func readLinkedProgress(_ key: String) async {
        guard widgets.contains(where: { linkedKey($0) == key }) else { return }
        let id = UUID()
        linkedCards[key] = LinkedCard(read: id, card: linkedCards[key]?.card)
        defer { if linkedCards[key]?.read == id { linkedCards[key]?.read = nil } }
        do {
            let card = try await readProgress(sessionKey: key, agentId: linkedAgent(key))
            guard linkedCards[key]?.read == id, !Task.isCancelled else { return }
            linkedCards[key]?.card = card
        } catch {
            guard linkedCards[key]?.read == id, !Task.isCancelled else { return }
            linkedCards[key] = LinkedCard(error: OpenClawErrors.message(for: error))
        }
    }

    func handleLiveEvent(_ event: OpenClawServerEvent) async {
        if event.name == "progressCard.changed", let key = RosterText.trimmed(event.payload["sessionKey"]),
           let target = linkedCards.keys.first(where: { Self.matches(.string(key), sessionKey: $0, agentId: linkedAgent($0)) }) {
            await readLinkedProgress(target)
            return
        }
        guard !selectedSessionKey.isEmpty,
              Self.matches(event.payload["sessionKey"], sessionKey: selectedSessionKey, agentId: selectedSession?.agentId) else { return }
        switch event.name {
        case "board.changed":
            await loadBoard(sessionKey: selectedSessionKey)
        case "board.command":
            if event.payload["command"]?["kind"]?.string == "focus_tab",
               let tabId = event.payload["command"]?["tabId"]?.string,
               tabs.contains(where: { $0.tabId == tabId }) {
                selectedTabId = tabId
            }
        case "progressCard.changed":
            await loadProgressCard(sessionKey: selectedSessionKey)
        default:
            break
        }
    }

    func widgetDescriptor(for w: WidgetItem) -> OpenClawWidgetDescriptor? {
        guard (w.grantState == "none" || w.grantState == "granted"),
              let frameUrl = w.frameUrl, !frameUrl.isEmpty,
              let ticket = w.viewTicket, !ticket.isEmpty else { return nil }
        return OpenClawWidgetDescriptor(
            sessionKey: selectedSessionKey,
            name: w.name,
            title: w.title,
            revision: w.revision,
            viewGeneration: w.viewGeneration,
            viewTicket: ticket,
            viewTicketTtlMs: w.viewTicketTtlMs,
            frameUrl: frameUrl,
            sandboxUrl: w.sandboxUrl,
            sandboxOrigin: w.sandboxOrigin,
            sandboxPort: w.sandboxPort,
            declaredSummary: w.declaredSummary
        )
    }
}


// MARK: - Gallery

/// The gallery: one card per task that saved a dashboard. The gallery is the picker; a card opens its board.
struct OpenClawDashboardsView: View {
    @Bindable var model: OpenClawDashboardsModel
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        OCPage(subtitle: "Dashboards saved by tasks.", actions: { countBadge }) {
            if let error = model.galleryError {
                OCNotice(error, tone: .bad) {
                    Button("Try again") { Task { await model.load() } }.ocButton()
                }
            }
            if model.sessions.isEmpty {
                if model.loading {
                    HQDelayedProgressView(label: "Loading dashboards…")
                } else if model.galleryError == nil {
                    OCEmpty("No dashboards yet", message: "Dashboards created in your tasks will appear here.",
                            systemImage: "square.grid.2x2")
                }
            } else {
                controls
                gallery
            }
        }
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["board.changed"]) { event in
            await model.handleGalleryEvent(event)
        }
    }

    @ViewBuilder private var countBadge: some View {
        if !model.sessions.isEmpty {
            let count = model.filteredSessions.count
            let total = model.sessions.count
            let loaded = total.formatted() + (model.hasMoreSessions ? "+" : "")
            let summary = count == total ? loaded : "\(count) of \(loaded)"
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                Text(summary)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.hqLabel)
                OCLabel(total == 1 ? "dashboard" : "dashboards")
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var authorTitle: String { model.authorFilter == "all" ? "All authors" : model.authorFilter }

    private var authorMenu: some View {
        OCFieldGroup("Author") {
            Menu {
                Picker("Author", selection: $model.authorFilter) {
                    Text("All authors").tag("all")
                    ForEach(model.availableAuthors, id: \.self) { author in
                        Text(author).tag(author)
                    }
                }
            } label: {
                OpenClawFillMenuLabel(text: authorTitle)
            }
            .accessibilityLabel("Author")
            .accessibilityValue(authorTitle)
        }
    }

    private var sortMenu: some View {
        OCFieldGroup("Sort") {
            Menu {
                Picker("Sort", selection: $model.sortMode) {
                    ForEach(OpenClawDashboardsModel.SortMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
            } label: {
                OpenClawFillMenuLabel(text: model.sortMode.rawValue)
            }
            .accessibilityLabel("Sort")
            .accessibilityValue(model.sortMode.rawValue)
        }
    }

    // A regular-width iPad split pane can still be too narrow for the search field beside both menus.
    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(alignment: .bottom, spacing: dp(12)) {
                    OCSearchField("Search dashboards…", text: $model.gallerySearch)
                        .frame(minWidth: dp(216), maxWidth: .infinity)
                    authorMenu.frame(width: dp(180))
                    sortMenu.frame(width: dp(180))
                }
            }
            VStack(alignment: .leading, spacing: dp(12)) {
                OCSearchField("Search dashboards…", text: $model.gallerySearch)
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: dp(10))) : AnyLayout(HStackLayout(alignment: .bottom, spacing: dp(10)))
                layout {
                    authorMenu.frame(maxWidth: .infinity, alignment: .leading)
                    sortMenu.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private var gallery: some View {
        let shown = model.filteredSessions
        if shown.isEmpty {
            OCEmpty("No matching dashboards", systemImage: "magnifyingglass") {
                Button("Clear filters") {
                    model.gallerySearch = ""
                    model.authorFilter = "all"
                }.ocButton()
            }
        } else {
            OCGrid(minimum: 280, spacing: 12) {
                ForEach(shown) { session in
                    Button {
                        model.openBoard(session)
                    } label: {
                        OpenClawDashboardGalleryCard(session: session, preview: model.previews[session.sessionKey],
                                                      failed: model.previewFailures.contains(session.sessionKey))
                    }
                    .ocPress()
                    .contextMenu {
                        Button {
                            model.openSessionInChat(session)
                        } label: {
                            Label("Open session", systemImage: "bubble.left.and.text.bubble.right")
                        }
                    }
                    .task(id: model.previewGeneration) { await model.loadPreview(for: session) }
                    .accessibilityIdentifier("openclaw.dashboards.card.\(session.sessionKey)")
                    .accessibilityLabel(cardLabel(session))
                    .accessibilityHint("Opens the dashboard")
                }
            }
        }
        if model.hasMoreSessions && model.nextOffset != nil {
            HStack {
                Spacer(minLength: 0)
                Button(model.loadingMore ? "Loading…" : "Load more") {
                    Task { await model.load(appendSessions: true) }
                }
                .ocButton(.ghost)
                .disabled(model.loading || model.loadingMore)
                Spacer(minLength: 0)
            }
        }
    }

    private func cardLabel(_ session: OpenClawDashboardsModel.DashboardSession) -> String {
        var words = "\(session.title), by \(session.author)"
        if session.status == "running" { words += ", live" }
        if session.updatedAtMs > 0 { words += ", updated \(OpenClawActivityWords.ago(session.updatedAtMs))" }
        if let preview = model.previews[session.id] {
            if !preview.title.isEmpty && preview.title != session.title { words += ", \(preview.title)" }
            if !preview.text.isEmpty { words += ", \(preview.text)" }
            for stat in preview.stats { words += ", \(stat.label), \(stat.value)" }
        } else if model.previewFailures.contains(session.id) {
            words += ", preview unavailable"
        }
        return words
    }
}

/// The green "done" strip and the red error line, above a dashboards page's content.
private struct OpenClawDashboardNotices: View {
    var model: OpenClawDashboardsModel

    var body: some View {
        if let banner = model.banner {
            OCNotice(banner, tone: .ok)
        }
        if let err = model.boardError {
            OCNotice(err, tone: .bad) {
                Button("Try again") { Task { await model.reloadBoard() } }.ocButton()
            }
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        }
    }
}

/// One gallery card: a cropped preview of the board, the task's name, who made it, when it last changed.
private struct OpenClawDashboardGalleryCard: View {
    var session: OpenClawDashboardsModel.DashboardSession
    var preview: OpenClawDashboardsModel.GalleryPreview?
    var failed: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let look = OCLook.on
        let inner = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            previewArea
                .frame(maxWidth: .infinity, minHeight: dp(96), alignment: .topLeading)
                .background(OCColor.inset, in: inner)
                .overlay { if look { inner.strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) } }
                .clipShape(inner)
                .padding([.horizontal, .top], dp(8))
            VStack(alignment: .leading, spacing: dp(6)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text(session.title)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if session.status == "running" {
                        OCChip("Live", tone: .ok, dot: true)
                    }
                    if session.archived {
                        OCChip("Archived")
                    }
                }
                HStack(spacing: dp(6)) {
                    OpenClawInitialFace(name: session.author, diameter: 18)
                    Text("By \(session.author)")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, dp(14))
            .padding(.top, dp(12))
            .padding(.bottom, look ? dp(12) : dp(4))
            // A hairline over the footer in the look; Native cards use room alone.
            if look { OCDivider() }
            HStack(spacing: dp(8)) {
                Text(session.updatedAtMs > 0 ? "Updated \(OpenClawActivityWords.ago(session.updatedAtMs))" : "Not updated yet")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, dp(14))
            .padding(.top, dp(8))
            .padding(.bottom, dp(look ? 8 : 12))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
        .contentShape(Rectangle())
    }

    @ViewBuilder private var previewArea: some View {
        if let preview {
            VStack(alignment: .leading, spacing: dp(6)) {
                if !preview.title.isEmpty && preview.title != session.title {
                    Text(preview.title)
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(2)
                }
                if !preview.text.isEmpty {
                    Text(preview.text)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !preview.stats.isEmpty {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(spacing: dp(8))) : AnyLayout(HStackLayout(spacing: dp(8)))
                    layout {
                        ForEach(preview.stats.indices, id: \.self) { i in
                            figure(preview.stats[i].label, preview.stats[i].value)
                        }
                    }
                } else if preview.bars.count >= 2 {
                    bars(preview.bars)
                } else {
                    // A board with no figures or chart on its first tab: what it holds.
                    HStack(spacing: dp(8)) {
                        figure("Widgets", preview.widgetCount.formatted())
                        figure("Tabs", preview.tabCount.formatted())
                    }
                }
            }
            .padding(dp(12))
        } else if failed {
            Label("Preview unavailable", systemImage: "square.grid.2x2")
                .font(OCLook.rowNote)
                .foregroundStyle(Color.hqLabel2)
                .frame(maxWidth: .infinity, minHeight: dp(96))
        } else {
            HQDelayedProgressView(label: "Loading preview…")
                .frame(maxWidth: .infinity, minHeight: dp(96))
        }
    }
}

extension OpenClawDashboardGalleryCard {
    /// A figure in the preview: a small grey name over the number (sentence case in both looks, as the web's preview).
    fileprivate func figure(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(label)
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(Font.hq(.subheadline, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, dp(10))
        .padding(.vertical, dp(8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.small, fill: OCColor.card)
        .accessibilityElement(children: .combine)
    }

    /// The first chart as plain bars in the accent.
    fileprivate func bars(_ values: [Double]) -> some View {
        Chart {
            RuleMark(y: .value("Zero", 0))
                .foregroundStyle(OCColor.divider)
            ForEach(values.indices, id: \.self) { i in
                BarMark(x: .value("Position", String(i)), y: .value("Value", values[i]), width: .ratio(0.72))
                    .cornerRadius(dp(2))
                    .foregroundStyle(values[i] < 0 ? Color.hqLabel2 : OCColor.accent)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(height: dp(44))
        .accessibilityHidden(true)
    }
}

/// A menu's label that fills its column (Author and Sort stand as two equal halves under the search field).
private struct OpenClawFillMenuLabel: View {
    var text: String

    var body: some View {
        HStack(spacing: dp(6)) {
            Text(text).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .font(Font.hq(.subheadline))
        .foregroundStyle(Color.hqLabel)
        .padding(.horizontal, dp(12))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 28 : 44))
        .ocFieldBack()
        .contentShape(Rectangle())
    }
}

// MARK: - Board

/// One task's dashboard: the thin top line, the board's tabs, its widgets, and the progress card (in a side panel
/// when the window is wide).
struct OpenClawDashboardBoardView: View {
    @Bindable var model: OpenClawDashboardsModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var focus = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showPanel = false
    @State private var panelTab = "progress"

    var body: some View {
        GeometryReader { bounds in
            let wide = sizeClass == .regular && !typeSize.isAccessibilitySize && bounds.size.width >= dp(740)
            HStack(spacing: 0) {
                board(wide: wide, columns: wide && bounds.size.width - (showPanel && !focus ? dp(312) : 0) >= dp(688))
                if wide && showPanel && !focus {
                    Rectangle().fill(OCColor.divider).frame(width: HQShape.hairline)
                    sidePanel.frame(width: dp(312))
                }
            }
        }
        .background(OCColor.page.ignoresSafeArea())
        .onOpenClawEvents(client: model.client, matching: ["board.changed", "board.command", "progressCard.changed"]) { ev in
            await model.handleLiveEvent(ev)
        }
        .modifier(OpenClawDashboardSheets(model: model))
    }

    private func board(wide: Bool, columns: Bool) -> some View {
        OCPage(maxWidth: .infinity) {
            OpenClawDashboardNotices(model: model)
            topLine(wide: wide)
            if !model.tabs.isEmpty { tabRow(wide: columns) }
            widgets(wide: columns)
            if model.progressCardSupported && !focus && !(wide && showPanel)
                && !model.widgets.contains(where: {
                    $0.pluginKind == "session:progress" && !model.linksOtherProgress($0)
                        && ($0.grantState == "none" || $0.grantState == "granted")
                }) {
                OpenClawDashboardProgressCard(model: model)
            }
        }
        .refreshable { await model.reloadBoard() }
    }

    // MARK: Top line

    private var session: OpenClawDashboardsModel.DashboardSession? { model.selectedSession }

    private var byLine: String {
        guard let session else { return "" }
        let by = "By \(session.author)"
        return session.updatedAtMs > 0 ? "\(by) · Updated \(OpenClawActivityWords.ago(session.updatedAtMs))" : by
    }

    private var author: some View {
        HStack(spacing: dp(6)) {
            OpenClawInitialFace(name: session?.author ?? "", diameter: 18)
            Text(byLine)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var liveChip: some View {
        if session?.status == "running" {
            OCChip("Live", tone: .ok, dot: true)
        }
    }

    @ViewBuilder private func topLine(wide: Bool) -> some View {
        if wide {
            HStack(spacing: dp(12)) {
                author
                liveChip
                Spacer(minLength: 0)
                HStack(spacing: dp(2)) {
                    Button { Task { await model.reloadBoard() } } label: { Image(systemName: "arrow.clockwise") }
                        .ocButton(.ghost, iconOnly: true)
                        .disabled(model.busy)
                        .accessibilityLabel("Refresh")
                    Button { focus.toggle() } label: {
                        Image(systemName: focus ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }
                    .ocButton(.ghost, iconOnly: true)
                    .accessibilityLabel(focus ? "Close focus mode" : "Open dashboard in focus mode")
                    Button { showPanel.toggle() } label: { Image(systemName: "sidebar.right") }
                        .ocButton(showPanel && !focus ? .secondary : .ghost, iconOnly: true)
                        .disabled(focus)
                        .accessibilityLabel("Side panel")
                        .accessibilityValue(showPanel && !focus ? "Shown" : "Hidden")
                    moreMenu
                }
            }
        } else {
            HStack(spacing: dp(8)) {
                author
                liveChip
                Spacer(minLength: 0)
                Button { model.openSelectedSessionInChat() } label: { Image(systemName: "bubble.left") }
                    .ocButton(.ghost, iconOnly: true)
                    .accessibilityLabel("Open chat")
                moreMenu
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            if model.canWriteBoard {
                Button { model.showAddWidgetSheet = true } label: { Label("Add widget", systemImage: "rectangle.badge.plus") }
                    .disabled(model.busy)
                Button { model.showNewTabSheet = true } label: { Label("Add tab", systemImage: "plus.square") }
                    .disabled(model.busy)
            }
            Button { Task { await model.reloadBoard() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            Button { model.openSelectedSessionInChat() } label: {
                Label("Open session", systemImage: "bubble.left.and.text.bubble.right")
            }
        } label: {
            OpenClawDashboardIcon(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
    }

    // MARK: Tabs

    private func tabRow(wide: Bool) -> some View {
        HStack(alignment: .center, spacing: dp(12)) {
            OpenClawDashboardTabStrip(model: model)
            if wide {
                Text(tabNote)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    private var tabNote: String {
        let count = model.activeTabWidgets.count
        let widgets = count == 1 ? "1 widget" : "\(count) widgets"
        guard model.canWriteBoard && !model.tabs.isEmpty else { return widgets }
        return DeviceWord.isMac ? "\(widgets) · Right-click a tab to edit it" : "\(widgets) · Touch and hold a tab to edit it"
    }

    // MARK: Widgets

    @ViewBuilder private func widgets(wide: Bool) -> some View {
        let shown = model.activeTabWidgets
        if model.tabs.isEmpty && model.widgets.isEmpty {
            if model.busy || model.loading {
                HQDelayedProgressView(label: "Loading dashboard…")
            } else if model.boardError == nil {
                OCEmpty("No dashboard yet", systemImage: "square.grid.2x2") {
                    if model.canWriteBoard {
                        Button("Add tab") { model.showNewTabSheet = true }.ocButton(.primary)
                    }
                }
            }
        } else if shown.isEmpty {
            OCEmpty("No widgets on this tab", systemImage: "rectangle.grid.2x2") {
                if model.canWriteBoard {
                    Button("Add widget") { model.showAddWidgetSheet = true }
                        .ocButton(.primary)
                        .disabled(model.busy)
                }
            }
        } else if wide {
            OpenClawDashboardSpanLayout(spans: shown.map { max(6, $0.sizeW) }, spacing: dp(12)) {
                ForEach(shown) { widget in
                    OpenClawDashboardWidgetCard(model: model, widget: widget)
                }
            }
        } else {
            ForEach(shown) { widget in
                OpenClawDashboardWidgetCard(model: model, widget: widget)
            }
        }
    }

    // MARK: Side panel

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dp(8)) {
                OCSeg("Side panel", options: [("Chat", "chat"), ("Progress", "progress")], selection: $panelTab)
                Spacer(minLength: 0)
                Button { showPanel = false } label: { Image(systemName: "minus") }
                    .ocButton(.ghost, iconOnly: true)
                    .accessibilityLabel("Hide side panel")
            }
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(10))
            OCDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: dp(12)) {
                    if panelTab == "progress" {
                        if model.progressCardSupported {
                            OpenClawDashboardProgressCard(model: model)
                        } else {
                            OCEmpty("No progress card", message: "This gateway does not keep progress cards.")
                        }
                    } else {
                        chatPanel
                    }
                }
                .padding(dp(12))
            }
        }
        .background(OCColor.page)
        .accessibilityIdentifier("openclaw.dashboards.sidepanel")
    }

    @ViewBuilder private var chatPanel: some View {
        let name = session?.agentId ?? "the bot"
        if session?.status == "running" {
            HStack(spacing: dp(6)) {
                OCDot(.ok)
                Text("\(name) is working")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        OCEmpty("Chat", message: "Talk to \(name) about this dashboard in the task's chat.",
                systemImage: "bubble.left.and.bubble.right") {
            Button("Open chat") { model.openSelectedSessionInChat() }
                .ocButton(.primary)
        }
    }
}

/// An icon the size of the page's icon buttons, for a `Menu`'s label.
private struct OpenClawDashboardIcon: View {
    var systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(Font.hq(.subheadline, weight: .semibold))
            .foregroundStyle(Color.hqLabel)
            .frame(width: dp(DeviceWord.isMac ? 28 : 34), height: dp(DeviceWord.isMac ? 28 : 34))
            .contentShape(Rectangle())
    }
}

/// The board's tabs with a + at the end. Hold or right-click a tab to rename or delete it. Drawn as the kit's page
/// tabs are: an underline strip in the OpenClaw Look, capsules with it off.
private struct OpenClawDashboardTabStrip: View {
    @Bindable var model: OpenClawDashboardsModel

    var body: some View {
        let look = OCLook.on
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: dp(look ? 16 : 8)) {
                    ForEach(model.tabs) { tab in
                        tabButton(tab, look: look)
                    }
                    if model.canWriteBoard {
                        Button { model.showNewTabSheet = true } label: {
                            Image(systemName: "plus")
                                .font(Font.hq(.subheadline, weight: .semibold))
                                .foregroundStyle(Color.hqLabel2)
                                .frame(width: dp(32), height: dp(32))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy)
                        .accessibilityLabel("Add tab")
                    }
                }
                .padding(.horizontal, dp(1))
            }
            .onChange(of: model.selectedTabId) { _, tab in
                if HQMotion.reduced { proxy.scrollTo(tab, anchor: .center) }
                else { withAnimation(.easeOut(duration: HQMotion.fade)) { proxy.scrollTo(tab, anchor: .center) } }
            }
        }
        .overlay(alignment: .bottom) {
            if look { Rectangle().fill(OCColor.edge).frame(height: HQShape.hairline).allowsHitTesting(false) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.dashboards.tabs")
    }

    private func tabButton(_ tab: OpenClawDashboardsModel.BoardTab, look: Bool) -> some View {
        let chosen = model.selectedTabId == tab.tabId
        return Button {
            guard !chosen else { return }
            Haptics.play(.selection)
            model.selectedTabId = tab.tabId
        } label: {
            tabLabel(tab.title, chosen: chosen, look: look)
        }
        .buttonStyle(.plain)
        .id(tab.tabId)
        .accessibilityIdentifier("openclaw.dashboards.tab.\(tab.tabId)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .contextMenu {
            if model.canWriteBoard {
                Button {
                    model.renameTabTitle = tab.title
                    model.renamingTab = tab
                } label: {
                    Label("Rename tab", systemImage: "pencil")
                }
                if model.tabs.count > 1 {
                    Button(role: .destructive) {
                        Task { await model.deleteTab(tab) }
                    } label: {
                        Label("Delete tab", systemImage: "trash")
                    }
                }
            }
        }
    }

    @ViewBuilder private func tabLabel(_ title: String, chosen: Bool, look: Bool) -> some View {
        let words = Text(title).font(Font.hq(.subheadline, weight: chosen ? .semibold : .regular)).lineLimit(1)
        if look {
            words
                .foregroundStyle(chosen ? Color.hqLabel : Color.hqLabel2)
                .padding(.top, dp(8))
                .padding(.bottom, dp(10))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(chosen ? OCColor.accent : Color.clear).frame(height: dp(2))
                }
                .contentShape(Rectangle())
        } else {
            words
                .foregroundStyle(chosen ? Color.hqOnTint : Color.hqLabel)
                .padding(.horizontal, dp(12))
                .frame(minHeight: dp(DeviceWord.isMac ? 26 : 32))
                .background(chosen ? OCColor.accent : OCColor.inset, in: Capsule())
                .contentShape(Capsule())
        }
    }
}

/// Widgets on the board's twelve columns: each as wide as its span, a new row when the next one does not fit.
private struct OpenClawDashboardSpanLayout: Layout {
    var spans: [Int]
    var spacing: CGFloat

    private func span(_ index: Int) -> Int {
        index < spans.count ? min(12, max(1, spans[index])) : 12
    }

    private func rows(_ count: Int) -> [[Int]] {
        var rows: [[Int]] = []
        var row: [Int] = []
        var used = 0
        for index in 0..<count {
            let width = span(index)
            if used + width > 12, !row.isEmpty {
                rows.append(row)
                row = []
                used = 0
            }
            row.append(index)
            used += width
        }
        if !row.isEmpty { rows.append(row) }
        return rows
    }

    private func width(_ index: Int, total: CGFloat) -> CGFloat {
        let column = max(0, (total - spacing * 11) / 12)
        let count = CGFloat(span(index))
        return column * count + spacing * (count - 1)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 600
        var height: CGFloat = 0
        for (number, row) in rows(subviews.count).enumerated() {
            let tallest = row.map { subviews[$0].sizeThatFits(ProposedViewSize(width: width($0, total: total), height: nil)).height }.max() ?? 0
            height += tallest + (number > 0 ? spacing : 0)
        }
        return CGSize(width: total, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews.count) {
            var x = bounds.minX
            var tallest: CGFloat = 0
            for index in row {
                let wide = width(index, total: bounds.width)
                let size = subviews[index].sizeThatFits(ProposedViewSize(width: wide, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: wide, height: size.height))
                x += wide + spacing
                tallest = max(tallest, size.height)
            }
            y += tallest + spacing
        }
    }
}

/// One widget: its name and size, what it says it does, its live view; or, while it waits for access, the
/// permission card with Grant capabilities and Reject.
private struct OpenClawDashboardWidgetCard: View {
    @Bindable var model: OpenClawDashboardsModel
    var widget: OpenClawDashboardsModel.WidgetItem

    private var sizeWords: String {
        let size = "\(widget.sizeW)×\(widget.sizeH)"
        switch (widget.sizeW, widget.sizeH) {
        case (6, 4): return "Compact · \(size)"
        case (12, 6): return "Wide · \(size)"
        case (12, 12): return "Tall · \(size)"
        default: return size
        }
    }

    private var hidden: Bool { model.hiddenWidgetIds.contains(widget.id) }

    var body: some View {
        if widget.grantState == "pending" {
            permissionCard
                .contextMenu { menuItems }
        } else {
            widgetCard
        }
    }

    private var authorized: Bool { widget.grantState == "none" || widget.grantState == "granted" }

    private var widgetCard: some View {
        OCCard(spacing: 12) {
            HStack(alignment: .center, spacing: dp(8)) {
                Text(widget.title)
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if !authorized {
                    OCChip(widget.grantState == "rejected" ? "Rejected" : "Restricted", tone: .bad)
                }
                menu
            }
            .contentShape(Rectangle())
            .contextMenu { menuItems }
            if !authorized {
                declared
            } else if hidden && canHide {
                Button("Show widget") { model.hiddenWidgetIds.remove(widget.id) }.ocButton()
            } else {
                widgetContent
            }
        }
    }

    @ViewBuilder private var widgetContent: some View {
        if widget.pluginKind == "session:progress" {
            OpenClawDashboardProgressCard(model: model, widget: widget)
        } else if !widget.blocks.isEmpty {
            OpenClawDashboardReport(title: widget.title, blocks: widget.blocks)
        } else if widget.pluginKind == "session:website",
                  let url = OpenClawReportBlock.webURL(widget.props?["url"]?.string, website: true) {
            Button { OpenClawWebSurfacePolicy.openExternalLink(url) } label: {
                Label("Open \(url.host ?? "website")", systemImage: "arrow.up.right.square")
            }
            .ocButton()
        } else if let descriptor = model.widgetDescriptor(for: widget) {
            OpenClawWidgetSurfaceView(
                client: model.client,
                account: model.account,
                descriptor: descriptor,
                onNeedsTicketRefresh: {
                    await model.loadBoard(sessionKey: model.selectedSessionKey)
                }
            )
        } else {
            declared
            OCHint("This widget has no displayable content. Refresh to check for updates.")
            Button("Refresh") { Task { await model.reloadBoard() } }
                .ocButton()
                .disabled(model.busy)
        }
    }

    @ViewBuilder private var declared: some View {
        if !widget.declaredSummary.isEmpty {
            Text(widget.declaredSummary.joined(separator: " • "))
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        if !widget.declaredTools.isEmpty {
            declaredLine("Tools", widget.declaredTools.joined(separator: ", "))
        }
        if !widget.declaredNetOrigins.isEmpty {
            declaredLine("Network", widget.declaredNetOrigins.joined(separator: ", "))
        }
    }

    private func declaredLine(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
            Text(name)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
            Text(value)
                .font(Font.hqSystem(.caption, design: .monospaced))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Image(systemName: "shield")
                    .foregroundStyle(Color.hqOrange)
                    .accessibilityHidden(true)
                Text("\(widget.title) wants access")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                OCChip("Waiting", tone: .warn)
                menu
            }
            declared
            if !model.canApproveWidgets {
                OCHint("Requires operator.approvals scope to grant.")
            } else if widget.instanceId?.isEmpty != false {
                OCHint("This widget has no instance id yet. Pull to refresh.")
            } else {
                HStack(spacing: dp(8)) {
                    Button("Grant capabilities") {
                        Task { await model.grantWidget(widget, allow: true) }
                    }
                    .ocButton(.primary, fullWidth: true)
                    .disabled(model.busy)
                    Button("Reject") {
                        Task { await model.grantWidget(widget, allow: false) }
                    }
                    .ocButton(.secondary, fullWidth: true)
                    .disabled(model.busy)
                }
                OCHint("Requires operator.approvals scope to grant.")
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(fill: Color.hqOrange.opacity(0.08))
    }

    /// The ••• menu: shown when there is anything in it (board edits, or hiding a live view).
    private var canHide: Bool {
        authorized && (!widget.blocks.isEmpty || model.widgetDescriptor(for: widget) != nil ||
                       widget.pluginKind == "session:website" || widget.pluginKind == "session:progress")
    }

    private var hasMenuItems: Bool { model.canWriteBoard || canHide }

    @ViewBuilder private var menu: some View {
        if hasMenuItems {
            Menu {
                Section {
                    menuItems
                } header: {
                    Text("\(widget.kindLabel ?? widget.contentKind) · \(sizeWords) · Revision \(widget.revision)")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(minWidth: dp(DeviceWord.isMac ? 28 : 44), minHeight: dp(DeviceWord.isMac ? 24 : 36))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Widget actions")
        }
    }

    @ViewBuilder private var menuItems: some View {
        if model.canWriteBoard {
            if model.tabs.count > 1 {
                Menu("Move to tab") {
                    ForEach(model.tabs.filter { $0.tabId != widget.tabId }) { tab in
                        Button(tab.title) { Task { await model.moveWidget(widget, toTab: tab.tabId) } }
                    }
                }
            }
            Menu("Resize") {
                Button("Compact (6×4)") { Task { await model.resizeWidget(widget, sizeW: 6, sizeH: 4) } }
                Button("Wide (12×6)") { Task { await model.resizeWidget(widget, sizeW: 12, sizeH: 6) } }
                Button("Tall (12×12)") { Task { await model.resizeWidget(widget, sizeW: 12, sizeH: 12) } }
            }
        }
        if canHide {
            Button(hidden ? "Show widget" : "Hide widget") {
                if hidden { model.hiddenWidgetIds.remove(widget.id) } else { model.hiddenWidgetIds.insert(widget.id) }
            }
        }
        if model.canWriteBoard {
            Button("Remove widget", role: .destructive) {
                Task { await model.removeWidget(widget) }
            }
        }
    }
}

/// The task's progress card: a health chip, the checklist, the notes, then Refresh card and Edit notes.
private struct OpenClawDashboardProgressCard: View {
    @Bindable var model: OpenClawDashboardsModel

    var widget: OpenClawDashboardsModel.WidgetItem?

    private var linked: OpenClawDashboardsModel.WidgetItem? {
        guard let widget, model.linksOtherProgress(widget) else { return nil }
        return widget
    }

    private var card: OpenClawDashboardsModel.ProgressCardState? {
        if let linked { return model.linkedProgress(for: linked) }
        return model.progressCard
    }

    private var progressError: String? {
        if let linked { return model.linkedProgressError(for: linked) }
        return model.progressError
    }

    private var loading: Bool {
        if let linked { return model.linkedProgressLoading(for: linked) }
        return model.progressLoading
    }

    /// The chip's word, worked out from the steps (the gateway's own health word is not read here).
    private var health: (text: String, tone: OCTone)? {
        guard let steps = card?.steps, !steps.isEmpty else { return nil }
        if steps.allSatisfy({ $0.status == "completed" }) { return (text: "Done", tone: .ok) }
        if steps.contains(where: { $0.status == "in_progress" }) { return (text: "Working", tone: .accent) }
        return nil
    }

    var body: some View {
        if widget != nil {
            if let health { OCChip(health.text, tone: health.tone) }
            details
        } else {
            OCCard {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text("Session progress")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.isHeader)
                    if let health { OCChip(health.text, tone: health.tone) }
                }
                details
            }
        }
    }

    @ViewBuilder private var details: some View {
        if linked == nil && !model.progressCardSupported {
            OCHint("This gateway does not keep progress cards.")
        } else {
            if let error = progressError {
                OCNotice(error, tone: .bad) {
                    Button("Try again") {
                        Task {
                            if linked != nil { await model.reloadBoard() }
                            else { await model.loadProgressCard(sessionKey: model.selectedSessionKey) }
                        }
                    }.ocButton()
                }
            }
            if let card {
                ForEach(card.steps) { step in
                    stepRow(step)
                }
                if !card.markdown.isEmpty {
                    Text(card.markdown)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if card.updatedAtMs > 0 {
                    Text("as of \(OpenClawActivityWords.ago(card.updatedAtMs))")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else if loading || model.busy {
                HQDelayedProgressView(label: "Loading progress…")
            } else if progressError == nil {
                Text("No progress card recorded for this session yet.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
            if linked == nil && model.canWriteBoard && progressError == nil && !loading {
                HStack(spacing: dp(8)) {
                    Button {
                        Task { await model.refreshProgressCard() }
                    } label: {
                        Label("Refresh card", systemImage: "arrow.clockwise")
                    }
                    .ocButton(.secondary, fullWidth: true)
                    .disabled(model.busy)
                    Button {
                        model.draftProgressMarkdown = model.progressCard?.markdown ?? ""
                        model.showEditProgressSheet = true
                    } label: {
                        Label("Edit notes", systemImage: "pencil")
                    }
                    .ocButton(.secondary, fullWidth: true)
                    .disabled(model.busy)
                }
            }
        }
    }

    private func stepRow(_ step: OpenClawDashboardsModel.ProgressStep) -> some View {
        let done = step.status == "completed"
        let now = step.status == "in_progress"
        return HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            Image(systemName: done ? "checkmark.circle.fill" : (now ? "circle.dotted" : "circle"))
                .foregroundStyle(done ? Color.hqGreen : (now ? Color.hqTintText : Color.hqLabel3))
                .accessibilityHidden(true)
            Text(step.step)
                .font(Font.hq(.footnote, weight: now ? .semibold : .regular))
                .foregroundStyle(done || now ? Color.hqLabel : Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(done ? "Done" : (now ? "In progress" : "Not started"))
    }
}

/// The board's four editors (new tab, rename tab, add widget, progress notes): plain forms, as before.
private struct OpenClawDashboardSheets: ViewModifier {
    @Bindable var model: OpenClawDashboardsModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.showNewTabSheet) {
                NavigationStack {
                    Form {
                        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                        Section("New dashboard tab") {
                            TextField("Tab title", text: $model.draftTabTitle)
                        }
                    }
                    .hqGroupedPage()
                    .navigationTitle("Add tab")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showNewTabSheet = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Create") { Task { await model.createTab() } }
                                .disabled(model.draftTabTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                        }
                    }
                }
            }
            .sheet(item: $model.renamingTab) { tab in
                NavigationStack {
                    Form {
                        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                        Section("Rename tab") {
                            TextField("Tab title", text: $model.renameTabTitle)
                        }
                    }
                    .hqGroupedPage()
                    .navigationTitle("Rename tab")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.renamingTab = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { Task { await model.renameTab(tab, newTitle: model.renameTabTitle) } }
                                .disabled(model.renameTabTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                        }
                    }
                }
            }
            .sheet(isPresented: $model.showAddWidgetSheet) {
                NavigationStack {
                    Form {
                        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                        Section("HTML widget") {
                            TextField("Widget id (slug)", text: $model.draftWidgetName)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            TextField("Title", text: $model.draftWidgetTitle)
                            TextEditor(text: $model.draftWidgetHTML)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(minHeight: dp(160))
                                .accessibilityLabel("HTML")
                        }
                    }
                    .hqGroupedPage()
                    .navigationTitle("Add widget")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showAddWidgetSheet = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Add") { Task { await model.putHTMLWidget() } }
                                .disabled(model.draftWidgetHTML.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                        }
                    }
                }
            }
            .sheet(isPresented: $model.showEditProgressSheet) {
                NavigationStack {
                    Form {
                        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                        Section("Progress card Markdown") {
                            TextEditor(text: $model.draftProgressMarkdown)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .frame(minHeight: dp(200))
                                .accessibilityLabel("Progress card Markdown")
                        }
                    }
                    .hqGroupedPage()
                    .navigationTitle("Edit progress card")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showEditProgressSheet = false } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { Task { await model.saveProgressCardMarkdown() } }
                                .disabled(model.busy)
                        }
                    }
                }
            }
    }
}
