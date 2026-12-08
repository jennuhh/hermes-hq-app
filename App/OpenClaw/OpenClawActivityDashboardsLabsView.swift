// Dedicated OpenClaw Activity & Audit, Dashboards, and Labs screens backed by `audit.*`, `artifacts.list`,
// `taskSuggestions.*`, `board.*`, `sessions.list`, and `config.get` / `config.patch`.

import Observation
import SwiftUI
import UIKit

// MARK: - Activity & Audit Screen

@MainActor
enum OpenClawActivityScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawActivityModel(client: client, account: account)
        let page = MorePageController(title: "Activity", identifier: "openclaw.activity.page", OpenClawActivityView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawActivityModel {
    enum Tab: String, CaseIterable, Identifiable {
        case feed = "Activity"
        case suggestions = "Suggestions"
        case artifacts = "Artifacts"
        var id: String { rawValue }
    }

    struct AuditEvent: Identifiable, Hashable {
        var id: String
        var kind: String
        var title: String
        var detail: String
        var status: String
        var runId: String?
        var sessionKey: String?
        var timestamp: String
    }

    struct TaskSuggestion: Identifiable, Hashable {
        var id: String
        var title: String
        var detail: String
        var status: String
    }

    struct ArtifactRow: Identifiable, Hashable {
        var id: String
        var title: String
        var kind: String
        var path: String
    }

    let client: any GatewayClient
    let account: GatewayAccount

    var selectedTab: Tab = .feed
    var events: [AuditEvent] = []
    var suggestions: [TaskSuggestion] = []
    var artifacts: [ArtifactRow] = []
    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    // Run audit inspector
    var inspectedRunId = ""
    var inspectedRunJSON = ""
    var showRunSheet = false

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let res: JSONValue
            if let act = try? await client.call("audit.activity.list", .object(["limit": .number(60)]), timeout: .seconds(15)) {
                res = act
            } else {
                res = try await client.call("audit.list", .object(["limit": .number(60)]), timeout: .seconds(15))
            }
            let raw = res["events"]?.array ?? res["items"]?.array ?? []
            events = raw.enumerated().map { idx, e in
                let id = e["id"]?.string ?? e["eventId"]?.string ?? "ev-\(idx)"
                let kind = e["kind"]?.string ?? e["type"]?.string ?? "event"
                let title = e["title"]?.string ?? e["summary"]?.string ?? e["action"]?.string ?? kind
                let detail = e["detail"]?.string ?? e["reason"]?.string ?? e["sessionKey"]?.string ?? ""
                let status = e["status"]?.string ?? e["outcome"]?.string ?? ""
                let runId = e["runId"]?.string
                let sessionKey = e["sessionKey"]?.string
                let ts = e["timestamp"]?.string ?? e["createdAt"]?.string ?? ""
                return AuditEvent(id: id, kind: kind, title: title, detail: detail, status: status, runId: runId, sessionKey: sessionKey, timestamp: ts)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let sug = try? await client.call("taskSuggestions.list", .object([:]), timeout: .seconds(12)) {
            let raw = sug["suggestions"]?.array ?? sug["items"]?.array ?? []
            suggestions = raw.compactMap { s in
                guard let id = s["id"]?.string, !id.isEmpty else { return nil }
                return TaskSuggestion(
                    id: id,
                    title: s["title"]?.string ?? s["prompt"]?.string ?? id,
                    detail: s["description"]?.string ?? s["reason"]?.string ?? "",
                    status: s["status"]?.string ?? "pending"
                )
            }
        }

        if let art = try? await client.call("artifacts.list", .object(["limit": .number(50)]), timeout: .seconds(12)) {
            let raw = art["artifacts"]?.array ?? art["items"]?.array ?? []
            artifacts = raw.enumerated().map { idx, a in
                ArtifactRow(
                    id: a["id"]?.string ?? "art-\(idx)",
                    title: a["title"]?.string ?? a["name"]?.string ?? a["path"]?.string ?? "Artifact",
                    kind: a["kind"]?.string ?? a["mimeType"]?.string ?? "file",
                    path: a["path"]?.string ?? a["sessionKey"]?.string ?? ""
                )
            }
        }
    }

    func inspectRun(_ runId: String) async {
        busy = true
        defer { busy = false }
        do {
            let res = try await client.call("audit.run.inspect", .object(["runId": .string(runId)]), timeout: .seconds(15))
            let data = try res.encoded()
            if let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: pretty, encoding: .utf8) {
                inspectedRunJSON = str
            } else {
                inspectedRunJSON = String(data: data, encoding: .utf8) ?? "{}"
            }
            inspectedRunId = runId
            showRunSheet = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func actOnSuggestion(_ suggestion: TaskSuggestion, accept: Bool) async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        let method = accept ? "taskSuggestions.accept" : "taskSuggestions.dismiss"
        do {
            _ = try await client.call(method, .object(["id": .string(suggestion.id)]), timeout: .seconds(15))
            banner = accept ? "Accepted \"\(suggestion.title)\"." : "Dismissed \"\(suggestion.title)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawActivityView: View {
    @Bindable var model: OpenClawActivityModel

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
            if let err = model.errorMessage {
                Section {
                    Text(err)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(.red)
                }
            }

            Section {
                HQSegmentedPicker("View", options: OpenClawActivityModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.selectedTab)
                    .labelsHidden()
            }

            switch model.selectedTab {
            case .feed:
                Section("Audit & Run Activity (\(model.events.count))") {
                    if model.loading && model.events.isEmpty {
                        ProgressView("Loading activity…")
                    } else if model.events.isEmpty {
                        Text("No recent audit activity.")
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.events) { ev in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(ev.title)
                                        .font(Font.hqSystem(.body, weight: .medium))
                                    Spacer()
                                    if !ev.status.isEmpty {
                                        Text(ev.status)
                                            .font(Font.hqSystem(.caption, weight: .semibold))
                                            .foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                if !ev.detail.isEmpty {
                                    Text(ev.detail)
                                        .font(Font.hqSystem(.footnote))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(2)
                                }
                                HStack(spacing: 10) {
                                    Text(ev.kind)
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                    if let runId = ev.runId, !runId.isEmpty {
                                        Button("Inspect Run") {
                                            Task { await model.inspectRun(runId) }
                                        }
                                        .font(Font.hqSystem(.caption, weight: .semibold))
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

            case .suggestions:
                Section("Task Suggestions (\(model.suggestions.count))") {
                    if model.suggestions.isEmpty {
                        Text("No pending task suggestions.")
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.suggestions) { s in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(s.title)
                                    .font(Font.hqSystem(.body, weight: .medium))
                                if !s.detail.isEmpty {
                                    Text(s.detail)
                                        .font(Font.hqSystem(.footnote))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                HStack(spacing: 12) {
                                    Button("Accept") {
                                        Task { await model.actOnSuggestion(s, accept: true) }
                                    }
                                    .disabled(model.busy)
                                    Button("Dismiss", role: .destructive) {
                                        Task { await model.actOnSuggestion(s, accept: false) }
                                    }
                                    .disabled(model.busy)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

            case .artifacts:
                Section("Generated Artifacts (\(model.artifacts.count))") {
                    if model.artifacts.isEmpty {
                        Text("No artifacts recorded.")
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.artifacts) { art in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(art.title)
                                        .font(Font.hqSystem(.body, weight: .medium))
                                    Spacer()
                                    Text(art.kind)
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                if !art.path.isEmpty {
                                    Text(art.path)
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                            }
                        }
                    }
                }
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(isPresented: $model.showRunSheet) {
            NavigationStack {
                ScrollView {
                    Text(model.inspectedRunJSON)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .navigationTitle("Run \(model.inspectedRunId.prefix(8))")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.showRunSheet = false }
                    }
                }
            }
        }
    }
}

// MARK: - Dashboards Screen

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
    struct DashboardSession: Identifiable, Hashable {
        var id: String { sessionKey }
        var sessionKey: String
        var title: String
        var agentId: String
        var status: String
    }

    struct WidgetItem: Identifiable, Hashable {
        var id: String { "\(name)-\(instanceId ?? "")" }
        var name: String
        var title: String
        var kind: String
        var grantState: String
        var revision: Int
        var instanceId: String?
        var summary: String
    }

    let client: any GatewayClient
    let account: GatewayAccount

    var sessions: [DashboardSession] = []
    var selectedSessionKey = ""
    var widgets: [WidgetItem] = []
    var tabNames: [String] = []
    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let res = try await client.call("sessions.list", .object([
                "rowMode": .string("compact"),
                "limit": .number(100),
            ]), timeout: .seconds(15))
            let raw = res["sessions"]?.array ?? []
            let boardSessions = raw.filter { row in
                row["hasBoard"]?.bool == true || row["board"] != nil || (row["widgetCount"]?.int ?? 0) > 0
            }
            let list = boardSessions.isEmpty ? Array(raw.prefix(20)) : boardSessions
            sessions = list.compactMap { s in
                guard let key = s["key"]?.string ?? s["sessionKey"]?.string, !key.isEmpty else { return nil }
                return DashboardSession(
                    sessionKey: key,
                    title: s["label"]?.string ?? s["derivedTitle"]?.string ?? key,
                    agentId: s["agentId"]?.string ?? "main",
                    status: s["status"]?.string ?? "idle"
                )
            }
            if selectedSessionKey.isEmpty, let first = sessions.first {
                selectedSessionKey = first.sessionKey
            }
            if !selectedSessionKey.isEmpty {
                await loadBoard(sessionKey: selectedSessionKey)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadBoard(sessionKey: String) async {
        guard !sessionKey.isEmpty else { return }
        busy = true
        defer { busy = false }
        do {
            let snap = try await client.call("board.get", .object(["sessionKey": .string(sessionKey)]), timeout: .seconds(15))
            let rawTabs = snap["tabs"]?.array ?? []
            tabNames = rawTabs.compactMap { $0["title"]?.string ?? $0["label"]?.string ?? $0["id"]?.string }
            let rawWidgets = snap["widgets"]?.array ?? []
            widgets = rawWidgets.compactMap { w in
                guard let name = w["name"]?.string, !name.isEmpty else { return nil }
                let title = w["title"]?.string ?? name
                let kind = w["contentKind"]?.string ?? w["kind"]?.string ?? "widget"
                let grant = w["grantState"]?.string ?? "none"
                let rev = w["revision"]?.int ?? 0
                let inst = w["instanceId"]?.string
                let summary = w["description"]?.string ?? w["url"]?.string ?? w["pluginKind"]?.string ?? ""
                return WidgetItem(name: name, title: title, kind: kind, grantState: grant, revision: rev, instanceId: inst, summary: summary)
            }
        } catch {
            widgets = []
            tabNames = []
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func grantWidget(_ widget: WidgetItem, allow: Bool) async {
        guard !selectedSessionKey.isEmpty else { return }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(selectedSessionKey),
            "name": .string(widget.name),
            "decision": .string(allow ? "grant" : "reject"),
            "revision": .number(Double(widget.revision)),
        ]
        if let inst = widget.instanceId { params["instanceId"] = .string(inst) }
        do {
            _ = try await client.call("board.widget.grant", .object(params), timeout: .seconds(15))
            banner = allow ? "Granted widget \"\(widget.title)\"." : "Rejected widget \"\(widget.title)\"."
            await loadBoard(sessionKey: selectedSessionKey)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawDashboardsView: View {
    @Bindable var model: OpenClawDashboardsModel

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
            if let err = model.errorMessage {
                Section {
                    Text(err)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(.red)
                }
            }

            Section("Session Dashboard") {
                if model.sessions.isEmpty {
                    Text(model.loading ? "Loading sessions…" : "No dashboards created in sessions yet.")
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    Picker("Session", selection: $model.selectedSessionKey) {
                        ForEach(model.sessions) { s in
                            Text("\(s.title) (\(s.agentId))").tag(s.sessionKey)
                        }
                    }
                    .onChange(of: model.selectedSessionKey) { _, next in
                        Task { await model.loadBoard(sessionKey: next) }
                    }
                }

                if !model.tabNames.isEmpty {
                    LabeledContent("Board Tabs", value: model.tabNames.joined(separator: ", "))
                }
            }

            Section("Widgets (\(model.widgets.count))") {
                if model.widgets.isEmpty {
                    Text("No widgets on this session's dashboard.")
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.widgets) { widget in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(widget.title)
                                    .font(Font.hqSystem(.body, weight: .medium))
                                Spacer()
                                Text(widget.kind)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            if !widget.summary.isEmpty {
                                Text(widget.summary)
                                    .font(Font.hqSystem(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            HStack(spacing: 12) {
                                Text("Grant: \(widget.grantState)")
                                    .font(Font.hqSystem(.caption))
                                    .foregroundStyle(widget.grantState == "pending" ? Color.hqOrange : Color.hqLabel2)
                                if widget.grantState == "pending" {
                                    Button("Allow") {
                                        Task { await model.grantWidget(widget, allow: true) }
                                    }
                                    .disabled(model.busy)
                                    Button("Reject", role: .destructive) {
                                        Task { await model.grantWidget(widget, allow: false) }
                                    }
                                    .disabled(model.busy)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
    }
}

// MARK: - Labs Screen (Official OpenClaw 2026.10.2 Experimental Features)

@MainActor
enum OpenClawLabsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawLabsModel(client: client, account: account)
        let page = MorePageController(title: "Labs", identifier: "openclaw.labs.page", OpenClawLabsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawLabsModel {
    let client: any GatewayClient
    let account: GatewayAccount

    var decisionAssistance = false
    var codeMode = true
    var codeModeExecutor = "node"
    var toolSearch = true
    var customPluginUi = false
    var hostDesktop = false
    var workerDesktop = false

    var baseHash = ""
    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.call("config.get", .object([:]), timeout: .seconds(15))
            baseHash = res["hash"]?.string ?? ""
            let root = res["config"] ?? res["parsed"] ?? .object([:])

            decisionAssistance = root["agents"]?["defaults"]?["experimental"]?["decisionAssistance"]?.bool ?? false

            let cm = root["tools"]?["codeMode"]
            if cm == nil {
                codeMode = true
                codeModeExecutor = "node"
            } else if let b = cm?.bool {
                codeMode = b
                codeModeExecutor = "node"
            } else if let s = cm?.string {
                codeMode = (s == "auto")
                codeModeExecutor = "node"
            } else {
                let en = cm?["enabled"]
                codeMode = (en == nil) || (en?.bool == true) || (en?.string == "auto")
                codeModeExecutor = cm?["executor"]?.string == "quickjs" ? "quickjs" : "node"
            }

            let ts = root["tools"]?["toolSearch"]
            if ts == nil {
                toolSearch = true
            } else if let b = ts?.bool {
                toolSearch = b
            } else {
                toolSearch = ts?["enabled"]?.bool ?? true
            }

            customPluginUi = root["gateway"]?["controlUi"]?["experimental"]?["customPlugins"]?.bool ?? false
            hostDesktop = root["desktop"]?["host"]?["enabled"]?.bool ?? false
            workerDesktop = root["cloudWorkers"]?["desktop"]?.bool ?? false
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func patchLab(_ patch: JSONValue, note: String) async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            let current = try await client.call("config.get", .object([:]), timeout: .seconds(12))
            let hash = current["hash"]?.string ?? baseHash
            let data = try patch.encoded()
            let raw = String(data: data, encoding: .utf8) ?? "{}"
            var params: [String: JSONValue] = [
                "raw": .string(raw),
                "note": .string(note),
            ]
            if !hash.isEmpty { params["baseHash"] = .string(hash) }
            _ = try await client.call("config.patch", .object(params), timeout: .seconds(20))
            banner = "Updated \(note)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawLabsView: View {
    @Bindable var model: OpenClawLabsModel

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
            if let err = model.errorMessage {
                Section {
                    Text(err)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(.red)
                }
            }

            Section {
                Text("Experimental OpenClaw agent, tool, plugin UI, and desktop capabilities.")
                    .font(Font.hqSystem(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }

            Section("Experimental Capabilities") {
                Toggle("Decision Assistance", isOn: Binding(
                    get: { model.decisionAssistance },
                    set: { v in
                        model.decisionAssistance = v
                        Task {
                            await model.patchLab(
                                .object(["agents": .object(["defaults": .object(["experimental": .object(["decisionAssistance": .bool(v)])])])]),
                                note: "labs: decisionAssistance"
                            )
                        }
                    }
                ))
                .disabled(model.busy)

                Toggle("Code Mode", isOn: Binding(
                    get: { model.codeMode },
                    set: { v in
                        model.codeMode = v
                        Task {
                            await model.patchLab(
                                .object(["tools": .object(["codeMode": .object(["enabled": v ? .string("auto") : .bool(false)])])]),
                                note: "labs: codeMode"
                            )
                        }
                    }
                ))
                .disabled(model.busy)

                if model.codeMode {
                    Picker("Code Mode Executor", selection: Binding(
                        get: { model.codeModeExecutor },
                        set: { v in
                            model.codeModeExecutor = v
                            Task {
                                await model.patchLab(
                                    .object(["tools": .object(["codeMode": .object(["enabled": .string("auto"), "executor": v == "node" ? .null : .string(v)])])]),
                                    note: "labs: codeModeExecutor"
                                )
                            }
                        }
                    )) {
                        Text("Node.js").tag("node")
                        Text("QuickJS Sandbox").tag("quickjs")
                    }
                    .disabled(model.busy)
                }

                Toggle("Tool Search", isOn: Binding(
                    get: { model.toolSearch },
                    set: { v in
                        model.toolSearch = v
                        Task {
                            await model.patchLab(
                                .object(["tools": .object(["toolSearch": .object(["enabled": .bool(v), "mode": .string("tools")])])]),
                                note: "labs: toolSearch"
                            )
                        }
                    }
                ))
                .disabled(model.busy)

                Toggle("Custom Plugin UI", isOn: Binding(
                    get: { model.customPluginUi },
                    set: { v in
                        model.customPluginUi = v
                        Task {
                            await model.patchLab(
                                .object(["gateway": .object(["controlUi": .object(["experimental": .object(["customPlugins": .bool(v)])])])]),
                                note: "labs: customPluginUi"
                            )
                        }
                    }
                ))
                .disabled(model.busy)

                Toggle("Host Desktop Control", isOn: Binding(
                    get: { model.hostDesktop },
                    set: { v in
                        model.hostDesktop = v
                        Task {
                            await model.patchLab(
                                .object(["desktop": .object(["host": .object(["enabled": .bool(v)])])]),
                                note: "labs: hostDesktop"
                            )
                        }
                    }
                ))
                .disabled(model.busy)

                Toggle("Cloud Worker Desktop", isOn: Binding(
                    get: { model.workerDesktop },
                    set: { v in
                        model.workerDesktop = v
                        Task {
                            await model.patchLab(
                                .object(["cloudWorkers": .object(["desktop": .bool(v)])]),
                                note: "labs: workerDesktop"
                            )
                        }
                    }
                ))
                .disabled(model.busy)
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
    }
}
