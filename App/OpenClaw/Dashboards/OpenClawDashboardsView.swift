// OpenClaw-native Dashboards & Session Progress Cards (`sessions.list(hasBoard:true)`, `board.*`, `progressCard.*`,
// live `board.changed`/`board.command`/`progressCard.changed` WS updates, and isolated `OpenClawWidgetSurfaceView`).
// [openclaw-look] Two pages from the look kit: the gallery (cards, one per task with a dashboard) and the board it
// opens (tabs, widgets, permissions, the progress card; a side panel in a wide window).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawDashboardsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawDashboardsModel(client: client, account: account)
        let page = MorePageController(title: "Dashboards", identifier: "openclaw.dashboards.page", OpenClawDashboardsView(model: model))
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
    @ObservationIgnored private var previewsAsked: Set<String> = []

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
    var busy = false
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
                let hay = "\(s.title) \(s.agentId) \(s.author) \(s.sessionKey)".lowercased()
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
        return widgets.filter { $0.tabId == selectedTabId }.sorted { $0.position < $1.position }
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
        if selectedSessionKey != session.sessionKey {
            selectedSessionKey = session.sessionKey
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
        await loadBoard(sessionKey: selectedSessionKey)
        await loadProgressCard(sessionKey: selectedSessionKey)
    }

    /// A card's preview: the first tab's first widget (its name and what it says it does) and the board's counts.
    func loadPreview(for session: DashboardSession) async {
        let key = session.sessionKey
        guard previews[key] == nil, !previewsAsked.contains(key) else { return }
        previewsAsked.insert(key)
        var params: [String: JSONValue] = ["sessionKey": .string(key)]
        if !session.agentId.isEmpty { params["agentId"] = .string(session.agentId) }
        guard let snap = try? await client.openClawNativeRequest("board.get", params: .object(params), timeout: .seconds(12)) else {
            previewsAsked.remove(key)
            return
        }
        let rawTabs = snap["tabs"]?.array ?? []
        let rawWidgets = snap["widgets"]?.array ?? []
        let firstTab = rawTabs.enumerated()
            .min { ($0.element["position"]?.int ?? $0.offset) < ($1.element["position"]?.int ?? $1.offset) }
            .flatMap { RosterText.trimmed($0.element["tabId"]) }
        let onFirst = rawWidgets
            .filter { firstTab == nil || RosterText.trimmed($0["tabId"]) == nil || RosterText.trimmed($0["tabId"]) == firstTab }
            .sorted { ($0["position"]?.int ?? 0) < ($1["position"]?.int ?? 0) }
        let lead = onFirst.first ?? rawWidgets.first
        // The first tab's blocks, in order: the preview takes its words, figures and first chart from them.
        let blocks = onFirst.flatMap { $0["props"]?["blocks"]?.array ?? [] }
        let firstText = blocks.first { $0["type"]?.string == "text" }.flatMap { RosterText.trimmed($0["text"]) }
        let stats: [GalleryPreview.Stat] = blocks.compactMap { block in
            guard let type = block["type"]?.string, ["stat", "metric", "kpi", "number"].contains(type),
                  let label = RosterText.trimmed(block["label"]) ?? RosterText.trimmed(block["title"]) else { return nil }
            let value = RosterText.trimmed(block["value"]) ?? block["value"]?.double.map { $0.formatted() }
            return value.map { GalleryPreview.Stat(label: label, value: $0) }
        }
        let declared = (lead?["declaredSummary"]?.array ?? []).compactMap(\.string).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let chart = blocks.first { $0["type"]?.string == "chart" }
        let bars = (chart?["points"]?.array ?? []).compactMap { $0["value"]?.double }.prefix(12)
        previews[key] = GalleryPreview(
            title: RosterText.trimmed(snap["title"]) ?? lead.flatMap { RosterText.trimmed($0["title"]) ?? RosterText.trimmed($0["name"]) } ?? "",
            text: RosterText.trimmed(snap["description"]) ?? (declared.isEmpty ? nil : declared) ?? firstText ?? "",
            widgetCount: rawWidgets.count,
            tabCount: rawTabs.count,
            stats: Array(stats.prefix(2)),
            bars: Array(bars)
        )
    }

    // MARK: Loading

    func load(appendSessions: Bool = false) async {
        if !appendSessions {
            loading = true
            errorMessage = nil
        }
        defer { loading = false }

        var params: [String: JSONValue] = [
            "hasBoard": .bool(true),
            "archived": .string("all"),
            "rowMode": .string("compact"),
            "limit": .number(50),
        ]
        if appendSessions, let off = nextOffset {
            params["offset"] = .number(Double(off))
        }

        do {
            let res = try await client.openClawNativeRequest("sessions.list", params: .object(params), timeout: .seconds(15))
            let raw = res["sessions"]?.array ?? []
            let parsed: [DashboardSession] = raw.compactMap { s in
                guard let key = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]) else { return nil }
                let agentId = RosterText.trimmed(s["agentId"]) ?? "main"
                let author = RosterText.trimmed(s["createdActor"])
                    ?? RosterText.trimmed(s["owner"]?["actor"])
                    ?? agentId
                return DashboardSession(
                    sessionKey: key,
                    title: RosterText.trimmed(s["label"]) ?? RosterText.trimmed(s["derivedTitle"]) ?? key,
                    agentId: agentId,
                    author: author,
                    status: s["status"]?.string ?? "idle",
                    updatedAtMs: s["updatedAt"]?.double ?? s["lastActivityAt"]?.double ?? 0,
                    archived: (s["archivedAt"]?.double ?? 0) > 0 || s["archived"]?.bool == true
                )
            }
            if appendSessions {
                let seen = Set(sessions.map(\.sessionKey))
                sessions.append(contentsOf: parsed.filter { !seen.contains($0.sessionKey) })
            } else {
                sessions = parsed
            }
            hasMoreSessions = res["hasMore"]?.bool ?? false
            nextOffset = res["nextOffset"]?.int

            if !sessions.contains(where: { $0.sessionKey == selectedSessionKey }) {
                selectedSessionKey = filteredSessions.first?.sessionKey ?? sessions.first?.sessionKey ?? ""
            }
            if !selectedSessionKey.isEmpty {
                await loadBoard(sessionKey: selectedSessionKey)
                await loadProgressCard(sessionKey: selectedSessionKey)
            } else {
                tabs = []
                widgets = []
                progressCard = nil
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadBoard(sessionKey: String) async {
        guard !sessionKey.isEmpty else { return }
        busy = true
        defer { busy = false }
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let aid = sessions.first(where: { $0.sessionKey == sessionKey })?.agentId, !aid.isEmpty {
            params["agentId"] = .string(aid)
        }
        do {
            let snap = try await client.openClawNativeRequest("board.get", params: .object(params), timeout: .seconds(15))
            applyBoardSnapshot(snap)
        } catch {
            widgets = []
            tabs = []
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyBoardSnapshot(_ snap: JSONValue) {
        boardRevision = snap["revision"]?.int ?? 0
        let rawTabs = snap["tabs"]?.array ?? []
        tabs = rawTabs.enumerated().compactMap { idx, t in
            guard let tid = RosterText.trimmed(t["tabId"]) else { return nil }
            return BoardTab(
                tabId: tid,
                title: RosterText.trimmed(t["title"]) ?? tid,
                position: t["position"]?.int ?? idx,
                chatDock: t["chatDock"]?.string ?? "right"
            )
        }.sorted { $0.position < $1.position }

        if !tabs.contains(where: { $0.tabId == selectedTabId }) {
            selectedTabId = tabs.first?.tabId ?? ""
        }

        let rawWidgets = snap["widgets"]?.array ?? []
        widgets = rawWidgets.compactMap { w in
            guard let name = RosterText.trimmed(w["name"]) else { return nil }
            let declared = w["declared"]
            return WidgetItem(
                name: name,
                tabId: RosterText.trimmed(w["tabId"]) ?? tabs.first?.tabId ?? "",
                title: RosterText.trimmed(w["title"]) ?? name,
                contentKind: w["contentKind"]?.string ?? "html",
                kindLabel: RosterText.trimmed(w["kindLabel"]),
                pluginKind: RosterText.trimmed(w["pluginKind"]),
                sizeW: w["sizeW"]?.int ?? 6,
                sizeH: w["sizeH"]?.int ?? 4,
                position: w["position"]?.int ?? 0,
                grantState: w["grantState"]?.string ?? "none",
                revision: max(1, w["revision"]?.int ?? 1),
                instanceId: RosterText.trimmed(w["instanceId"]),
                declaredSummary: (w["declaredSummary"]?.array ?? []).compactMap(\.string),
                declaredTools: (declared?["tools"]?.array ?? []).compactMap(\.string),
                declaredNetOrigins: (declared?["netOrigins"]?.array ?? []).compactMap(\.string),
                frameUrl: RosterText.trimmed(w["frameUrl"]),
                viewTicket: RosterText.trimmed(w["viewTicket"]),
                viewTicketTtlMs: w["viewTicketTtlMs"]?.int,
                viewGeneration: RosterText.trimmed(w["viewGeneration"]),
                sandboxUrl: RosterText.trimmed(w["sandboxUrl"]),
                sandboxOrigin: RosterText.trimmed(w["sandboxOrigin"]),
                sandboxPort: w["sandboxPort"]?.int
            )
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
            busy = true
            errorMessage = nil
            banner = nil
            defer { busy = false }
            do {
                let snap = try await client.openClawNativeRequest("board.widget.grant", params: params, timeout: .seconds(15))
                applyBoardSnapshot(snap)
                banner = allow ? "Granted widget \"\(widget.title)\"." : "Rejected widget \"\(widget.title)\"."
            } catch {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func applyBoardOps(_ ops: [JSONValue], successMessage: String) async {
        guard !selectedSessionKey.isEmpty, !ops.isEmpty else { return }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "ops": .array(ops),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        do {
            let snap = try await client.openClawNativeRequest("board.update", params: .object(params), timeout: .seconds(15))
            applyBoardSnapshot(snap)
            banner = successMessage
        } catch {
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
        await applyBoardOps([op], successMessage: "Created tab \"\(title)\".")
        if errorMessage == nil {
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
        await applyBoardOps([op], successMessage: "Renamed tab to \"\(trimmed)\".")
        if errorMessage == nil { renamingTab = nil }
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
        busy = true
        errorMessage = nil
        defer { busy = false }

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
            applyBoardSnapshot(snap)
            draftWidgetName = ""
            draftWidgetTitle = ""
            draftWidgetHTML = ""
            showAddWidgetSheet = false
            banner = "Added widget \"\(t.isEmpty ? name : t)\"."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Progress Card (`progressCard.{get,put,refresh}`)

    func loadProgressCard(sessionKey: String) async {
        guard !sessionKey.isEmpty else { return }
        if let h = handshake, h.isPopulated, !h.supportsMethod("progressCard.get") {
            progressCardSupported = false
            progressCard = nil
            return
        }
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        if let aid = sessions.first(where: { $0.sessionKey == sessionKey })?.agentId, !aid.isEmpty {
            params["agentId"] = .string(aid)
        }
        do {
            let res = try await client.openClawNativeRequest("progressCard.get", params: .object(params), timeout: .seconds(12))
            progressCardSupported = true
            parseProgressCardResponse(res)
        } catch {
            if OpenClawErrors.isUnknownMethod(error) {
                progressCardSupported = false
                progressCard = nil
            }
        }
    }

    func refreshProgressCard() async {
        guard !selectedSessionKey.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "idempotencyKey": .string(UUID().uuidString),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        do {
            _ = try await client.openClawNativeRequest("progressCard.refresh", params: .object(params), timeout: .seconds(20))
            banner = "Requested Progress Card refresh."
            await loadProgressCard(sessionKey: selectedSessionKey)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveProgressCardMarkdown() async {
        guard !selectedSessionKey.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "markdown": .string(draftProgressMarkdown),
        ]
        if let aid = selectedSession?.agentId, !aid.isEmpty { params["agentId"] = .string(aid) }
        if let rev = progressCard?.revision, rev >= 1 {
            params["expectedRevision"] = .number(Double(rev))
        }
        do {
            let res = try await client.openClawNativeRequest("progressCard.put", params: .object(params), timeout: .seconds(15))
            parseProgressCardResponse(res)
            showEditProgressSheet = false
            banner = "Updated Progress Card."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// The reply's card, read by the one parser the chat's Task progress card uses too (App/Chat/ChatProgressCard.swift).
    private func parseProgressCardResponse(_ res: JSONValue) {
        progressCard = Self.progressCardState(from: res)
    }

    func handleLiveEvent(_ event: OpenClawServerEvent) async {
        let sk = event.payload["sessionKey"]?.string ?? ""
        guard sk.isEmpty || sk == selectedSessionKey else { return }
        switch event.name {
        case "board.changed":
            if !selectedSessionKey.isEmpty {
                previews[selectedSessionKey] = nil
                previewsAsked.remove(selectedSessionKey)
                await loadBoard(sessionKey: selectedSessionKey)
            }
        case "board.command":
            if event.payload["command"]?["kind"]?.string == "focus_tab",
               let tabId = event.payload["command"]?["tabId"]?.string,
               tabs.contains(where: { $0.tabId == tabId }) {
                selectedTabId = tabId
            }
        case "progressCard.changed":
            if !selectedSessionKey.isEmpty {
                await loadProgressCard(sessionKey: selectedSessionKey)
            }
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
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let wide = sizeClass == .regular
        OCPage("Dashboards", subtitle: "Tasks with saved dashboards.", actions: { countBadge }) {
            OpenClawDashboardNotices(model: model)
            controls(wide: wide)
            if model.sessions.isEmpty {
                if model.loading {
                    OCEmpty("Loading dashboards…")
                } else {
                    OCEmpty("No dashboards yet", message: "Dashboards created in your tasks will appear here.",
                            systemImage: "square.grid.2x2")
                }
            } else {
                gallery
            }
        }
        .refreshable { await model.load() }
    }

    private var countBadge: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
            Text(model.sessions.count.formatted())
                .font(Font.hq(.subheadline, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.hqLabel)
            OCLabel(model.sessions.count == 1 ? "dashboard" : "dashboards")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.sessions.count) dashboards")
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

    @ViewBuilder private func controls(wide: Bool) -> some View {
        if wide {
            HStack(alignment: .bottom, spacing: dp(12)) {
                OCSearchField("Search dashboards…", text: $model.gallerySearch)
                    .frame(maxWidth: .infinity)
                authorMenu.frame(width: dp(180))
                sortMenu.frame(width: dp(180))
            }
        } else {
            OCSearchField("Search dashboards…", text: $model.gallerySearch)
            HStack(alignment: .bottom, spacing: dp(10)) {
                authorMenu.frame(maxWidth: .infinity, alignment: .leading)
                sortMenu.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var gallery: some View {
        let shown = model.filteredSessions
        Text("Dashboards: \(shown.count)")
            .font(Font.hq(.footnote))
            .foregroundStyle(Color.hqLabel2)
        if shown.isEmpty {
            OCEmpty("No matching dashboards", message: "Try another search or author.", systemImage: "magnifyingglass")
        } else {
            OCGrid(minimum: 280, spacing: 12) {
                ForEach(shown) { session in
                    Button {
                        model.openBoard(session)
                    } label: {
                        OpenClawDashboardGalleryCard(session: session, preview: model.previews[session.sessionKey])
                    }
                    .ocPress()
                    .contextMenu {
                        Button {
                            model.openSessionInChat(session)
                        } label: {
                            Label("Open session", systemImage: "bubble.left.and.text.bubble.right")
                        }
                    }
                    .task { await model.loadPreview(for: session) }
                    .accessibilityLabel(cardLabel(session))
                    .accessibilityHint("Opens the dashboard")
                }
            }
        }
        if model.hasMoreSessions {
            HStack {
                Spacer(minLength: 0)
                Button("Load more") {
                    Task { await model.load(appendSessions: true) }
                }
                .ocButton(.ghost)
                .disabled(model.loading)
                Spacer(minLength: 0)
            }
        }
    }

    private func cardLabel(_ session: OpenClawDashboardsModel.DashboardSession) -> String {
        var words = "\(session.title), by \(session.author)"
        if session.status == "running" { words += ", live" }
        if session.updatedAtMs > 0 { words += ", updated \(OpenClawActivityWords.ago(session.updatedAtMs))" }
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
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        }
    }
}

/// One gallery card: a cropped preview of the board, the task's name, who made it, when it last changed.
private struct OpenClawDashboardGalleryCard: View {
    var session: OpenClawDashboardsModel.DashboardSession
    var preview: OpenClawDashboardsModel.GalleryPreview?

    var body: some View {
        let look = OCLook.on
        let inner = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            // The preview is a small card of its own inside the card (dashboards.html): it hugs what it shows, up to
            // 150 pt, so no empty band sits under the figures.
            previewArea
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(minHeight: dp(96), maxHeight: dp(150), alignment: .top)
                .background(OCColor.inset, in: inner)
                .overlay { if look { inner.strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) } }
                .clipShape(inner)
                .padding([.horizontal, .top], dp(8))
            VStack(alignment: .leading, spacing: dp(6)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text(session.title)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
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
                Text(preview.title.isEmpty ? session.title : preview.title)
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                if !preview.text.isEmpty {
                    Text(preview.text)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !preview.stats.isEmpty {
                    HStack(spacing: dp(8)) {
                        ForEach(preview.stats, id: \.self) { stat in figure(stat.label, stat.value) }
                    }
                } else if preview.bars.count >= 2 {
                    bars(preview.bars)
                } else {
                    // A board with no figures or chart on its first tab: what it holds.
                    HStack(spacing: dp(8)) {
                        figure("Widgets", preview.widgetCount.formatted())
                        figure("Tabs", max(1, preview.tabCount).formatted())
                    }
                }
            }
            .padding(dp(12))
        } else {
            VStack {
                Spacer(minLength: dp(32))
                Image(systemName: "square.grid.2x2")
                    .font(Font.hq(.title2))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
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
                .lineLimit(1)
            Text(value)
                .font(Font.hq(.subheadline, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, dp(10))
        .padding(.vertical, dp(8))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.small, fill: OCColor.card)
        .accessibilityElement(children: .combine)
    }

    /// The first chart as plain bars in the accent.
    fileprivate func bars(_ values: [Double]) -> some View {
        let peak = max(values.max() ?? 1, 0.0001)
        return HStack(alignment: .bottom, spacing: dp(4)) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                RoundedRectangle(cornerRadius: dp(2), style: .continuous)
                    .fill(OCColor.accent.opacity(0.8))
                    .frame(height: max(dp(4), CGFloat(value / peak) * dp(44)))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: dp(44), alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// A menu's label that fills its column (Author and Sort stand as two equal halves under the search field).
private struct OpenClawFillMenuLabel: View {
    var text: String

    var body: some View {
        HStack(spacing: dp(6)) {
            Text(text).lineLimit(1)
            Spacer(minLength: 0)
            Image(systemName: "chevron.up.chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .font(Font.hq(.subheadline))
        .foregroundStyle(Color.hqLabel)
        .padding(.horizontal, dp(12))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 28 : 34))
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
    @State private var showPanel = true
    @State private var panelTab = "chat"

    var body: some View {
        let wide = sizeClass == .regular
        HStack(spacing: 0) {
            board(wide: wide)
            if wide && showPanel && !focus {
                Rectangle().fill(OCColor.divider).frame(width: HQShape.hairline)
                sidePanel.frame(width: dp(312))
            }
        }
        .background(OCColor.page.ignoresSafeArea())
        .onOpenClawEvents(client: model.client, matching: ["board.changed", "board.command", "progressCard.changed"]) { ev in
            await model.handleLiveEvent(ev)
        }
        .modifier(OpenClawDashboardSheets(model: model))
    }

    private func board(wide: Bool) -> some View {
        OCPage(maxWidth: .infinity) {
            OpenClawDashboardNotices(model: model)
            topLine(wide: wide)
            tabRow(wide: wide)
            widgets(wide: wide)
            if model.progressCardSupported && !focus && !(wide && showPanel) {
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

    private var crumb: some View {
        HStack(spacing: dp(6)) {
            Image(systemName: "folder")
                .foregroundStyle(Color.hqLabel2)
                .accessibilityHidden(true)
            Text("Dashboards /")
                .foregroundStyle(Color.hqLabel2)
                .layoutPriority(1)
            Text(session?.title ?? "Dashboard")
                .fontWeight(.semibold)
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
        }
        .font(Font.hq(.subheadline))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var author: some View {
        HStack(spacing: dp(6)) {
            OpenClawInitialFace(name: session?.author ?? "", diameter: 18)
            Text(byLine)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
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
                crumb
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
                crumb
                Spacer(minLength: 0)
                liveChip
            }
            HStack(spacing: dp(8)) {
                author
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
        return model.canWriteBoard && !model.tabs.isEmpty ? "\(widgets) · right-click a tab to rename or delete" : widgets
    }

    // MARK: Widgets

    @ViewBuilder private func widgets(wide: Bool) -> some View {
        let shown = model.activeTabWidgets
        if model.tabs.isEmpty && model.widgets.isEmpty {
            if model.busy || model.loading {
                OCEmpty("Loading dashboard…")
            } else {
                OCEmpty("This task does not have a dashboard yet.", systemImage: "square.grid.2x2")
            }
        } else if shown.isEmpty {
            OCEmpty("No widgets on this tab.")
        } else if wide {
            OpenClawDashboardSpanLayout(spans: shown.map(\.sizeW), spacing: dp(12)) {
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

    private var widgetCard: some View {
        let descriptor = model.widgetDescriptor(for: widget)
        return OCCard {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(widget.title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if widget.grantState == "rejected" {
                    OCChip("Rejected", tone: .bad)
                }
                Text(sizeWords)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                menu
            }
            .contentShape(Rectangle())
            .contextMenu { menuItems }
            Text("\(widget.kindLabel ?? widget.contentKind) · rev \(widget.revision)")
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel3)
            declared
            if let descriptor {
                if hidden {
                    Button("Show widget") { model.hiddenWidgetIds.remove(widget.id) }
                        .ocButton()
                } else {
                    OpenClawWidgetSurfaceView(
                        client: model.client,
                        account: model.account,
                        descriptor: descriptor,
                        onNeedsTicketRefresh: {
                            await model.loadBoard(sessionKey: model.selectedSessionKey)
                        }
                    )
                }
            }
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
    private var hasMenuItems: Bool { model.canWriteBoard || model.widgetDescriptor(for: widget) != nil }

    @ViewBuilder private var menu: some View {
        if hasMenuItems {
            Menu { menuItems } label: {
                Image(systemName: "ellipsis")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: dp(28), height: dp(24))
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
        if model.widgetDescriptor(for: widget) != nil {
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

    /// The chip's word, worked out from the steps (the gateway's own health word is not read here).
    private var health: (text: String, tone: OCTone)? {
        guard let steps = model.progressCard?.steps, !steps.isEmpty else { return nil }
        if steps.allSatisfy({ $0.status == "completed" }) { return (text: "Done", tone: .ok) }
        if steps.contains(where: { $0.status == "in_progress" }) { return (text: "Working", tone: .accent) }
        return nil
    }

    var body: some View {
        OCCard {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text("Session progress")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if let health {
                    OCChip(health.text, tone: health.tone)
                }
            }
            if let card = model.progressCard {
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
            } else {
                Text("No progress card recorded for this session yet.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
            if model.canWriteBoard {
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
                        Section("HTML widget") {
                            TextField("Widget id (slug)", text: $model.draftWidgetName)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            TextField("Title", text: $model.draftWidgetTitle)
                            TextEditor(text: $model.draftWidgetHTML)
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
