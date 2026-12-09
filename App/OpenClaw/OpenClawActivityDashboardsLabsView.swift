// Dedicated OpenClaw Activity (Sessions Feed, Live Runs/Tools, Audit & Run Inspector, Task Suggestions, Artifacts)
// and Labs (`OpenClawLabsEngine` backed by `OpenClawConfigPatcher` reading `sourceConfig ?? resolved ?? config`).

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
        case feed = "Feed"
        case live = "Live"
        case audit = "Audit"
        case suggestions = "Tasks"
        case artifacts = "Artifacts"
        var id: String { rawValue }
    }

    struct SessionFeedRow: Identifiable, Hashable {
        var id: String { key }
        var key: String
        var title: String
        var agentId: String
        var status: String
        var summaryHeadline: String?
        var summaryText: String?
        var updatedAtMs: Double
        var branch: String?
    }

    struct LiveToolEvent: Identifiable, Hashable {
        var id: String
        var sessionKey: String
        var runId: String?
        var toolName: String
        var status: String // running | done | error
        var detail: String
        var receivedAt: Date
    }

    typealias AuditEvent = OpenClawActivitySupport.AuditEventRow
    typealias TaskSuggestion = OpenClawActivitySupport.TaskSuggestionRow
    typealias ArtifactRow = OpenClawActivitySupport.ArtifactSummaryRow

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var selectedTab: Tab = .feed

    // Sessions Activity Feed
    var feedSessions: [SessionFeedRow] = []
    var pulseCounts: [Int] = []
    var feedPeople: [(id: String, label: String)] = []
    var feedPeopleFilter = "__all__"

    // Live Activity
    var activeSessions: [SessionFeedRow] = []
    var liveEvents: [LiveToolEvent] = []
    var liveFilterText = ""
    var liveStatusFilter = "all"

    // Audit Activity
    var events: [AuditEvent] = []
    var auditKindFilter = "all" // all | agent_run | tool_action | message
    var auditStatusFilter = "all"
    var auditNextCursor: String?
    var loadingMoreAudit = false

    // Task Suggestions
    var suggestions: [TaskSuggestion] = []
    var acceptModeByTask: [String: String] = [:] // taskId -> worktree | local | cloud | session

    // Artifacts (strictly requires sessionKey or runId!)
    var artifactSessions: [(key: String, label: String, agentId: String)] = []
    var selectedArtifactSessionKey = ""
    var artifactRunIdFilter = ""
    var artifactImagesOnly = false
    var artifacts: [ArtifactRow] = []
    var artifactPreviewImage: UIImage?
    var artifactPreviewTitle = ""
    var showArtifactImagePreview = false

    // Inspector
    var inspectorModel: OpenClawRunInspectorModel?

    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "taskSuggestions.accept")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "taskSuggestions.dismiss")
    }

    var filteredLiveEvents: [LiveToolEvent] {
        let q = liveFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return liveEvents.filter { ev in
            if liveStatusFilter != "all" && ev.status != liveStatusFilter { return false }
            if !q.isEmpty {
                let hay = "\(ev.toolName) \(ev.sessionKey) \(ev.detail)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    func openSession(_ key: String, agentId: String? = nil) {
        guard !key.isEmpty else { return }
        NotificationHub.shared.openChat?(key, agentId)
    }

    func openInspector(runId: String = "", executionId: String = "") {
        inspectorModel = OpenClawRunInspectorModel(client: client, runId: runId, executionId: executionId)
    }

    // MARK: Load All Tabs

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        await loadSessionsFeed()
        await loadActiveSessions()
        await loadAudit(append: false)
        await loadSuggestions()
        await loadArtifacts()
    }

    func loadSessionsFeed() async {
        let nowMs = Date().timeIntervalSince1970 * 1000
        let hourMs = 3_600_000.0
        let boundaries = (0...12).map { nowMs - Double(12 - $0) * hourMs }
        var params: [String: JSONValue] = [
            "includeActivitySummary": .bool(true),
            "activityPulseBoundaries": .array(boundaries.map(JSONValue.number)),
            "sortBy": .string("activity"),
            "includePeople": .bool(true),
            "limit": .number(40),
        ]
        if feedPeopleFilter == "__me__" {
            params["involvingMe"] = .bool(true)
        } else if feedPeopleFilter != "__all__" {
            params["involvingProfileId"] = .string(feedPeopleFilter)
        }

        do {
            let res = try await client.openClawNativeRequest("sessions.list", params: .object(params), timeout: .seconds(15))
            let rows = (res["sessions"]?.array ?? []).compactMap(parseSessionFeedRow)
            feedSessions = rows
            artifactSessions = rows.map { ($0.key, $0.title, $0.agentId) }
            if selectedArtifactSessionKey.isEmpty, let first = rows.first {
                selectedArtifactSessionKey = first.key
            }

            if let buckets = res["activityPulse"]?["buckets"]?.array ?? res["activityPulse"]?.array {
                pulseCounts = buckets.map { $0["count"]?.int ?? $0.int ?? 0 }
            }
            feedPeople = (res["people"]?.array ?? []).compactMap { p in
                guard let id = RosterText.trimmed(p["profileId"]) ?? RosterText.trimmed(p["id"]) else { return nil }
                return (id: id, label: RosterText.trimmed(p["displayName"]) ?? RosterText.trimmed(p["label"]) ?? id)
            }

            // Ensure durable summaries in a single small batch (<= 20) for rows lacking one
            let missing = rows.filter { $0.summaryHeadline == nil && $0.summaryText == nil }.prefix(20)
            if !missing.isEmpty, canWrite, handshake?.supportsMethod("sessions.activitySummary.ensure") != false {
                let batch: [JSONValue] = missing.map { .object(["key": .string($0.key), "agentId": .string($0.agentId)]) }
                if let ensured = try? await client.openClawNativeRequest("sessions.activitySummary.ensure", params: .object(["sessions": .array(batch)]), timeout: .seconds(15)) {
                    var summaryByKey: [String: (String?, String?)] = [:]
                    for row in ensured["sessions"]?.array ?? [] {
                        if let k = row["key"]?.string {
                            let s = row["activitySummary"]
                            summaryByKey[k] = (RosterText.trimmed(s?["headline"]), RosterText.trimmed(s?["summary"]) ?? RosterText.trimmed(s?["text"]))
                        }
                    }
                    if !summaryByKey.isEmpty {
                        feedSessions = feedSessions.map { r in
                            var copy = r
                            if let got = summaryByKey[r.key] {
                                copy.summaryHeadline = got.0 ?? copy.summaryHeadline
                                copy.summaryText = got.1 ?? copy.summaryText
                            }
                            return copy
                        }
                    }
                }
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadActiveSessions() async {
        if let res = try? await client.openClawNativeRequest("sessions.list", params: .object([
            "activeOnly": .bool(true),
            "limit": .number(30),
        ]), timeout: .seconds(12)) {
            activeSessions = (res["sessions"]?.array ?? []).compactMap(parseSessionFeedRow)
        }
    }

    func loadAudit(append: Bool) async {
        if append { loadingMoreAudit = true }
        defer { loadingMoreAudit = false }

        var params: [String: JSONValue] = ["limit": .number(60)]
        if auditKindFilter != "all" { params["kind"] = .string(auditKindFilter) }
        if auditStatusFilter != "all" { params["status"] = .string(auditStatusFilter) }
        if append, let cursor = auditNextCursor, !cursor.isEmpty { params["cursor"] = .string(cursor) }

        do {
            let res: JSONValue
            do {
                res = try await client.openClawNativeRequest("audit.activity.list", params: .object(params), timeout: .seconds(15))
            } catch let err where OpenClawErrors.isUnknownMethod(err) {
                var legacy = params
                if legacy["kind"]?.string == "message" { legacy.removeValue(forKey: "kind") }
                res = try await client.openClawNativeRequest("audit.list", params: .object(legacy), timeout: .seconds(15))
            }
            let raw = res["events"]?.array ?? res["items"]?.array ?? []
            let parsed = raw.enumerated().map { OpenClawActivitySupport.parseAuditEvent($0.element, fallbackIndex: events.count + $0.offset) }
            if append {
                let seen = Set(events.map(\.id))
                events.append(contentsOf: parsed.filter { !seen.contains($0.id) })
            } else {
                events = parsed
            }
            auditNextCursor = RosterText.trimmed(res["nextCursor"])
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadSuggestions() async {
        do {
            let sug = try await client.openClawNativeRequest("taskSuggestions.list", params: .object([:]), timeout: .seconds(12))
            let raw = sug["suggestions"]?.array ?? []
            suggestions = raw.compactMap(OpenClawActivitySupport.parseTaskSuggestion)
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            errorMessage = OpenClawErrors.message(for: err)
        } catch {}
    }

    func actOnSuggestion(_ suggestion: TaskSuggestion, accept: Bool) async {
        if accept && !isAdmin {
            errorMessage = "Accepting task suggestions requires operator.admin scope."
            return
        }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            if accept {
                let mode = acceptModeByTask[suggestion.id] ?? "worktree"
                let params = OpenClawActivitySupport.buildTaskAcceptParams(
                    taskId: suggestion.id,
                    mode: mode,
                    cwd: suggestion.cwd.isEmpty ? nil : suggestion.cwd
                )
                let res = try await client.openClawNativeRequest("taskSuggestions.accept", params: params, timeout: .seconds(25))
                banner = "Accepted \"\(suggestion.title)\" (\(mode))."
                await loadSuggestions()
                if let key = RosterText.trimmed(res["key"]) {
                    openSession(key, agentId: suggestion.agentId)
                }
            } else {
                let params = OpenClawActivitySupport.buildTaskDismissParams(taskId: suggestion.id)
                _ = try await client.openClawNativeRequest("taskSuggestions.dismiss", params: params, timeout: .seconds(15))
                banner = "Dismissed \"\(suggestion.title)\"."
                await loadSuggestions()
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadArtifacts() async {
        guard let params = OpenClawActivitySupport.buildArtifactsListParams(
            sessionKey: selectedArtifactSessionKey,
            runId: artifactRunIdFilter,
            imagesOnly: artifactImagesOnly,
            limit: artifactImagesOnly ? 4 : nil
        ) else {
            artifacts = []
            return
        }
        do {
            let res = try await client.openClawNativeRequest("artifacts.list", params: params, timeout: .seconds(15))
            artifacts = (res["artifacts"]?.array ?? []).compactMap {
                OpenClawActivitySupport.parseArtifact(
                    $0,
                    fallbackSessionKey: selectedArtifactSessionKey.isEmpty ? nil : selectedArtifactSessionKey,
                    fallbackRunId: artifactRunIdFilter.isEmpty ? nil : artifactRunIdFilter
                )
            }
        } catch {
            artifacts = []
            if !OpenClawErrors.isUnknownMethod(error) {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func downloadArtifact(_ art: ArtifactRow) async {
        var params: [String: JSONValue] = ["artifactId": .string(art.id)]
        if let sk = art.sessionKey, !sk.isEmpty { params["sessionKey"] = .string(sk) }
        else if !selectedArtifactSessionKey.isEmpty { params["sessionKey"] = .string(selectedArtifactSessionKey) }
        if let rid = art.runId, !rid.isEmpty { params["runId"] = .string(rid) }
        else if !artifactRunIdFilter.isEmpty { params["runId"] = .string(artifactRunIdFilter) }

        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("artifacts.download", params: .object(params), timeout: .seconds(30))
            let filename = art.filename ?? "\(art.title)"
            if let b64 = res["data"]?.string, !b64.isEmpty {
                if (art.mimeType ?? "").hasPrefix("image/") || art.type == "image",
                   let img = await OpenClawShareHelper.decodeImage(fromBase64: b64) {
                    artifactPreviewImage = img
                    artifactPreviewTitle = art.title
                    showArtifactImagePreview = true
                } else if let data = await OpenClawShareHelper.decodeBase64(b64) {
                    OpenClawShareHelper.share(data: data, filename: filename)
                }
            } else if let rawUrl = RosterText.trimmed(res["url"]),
                      let resolved = URL(string: rawUrl, relativeTo: account.baseURL)?.absoluteURL {
                var req = URLRequest(url: resolved)
                req.timeoutInterval = 25
                if OpenClawDashboardsSupport.sameOrigin(resolved, account.baseURL) {
                    for (k, v) in client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
                }
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    errorMessage = "Artifact download failed (HTTP \(http.statusCode))."
                    return
                }
                if (art.mimeType ?? "").hasPrefix("image/") || art.type == "image",
                   let img = UIImage(data: data) {
                    artifactPreviewImage = img
                    artifactPreviewTitle = art.title
                    showArtifactImagePreview = true
                } else {
                    OpenClawShareHelper.share(data: data, filename: filename)
                }
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func handleLiveEvent(_ ev: OpenClawServerEvent) async {
        switch ev.name {
        case "task.suggestion":
            await loadSuggestions()
        case "sessions.changed":
            await loadActiveSessions()
        case "agent", "session.tool":
            let p = ev.payload
            let sk = RosterText.trimmed(p["sessionKey"]) ?? ""
            let rid = RosterText.trimmed(p["runId"])
            let stream = p["stream"]?.string ?? ev.name
            let toolName = RosterText.trimmed(p["data"]?["name"]) ?? RosterText.trimmed(p["toolName"]) ?? stream
            let phase = (p["data"]?["phase"]?.string ?? p["phase"]?.string ?? p["status"]?.string ?? "").lowercased()
            let mappedStatus: String
            if phase.contains("err") || phase.contains("fail") { mappedStatus = "error" }
            else if phase.contains("end") || phase.contains("done") || phase.contains("result") { mappedStatus = "done" }
            else { mappedStatus = "running" }
            let detail = RosterText.trimmed(p["data"]?["summary"]) ?? RosterText.trimmed(p["data"]?["error"]) ?? phase
            let item = LiveToolEvent(
                id: "\(ev.seq ?? 0)-\(UUID().uuidString.prefix(6))",
                sessionKey: sk,
                runId: rid,
                toolName: toolName,
                status: mappedStatus,
                detail: detail,
                receivedAt: ev.receivedAt
            )
            liveEvents.insert(item, at: 0)
            if liveEvents.count > 120 { liveEvents.removeLast(liveEvents.count - 120) }
        default:
            break
        }
    }

    private func parseSessionFeedRow(_ s: JSONValue) -> SessionFeedRow? {
        guard let key = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]) else { return nil }
        let summary = s["activitySummary"]
        return SessionFeedRow(
            key: key,
            title: RosterText.trimmed(s["label"]) ?? RosterText.trimmed(s["derivedTitle"]) ?? key,
            agentId: RosterText.trimmed(s["agentId"]) ?? "main",
            status: s["status"]?.string ?? "idle",
            summaryHeadline: RosterText.trimmed(summary?["headline"]),
            summaryText: RosterText.trimmed(summary?["summary"]) ?? RosterText.trimmed(summary?["text"]),
            updatedAtMs: s["updatedAt"]?.double ?? s["lastActivityAt"]?.double ?? 0,
            branch: RosterText.trimmed(s["gitBranch"]) ?? RosterText.trimmed(s["branch"])
        )
    }
}

struct OpenClawActivityView: View {
    @Bindable var model: OpenClawActivityModel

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

            Section {
                HQSegmentedPicker("View", options: OpenClawActivityModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.selectedTab)
                    .labelsHidden()
            }

            switch model.selectedTab {
            case .feed: feedSections
            case .live: liveSections
            case .audit: auditSections
            case .suggestions: suggestionsSections
            case .artifacts: artifactsSections
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["task.suggestion", "sessions.changed", "agent", "session.tool"]) { ev in
            await model.handleLiveEvent(ev)
        }
        .sheet(item: $model.inspectorModel) { insp in
            OpenClawRunInspectorSheet(model: insp)
        }
        .sheet(isPresented: $model.showArtifactImagePreview) {
            NavigationStack {
                Group {
                    if let img = model.artifactPreviewImage {
                        ScrollView([.horizontal, .vertical]) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .padding(16)
                        }
                    }
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(model.artifactPreviewTitle)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.showArtifactImagePreview = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var feedSections: some View {
        if !model.pulseCounts.isEmpty {
            Section("Recent Activity Pulse") {
                let peak = max(1, model.pulseCounts.max() ?? 1)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(model.pulseCounts.enumerated()), id: \.offset) { _, count in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(count > 0 ? Color.hqTint : Color.hqFill3)
                            .frame(height: max(4, CGFloat(count) / CGFloat(peak) * 34))
                    }
                }
                .frame(height: 38, alignment: .bottom)
            }
        }

        Section("Sessions Activity Feed (\(model.feedSessions.count))") {
            if !model.feedPeople.isEmpty {
                Picker("People", selection: $model.feedPeopleFilter) {
                    Text("Everyone").tag("__all__")
                    Text("Involving Me").tag("__me__")
                    ForEach(model.feedPeople, id: \.id) { p in
                        Text(p.label).tag(p.id)
                    }
                }
                .onChange(of: model.feedPeopleFilter) { _, _ in
                    Task { await model.loadSessionsFeed() }
                }
            }
            if model.loading && model.feedSessions.isEmpty {
                ProgressView("Loading activity feed…")
            } else if model.feedSessions.isEmpty {
                Text("No recent session activity.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.feedSessions) { s in
                    Button {
                        model.openSession(s.key, agentId: s.agentId)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(s.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(s.status).font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(s.status == "running" ? Color.hqTint : Color.hqLabel2)
                            }
                            if let hl = s.summaryHeadline {
                                Text(hl).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                            }
                            if let txt = s.summaryText, txt != s.summaryHeadline {
                                Text(txt).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                            }
                            HStack(spacing: 8) {
                                Text(s.agentId).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                                if let br = s.branch {
                                    Text(br).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqTint)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var liveSections: some View {
        Section("Current Work (\(model.activeSessions.count))") {
            if model.activeSessions.isEmpty {
                Text("No sessions actively running right now.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.activeSessions) { s in
                    Button {
                        model.openSession(s.key, agentId: s.agentId)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Text(s.agentId).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                            }
                            Spacer()
                            Label("Running", systemImage: "bolt.fill")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqTint)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }

        Section("Live Tool Stream (\(model.filteredLiveEvents.count))") {
            HStack {
                TextField("Filter live events…", text: $model.liveFilterText)
                if !model.liveEvents.isEmpty {
                    Button("Clear") { model.liveEvents.removeAll() }
                        .font(Font.hq(.caption))
                }
            }
            Picker("Status", selection: $model.liveStatusFilter) {
                Text("All").tag("all")
                Text("Running").tag("running")
                Text("Done").tag("done")
                Text("Error").tag("error")
            }
            .pickerStyle(.segmented)

            if model.filteredLiveEvents.isEmpty {
                Text("Listening for live agent and tool activity events…")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.filteredLiveEvents) { ev in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(ev.toolName).font(Font.hqSystem(.subheadline, design: .monospaced))
                            Spacer()
                            Text(ev.status)
                                .font(Font.hq(.caption).weight(.semibold))
                                .foregroundStyle(ev.status == "error" ? Color.hqRed : (ev.status == "done" ? Color.hqGreen : Color.hqTint))
                        }
                        if !ev.detail.isEmpty {
                            Text(ev.detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                        }
                        HStack(spacing: 10) {
                            Text(ev.receivedAt.formatted(date: .omitted, time: .standard))
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .foregroundStyle(Color.hqLabel3)
                            if let rid = ev.runId, !rid.isEmpty {
                                Button("Inspect Run") { model.openInspector(runId: rid) }
                                    .font(Font.hq(.caption).weight(.semibold))
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var auditSections: some View {
        Section("Audit Filters") {
            Picker("Kind", selection: $model.auditKindFilter) {
                Text("All Kinds").tag("all")
                Text("Agent Runs").tag("agent_run")
                Text("Tool Actions").tag("tool_action")
                Text("Messages").tag("message")
            }
            .onChange(of: model.auditKindFilter) { _, _ in Task { await model.loadAudit(append: false) } }

            Picker("Status", selection: $model.auditStatusFilter) {
                Text("All Statuses").tag("all")
                ForEach(["started", "succeeded", "failed", "cancelled", "timed_out", "blocked"], id: \.self) { st in
                    Text(st.replacingOccurrences(of: "_", with: " ").capitalized).tag(st)
                }
            }
            .onChange(of: model.auditStatusFilter) { _, _ in Task { await model.loadAudit(append: false) } }

            Button {
                model.openInspector()
            } label: {
                Label("Open Run / Execution Inspector", systemImage: "magnifyingglass.circle")
            }
        }

        Section("Audit Events (\(model.events.count))") {
            if model.loading && model.events.isEmpty {
                ProgressView("Loading audit events…")
            } else if model.events.isEmpty {
                Text("No audit activity matches these filters.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.events) { ev in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(ev.title).font(Font.hqSystem(.body, weight: .medium))
                            Spacer()
                            if !ev.status.isEmpty {
                                Text(ev.status)
                                    .font(Font.hqSystem(.caption, weight: .semibold))
                                    .foregroundStyle(ev.status == "failed" || ev.status == "blocked" ? Color.hqRed : Color.hqLabel2)
                            }
                        }
                        if !ev.detail.isEmpty {
                            Text(ev.detail)
                                .font(Font.hqSystem(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(2)
                        }
                        HStack(spacing: 10) {
                            Text(ev.kind).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                            if let ms = ev.occurredAtMs, ms > 0 {
                                Text(Date(timeIntervalSince1970: ms / 1000.0).formatted(date: .omitted, time: .shortened))
                                    .font(Font.hqSystem(.caption2))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                            if let dur = ev.durationMs {
                                Text("\(dur) ms").font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                            }
                            if let runId = ev.runId, !runId.isEmpty {
                                Button("Inspect Run") { model.openInspector(runId: runId) }
                                    .font(Font.hqSystem(.caption, weight: .semibold))
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                if model.auditNextCursor != nil {
                    Button(model.loadingMoreAudit ? "Loading…" : "Load Older Events") {
                        Task { await model.loadAudit(append: true) }
                    }
                    .disabled(model.loadingMoreAudit)
                }
            }
        }
    }

    @ViewBuilder
    private var suggestionsSections: some View {
        Section("Task Suggestions (\(model.suggestions.count))") {
            if model.suggestions.isEmpty {
                Text("No pending task suggestions.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.suggestions) { s in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(s.title).font(Font.hqSystem(.body, weight: .medium))
                        if !s.tldr.isEmpty {
                            Text(s.tldr).font(Font.hqSystem(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                        if !s.cwd.isEmpty {
                            Text(s.cwd).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                        }
                        if model.isAdmin {
                            Picker("Mode", selection: Binding(
                                get: { model.acceptModeByTask[s.id] ?? "worktree" },
                                set: { model.acceptModeByTask[s.id] = $0 }
                            )) {
                                Text("Worktree").tag("worktree")
                                Text("Local").tag("local")
                                Text("Cloud").tag("cloud")
                                Text("Session").tag("session")
                            }
                            .pickerStyle(.segmented)
                        }
                        HStack(spacing: 12) {
                            if model.isAdmin {
                                Button("Accept & Start") {
                                    Task { await model.actOnSuggestion(s, accept: true) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.busy)
                            } else {
                                Text("Accept requires operator.admin").font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                            }
                            if model.canWrite {
                                Button("Dismiss", role: .destructive) {
                                    Task { await model.actOnSuggestion(s, accept: false) }
                                }
                                .buttonStyle(.bordered)
                                .disabled(model.busy)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    @ViewBuilder
    private var artifactsSections: some View {
        Section("Artifact Scope (Session or Run Required)") {
            if !model.artifactSessions.isEmpty {
                Picker("Session", selection: $model.selectedArtifactSessionKey) {
                    Text("None").tag("")
                    ForEach(model.artifactSessions, id: \.key) { item in
                        Text("\(item.label) (\(item.agentId))").tag(item.key)
                    }
                }
                .onChange(of: model.selectedArtifactSessionKey) { _, _ in
                    Task { await model.loadArtifacts() }
                }
            }
            TextField("Run ID (optional)", text: $model.artifactRunIdFilter)
                .font(Font.hqSystem(.footnote, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Toggle("Images Only (max 4)", isOn: $model.artifactImagesOnly)
                .onChange(of: model.artifactImagesOnly) { _, _ in
                    Task { await model.loadArtifacts() }
                }
            Button("Query Artifacts") {
                Task { await model.loadArtifacts() }
            }
            .disabled(model.selectedArtifactSessionKey.isEmpty && model.artifactRunIdFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }

        Section("Artifacts (\(model.artifacts.count))") {
            if model.selectedArtifactSessionKey.isEmpty && model.artifactRunIdFilter.isEmpty {
                Text("Select a session or enter a Run ID to browse generated artifacts.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else if model.artifacts.isEmpty {
                Text("No artifacts found for this session/run.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.artifacts) { art in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(art.title).font(Font.hqSystem(.body, weight: .medium))
                            let meta = [art.mimeType ?? art.type, art.sizeBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }].compactMap { $0 }.joined(separator: " · ")
                            Text(meta).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        }
                        Spacer()
                        Button("Download") {
                            Task { await model.downloadArtifact(art) }
                        }
                        .font(Font.hq(.caption))
                        .buttonStyle(.bordered)
                        .disabled(model.busy)
                    }
                }
            }
        }
    }
}

extension OpenClawRunInspectorModel: Identifiable {
    var id: ObjectIdentifier { ObjectIdentifier(self) }
}

// MARK: - Labs Screen (1:1 Parity with OpenClaw 2026.10.2 `labs-registry.ts`)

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
    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()

    var effectiveConfig: JSONValue = .object([:])
    var baseHash: String?
    var configValid = false
    var loaded = false

    var states: [OpenClawLabsEngine.FeatureID: OpenClawLabsEngine.FeatureState] = [:]
    var codeModeExecutor = "node"

    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
        recomputeDerivedState()
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canEdit: Bool {
        loaded && configValid && !busy && !loading && isAdmin && (baseHash?.isEmpty == false)
    }

    func state(for feature: OpenClawLabsEngine.FeatureID) -> OpenClawLabsEngine.FeatureState {
        states[feature] ?? OpenClawLabsEngine.resolveState(config: effectiveConfig, feature: feature)
    }

    func openDocs(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        authBrowser.open(url)
    }

    func load() async {
        loading = true
        errorMessage = nil
        loaded = false
        defer { loading = false }
        do {
            // Reads `sourceConfig ?? resolved ?? config` via `OpenClawConfigPatcher` (never swallows errors!).
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(15))
            effectiveConfig = snap.effectiveConfig
            baseHash = snap.hash
            configValid = snap.valid
            loaded = true
            recomputeDerivedState()
        } catch {
            effectiveConfig = .object([:])
            baseHash = nil
            configValid = false
            loaded = false
            recomputeDerivedState()
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func toggle(_ feature: OpenClawLabsEngine.FeatureID, to next: Bool) async {
        guard canEdit else { return }
        let previousStates = states
        var updated = state(for: feature)
        updated.enabled = next
        states[feature] = updated

        let patch = OpenClawLabsEngine.togglePatch(config: effectiveConfig, feature: feature, targetEnabled: next)
        let ok = await patchLab(patch, note: "labs: \(feature.rawValue)")
        if !ok {
            states = previousStates
        }
    }

    func setCodeModeExecutor(_ next: String) async {
        guard canEdit else { return }
        let previous = codeModeExecutor
        codeModeExecutor = next
        let patch = OpenClawLabsEngine.codeModeExecutorPatch(config: effectiveConfig, executor: next)
        let ok = await patchLab(patch, note: "labs: codeModeExecutor")
        if !ok {
            codeModeExecutor = previous
        }
    }

    private func patchLab(_ patch: JSONValue, note: String) async -> Bool {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patch,
                note: note,
                baseHash: baseHash,
                timeout: .seconds(25)
            )
            banner = "Updated \(note)."
            await load()
            return true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            return false
        }
    }

    private func recomputeDerivedState() {
        var next: [OpenClawLabsEngine.FeatureID: OpenClawLabsEngine.FeatureState] = [:]
        for f in OpenClawLabsEngine.FeatureID.allCases {
            next[f] = OpenClawLabsEngine.resolveState(config: effectiveConfig, feature: f)
        }
        states = next
        codeModeExecutor = OpenClawLabsEngine.resolveCodeModeExecutor(config: effectiveConfig)
    }
}

struct OpenClawLabsView: View {
    @Bindable var model: OpenClawLabsModel

    var body: some View {
        List {
            if !model.isAdmin {
                Section {
                    Label("Read-only: modifying Labs settings requires operator.admin scope.", systemImage: "lock.shield")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqOrange)
                }
            }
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
            if model.loaded && !model.configValid {
                Section {
                    Label("Gateway config has validation errors; fix them in Gateway Config before changing Labs flags.", systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqOrange)
                }
            }

            Section("Experimental Capabilities") {
                ForEach(OpenClawLabsEngine.FeatureID.allCases) { feature in
                    let st = model.state(for: feature)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(feature.title, isOn: Binding(
                            get: { st.enabled },
                            set: { v in Task { await model.toggle(feature, to: v) } }
                        ))
                        .disabled(!model.canEdit)

                        Text(feature.description)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)

                        HStack(spacing: 8) {
                            let defText = st.defaultEnabled ? "Default: On" : "Default: Off"
                            Text(st.overridden ? "\(defText) · Overridden" : defText)
                                .font(Font.hq(.caption2))
                                .foregroundStyle(st.overridden ? Color.hqTint : Color.hqLabel3)
                            Spacer()
                            Button("Docs") { model.openDocs(feature.docsURL) }
                                .font(Font.hq(.caption2))
                        }
                    }
                    .padding(.vertical, 2)

                    // Native `labs-page.ts:246`: Executor picker stays visible even when Code Mode is off (per-model overrides!).
                    if feature == .codeMode {
                        Picker("Code Mode Executor", selection: Binding(
                            get: { model.codeModeExecutor },
                            set: { v in Task { await model.setCodeModeExecutor(v) } }
                        )) {
                            Text("Node.js (Default)").tag("node")
                            Text("QuickJS Sandbox").tag("quickjs")
                        }
                        .disabled(!model.canEdit)
                    }
                }
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed"]) { _ in
            await model.load()
        }
    }
}
