// OpenClaw-native Dashboards & Session Progress Cards (`sessions.list(hasBoard:true)`, `board.*`, `progressCard.*`,
// live `board.changed`/`board.command`/`progressCard.changed` WS updates, and isolated `OpenClawWidgetSurfaceView`).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawDashboardsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawDashboardsModel(client: client, account: account)
        let page = MorePageController(title: "Dashboards", identifier: "openclaw.dashboards.page", OpenClawDashboardsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawDashboardsModel {
    enum SortMode: String, CaseIterable, Identifiable {
        case recent = "Recently Updated"
        case title = "Title"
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
    var expandedWidgetIds: Set<String> = []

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

    private func parseProgressCardResponse(_ res: JSONValue) {
        guard let card = res["card"], card.object != nil else {
            progressCard = nil
            return
        }
        let steps: [ProgressStep] = (card["steps"]?.array ?? []).enumerated().compactMap { idx, st in
            guard let text = RosterText.trimmed(st["step"]) else { return nil }
            return ProgressStep(index: idx, step: text, status: st["status"]?.string ?? "pending")
        }
        progressCard = ProgressCardState(
            revision: max(1, card["revision"]?.int ?? 1),
            updatedAtMs: card["updatedAt"]?.double ?? 0,
            markdown: card["markdown"]?.string ?? "",
            steps: steps
        )
    }

    func handleLiveEvent(_ event: OpenClawServerEvent) async {
        let sk = event.payload["sessionKey"]?.string ?? ""
        guard sk.isEmpty || sk == selectedSessionKey else { return }
        switch event.name {
        case "board.changed":
            if !selectedSessionKey.isEmpty {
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

struct OpenClawDashboardsView: View {
    @Bindable var model: OpenClawDashboardsModel

    var body: some View {
        List {
            if let banner = model.banner {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.hqGreen)
                        Text(banner).font(Font.hqSystem(.footnote))
                    }
                }
            }
            if let err = model.errorMessage {
                Section {
                    Text(err).font(Font.hqSystem(.footnote)).foregroundStyle(Color.hqRed)
                }
            }

            gallerySection

            if !model.selectedSessionKey.isEmpty {
                tabsAndWidgetsSection
                if model.progressCardSupported {
                    progressCardSection
                }
            }
        }
        .hqGroupedPage()
        .searchable(text: $model.gallerySearch, prompt: "Search dashboards")
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["board.changed", "board.command", "progressCard.changed"]) { ev in
            await model.handleLiveEvent(ev)
        }
        .sheet(isPresented: $model.showNewTabSheet) {
            NavigationStack {
                Form {
                    Section("New Dashboard Tab") {
                        TextField("Tab Title", text: $model.draftTabTitle)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Add Tab")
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
                    Section("Rename Tab") {
                        TextField("Tab Title", text: $model.renameTabTitle)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Rename Tab")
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
                    Section("HTML Widget") {
                        TextField("Widget ID (slug)", text: $model.draftWidgetName)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Title", text: $model.draftWidgetTitle)
                        TextEditor(text: $model.draftWidgetHTML)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .frame(minHeight: 160)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Add Widget")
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
                    Section("Progress Card Markdown") {
                        TextEditor(text: $model.draftProgressMarkdown)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .frame(minHeight: 200)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Edit Progress Card")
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

    @ViewBuilder
    private var gallerySection: some View {
        Section("Dashboards Gallery (\(model.filteredSessions.count))") {
            if model.sessions.isEmpty {
                Text(model.loading ? "Loading dashboards…" : "No session dashboards created yet.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                if model.availableAuthors.count > 1 {
                    Picker("Author", selection: $model.authorFilter) {
                        Text("All Authors").tag("all")
                        ForEach(model.availableAuthors, id: \.self) { a in
                            Text(a).tag(a)
                        }
                    }
                }
                Picker("Sort", selection: $model.sortMode) {
                    ForEach(OpenClawDashboardsModel.SortMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                Picker("Session", selection: $model.selectedSessionKey) {
                    ForEach(model.filteredSessions) { s in
                        let live = s.status == "running" ? " ● Live" : ""
                        Text("\(s.title) (\(s.agentId))\(live)").tag(s.sessionKey)
                    }
                }
                .onChange(of: model.selectedSessionKey) { _, next in
                    model.expandedWidgetIds.removeAll()
                    Task {
                        await model.loadBoard(sessionKey: next)
                        await model.loadProgressCard(sessionKey: next)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        model.openSelectedSessionInChat()
                    } label: {
                        Label("Open Session", systemImage: "bubble.left.and.text.bubble.right")
                    }
                    .disabled(model.selectedSessionKey.isEmpty)

                    if model.hasMoreSessions {
                        Spacer()
                        Button("Load More") {
                            Task { await model.load(appendSessions: true) }
                        }
                        .disabled(model.loading)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tabsAndWidgetsSection: some View {
        Section("Board Tabs") {
            if !model.tabs.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.tabs) { tab in
                            let selected = model.selectedTabId == tab.tabId
                            Button {
                                model.selectedTabId = tab.tabId
                            } label: {
                                Text(tab.title)
                                    .font(Font.hqSystem(.caption, weight: selected ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(selected ? Color.hqTint.opacity(0.18) : Color.hqFill3)
                                    .foregroundStyle(selected ? Color.hqTint : Color.hqLabel)
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if model.canWriteBoard {
                                    Button("Rename Tab") {
                                        model.renameTabTitle = tab.title
                                        model.renamingTab = tab
                                    }
                                    if model.tabs.count > 1 {
                                        Button("Delete Tab", role: .destructive) {
                                            Task { await model.deleteTab(tab) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if model.canWriteBoard {
                HStack(spacing: 12) {
                    Button { model.showNewTabSheet = true } label: {
                        Label("Add Tab", systemImage: "plus.square")
                    }
                    .disabled(model.busy)
                    Spacer()
                    Button { model.showAddWidgetSheet = true } label: {
                        Label("Add HTML Widget", systemImage: "rectangle.badge.plus")
                    }
                    .disabled(model.busy)
                }
            }
        }

        Section("Widgets (\(model.activeTabWidgets.count))") {
            if model.activeTabWidgets.isEmpty {
                Text("No widgets on this tab.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.activeTabWidgets) { widget in
                    widgetRow(widget)
                }
            }
        }
    }

    private func widgetRow(_ widget: OpenClawDashboardsModel.WidgetItem) -> some View {
        let isExpanded = model.expandedWidgetIds.contains(widget.id)
        let desc = model.widgetDescriptor(for: widget)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(widget.title)
                        .font(Font.hqSystem(.body, weight: .medium))
                    Text("\(widget.kindLabel ?? widget.contentKind) · \(widget.sizeW)×\(widget.sizeH) · rev \(widget.revision)")
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                }
                Spacer()
                Text(widget.grantState)
                    .font(Font.hqSystem(.caption, weight: .semibold))
                    .foregroundStyle(widget.grantState == "pending" ? Color.hqOrange : (widget.grantState == "rejected" ? Color.hqRed : Color.hqGreen))
            }

            if !widget.declaredSummary.isEmpty || !widget.declaredTools.isEmpty || !widget.declaredNetOrigins.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    if !widget.declaredSummary.isEmpty {
                        Text(widget.declaredSummary.joined(separator: " • "))
                            .font(Font.hqSystem(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    if !widget.declaredTools.isEmpty {
                        Text("Tools: \(widget.declaredTools.joined(separator: ", "))")
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel3)
                    }
                    if !widget.declaredNetOrigins.isEmpty {
                        Text("Network: \(widget.declaredNetOrigins.joined(separator: ", "))")
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel3)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.hqFill3, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if widget.grantState == "pending" {
                HStack(spacing: 12) {
                    if !model.canApproveWidgets {
                        Text("Requires operator.approvals scope to grant.")
                            .font(Font.hqSystem(.caption))
                            .foregroundStyle(Color.hqOrange)
                    } else if widget.instanceId?.isEmpty != false {
                        Text("Missing widget instanceId — pull to refresh.")
                            .font(Font.hqSystem(.caption))
                            .foregroundStyle(Color.hqOrange)
                    } else {
                        Button("Grant Capabilities") {
                            Task { await model.grantWidget(widget, allow: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy)
                        Button("Reject", role: .destructive) {
                            Task { await model.grantWidget(widget, allow: false) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.busy)
                    }
                }
            }

            if let desc {
                Button(isExpanded ? "Hide Interactive Widget" : "Render Interactive Widget") {
                    if isExpanded { model.expandedWidgetIds.remove(widget.id) }
                    else { model.expandedWidgetIds.insert(widget.id) }
                }
                .font(Font.hqSystem(.caption, weight: .semibold))
                .buttonStyle(.bordered)

                if isExpanded {
                    OpenClawWidgetSurfaceView(
                        client: model.client,
                        account: model.account,
                        descriptor: desc,
                        onNeedsTicketRefresh: {
                            await model.loadBoard(sessionKey: model.selectedSessionKey)
                        }
                    )
                }
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if model.canWriteBoard {
                if model.tabs.count > 1 {
                    Menu("Move to Tab") {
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
                Button("Remove Widget", role: .destructive) {
                    Task { await model.removeWidget(widget) }
                }
            }
        }
    }

    @ViewBuilder
    private var progressCardSection: some View {
        Section("Session Progress Card") {
            if let pc = model.progressCard {
                if !pc.steps.isEmpty {
                    ForEach(pc.steps) { st in
                        HStack(spacing: 8) {
                            Image(systemName: st.status == "completed" ? "checkmark.circle.fill" : (st.status == "in_progress" ? "clock.fill" : "circle"))
                                .foregroundStyle(st.status == "completed" ? Color.hqGreen : (st.status == "in_progress" ? Color.hqTint : Color.hqLabel3))
                            Text(st.step).font(Font.hq(.footnote))
                        }
                    }
                }
                if !pc.markdown.isEmpty {
                    Text(pc.markdown)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .textSelection(.enabled)
                }
            } else {
                Text("No progress card recorded for this session yet.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
            if model.canWriteBoard {
                HStack(spacing: 12) {
                    Button("Refresh Card") {
                        Task { await model.refreshProgressCard() }
                    }
                    .disabled(model.busy)
                    Spacer()
                    Button("Edit Notes") {
                        model.draftProgressMarkdown = model.progressCard?.markdown ?? ""
                        model.showEditProgressSheet = true
                    }
                    .disabled(model.busy)
                }
            }
        }
    }
}
