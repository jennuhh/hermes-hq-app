// Dedicated OpenClaw Activity (Sessions Feed, Live Runs/Tools, Audit & Run Inspector, Task Suggestions, Artifacts)
// and Labs (`OpenClawLabsEngine` backed by `OpenClawConfigPatcher` reading `sourceConfig ?? resolved ?? config`).
// [openclaw-look] Both pages are laid out once from the look kit (`OpenClawLookKit.swift`), which draws them for the
// Native look and for the OpenClaw Look.

import Observation
import SwiftUI
import UIKit

// MARK: - Activity & Audit Screen

@MainActor
enum OpenClawActivityScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawActivityModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.activity, identifier: "openclaw.activity.page", OpenClawActivityView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawActivityModel {
    enum Tab: String, CaseIterable, Identifiable {
        case feed = "Sessions"
        case live = "Live activity"
        case audit = "Audit"
        case suggestions = "Tasks"
        case artifacts = "Artifacts"
        var id: String { rawValue }
    }

    /// How far back the Sessions tab looks (the web page's time pills; sent as `activeMinutes`).
    enum FeedRange: String, CaseIterable, Identifiable {
        case day, week, month, all
        var id: String { rawValue }

        var short: String {
            switch self {
            case .day: "24h"
            case .week: "7d"
            case .month: "30d"
            case .all: "All time"
            }
        }

        var long: String {
            switch self {
            case .day: "Last 24 hours"
            case .week: "Last 7 days"
            case .month: "Last 30 days"
            case .all: "All time"
            }
        }

        var activeMinutes: Int? {
            switch self {
            case .day: 1440
            case .week: 10080
            case .month: 43200
            case .all: nil
            }
        }
    }

    struct FeedDayGroup: Identifiable {
        var id: String
        var title: String
        var rows: [SessionFeedRow]
    }

    struct PulseStats: Equatable {
        var sessions: Int?
        var started: Int?
        var people: Int?
        var running: Int?
    }

    struct SessionFeedRow: Identifiable, Hashable {
        var id: String { "\(agentId):\(key)" }
        var key: String
        var title: String
        var agentId: String
        var status: String
        var summaryHeadline: String?
        var summaryText: String?
        var updatedAtMs: Double
        var branch: String?
        var channel: String?
        /// A scheduled run (the web folds these into one row per day).
        var isAutomation = false
        var hasActiveRun = false
        /// The active run the session's digest names, for "Inspect run".
        var runId: String?
        /// `activitySummary.state`: current, updating, stale, unavailable (nil on a gateway that does not say).
        var recapState: String?
        var recapUpdatedAtMs: Double?
        var canEnsureRecap = false
        /// The session's last words, shown when it has no recap yet (a gateway without recaps).
        var preview: String?
        /// Whether the gateway says the session made pictures (nil: it does not say).
        var hasImages: Bool?

        var isRunning: Bool { status != "queued" && (hasActiveRun || status == "running") }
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
    @ObservationIgnored private var feedScope: (query: String, person: String, range: FeedRange)?
    var feedPeopleFilter = "__all__"
    var feedQuery = ""
    var feedRange: FeedRange = .week
    var pulseStats = PulseStats()
    /// The pulse's bucket edges as sent (ms), for the dates under its bars.
    var pulseBoundaries: [Double] = []
    var recapBusy: Set<String> = []
    /// "Older images": a session's pictures, four at a time.
    var feedImages: [String: [ArtifactRow]] = [:]
    var feedImagesDone: Set<String> = []
    var feedImagesBusy: Set<String> = []
    @ObservationIgnored private var feedImageCursor: [String: String] = [:]
    @ObservationIgnored private var feedReload: Task<Void, Never>?

    // Live Activity
    var activeSessions: [SessionFeedRow] = []
    var liveEvents: [LiveToolEvent] = []
    var liveFilterText = ""
    var liveStatusFilter = "all"
    var liveToolFilter = "all"
    var liveAutoFollow = true
    var liveExpandAll = false

    // Audit Activity
    var events: [AuditEvent] = []
    @ObservationIgnored private var auditScope: (kind: String, status: String)?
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
    @ObservationIgnored private var artifactScope: (session: String, run: String, images: Bool)?
    var artifactRunIdFilter = ""
    var artifactImagesOnly = false
    var artifacts: [ArtifactRow] = []
    var artifactPreviewImage: UIImage?
    var artifactPreviewTitle = ""
    var showArtifactImagePreview = false

    // Inspector
    var inspectorModel: OpenClawRunInspectorModel?

    // A slow audit request must not keep the feed loading or replace its error.
    private var reads: [Tab: UUID] = [:]
    private(set) var readErrors: [Tab: String] = [:]

    func isLoading(_ tab: Tab) -> Bool { reads[tab] != nil }

    private func beginRead(_ tab: Tab) -> UUID {
        let id = UUID()
        reads[tab] = id
        readErrors[tab] = nil
        return id
    }

    private func endRead(_ tab: Tab, _ id: UUID) {
        if reads[tab] == id { reads[tab] = nil }
    }

    func retry(_ tab: Tab) async {
        switch tab {
        case .feed: await loadSessionsFeed()
        case .live: await loadActiveSessions()
        case .audit: await loadAudit(append: false)
        case .suggestions: await loadSuggestions()
        case .artifacts: await loadArtifacts()
        }
    }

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
            if liveToolFilter != "all" && ev.toolName != liveToolFilter { return false }
            if !q.isEmpty {
                let hay = "\(ev.toolName) \(ev.sessionKey) \(ev.runId ?? "") \(ev.detail)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    /// The tool names seen so far, for the "All tools" menu.
    var liveToolNames: [String] {
        Array(Set(liveEvents.map(\.toolName))).sorted()
    }

    /// "bot · session" for an entry, from the sessions this page already knows.
    func sessionWords(for key: String, agentId: String? = nil) -> String {
        guard !key.isEmpty else { return agentId ?? "" }
        if let row = activeSessions.first(where: { $0.key == key }) ?? feedSessions.first(where: { $0.key == key }) {
            return "\(row.agentId) · \(row.title)"
        }
        if let agentId, !agentId.isEmpty { return "\(agentId) · \(key)" }
        return key
    }

    var canRetryRecap: Bool {
        canWrite && handshake?.supportsMethod("sessions.activitySummary.ensure") != false
    }

    var canListImages: Bool {
        handshake?.supportsMethod("artifacts.list") != false
    }

    var feedFiltersAreDefault: Bool {
        feedPeopleFilter == "__all__" && feedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The feed by day, newest first: Today, Yesterday, then the date.
    var feedDayGroups: [FeedDayGroup] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var order: [String] = []
        var byDay: [String: FeedDayGroup] = [:]
        for row in feedSessions {
            let id: String
            let title: String
            if row.updatedAtMs <= 0 {
                id = "unknown"
                title = "Unknown date"
            } else {
                let day = calendar.startOfDay(for: Date(timeIntervalSince1970: row.updatedAtMs / 1000))
                id = String(Int(day.timeIntervalSince1970))
                let back = calendar.dateComponents([.day], from: day, to: today).day ?? 0
                if back <= 0 { title = "Today" }
                else if back == 1 { title = "Yesterday" }
                else { title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) }
            }
            if byDay[id] == nil {
                order.append(id)
                byDay[id] = FeedDayGroup(id: id, title: title, rows: [])
            }
            byDay[id]?.rows.append(row)
        }
        return order.compactMap { byDay[$0] }
    }

    /// The search field and the filters changed: read the feed again (a typed search waits a moment first).
    func feedFilterChanged(debounce: Bool = false) {
        feedReload?.cancel()
        feedReload = Task { [weak self] in
            if debounce { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled else { return }
            await self?.loadSessionsFeed()
        }
    }

    /// Sessions last active in each bucket between `edges` (ms), counted on the phone.
    static func localPulse(_ rows: [SessionFeedRow], edges: [Double]) -> [Int] {
        guard edges.count >= 2 else { return [] }
        var counts = Array(repeating: 0, count: edges.count - 1)
        for row in rows where row.updatedAtMs >= edges[0] {
            if let index = (0..<(edges.count - 1)).first(where: { row.updatedAtMs >= edges[$0] && row.updatedAtMs < edges[$0 + 1] }) {
                counts[index] += 1
            }
        }
        return counts
    }

    /// OpenClaw includes both partial buckets at the ends of a rolling interval.
    /// All time shows a year of monthly bars alongside the lifetime session total.
    static func pulseEdges(_ range: FeedRange, now: Date, calendar: Calendar = .current) -> [Double] {
        let component: Calendar.Component
        let count: Int
        switch range {
        case .day: (component, count) = (.hour, 25)
        case .week: (component, count) = (.day, 8)
        case .month: (component, count) = (.day, 31)
        case .all: (component, count) = (.month, 12)
        }
        let current = calendar.dateInterval(of: component, for: now)?.start ?? now
        return ((1 - count)...1).compactMap { offset in
            calendar.date(byAdding: component, value: offset, to: current).map { $0.timeIntervalSince1970 * 1000 }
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
        errorMessage = nil
        async let active: Void = loadActiveSessions()
        async let audit: Void = loadAudit(append: false)
        async let tasks: Void = loadSuggestions()
        await loadSessionsFeed()
        if !isLoading(.artifacts) { await loadArtifacts() }
        _ = await (active, audit, tasks)
    }

    func loadSessionsFeed() async {
        let id = beginRead(.feed)
        defer { endRead(.feed, id) }
        let boundaries = Self.pulseEdges(feedRange, now: Date())
        var params: [String: JSONValue] = [
            "rowMode": "compact", "archived": "all", "includeGlobal": true, "includeUnknown": true,
            "includeDerivedTitles": true, "includeLastMessage": true, "excludeSubagents": true,
            "includeActivitySummary": .bool(true),
            "activityPulseBoundaries": .array(boundaries.map(JSONValue.number)),
            "sortBy": .string("activity"),
            "includePeople": .bool(true),
            "limit": .number(100),
        ]
        if feedPeopleFilter == "__me__" {
            params["involvingMe"] = .bool(true)
        } else if feedPeopleFilter != "__all__" {
            params["involvingProfileId"] = .string(feedPeopleFilter)
        }
        if let minutes = feedRange.activeMinutes { params["activeMinutes"] = .number(Double(minutes)) }
        let query = feedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty { params["search"] = .string(query) }

        if feedScope?.query != query || feedScope?.person != feedPeopleFilter || feedScope?.range != feedRange {
            feedSessions = []
            pulseCounts = []
            feedScope = (query, feedPeopleFilter, feedRange)
        }
        do {
            let res = try await client.openClawNativeRequest("sessions.list", params: .object(params), timeout: .seconds(15))
            guard reads[.feed] == id, !Task.isCancelled else { return }
            guard let sessions = res["sessions"]?.array else {
                throw MenusError("OpenClaw didn’t return a session feed. Try refreshing.")
            }
            let rows = sessions.compactMap(parseSessionFeedRow)
            feedSessions = rows
            // Narrowing the feed should not hide the selected artifact session.
            let selection = artifactSessions.first { $0.key == selectedArtifactSessionKey }
            artifactSessions = rows.map { ($0.key, $0.title, $0.agentId) }
            if let selection, !artifactSessions.contains(where: { $0.key == selection.key }) {
                artifactSessions.insert(selection, at: 0)
            }
            if selectedArtifactSessionKey.isEmpty, let first = rows.first {
                selectedArtifactSessionKey = first.key
            }

            if let buckets = res["activityPulse"]?["buckets"]?.array ?? res["activityPulse"]?.array {
                pulseCounts = buckets.map { $0["count"]?.int ?? $0["sessions"]?.int ?? $0.int ?? 0 }
                pulseBoundaries = boundaries
            } else {
                // A gateway that sends no pulse: the same buckets counted from the feed's own rows, so the card that
                // heads the feed is always there (activity.html).
                pulseCounts = Self.localPulse(rows, edges: boundaries)
                pulseBoundaries = boundaries
            }
            let pulse = res["activityPulse"]
            pulseStats = PulseStats(sessions: pulse?["sessions"]?.int, started: pulse?["started"]?.int,
                                    people: pulse?["people"]?.int, running: pulse?["running"]?.int)
            feedPeople = OpenClawActivitySupport.sessionPeople(res)

            // Ensure durable summaries in a single small batch (<= 20) for rows lacking one
            let missing = rows.filter { $0.canEnsureRecap && $0.summaryHeadline == nil && $0.summaryText == nil }.prefix(20)
            if !missing.isEmpty, canWrite, handshake?.supportsMethod("sessions.activitySummary.ensure") != false {
                let batch: [JSONValue] = missing.map { .object(["key": .string($0.key), "agentId": .string($0.agentId)]) }
                if let ensured = try? await client.openClawNativeRequest("sessions.activitySummary.ensure", params: .object(["sessions": .array(batch)]), timeout: .seconds(15)) {
                    guard reads[.feed] == id, !Task.isCancelled else { return }
                    applyEnsuredSummaries(ensured)
                }
            }
        } catch {
            guard reads[.feed] == id, !Task.isCancelled else { return }
            readErrors[.feed] = OpenClawErrors.message(for: error)
        }
    }

    /// Folds the recaps `sessions.activitySummary.ensure` returned into the feed's rows.
    private func applyEnsuredSummaries(_ ensured: JSONValue) {
        var summaryByKey: [String: JSONValue] = [:]
        for row in ensured["sessions"]?.array ?? [] {
            if let k = row["key"]?.string, let summary = row["activitySummary"] { summaryByKey[k] = summary }
        }
        guard !summaryByKey.isEmpty else { return }
        feedSessions = feedSessions.map { r in
            guard let s = summaryByKey[r.key] else { return r }
            var copy = r
            copy.summaryHeadline = RosterText.trimmed(s["headline"]) ?? copy.summaryHeadline
            copy.summaryText = RosterText.trimmed(s["summary"]) ?? RosterText.trimmed(s["text"]) ?? copy.summaryText
            copy.recapState = RosterText.trimmed(s["state"]) ?? copy.recapState
            copy.recapUpdatedAtMs = s["updatedAt"]?.double ?? copy.recapUpdatedAtMs
            if let can = s["canEnsure"]?.bool { copy.canEnsureRecap = can }
            return copy
        }
    }

    /// "Retry recap": asks the gateway to write this one session's recap again.
    func retryRecap(_ row: SessionFeedRow) async {
        guard canRetryRecap, !recapBusy.contains(row.id) else { return }
        recapBusy.insert(row.id)
        defer { recapBusy.remove(row.id) }
        let batch: [JSONValue] = [.object(["key": .string(row.key), "agentId": .string(row.agentId)])]
        do {
            let ensured = try await client.openClawNativeRequest("sessions.activitySummary.ensure", params: .object(["sessions": .array(batch)]), timeout: .seconds(20))
            applyEnsuredSummaries(ensured)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// "Older images": the next (up to four) pictures the session made, oldest last.
    func loadOlderImages(_ row: SessionFeedRow) async {
        guard !feedImagesBusy.contains(row.id), !feedImagesDone.contains(row.id) else { return }
        guard let params = OpenClawActivitySupport.buildArtifactsListParams(
            sessionKey: row.key, runId: nil, agentId: row.agentId, imagesOnly: true, limit: 4, cursor: feedImageCursor[row.id]
        ) else { return }
        feedImagesBusy.insert(row.id)
        errorMessage = nil
        defer { feedImagesBusy.remove(row.id) }
        do {
            let res = try await client.openClawNativeRequest("artifacts.list", params: params, timeout: .seconds(15))
            guard let raw = res["artifacts"]?.array else {
                throw MenusError("OpenClaw didn’t return the image list. Try again.")
            }
            let found = raw.compactMap {
                OpenClawActivitySupport.parseArtifact($0, fallbackSessionKey: row.key, fallbackAgentId: row.agentId)
            }
            let seen = Set((feedImages[row.id] ?? []).map(\.id))
            feedImages[row.id, default: []].append(contentsOf: found.filter { !seen.contains($0.id) })
            if let next = RosterText.trimmed(res["nextCursor"]), !found.isEmpty {
                feedImageCursor[row.id] = next
            } else {
                feedImagesDone.insert(row.id)
            }
        } catch {
            // A failed page says nothing about whether the session has pictures.
            // Keep the cursor and the retry action until a successful final page.
            guard !Task.isCancelled else { return }
            errorMessage = OpenClawErrors.isUnknownMethod(error)
                ? "This gateway doesn’t support artifacts."
                : OpenClawErrors.message(for: error)
        }
    }

    func loadActiveSessions() async {
        let id = beginRead(.live)
        defer { endRead(.live, id) }
        do {
            let res = try await client.openClawNativeRequest("sessions.list", params: .object([
                "rowMode": "compact", "archived": "all", "includeGlobal": true, "includeUnknown": true,
                "includeDerivedTitles": true, "activeOnly": true, "limit": 100,
            ]), timeout: .seconds(12))
            guard reads[.live] == id, !Task.isCancelled else { return }
            guard let sessions = res["sessions"]?.array else {
                throw MenusError("OpenClaw didn’t return active sessions. Try refreshing.")
            }
            activeSessions = sessions.compactMap(parseSessionFeedRow)
        } catch {
            guard reads[.live] == id, !Task.isCancelled else { return }
            readErrors[.live] = OpenClawErrors.message(for: error)
        }
    }

    func loadAudit(append: Bool) async {
        if append && (isLoading(.audit) || auditNextCursor == nil) { return }
        if auditScope?.kind != auditKindFilter || auditScope?.status != auditStatusFilter {
            guard !append else { return }
            auditNextCursor = nil
            events = []
            auditScope = (auditKindFilter, auditStatusFilter)
        }
        let id = beginRead(.audit)
        loadingMoreAudit = append
        defer {
            if reads[.audit] == id { loadingMoreAudit = false }
            endRead(.audit, id)
        }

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
            guard reads[.audit] == id, !Task.isCancelled else { return }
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
            guard reads[.audit] == id, !Task.isCancelled else { return }
            readErrors[.audit] = OpenClawErrors.message(for: error)
        }
    }

    func loadSuggestions() async {
        let id = beginRead(.suggestions)
        defer { endRead(.suggestions, id) }
        do {
            let sug = try await client.openClawNativeRequest("taskSuggestions.list", params: .object([:]), timeout: .seconds(12))
            guard reads[.suggestions] == id, !Task.isCancelled else { return }
            let raw = sug["suggestions"]?.array ?? []
            suggestions = raw.compactMap(OpenClawActivitySupport.parseTaskSuggestion)
        } catch {
            guard reads[.suggestions] == id, !Task.isCancelled else { return }
            readErrors[.suggestions] = OpenClawErrors.isUnknownMethod(error)
                ? "This gateway doesn’t support task suggestions."
                : OpenClawErrors.message(for: error)
        }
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
        let id = beginRead(.artifacts)
        defer { endRead(.artifacts, id) }
        let session = selectedArtifactSessionKey
        let run = artifactRunIdFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let agent = artifactSessions.first { $0.key == session }?.agentId
        if artifactScope?.session != session || artifactScope?.run != run || artifactScope?.images != artifactImagesOnly {
            artifacts = []
            artifactScope = (session, run, artifactImagesOnly)
        }
        guard let params = OpenClawActivitySupport.buildArtifactsListParams(
            sessionKey: session,
            runId: run,
            agentId: agent,
            imagesOnly: artifactImagesOnly,
            limit: artifactImagesOnly ? 4 : nil
        ) else {
            artifacts = []
            return
        }
        do {
            let res = try await client.openClawNativeRequest("artifacts.list", params: params, timeout: .seconds(15))
            guard reads[.artifacts] == id, !Task.isCancelled else { return }
            guard let raw = res["artifacts"]?.array else {
                throw MenusError("OpenClaw didn’t return the artifact list. Try again.")
            }
            artifacts = raw.compactMap {
                OpenClawActivitySupport.parseArtifact(
                    $0,
                    fallbackSessionKey: session.isEmpty ? nil : session,
                    fallbackRunId: run.isEmpty ? nil : run,
                    fallbackAgentId: agent
                )
            }
        } catch {
            guard reads[.artifacts] == id, !Task.isCancelled else { return }
            readErrors[.artifacts] = OpenClawErrors.isUnknownMethod(error)
                ? "This gateway doesn’t support artifacts."
                : OpenClawErrors.message(for: error)
        }
    }

    func downloadArtifact(_ art: ArtifactRow) async {
        // Pictures on the feed carry their own scope. Filters on the Artifacts tab
        // may point to an unrelated run or another agent.
        guard art.downloadMode != "unsupported",
              var params = OpenClawActivitySupport.buildArtifactsListParams(
                  sessionKey: art.sessionKey, runId: art.runId, agentId: art.agentId
              )?.object else {
            errorMessage = "This artifact isn’t available for download."
            return
        }
        params["artifactId"] = .string(art.id)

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
                      let resolved = URL(string: rawUrl, relativeTo: account.baseURL)?.absoluteURL,
                      let scheme = resolved.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                var req = URLRequest(url: resolved)
                req.timeoutInterval = 25
                let isSameOrigin = OpenClawDashboardsSupport.sameOrigin(resolved, account.baseURL)
                if isSameOrigin {
                    for (k, v) in client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
                }
                let (data, resp) = try await OpenClawWebSurfacePolicy.noRedirectSession.data(for: req)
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
            let data = p["data"] ?? p
            let rid = RosterText.trimmed(p["runId"])
            let stream = p["stream"]?.string
            let candidate = stream == "item" && data["kind"]?.string == "answer_candidate"
            guard stream == "tool" || candidate || (stream == nil && ev.name == "session.tool") else { return }
            let phase = (data["phase"]?.string ?? p["phase"]?.string ?? p["status"]?.string ?? "").lowercased()
            let status: String
            if candidate {
                guard let state = data["status"]?.string, ["candidate", "superseded", "selected"].contains(state) else { return }
                status = state == "candidate" ? "running" : "done"
            } else {
                status = Self.toolStatus(data, phase: phase)
            }
            // A result replaces the start/update row for that invocation. The same
            // invocation can arrive on either the agent or the session.tool stream.
            let call = RosterText.trimmed(data[candidate ? "itemId" : "toolCallId"])
            let id: String
            if let rid, let call { id = "\(rid):\(candidate ? "answer" : "tool"):\(call)" }
            else { id = UUID().uuidString }
            let previous = liveEvents.firstIndex { $0.id == id }.map { liveEvents.remove(at: $0) }
            let name = RosterText.trimmed(data["name"]) ?? RosterText.trimmed(p["toolName"]) ?? previous?.toolName
            let detail = RosterText.trimmed(data["summary"]) ?? RosterText.trimmed(data["error"])
                ?? RosterText.trimmed(data["status"]) ?? phase
            let item = LiveToolEvent(
                id: id, sessionKey: RosterText.trimmed(p["sessionKey"]) ?? previous?.sessionKey ?? "", runId: rid,
                toolName: candidate ? "Answer candidate" : name ?? "Tool",
                status: status, detail: detail, receivedAt: ev.receivedAt
            )
            liveEvents.insert(item, at: 0)
            if liveEvents.count > 120 { liveEvents.removeLast(liveEvents.count - 120) }
        default:
            break
        }
    }

    private static func toolStatus(_ data: JSONValue, phase: String) -> String {
        if phase.contains("err") || phase.contains("fail") { return "error" }
        guard ["result", "end", "done", "completed"].contains(phase) else { return "running" }
        let result = data["result"]
        let status = (data["status"]?.string ?? result?["status"]?.string ?? "").lowercased()
        let exitCode = result?["exitCode"]?.int ?? data["exitCode"]?.int ?? 0
        if data["isError"]?.bool == true || data["is_error"]?.bool == true ||
            result?["isError"]?.bool == true || result?["is_error"]?.bool == true ||
            status.contains("error") || status.contains("fail") || exitCode != 0 { return "error" }
        return "done"
    }

    private func parseSessionFeedRow(_ s: JSONValue) -> SessionFeedRow? {
        guard let key = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]) else { return nil }
        let summary = s["activitySummary"]
        return SessionFeedRow(
            key: key,
            title: OpenClawActivitySupport.sessionTitle(s, key: key),
            agentId: RosterText.trimmed(s["agentId"]) ?? OpenClawTranslation.agentId(fromSessionKey: key),
            status: RosterText.trimmed(s["status"])?.lowercased() ?? "idle",
            summaryHeadline: RosterText.trimmed(summary?["headline"]),
            summaryText: RosterText.trimmed(summary?["summary"]) ?? RosterText.trimmed(summary?["text"]),
            updatedAtMs: OpenClawActivitySupport.activityTimeMs(s),
            branch: RosterText.trimmed(s["gitBranch"]) ?? RosterText.trimmed(s["branch"]),
            channel: RosterText.trimmed(s["channel"]) ?? RosterText.trimmed(s["lastChannel"])
                ?? RosterText.trimmed(s["deliveryContext"]?["channel"]) ?? RosterText.trimmed(s["origin"]?["provider"]),
            isAutomation: s["hasAutomation"]?.bool == true || s["createdVia"]?.string == "cron" || s["kind"]?.string == "cron"
                || key.contains(":cron:"),
            hasActiveRun: OpenClawTranslation.isRunningRow(s),
            runId: RosterText.trimmed(s["observerDigest"]?["runId"]),
            recapState: RosterText.trimmed(summary?["state"]),
            recapUpdatedAtMs: summary?["updatedAt"]?.double,
            canEnsureRecap: summary?["canEnsure"]?.bool == true,
            preview: RosterText.trimmed(s["lastMessagePreview"]) ?? RosterText.trimmed(s["preview"]),
            hasImages: s["hasImages"]?.bool ?? s["imageCount"]?.int.map { $0 > 0 } ?? s["artifactCounts"]?["images"]?.int.map { $0 > 0 }
        )
    }
}

// MARK: - Shared words and small pieces (Activity, Dashboards, Run inspector)

/// Plain words for the states these pages show, and the tone each one takes.
enum OpenClawActivityWords {
    /// "timed_out" → "Timed out".
    static func status(_ raw: String) -> String {
        let words = raw.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = words.first else { return "" }
        return first.uppercased() + words.dropFirst().lowercased()
    }

    /// Coral while it runs, green when it went well, red for errors and blocks, amber for the ones that stopped short.
    static func tone(_ raw: String) -> OCTone {
        let s = raw.lowercased()
        if s.contains("fail") || s.contains("err") || s.contains("block") || s.contains("den") || s.contains("reject") { return .bad }
        if s.contains("timed") || s.contains("cancel") || s.contains("pending") || s.contains("wait") || s.contains("ambiguous") { return .warn }
        if s.contains("run") || s.contains("start") || s.contains("progress") { return .accent }
        if s.contains("succe") || s.contains("done") || s.contains("complete") || s.contains("allow") || s.contains("grant")
            || s == "ok" || s == "present" { return .ok }
        return .neutral
    }

    /// "26m ago" from a time in milliseconds.
    static func ago(_ ms: Double, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince1970 - ms / 1000)
        if seconds < 60 { return "just now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m ago" }
        if seconds < 86400 { return "\(Int(seconds / 3600))h ago" }
        return "\(Int(seconds / 86400))d ago"
    }
}

/// A bot's or a person's face where only the name is known. A bot (`bot: true`) wears its own face, the head HQ draws
/// for that profile (each bot its own colour, as in the sidebar); a person gets the first letter on a soft round.
struct OpenClawInitialFace: View {
    var name: String
    var diameter: CGFloat = 28
    var bot = false

    var body: some View {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if bot && !trimmed.isEmpty {
            HeadImage(raw: nil, profile: trimmed, size: dp(diameter))
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            Text(String(trimmed.prefix(1)).uppercased())
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(OCColor.accentText)
                .frame(width: dp(diameter), height: dp(diameter))
                .background(OCColor.accent.opacity(0.18), in: Circle())
                .accessibilityHidden(true)
        }
    }
}

/// A small underlined link under a card's text (Inspect run, Retry recap).
private struct OpenClawActivityLink: View {
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Font.hq(.caption))
                .underline()
                .foregroundStyle(Color.hqLabel2)
                .frame(minHeight: dp(24))
                .contentShape(Rectangle())
                .ocTapRoom(drawn: dp(24))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Activity page

struct OpenClawActivityView: View {
    @Bindable var model: OpenClawActivityModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private static let liveTop = "openclaw.activity.live.top"

    var body: some View {
        let wide = sizeClass == .regular
        HStack(spacing: 0) {
            page(wide: wide)
            if wide, let inspector = model.inspectorModel {
                Rectangle().fill(OCColor.divider).frame(width: HQShape.hairline)
                OpenClawRunInspectorPanel(model: inspector) { model.inspectorModel = nil }
                    .frame(width: dp(372))
                    .id(inspector.id)
            }
        }
        .background(OCColor.page.ignoresSafeArea())
        .onOpenClawEvents(client: model.client, matching: ["task.suggestion", "sessions.changed", "agent", "session.tool"]) { ev in
            await model.handleLiveEvent(ev)
        }
        .sheet(item: sheetInspector(wide: wide)) { insp in
            OpenClawRunInspectorSheet(model: insp)
        }
        .sheet(isPresented: $model.showArtifactImagePreview) {
            OpenClawActivityImagePreview(model: model)
        }
    }

    /// The inspector is a sheet in a narrow window and a side panel in a wide one.
    private func sheetInspector(wide: Bool) -> Binding<OpenClawRunInspectorModel?> {
        Binding(
            get: { wide ? nil : model.inspectorModel },
            set: { next in if !wide { model.inspectorModel = next } }
        )
    }

    private func page(wide: Bool) -> some View {
        ScrollViewReader { proxy in
            OCPage(subtitle: "Sessions and activity across this gateway.") {
                if let banner = model.banner {
                    OCNotice(banner, tone: .ok)
                }
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                OCTabs(OpenClawActivityModel.Tab.allCases, selection: $model.selectedTab,
                       identifier: "openclaw.activity.tabs") { $0.rawValue }
                let tab = model.selectedTab
                if let error = model.readErrors[tab] {
                    OCNotice(error, tone: .bad) {
                        Button("Try again") { Task { await model.retry(tab) } }.ocButton()
                    }
                }
                switch tab {
                case .feed: OpenClawActivitySessionsTab(model: model, wide: wide)
                case .live: OpenClawActivityLiveTab(model: model, wide: wide, topID: Self.liveTop)
                case .audit: OpenClawActivityAuditTab(model: model, wide: wide)
                case .suggestions: OpenClawActivityTasksTab(model: model)
                case .artifacts: OpenClawActivityArtifactsTab(model: model, wide: wide)
                }
            }
            .refreshable { await model.load() }
            .onChange(of: model.liveEvents.first?.id) { _, _ in
                guard model.selectedTab == .live, model.liveAutoFollow else { return }
                if HQMotion.reduced { proxy.scrollTo(Self.liveTop, anchor: .top) }
                else { withAnimation(.easeOut(duration: HQMotion.fade)) { proxy.scrollTo(Self.liveTop, anchor: .top) } }
            }
        }
    }
}

/// An image artifact, zoomable, under its file name.
private struct OpenClawActivityImagePreview: View {
    @Bindable var model: OpenClawActivityModel

    var body: some View {
        NavigationStack {
            Group {
                if let img = model.artifactPreviewImage {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFit()
                            .padding(dp(16))
                            .accessibilityLabel(model.artifactPreviewTitle)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OCColor.page)
            .navigationTitle(model.artifactPreviewTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.showArtifactImagePreview = false }
                }
            }
        }
    }
}

// MARK: Sessions tab

private struct OpenClawActivitySessionsTab: View {
    @Bindable var model: OpenClawActivityModel
    var wide: Bool
    @State private var openAutomationDays: Set<String> = []

    var body: some View {
        controls
        if !model.pulseCounts.isEmpty {
            OpenClawActivityPulseCard(model: model, wide: wide)
        }
        if model.feedSessions.isEmpty {
            if model.isLoading(.feed) {
                HQDelayedProgressView(label: "Loading sessions…")
            } else if model.readErrors[.feed] == nil {
                if !model.feedFiltersAreDefault {
                    OCEmpty("No matching sessions", systemImage: "magnifyingglass") {
                        Button("Clear filters") {
                            model.feedQuery = ""
                            model.feedPeopleFilter = "__all__"
                        }.ocButton()
                    }
                } else if model.feedRange != .all {
                    OCEmpty("No sessions in this period", systemImage: "calendar") {
                        Button("Show all time") { model.feedRange = .all }.ocButton()
                    }
                } else {
                    OCEmpty("No session activity yet", systemImage: "waveform.path.ecg")
                }
            }
        } else {
            ForEach(model.feedDayGroups) { group in
                OCLabel(group.title)
                    .padding(.top, dp(4))
                dayRows(group)
            }
        }
    }

    private var peopleTitle: String {
        switch model.feedPeopleFilter {
        case "__all__": return "Everyone"
        case "__me__": return "Involving me"
        default: return model.feedPeople.first(where: { $0.id == model.feedPeopleFilter })?.label ?? model.feedPeopleFilter
        }
    }

    private var peoplePicker: some View {
        Picker("People", selection: $model.feedPeopleFilter) {
            Text("Everyone").tag("__all__")
            Text("Involving me").tag("__me__")
            ForEach(model.feedPeople, id: \.id) { person in
                Text(person.label).tag(person.id)
            }
        }
    }

    /// Who the feed is about: a named menu in a wide pane; on a phone the round people button (activity.html), filled
    /// while it narrows the feed, so the range pills keep their room.
    @ViewBuilder private var peopleMenu: some View {
        if wide {
            Menu { peoplePicker } label: { OCMenuLabel(text: peopleTitle, systemImage: "person.2") }
                .accessibilityLabel("Filter sessions by person")
                .accessibilityValue(peopleTitle)
        } else {
            Menu { peoplePicker } label: {
                Image(systemName: model.feedPeopleFilter == "__all__" ? "person.2" : "person.2.fill")
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .ocButton(model.feedPeopleFilter == "__all__" ? OCButtonKind.secondary : OCButtonKind.outline, iconOnly: true)
            .fixedSize()
            .accessibilityLabel("Filter sessions by person")
            .accessibilityValue(peopleTitle)
        }
    }

    private func rangePills(long: Bool) -> some View {
        OCSeg("Time range",
              options: OpenClawActivityModel.FeedRange.allCases.map { (title: long ? $0.long : $0.short, value: $0) },
              selection: $model.feedRange)
    }

    @ViewBuilder private var controls: some View {
        Group {
            if wide {
                HStack(spacing: dp(10)) {
                    OCSearchField("Search session titles…", text: $model.feedQuery)
                        .frame(maxWidth: .infinity)
                    ViewThatFits(in: .horizontal) {
                        rangePills(long: true)
                        rangePills(long: false)
                    }
                    peopleMenu
                }
            } else {
                OCSearchField("Search session titles…", text: $model.feedQuery)
                HStack(spacing: dp(8)) {
                    rangePills(long: false)
                    Spacer(minLength: 0)
                    peopleMenu
                }
            }
        }
        .onChange(of: model.feedQuery) { _, _ in model.feedFilterChanged(debounce: true) }
        .onChange(of: model.feedRange) { _, _ in model.feedFilterChanged() }
        .onChange(of: model.feedPeopleFilter) { _, _ in model.feedFilterChanged() }
    }

    @ViewBuilder private func dayRows(_ group: OpenClawActivityModel.FeedDayGroup) -> some View {
        let automation = group.rows.filter(\.isAutomation)
        if model.feedFiltersAreDefault && automation.count >= 2 {
            let open = openAutomationDays.contains(group.id)
            automationFold(group.id, count: automation.count, open: open)
            if open {
                ForEach(automation) { row in
                    OpenClawActivitySessionCard(model: model, row: row, wide: wide)
                }
            }
            ForEach(group.rows.filter { !$0.isAutomation }) { row in
                OpenClawActivitySessionCard(model: model, row: row, wide: wide)
            }
        } else {
            ForEach(group.rows) { row in
                OpenClawActivitySessionCard(model: model, row: row, wide: wide)
            }
        }
    }

    private func flipAutomation(_ day: String) {
        if openAutomationDays.contains(day) { openAutomationDays.remove(day) } else { openAutomationDays.insert(day) }
    }

    private func automationFold(_ day: String, count: Int, open: Bool) -> some View {
        Button {
            if HQMotion.reduced { flipAutomation(day) }
            else { withAnimation(.easeOut(duration: HQMotion.fade)) { flipAutomation(day) } }
        } label: {
            HStack(spacing: dp(12)) {
                Image(systemName: "clock")
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: dp(28))
                    .accessibilityHidden(true)
                Text("\(count) automation sessions")
                    .font(OCLook.rowTitle)
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .ocCardBack()
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityValue(open ? "Open" : "Closed")
    }
}

/// The pulse: the range's name, its counts, a bar per day (per hour for the last day), the dates under them.
private struct OpenClawActivityPulseCard: View {
    var model: OpenClawActivityModel
    var wide: Bool

    private var statsLine: String {
        let stats = model.pulseStats
        var parts: [String] = []
        parts.append("\(stats.sessions ?? model.feedSessions.count) sessions")
        if let started = stats.started { parts.append("\(started) started") }
        if let people = stats.people { parts.append("\(people) people") }
        if let running = stats.running { parts.append("\(running) running now") }
        return parts.joined(separator: " · ")
    }

    private func edgeLabel(_ index: Int) -> String {
        guard index >= 0, index < model.pulseBoundaries.count else { return "" }
        let date = Date(timeIntervalSince1970: model.pulseBoundaries[index] / 1000)
        if model.feedRange == .day { return date.formatted(date: .omitted, time: .shortened) }
        if model.feedRange == .all { return date.formatted(.dateTime.month(.abbreviated).year()) }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    private func barHeight(_ count: Int, peak: Int) -> CGFloat {
        max(dp(2), CGFloat(count) / CGFloat(peak) * dp(36))
    }

    private func barColor(_ count: Int, peak: Int) -> Color {
        if count == 0 { return OCColor.divider }
        return count == peak ? OCColor.accent : OCColor.accent.opacity(0.56)
    }

    var body: some View {
        let counts = model.pulseCounts
        let peak = max(1, counts.max() ?? 1)
        OCCard {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Image(systemName: "waveform.path.ecg")
                    .foregroundStyle(Color.hqLabel2)
                    .accessibilityHidden(true)
                Text(model.feedRange.long)
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                Spacer(minLength: 0)
                if wide { stats }
            }
            if !wide { stats }
            HStack(alignment: .bottom, spacing: dp(2)) {
                ForEach(Array(counts.enumerated()), id: \.offset) { _, count in
                    RoundedRectangle(cornerRadius: dp(2), style: .continuous)
                        .fill(barColor(count, peak: peak))
                        .frame(height: barHeight(count, peak: peak))
                }
            }
            .frame(height: dp(36), alignment: .bottom)
            HStack {
                Text(edgeLabel(0))
                Spacer(minLength: 0)
                Text(edgeLabel(counts.count / 2))
                Spacer(minLength: 0)
                Text(edgeLabel(counts.count - 1))
            }
            .font(Font.hq(.caption2))
            .foregroundStyle(Color.hqLabel2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(model.feedRange.long): \(statsLine)")
    }

    private var stats: some View {
        Text(statsLine)
            .font(Font.hq(.footnote))
            .monospacedDigit()
            .foregroundStyle(Color.hqLabel2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One session in the feed: who ran it, its name and state, a small line of facts, the recap, then small links.
private struct OpenClawActivitySessionCard: View {
    var model: OpenClawActivityModel
    var row: OpenClawActivityModel.SessionFeedRow
    var wide: Bool

    private var ago: String { row.updatedAtMs > 0 ? OpenClawActivityWords.ago(row.updatedAtMs) : "" }

    private var hasRecap: Bool { row.summaryHeadline != nil || row.summaryText != nil }

    /// The recap's state in the web page's words, when there is something to say.
    private var recapNote: String? {
        if model.recapBusy.contains(row.id) { return "Updating recap…" }
        switch row.recapState {
        case "unavailable": return hasRecap ? "Couldn’t refresh recap" : "Recap unavailable"
        case "stale": return hasRecap ? "New activity since this recap" : "No recap yet"
        case "updating": return "Updating recap…"
        case "current":
            if let at = row.recapUpdatedAtMs, at > 0, hasRecap { return "Recap updated \(OpenClawActivityWords.ago(at))" }
            return hasRecap ? nil : "No recap yet"
        default: return nil
        }
    }

    /// "Older images" as a link only on a session the gateway says made pictures (a link on every card read as noise);
    /// on the others it waits in the card's menu.
    private var canLoadImages: Bool { model.canListImages && !model.feedImagesDone.contains(row.id) }
    private var showsImagesLink: Bool { canLoadImages && (row.hasImages == true || model.feedImagesBusy.contains(row.id)) }

    private var canRetry: Bool {
        (row.recapState == "unavailable" || row.recapState == "stale") && row.canEnsureRecap && model.canRetryRecap
            && !model.recapBusy.contains(row.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Button {
                model.openSession(row.key, agentId: row.agentId)
            } label: {
                HStack(alignment: .top, spacing: dp(12)) {
                    OpenClawInitialFace(name: row.agentId, bot: true)
                    VStack(alignment: .leading, spacing: dp(6)) {
                        titleLine
                        metaLine
                        recap
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityHint("Opens the session")
            links
                .padding(.leading, dp(40))
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
        .contextMenu {
            Button { model.openSession(row.key, agentId: row.agentId) } label: { Label("Open Session", systemImage: "bubble.left") }
            if canLoadImages && row.hasImages != false {
                Button { Task { await model.loadOlderImages(row) } } label: { Label("Older Images", systemImage: "photo") }
            }
            if let runId = row.runId {
                Button { model.openInspector(runId: runId) } label: { Label("Inspect Run", systemImage: "waveform.path.ecg") }
            }
        }
    }

    private var titleLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            Text(row.title)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if row.isRunning {
                OCChip("Running", tone: .ok, dot: true)
            } else if row.status != "idle" && !row.status.isEmpty {
                OCChip(OpenClawActivityWords.status(row.status), tone: OpenClawActivityWords.tone(row.status))
            }
            if wide && !ago.isEmpty {
                Text(ago)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
    }

    private var metaLine: some View {
        OCFlowLayout(spacing: dp(8)) {
            Text(row.agentId)
            if row.isAutomation { Text("Automation") }
            if let channel = row.channel { Text("Channel: \(channel)") }
            if let branch = row.branch {
                OCChip(branch, tone: .accent, systemImage: "arrow.triangle.branch", mono: true)
            }
            if !wide && !ago.isEmpty { Text(ago) }
        }
        .font(Font.hq(.caption))
        .foregroundStyle(Color.hqLabel2)
    }

    @ViewBuilder private var recap: some View {
        if let headline = row.summaryHeadline {
            Text(headline)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let text = row.summaryText, text != row.summaryHeadline {
            Text(text)
                .font(Font.hq(.footnote))
                .foregroundStyle(row.summaryHeadline == nil ? Color.hqLabel : Color.hqLabel2)
                .multilineTextAlignment(.leading)
                .lineLimit(4)
        }
        if !hasRecap, let preview = row.preview {
            // No recap yet: the session's last words, so the card says what happened (activity.html).
            Text(preview)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.leading)
                .lineLimit(3)
        }
    }

    @ViewBuilder private var pictures: some View {
        let images = model.feedImages[row.id] ?? []
        if !images.isEmpty {
            OCFlowLayout(spacing: dp(6)) {
                ForEach(images) { image in
                    Button {
                        Task { await model.downloadArtifact(image) }
                    } label: {
                        OCChip(image.title, systemImage: "photo")
                    }
                    .buttonStyle(.plain)
                    .disabled(model.busy)
                    .accessibilityHint("Opens the image")
                }
            }
        } else if model.feedImagesDone.contains(row.id) {
            Text("No images")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
        }
    }

    @ViewBuilder private var links: some View {
        pictures
        OCFlowLayout(spacing: dp(12)) {
            if let note = recapNote {
                Text(note)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(minHeight: dp(24))
            }
            if canRetry {
                OpenClawActivityLink(title: "Retry recap") {
                    Task { await model.retryRecap(row) }
                }
            }
            if showsImagesLink {
                OpenClawActivityLink(title: model.feedImagesBusy.contains(row.id) ? "Loading images…" : "Older images") {
                    Task { await model.loadOlderImages(row) }
                }
            }
            if let runId = row.runId {
                OpenClawActivityLink(title: "Inspect run") {
                    model.openInspector(runId: runId)
                }
            }
        }
    }
}

// MARK: Live activity and Audit: one entry row

/// One entry of the live list or the audit list: the time, a bold name, grey "bot · session", a status chip,
/// a line of detail, then whatever small line the list adds under it.
private struct OpenClawActivityEntryRow<Footer: View>: View {
    var time: String
    var title: String
    var monoTitle = false
    var who: String
    var status: String
    var detail: String
    var monoDetail = false
    var expanded = false
    var wide: Bool
    @ViewBuilder var footer: Footer

    private var failed: Bool { OpenClawActivityWords.tone(status) == .bad }

    private var titleFont: Font {
        monoTitle ? Font.hqSystem(.subheadline, design: .monospaced).weight(.semibold) : Font.hq(.subheadline, weight: .semibold)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(10)) {
            Text(time)
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel3)
                .frame(minWidth: dp(48), alignment: .leading)
            VStack(alignment: .leading, spacing: dp(4)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text(title)
                        .font(titleFont)
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    if wide && !who.isEmpty { whoText }
                    Spacer(minLength: 0)
                    if !status.isEmpty {
                        OCChip(OpenClawActivityWords.status(status), tone: OpenClawActivityWords.tone(status))
                    }
                }
                if !wide && !who.isEmpty { whoText }
                if !detail.isEmpty {
                    Text(detail)
                        .font(monoDetail ? Font.hqSystem(.caption, design: .monospaced) : Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .multilineTextAlignment(.leading)
                        .lineLimit(expanded ? nil : 2)
                }
                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(failed ? Color.hqRed.opacity(0.06) : Color.clear)
        .contentShape(Rectangle())
    }

    private var whoText: some View {
        Text(who)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
            .lineLimit(1)
    }
}

/// A card holding one plain grey line (a list's loading or empty text).
private struct OpenClawActivityLine: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        OCCard {
            Text(text)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: Live activity tab

private struct OpenClawActivityLiveTab: View {
    @Bindable var model: OpenClawActivityModel
    var wide: Bool
    var topID: String

    private static let statuses: [(id: String, title: String)] = [
        ("all", "All"), ("running", "Running"), ("done", "Done"), ("error", "Error"),
    ]

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    var body: some View {
        OCSection("Active sessions", count: model.activeSessions.count) {
            OCRows {
                if model.activeSessions.isEmpty {
                    if model.isLoading(.live) {
                        HQDelayedProgressView(label: "Checking active sessions…").padding(dp(12))
                    } else if model.readErrors[.live] == nil {
                        OCRow("No active sessions.", titleTone: .neutral)
                    }
                } else {
                    ForEach(model.activeSessions) { row in
                        Button {
                            model.openSession(row.key, agentId: row.agentId)
                        } label: {
                            OCRow(row.title, subtitle: row.agentId, leading: {
                                OpenClawInitialFace(name: row.agentId, bot: true)
                            }, trailing: {
                                if row.status == "queued" { OCChip("Queued", tone: .warn) }
                                else { OCChip("Running", tone: .ok, dot: true) }
                            })
                        }
                        .ocPress()
                        .accessibilityHint("Opens the session")
                    }
                }
            }
        }
        head
            .id(topID)
        filters
        let shown = model.filteredLiveEvents
        if shown.isEmpty {
            if model.liveEvents.isEmpty {
                OpenClawActivityLine("New activity appears here while this view is open.")
            } else {
                OCEmpty("No matching activity", systemImage: "magnifyingglass") {
                    Button("Clear filters") {
                        model.liveFilterText = ""
                        model.liveStatusFilter = "all"
                        model.liveToolFilter = "all"
                    }.ocButton()
                }
            }
        } else {
            OCRows {
                ForEach(shown) { event in
                    entry(event)
                }
            }
        }
    }

    @ViewBuilder private func entry(_ event: OpenClawActivityModel.LiveToolEvent) -> some View {
        let row = OpenClawActivityEntryRow(
            time: Self.clock.string(from: event.receivedAt),
            title: event.toolName,
            monoTitle: true,
            who: model.sessionWords(for: event.sessionKey),
            status: event.status,
            detail: event.detail.isEmpty ? "No output preview." : event.detail,
            monoDetail: true,
            expanded: model.liveExpandAll,
            wide: wide
        ) { EmptyView() }
        if let runId = event.runId, !runId.isEmpty {
            Button {
                model.openInspector(runId: runId)
            } label: {
                row
            }
            .ocPress()
            .accessibilityHint("Inspects the run")
        } else {
            row
        }
    }

    private var followToggle: some View {
        Toggle("Auto-follow", isOn: $model.liveAutoFollow)
            .font(Font.hq(.footnote))
            .foregroundStyle(Color.hqLabel)
            .ocSwitch()
            .fixedSize()
    }

    private var expandButton: some View {
        Button(model.liveExpandAll ? "Collapse all" : "Expand all") {
            model.liveExpandAll.toggle()
        }
        .ocButton()
    }

    private var clearButton: some View {
        Button("Clear log") {
            model.liveEvents.removeAll()
            model.liveToolFilter = "all"
        }
        .ocButton()
        .disabled(model.liveEvents.isEmpty)
        .accessibilityLabel("Clear activity entries")
    }

    private var head: some View {
        HStack(spacing: dp(8)) {
            OCLabel("Activity entries", count: model.filteredLiveEvents.count)
            Spacer(minLength: 0)
            if wide {
                followToggle
                expandButton
                clearButton
            }
        }
        .padding(.top, dp(4))
    }

    private var statusTitle: String {
        if model.liveStatusFilter == "all" { return "All statuses" }
        return Self.statuses.first(where: { $0.id == model.liveStatusFilter })?.title ?? "All statuses"
    }

    private var toolMenu: some View {
        Menu {
            Picker("Tool", selection: $model.liveToolFilter) {
                Text("All tools").tag("all")
                ForEach(model.liveToolNames, id: \.self) { name in
                    Text(name).tag(name)
                }
            }
        } label: {
            OCMenuLabel(text: model.liveToolFilter == "all" ? "All tools" : model.liveToolFilter)
        }
        .accessibilityLabel("Filter by tool")
        .accessibilityValue(model.liveToolFilter == "all" ? "All tools" : model.liveToolFilter)
    }

    private var statusMenu: some View {
        Menu {
            Picker("Status", selection: $model.liveStatusFilter) {
                Text("All statuses").tag("all")
                ForEach(Self.statuses.dropFirst(), id: \.id) { status in
                    Text(status.title).tag(status.id)
                }
            }
        } label: {
            OCMenuLabel(text: statusTitle)
        }
        .accessibilityLabel("Filter by status")
        .accessibilityValue(statusTitle)
    }

    @ViewBuilder private var filters: some View {
        if wide {
            HStack(spacing: dp(10)) {
                OCSearchField("Filter by activity, summary, run, session", text: $model.liveFilterText)
                    .frame(maxWidth: .infinity)
                toolMenu
                OCSeg("Status", options: Self.statuses.map { (title: $0.title, value: $0.id) },
                      selection: $model.liveStatusFilter)
            }
        } else {
            OCSearchField("Filter by activity, summary, run, session", text: $model.liveFilterText)
            HStack(spacing: dp(8)) {
                toolMenu
                statusMenu
                Spacer(minLength: 0)
            }
            HStack(spacing: dp(8)) {
                followToggle
                Spacer(minLength: 0)
                expandButton
                clearButton
            }
        }
    }
}

// MARK: Audit tab

private struct OpenClawActivityAuditTab: View {
    @Bindable var model: OpenClawActivityModel
    var wide: Bool

    private static let kinds: [(id: String, title: String)] = [
        ("all", "All kinds"), ("agent_run", "Agent runs"), ("tool_action", "Tool actions"), ("message", "Messages"),
    ]
    private static let statuses = ["started", "succeeded", "failed", "cancelled", "timed_out", "blocked"]

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private var kindTitle: String {
        Self.kinds.first(where: { $0.id == model.auditKindFilter })?.title ?? "All kinds"
    }

    private var statusTitle: String {
        model.auditStatusFilter == "all" ? "All statuses" : OpenClawActivityWords.status(model.auditStatusFilter)
    }

    var body: some View {
        HStack(spacing: dp(8)) {
            Menu {
                Picker("Kind", selection: $model.auditKindFilter) {
                    ForEach(Self.kinds, id: \.id) { kind in
                        Text(kind.title).tag(kind.id)
                    }
                }
            } label: {
                OCMenuLabel(text: kindTitle)
            }
            .accessibilityLabel("Filter by kind")
            .accessibilityValue(kindTitle)
            Menu {
                Picker("Status", selection: $model.auditStatusFilter) {
                    Text("All statuses").tag("all")
                    ForEach(Self.statuses, id: \.self) { status in
                        Text(OpenClawActivityWords.status(status)).tag(status)
                    }
                }
            } label: {
                OCMenuLabel(text: statusTitle)
            }
            .accessibilityLabel("Filter by status")
            .accessibilityValue(statusTitle)
            Spacer(minLength: 0)
            if wide { inspectorButton }
        }
        .onChange(of: model.auditKindFilter) { _, _ in Task { await model.loadAudit(append: false) } }
        .onChange(of: model.auditStatusFilter) { _, _ in Task { await model.loadAudit(append: false) } }

        HStack(spacing: dp(8)) {
            OCLabel("Audit events", count: model.events.count)
            Spacer(minLength: 0)
            if !wide { inspectorButton }
        }
        .padding(.top, dp(4))
        if model.events.isEmpty {
            if model.isLoading(.audit) {
                HQDelayedProgressView(label: "Loading audit events…")
            } else if model.readErrors[.audit] == nil {
                if model.auditKindFilter == "all" && model.auditStatusFilter == "all" {
                    OCEmpty("No audit events yet", systemImage: "list.bullet.rectangle")
                } else {
                    OCEmpty("No matching audit events", systemImage: "magnifyingglass") {
                        Button("Clear filters") {
                            model.auditKindFilter = "all"
                            model.auditStatusFilter = "all"
                        }.ocButton()
                    }
                }
            }
        } else {
            OCRows {
                ForEach(model.events) { event in
                    entry(event)
                }
            }
            if let cursor = model.auditNextCursor, !cursor.isEmpty {
                Button(model.loadingMoreAudit ? "Loading…" : "Load older events") {
                    Task { await model.loadAudit(append: true) }
                }
                .ocButton(fullWidth: true)
                .disabled(model.isLoading(.audit))
            }
        }
    }

    private var inspectorButton: some View {
        Button { model.openInspector() } label: {
            Label("Run inspector", systemImage: "magnifyingglass")
        }
        .ocButton()
    }

    private func time(_ event: OpenClawActivityModel.AuditEvent) -> String {
        guard let ms = event.occurredAtMs, ms > 0 else { return "" }
        return Self.clock.string(from: Date(timeIntervalSince1970: ms / 1000))
    }

    private func title(_ event: OpenClawActivityModel.AuditEvent) -> String {
        return event.title.isEmpty ? OpenClawActivityWords.status(event.action) : event.title
    }

    private func who(_ event: OpenClawActivityModel.AuditEvent) -> String {
        let words = model.sessionWords(for: event.sessionKey ?? "", agentId: event.agentId)
        if !words.isEmpty { return words }
        return event.actorLabel ?? ""
    }

    private func kindWord(_ event: OpenClawActivityModel.AuditEvent) -> String {
        switch event.kind {
        case "agent_run": return "agent run"
        case "tool_action": return "tool action"
        default: return event.kind.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The parsed detail already carries the error, reason and stage (and the title the channel and direction), so
    /// only a tool entry adds its channel here.
    private func detail(_ event: OpenClawActivityModel.AuditEvent) -> String {
        var parts: [String] = []
        if !event.detail.isEmpty { parts.append(event.detail) }
        if event.toolName != nil, let channel = event.channel { parts.append("Channel: \(channel)") }
        return parts.joined(separator: " · ")
    }

    private func entry(_ event: OpenClawActivityModel.AuditEvent) -> some View {
        OpenClawActivityEntryRow(
            time: time(event),
            title: title(event),
            monoTitle: event.toolName != nil,
            who: who(event),
            status: event.status,
            detail: detail(event),
            wide: wide
        ) {
            OCFlowLayout(spacing: dp(12)) {
                Text(kindWord(event))
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel3)
                    .frame(minHeight: dp(24))
                if let ms = event.durationMs {
                    Text("\(ms) ms")
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                        .frame(minHeight: dp(24))
                }
                if let runId = event.runId, !runId.isEmpty {
                    OpenClawActivityLink(title: "Inspect run") {
                        model.openInspector(runId: runId)
                    }
                }
            }
        }
    }
}

// MARK: Tasks tab

private struct OpenClawActivityTasksTab: View {
    @Bindable var model: OpenClawActivityModel

    private static let modes: [(title: String, value: String)] = [
        ("Worktree", "worktree"), ("Local", "local"), ("Cloud", "cloud"), ("Session", "session"),
    ]

    var body: some View {
        OCLabel("Task suggestions", count: model.suggestions.count)
        if model.suggestions.isEmpty {
            if model.isLoading(.suggestions) {
                HQDelayedProgressView(label: "Loading suggestions…")
            } else if model.readErrors[.suggestions] == nil {
                OCEmpty("No pending task suggestions", systemImage: "checklist")
            }
        } else {
            ForEach(model.suggestions) { suggestion in
                card(suggestion)
            }
        }
    }

    private func mode(_ id: String) -> Binding<String> {
        Binding(
            get: { model.acceptModeByTask[id] ?? "worktree" },
            set: { model.acceptModeByTask[id] = $0 }
        )
    }

    private func modeTitle(_ id: String) -> String {
        let current = model.acceptModeByTask[id] ?? "worktree"
        return Self.modes.first(where: { $0.value == current })?.title ?? "Worktree"
    }

    private func card(_ suggestion: OpenClawActivityModel.TaskSuggestion) -> some View {
        OCCard(spacing: 12) {
            HStack(alignment: .top, spacing: dp(12)) {
                OpenClawInitialFace(name: suggestion.agentId ?? suggestion.title, bot: suggestion.agentId != nil)
                VStack(alignment: .leading, spacing: dp(4)) {
                    Text(suggestion.title)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    if !suggestion.tldr.isEmpty {
                        Text(suggestion.tldr)
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !suggestion.cwd.isEmpty {
                        Text(suggestion.cwd)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: dp(10)) {
                Text("Mode")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                ViewThatFits(in: .horizontal) {
                    OCSeg("Mode", options: Self.modes, selection: mode(suggestion.id))
                    Menu {
                        Picker("Mode", selection: mode(suggestion.id)) {
                            ForEach(Self.modes, id: \.value) { item in
                                Text(item.title).tag(item.value)
                            }
                        }
                    } label: {
                        OCMenuLabel(text: modeTitle(suggestion.id))
                    }
                    .accessibilityLabel("Mode")
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: dp(8)) {
                Button("Accept & Start") {
                    Task { await model.actOnSuggestion(suggestion, accept: true) }
                }
                .ocButton(.primary)
                .disabled(model.busy || !model.isAdmin)
                Button("Dismiss") {
                    Task { await model.actOnSuggestion(suggestion, accept: false) }
                }
                .ocButton()
                .disabled(model.busy || !model.canWrite)
                Spacer(minLength: 0)
            }
            if !model.isAdmin {
                OCHint("Accept requires operator.admin")
            }
        }
        .contextMenu {
            if !suggestion.sessionKey.isEmpty {
                Button("Open session", systemImage: "bubble.left") {
                    model.openSession(suggestion.sessionKey, agentId: suggestion.agentId)
                }
            }
        }
    }
}

// MARK: Artifacts tab

private struct OpenClawActivityArtifactsTab: View {
    @Bindable var model: OpenClawActivityModel
    var wide: Bool

    private var sessionTitle: String {
        model.artifactSessions.first(where: { $0.key == model.selectedArtifactSessionKey })?.label ?? "None"
    }

    private var hasScope: Bool {
        !model.selectedArtifactSessionKey.isEmpty
            || !model.artifactRunIdFilter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        OCLabel("Artifact scope")
        OCCard(spacing: 12) {
            if wide {
                HStack(alignment: .top, spacing: dp(12)) {
                    sessionField
                    runField
                }
            } else {
                sessionField
                runField
            }
            OCToggleRow("Images only (max 4)", isOn: $model.artifactImagesOnly)
            Button(model.isLoading(.artifacts) ? "Finding artifacts…" : "Find artifacts") {
                Task { await model.loadArtifacts() }
            }
            .ocButton(.primary)
            .disabled(!hasScope || model.isLoading(.artifacts))
        }
        .onChange(of: model.selectedArtifactSessionKey) { _, _ in Task { await model.loadArtifacts() } }
        .onChange(of: model.artifactImagesOnly) { _, _ in Task { await model.loadArtifacts() } }

        OCLabel("Artifacts", count: model.artifacts.count)
            .padding(.top, dp(4))
        if model.artifacts.isEmpty {
            if model.isLoading(.artifacts) || (!hasScope && model.isLoading(.feed)) {
                HQDelayedProgressView(label: "Loading artifacts…")
            } else if model.readErrors[.artifacts] == nil {
                OpenClawActivityLine(hasScope
                    ? "No artifacts found for this selection."
                    : "Select a session or enter a run ID to browse generated artifacts.")
            }
        } else {
            OCGrid(minimum: 180) {
                ForEach(model.artifacts) { artifact in
                    OpenClawActivityArtifactCard(model: model, artifact: artifact)
                }
            }
        }
    }

    private var sessionField: some View {
        OCFieldGroup("Session") {
            Menu {
                Picker("Session", selection: $model.selectedArtifactSessionKey) {
                    Text("None").tag("")
                    ForEach(model.artifactSessions, id: \.key) { session in
                        Text(session.label).tag(session.key)
                    }
                }
            } label: {
                OCMenuLabel(text: sessionTitle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel("Session")
            .accessibilityValue(sessionTitle)
        }
    }

    private var runField: some View {
        OCFieldGroup("Run ID (optional)") {
            TextField("Run ID", text: $model.artifactRunIdFilter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { Task { await model.loadArtifacts() } }
                .ocField(mono: true)
        }
    }
}

/// One artifact: a tile for its kind, its name, kind and size, then Download.
private struct OpenClawActivityArtifactCard: View {
    var model: OpenClawActivityModel
    var artifact: OpenClawActivityModel.ArtifactRow

    private var isImage: Bool {
        artifact.type == "image" || (artifact.mimeType ?? "").hasPrefix("image/")
    }

    private var facts: String {
        var parts = [artifact.type.isEmpty ? "file" : artifact.type]
        if let bytes = artifact.sizeBytes, bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        OCCard {
            Image(systemName: isImage ? "photo" : "doc")
                .font(Font.hq(.title2))
                .foregroundStyle(Color.hqLabel3)
                .frame(maxWidth: .infinity, minHeight: dp(72))
                .background(OCColor.inset, in: RoundedRectangle(cornerRadius: dp(8), style: .continuous))
                .accessibilityHidden(true)
            Text(artifact.filename ?? artifact.title)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(facts)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
            Button(isImage ? "Open" : "Download") {
                Task { await model.downloadArtifact(artifact) }
            }
            .ocButton(fullWidth: true)
            .disabled(model.busy)
            .accessibilityLabel("\(isImage ? "Open" : "Download") \(artifact.filename ?? artifact.title)")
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
        let page = MorePageController(title: OpenClawPageTitle.labs, identifier: "openclaw.labs.page", OpenClawLabsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        // iPhone and iPad: refresh sits in the bar, as on Debug; the Mac keeps it in the page's head.
        if !DeviceWord.isMac {
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.load() }
            })
            refresh.accessibilityLabel = "Refresh"
            refresh.accessibilityIdentifier = "openclaw.labs.refresh"
            page.navigationItem.rightBarButtonItems = [refresh]
        }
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
        guard !loading else { return }
        loading = true
        errorMessage = nil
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
            // Keep the last confirmed switch values visible, but block writes until a fresh read.
            baseHash = nil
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
    @Environment(\.horizontalSizeClass) private var sizeClass

    private static let subtitle = "Labs contains experimental capabilities that may change, break, or disappear between releases."

    var body: some View {
        let wide = sizeClass == .regular
        OCPage {
            OCPageHead(
                subtitle: Self.subtitle,
                learnMore: URL(string: "https://docs.openclaw.ai/concepts/experimental-features")
            ) {
                if DeviceWord.isMac {
                    Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                        .ocButton(.ghost, iconOnly: true)
                        .disabled(model.loading)
                        .accessibilityLabel("Refresh")
                }
            }
            notices
            if model.loaded {
                features(wide: wide)
            } else if model.loading {
                HQDelayedProgressView(label: "Loading experimental features…")
            }
        }
        .refreshable { await model.load() }
        .environment(\.openURL, OpenURLAction { url in
            model.openDocs(url.absoluteString)
            return .handled
        })
        .onOpenClawEvents(client: model.client, matching: ["config.changed"]) { _ in
            await model.load()
        }
    }

    @ViewBuilder private func features(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCLabel("Experimental features")
            OCHint("Changes save without restarting the Gateway. Code Mode and Tool Search apply to future agent runs.")
        }
        OCRows {
            ForEach(OpenClawLabsEngine.FeatureID.allCases) { feature in
                OpenClawLabsFeatureRow(model: model, feature: feature)
                // The web keeps the executor row in view even with Code Mode off (models can override it).
                if feature == .codeMode {
                    OpenClawLabsExecutorRow(model: model, wide: wide)
                }
            }
        }
    }

    @ViewBuilder private var notices: some View {
        if !model.isAdmin {
            OCNotice("Read-only: changing Labs settings requires the operator.admin scope.", tone: .warn, systemImage: "lock.shield")
        }
        if let banner = model.banner {
            OCNotice(banner, tone: .ok)
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad) {
                if !model.loaded || model.baseHash == nil {
                    Button("Try again") { Task { await model.load() } }.ocButton()
                }
            }
        }
        if model.loaded && !model.configValid {
            OCNotice("The gateway config has errors. Fix them in Config before changing Labs switches.", tone: .warn)
        }
    }
}

/// The web Labs page's names and explanations for each switch.
private enum OpenClawLabsWords {
    static func title(_ feature: OpenClawLabsEngine.FeatureID) -> String {
        switch feature {
        case .decisionAssistance: "Decision assistance"
        case .codeMode: "Code Mode"
        case .toolSearch: "Tool Search for all models"
        case .customPluginUi: "Custom plugin UI"
        case .hostDesktop: "Host Desktop"
        case .workerDesktop: "Cloud Worker Desktop"
        }
    }

    static func explanation(_ feature: OpenClawLabsEngine.FeatureID) -> String {
        switch feature {
        case .decisionAssistance:
            "Enable experimental assistance from your configured Decision model. See the documentation for supported uses, setup, and data handling."
        case .codeMode:
            "Set the global default for compact JavaScript tool workflows. On selects Auto for evaluated models; Off disables the default. Per-model Code Mode overrides are in Agent Defaults → Models (Advanced)."
        case .toolSearch:
            "Defer tool schemas and discover tools on demand. Enabled by default with structured tool calls; turning it off disables the global default."
        case .customPluginUi:
            "Let installed plugins add pages, widgets, and custom views. Their JavaScript runs with your signed-in permissions, so enable only plugins you trust. Bundled plugin views remain available."
        case .hostDesktop:
            "Watch and control this Gateway machine from the Desktop panel through its existing VNC or Screen Sharing server."
        case .workerDesktop:
            "Watch and control node-carried desktops from capable Crabbox AWS, Azure, or Hetzner profiles with desktop: true."
        }
    }

    /// Host Desktop says Disabled / Enabled, as on the web; the others say Off / On.
    static func defaultLine(_ feature: OpenClawLabsEngine.FeatureID, on: Bool) -> String {
        if feature == .hostDesktop { return on ? "Default: Enabled" : "Default: Disabled" }
        return on ? "Default: On" : "Default: Off"
    }
}

/// One switch: its name, what it does, the Documentation link, its default, and the switch at the right.
private struct OpenClawLabsFeatureRow: View {
    var model: OpenClawLabsModel
    var feature: OpenClawLabsEngine.FeatureID

    private var explanation: AttributedString {
        var text = AttributedString(OpenClawLabsWords.explanation(feature) + " ")
        var link = AttributedString("Documentation")
        link.link = URL(string: feature.docsURL)
        link.swiftUI.underlineStyle = .single
        text.append(link)
        return text
    }

    var body: some View {
        let state = model.state(for: feature)
        let title = OpenClawLabsWords.title(feature)
        HStack(alignment: .top, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                // "Documentation" runs on at the end of the explanation, as on the web page.
                Text(explanation)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .tint(OCColor.accentText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: dp(4)) {
                    Text(OpenClawLabsWords.defaultLine(feature, on: state.defaultEnabled))
                        .foregroundStyle(Color.hqLabel2)
                    if state.overridden {
                        Text("· Overridden")
                            .foregroundStyle(OCColor.accentText)
                    }
                }
                .font(Font.hq(.caption))
                .accessibilityElement(children: .combine)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Toggle(title, isOn: Binding(
                get: { state.enabled },
                set: { next in Task { await model.toggle(feature, to: next) } }
            ))
            .labelsHidden()
            .ocSwitch()
            .disabled(!model.canEdit)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }
}

/// Code Mode's executor: its own row with a menu, full width on a phone.
private struct OpenClawLabsExecutorRow: View {
    var model: OpenClawLabsModel
    var wide: Bool

    private static let explanation = "Node.js is for trusted code; its VM is not a security sandbox. QuickJS runs code in an isolated WebAssembly runtime. Calls through OpenClaw tools use the same permissions. Applies to new runs; agent overrides take precedence."

    private var pick: String { model.codeModeExecutor == "quickjs" ? "QuickJS (isolated)" : "Node.js (default)" }

    private var words: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            Text("Code Mode executor")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            Text(Self.explanation)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var menu: some View {
        Menu {
            Picker("Code Mode executor", selection: Binding(
                get: { model.codeModeExecutor },
                set: { next in Task { await model.setCodeModeExecutor(next) } }
            )) {
                Text("Node.js (default)").tag("node")
                Text("QuickJS (isolated)").tag("quickjs")
            }
        } label: {
            if wide {
                OCMenuLabel(text: pick)
            } else {
                // A phone: a full-width menu field with a down chevron.
                HStack(spacing: dp(8)) {
                    Text(pick).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel2)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                .ocField()
                .contentShape(Rectangle())
            }
        }
        .disabled(!model.canEdit)
        .accessibilityLabel("Code Mode executor")
        .accessibilityValue(pick)
    }

    var body: some View {
        Group {
            if wide {
                HStack(alignment: .top, spacing: dp(12)) {
                    words
                    menu
                }
            } else {
                VStack(alignment: .leading, spacing: dp(8)) {
                    words
                    menu
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }
}
