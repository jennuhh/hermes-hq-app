// OpenClaw 2026.10.2 Usage enhancements & Mac Sidebar Plan Usage source:
// - `usage.status` provider quota windows with backoff polling while `refreshing == true`
// - Extended ranges (`Today`/`7d`/`30d`/`90d`/`1y`/`All`), per-agent filter (`agentScope: "all"` ONLY when no `agentId`!),
//   cache token breakdown (`cacheRead`/`cacheWrite`), `cacheStatus` banner, multi-dimensional breakdowns
//   (`byAgent`/`byProvider`/`byChannel`/`byCreator`/latency/tools), and session drilldown (`sessions.usage.timeseries` & `logs`).
// - `OpenClawPlanUsageSource` for Mac Sidebar Plan Usage (`SidebarUsageStore`) with zero edits to Hermes `SidebarUsageEngine`.

import Charts
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Usage Status & Quotas (`usage.status` with `refreshing` backoff)

nonisolated struct OpenClawProviderQuotaWindow: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var usedPercent: Double
    var resetAt: Date?

    var leftFraction: Double {
        max(0, min(1, 1.0 - usedPercent / 100.0))
    }
}

nonisolated struct OpenClawProviderQuota: Identifiable, Equatable, Sendable {
    var id: String
    var provider: String
    var displayName: String
    var plan: String?
    var error: String?
    var windows: [OpenClawProviderQuotaWindow]
}

nonisolated struct OpenClawUsageStatusSnapshot: Equatable, Sendable {
    var updatedAt: Date?
    var refreshing: Bool
    var providers: [OpenClawProviderQuota]

    static func parse(_ json: JSONValue) -> OpenClawUsageStatusSnapshot {
        let updatedAt = OpenClawTranslation.unixSeconds(json["updatedAt"]).map { Date(timeIntervalSince1970: $0) }
        let refreshing = json["refreshing"]?.bool ?? false
        let providers: [OpenClawProviderQuota] = (json["providers"]?.array ?? []).enumerated().compactMap { idx, p in
            let slug = RosterText.trimmed(p["provider"]) ?? "provider-\(idx)"
            let display = RosterText.trimmed(p["displayName"]) ?? ModelNames.readableProviderName(slug: slug, catalogName: nil)
            let windows: [OpenClawProviderQuotaWindow] = (p["windows"]?.array ?? []).enumerated().compactMap { wIdx, w in
                let label = RosterText.trimmed(w["label"]) ?? "Window \(wIdx + 1)"
                guard let used = w["usedPercent"]?.double, used.isFinite else { return nil }
                let resetAt = OpenClawTranslation.unixSeconds(w["resetAt"]).map { Date(timeIntervalSince1970: $0) }
                return OpenClawProviderQuotaWindow(
                    id: "\(slug)-\(wIdx)-\(label)",
                    label: label,
                    usedPercent: used,
                    resetAt: resetAt
                )
            }
            return OpenClawProviderQuota(
                id: "\(slug)-\(idx)",
                provider: slug,
                displayName: display,
                plan: RosterText.trimmed(p["plan"]),
                error: RosterText.trimmed(p["error"]),
                windows: windows
            )
        }
        return OpenClawUsageStatusSnapshot(updatedAt: updatedAt, refreshing: refreshing, providers: providers)
    }

    /// Converts OpenClaw `usage.status` provider windows into HQ's native `UsageBlock` structs for Mac Sidebar rendering.
    func toUsageBlocks(now: Date = Date()) -> [UsageBlock] {
        providers.compactMap { prov in
            let gauges: [UsageGauge] = prov.windows.map { w in
                let resetText = w.resetAt.map { "resets \(UsageDates.until($0, now: now))" }
                return UsageGauge(
                    id: w.id,
                    title: w.label,
                    left: w.leftFraction,
                    reset: resetText,
                    resetsAt: w.resetAt
                )
            }
            guard !gauges.isEmpty else { return nil }
            var notes: [String] = []
            if let plan = prov.plan, !plan.isEmpty { notes.append(plan) }
            if let err = prov.error, !err.isEmpty { notes.append(err) }
            return UsageBlock(
                id: prov.id,
                provider: prov.provider,
                title: prov.displayName,
                account: prov.plan,
                current: false,
                gauges: gauges,
                notes: notes
            )
        }
    }
}

// MARK: - Dedicated Mac Sidebar Plan Usage Source (OpenClaw `usage.status`)

#if targetEnvironment(macCatalyst)
@MainActor
final class OpenClawPlanUsageSource {
    private(set) var blocks: [UsageBlock] = []
    private(set) var updatedAt: Date?
    private(set) var isRefreshing = false
    private var fetchTask: Task<Void, Never>?
    var onChange: (() -> Void)?

    func reset() {
        fetchTask?.cancel()
        fetchTask = nil
        blocks = []
        updatedAt = nil
        isRefreshing = false
        onChange?()
    }

    func refresh(client: any GatewayClient, force: Bool = false) {
        if !force, let updatedAt, Date().timeIntervalSince(updatedAt) < 60, !blocks.isEmpty {
            return
        }
        fetchTask?.cancel()
        isRefreshing = true
        onChange?()
        fetchTask = Task { [weak self] in
            defer {
                if let self, !Task.isCancelled {
                    self.isRefreshing = false
                    self.onChange?()
                }
            }
            // Respect OpenClaw `usage-refreshing` capability: if server returns `{ providers: [], refreshing: true }`,
            // poll with exponential backoff (1s, 2s, 4s, 6s) up to 4 retries.
            let delaysMs = [1_000, 2_000, 4_000, 6_000]
            for attempt in 0...delaysMs.count {
                guard !Task.isCancelled else { return }
                do {
                    let res = try await client.openClawNativeRequest("usage.status", params: .object([:]), timeout: .seconds(15))
                    guard !Task.isCancelled, let self else { return }
                    let snap = OpenClawUsageStatusSnapshot.parse(res)
                    let mapped = snap.toUsageBlocks()
                    if !mapped.isEmpty || !snap.refreshing || attempt == delaysMs.count {
                        self.blocks = mapped
                        self.updatedAt = snap.updatedAt ?? Date()
                        self.onChange?()
                        if !snap.refreshing { return }
                    }
                    if attempt < delaysMs.count {
                        try? await Task.sleep(for: .milliseconds(delaysMs[attempt]))
                    }
                } catch {
                    return
                }
            }
        }
    }
}
#endif

// MARK: - OpenClaw Usage Extra Analytics Model & Views

nonisolated struct OpenClawUsageBreakdownRow: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var tokens: Int
    var cost: Double?
    var count: Int?
}

nonisolated struct OpenClawUsageSessionRow: Identifiable, Equatable, Sendable {
    var id: String { key }
    var key: String
    var label: String
    var agentId: String?
    var model: String?
    var tokens: Int
    var cost: Double?
    var messageCount: Int
    var errorCount: Int
    var contextWeight: Double?
    var provider: String?
    var channel: String?
    var updatedAt: Date?
    var firstActivity: Date?
    var lastActivity: Date?
    var durationMs: Double?
    var toolCalls = 0
    var tools: [String] = []
    /// The days ("yyyy-MM-dd") this session used tokens on.
    var days: [String] = []

    var lastSeen: Date? { lastActivity ?? updatedAt }
}

/// One day of the range: tokens by type, cost, and what happened that day.
nonisolated struct OpenClawUsageDayRow: Identifiable, Equatable, Sendable {
    var id: String { date }
    var date: String
    var day: Date
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0
    var totalTokens = 0
    var cost: Double = 0
    var messages = 0
    var toolCalls = 0
    var errors = 0
}

/// Who started sessions: one identity's share of the range.
nonisolated struct OpenClawUsageCreatorRow: Identifiable, Equatable, Sendable {
    var id: String { key }
    var key: String
    var label: String
    var tokens: Int
    var cost: Double?
    var sessions: Int
}

/// A file made when the share sheet asks for it (Daily CSV, Sessions CSV, JSON).
nonisolated struct OpenClawUsageExport: Transferable, Sendable {
    var name: String
    var build: @Sendable () -> Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .data) { item in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(item.name)
            try item.build().write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

@MainActor @Observable
final class OpenClawUsageExtraModel {
    enum ListMode: String, CaseIterable, Identifiable {
        case recent = "Recent"
        case viewed = "Recently viewed"
        case pinned = "Pinned"
        var id: String { rawValue }
    }

    enum SortKey: String, CaseIterable, Identifiable {
        case recent = "Recent"
        case tokens = "Tokens"
        case cost = "Cost"
        case messages = "Messages"
        case errors = "Errors"
        var id: String { rawValue }
    }

    @ObservationIgnored let client: any GatewayClient

    var quotas: [OpenClawProviderQuota] = []
    var quotasRefreshing = false
    var cacheStatusNote: String?

    var selectedRange: String = "30d" // today | 7d | 30d | 90d | 1y | all | custom
    var selectedAgent: String = "all"
    var availableAgents: [String] = []
    /// The two date fields: what the picked range covers, or the owner's own dates when the range is "custom".
    var customStart = Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date()
    var customEnd = Date()
    var utc = false
    var selectedCreator: String = "all"
    var availableCreators: [OpenClawUsageCreatorRow] = []
    /// Historical lineage (`groupBy: "family"`) instead of the current instance.
    var historical = false
    var showsCost = false

    var totalInput = 0
    var totalOutput = 0
    var totalCacheRead = 0
    var totalCacheWrite = 0
    var totalTokens = 0
    var totalCost: Double = 0
    var avgLatencyMs: Int?
    var p95LatencyMs: Int?
    var sessionCount = 0
    var limitReached = false

    var messagesTotal = 0
    var messagesUser = 0
    var messagesAssistant = 0
    var messageErrors = 0
    var toolCallsTotal = 0
    var uniqueTools = 0

    var daily: [OpenClawUsageDayRow] = []
    var byAgent: [OpenClawUsageBreakdownRow] = []
    var byProvider: [OpenClawUsageBreakdownRow] = []
    var byChannel: [OpenClawUsageBreakdownRow] = []
    var byModel: [OpenClawUsageBreakdownRow] = []
    var topTools: [OpenClawUsageBreakdownRow] = []
    var byCreator: [OpenClawUsageCreatorRow] = []
    var sessions: [OpenClawUsageSessionRow] = []

    // The Sessions list: its filter line, chips, tabs and order.
    var filterText = ""
    var filterChannel: String?
    var filterProvider: String?
    var filterModel: String?
    var filterTool: String?
    var filterDay: String?
    var listMode: ListMode = .recent
    var sortKey: SortKey = .recent
    var ascending = false
    var shownCount = 20
    var chartByType = true
    var pinnedKeys: Set<String> = Set(UserDefaults.standard.stringArray(forKey: OpenClawUsageExtraModel.pinnedDefaultsKey) ?? [])
    var viewedKeys: [String] = UserDefaults.standard.stringArray(forKey: OpenClawUsageExtraModel.viewedDefaultsKey) ?? []

    var inspectingSession: OpenClawUsageSessionRow?
    var loading = false
    var errorMessage: String?

    @ObservationIgnored private var quotaTask: Task<Void, Never>?

    static let pinnedDefaultsKey = "openclaw.usage.pinned-sessions"
    static let viewedDefaultsKey = "openclaw.usage.viewed-sessions"

    /// Pin (usage.html): the range, the switches and the filters are kept for this gateway and come back the next time
    /// the page opens. `pinScope` names the gateway.
    @ObservationIgnored let pinScope: String
    private(set) var viewPinned = false
    private var pinnedViewKey: String { "openclaw.usage.pinned-view.\(pinScope)" }

    init(client: any GatewayClient, pinScope: String = "default") {
        self.client = client
        self.pinScope = pinScope
        restorePinnedView()
    }

    private func restorePinnedView() {
        guard let saved = UserDefaults.standard.dictionary(forKey: pinnedViewKey) else { return }
        viewPinned = true
        // Custom dates are not kept (they would be stale the next day); a pinned custom range opens as 30 days.
        if let range = saved["range"] as? String, ["today", "7d", "30d", "90d", "1y", "all"].contains(range) {
            selectedRange = range
            let days: Int? = switch range {
            case "today": 0
            case "7d": 6
            case "30d": 29
            case "90d": 89
            case "1y": 364
            default: nil
            }
            if let days { customStart = Calendar.current.date(byAdding: .day, value: -days, to: customEnd) ?? customEnd }
        }
        selectedAgent = saved["agent"] as? String ?? "all"
        selectedCreator = saved["creator"] as? String ?? "all"
        utc = saved["utc"] as? Bool ?? false
        historical = saved["historical"] as? Bool ?? false
        showsCost = saved["cost"] as? Bool ?? false
        filterText = saved["text"] as? String ?? ""
        filterChannel = saved["channel"] as? String
        filterProvider = saved["provider"] as? String
        filterModel = saved["model"] as? String
        filterTool = saved["tool"] as? String
    }

    private func savePinnedView() {
        var saved: [String: Any] = [
            "range": selectedRange, "agent": selectedAgent, "creator": selectedCreator, "utc": utc,
            "historical": historical, "cost": showsCost, "text": filterText,
        ]
        saved["channel"] = filterChannel
        saved["provider"] = filterProvider
        saved["model"] = filterModel
        saved["tool"] = filterTool
        UserDefaults.standard.set(saved, forKey: pinnedViewKey)
    }

    /// Pin keeps the view as it stands now; tapping it again forgets it.
    func togglePinnedView() {
        viewPinned.toggle()
        if viewPinned { savePinnedView() } else { UserDefaults.standard.removeObject(forKey: pinnedViewKey) }
        PagesHaptics.selection()
    }

    /// A pinned view follows the choices made after it was pinned.
    func savePinnedViewIfPinned() {
        if viewPinned { savePinnedView() }
    }

    isolated deinit {
        quotaTask?.cancel()
    }

    // MARK: Choices that reload

    func reload() { Task { await loadAll() } }

    func pickRange(_ range: String) {
        guard range != selectedRange else { return }
        selectedRange = range
        let days: Int? = switch range {
        case "today": 0
        case "7d": 6
        case "30d": 29
        case "90d": 89
        case "1y": 364
        default: nil
        }
        if let days {
            customEnd = Date()
            customStart = Calendar.current.date(byAdding: .day, value: -days, to: customEnd) ?? customEnd
        }
        filterDay = nil
        savePinnedViewIfPinned()
        reload()
    }

    func setCustomStart(_ date: Date) {
        customStart = date
        if customEnd < date { customEnd = date }
        selectedRange = "custom"
        filterDay = nil
        reload()
    }

    func setCustomEnd(_ date: Date) {
        customEnd = date
        if customStart > date { customStart = date }
        selectedRange = "custom"
        filterDay = nil
        reload()
    }

    func setUTC(_ on: Bool) { guard on != utc else { return }; utc = on; savePinnedViewIfPinned(); reload() }
    func setHistorical(_ on: Bool) { guard on != historical else { return }; historical = on; savePinnedViewIfPinned(); reload() }
    func setAgent(_ id: String) { guard id != selectedAgent else { return }; selectedAgent = id; savePinnedViewIfPinned(); reload() }
    func setCreator(_ key: String) { guard key != selectedCreator else { return }; selectedCreator = key; savePinnedViewIfPinned(); reload() }

    // MARK: Loading

    func loadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        startQuotaFetch()

        var params: [String: JSONValue] = [
            "limit": .number(1000),
            "includeContextWeight": .bool(true),
        ]
        if selectedRange == "today" {
            let today = isoDay(Date())
            params["startDate"] = .string(today)
            params["endDate"] = .string(today)
        } else if selectedRange == "custom" {
            params["startDate"] = .string(isoDay(customStart))
            params["endDate"] = .string(isoDay(customEnd))
        } else {
            params["range"] = .string(selectedRange)
        }
        // Per OpenClaw 2026.10.2 rule: NEVER combine `agentScope: "all"` with `agentId`!
        if selectedAgent == "all" {
            params["agentScope"] = .string("all")
        } else {
            params["agentId"] = .string(selectedAgent)
        }
        // The plain request is what every gateway takes; these are the web page's newer keys, sent only when chosen.
        var newer: [String: JSONValue] = [:]
        if utc { newer["mode"] = .string("utc") }
        if historical { newer["groupBy"] = .string("family") }
        if selectedCreator != "all" { newer["creatorKey"] = .string(selectedCreator) }

        do {
            let res: JSONValue
            if newer.isEmpty {
                res = try await client.openClawNativeRequest("sessions.usage", params: .object(params), timeout: .seconds(25))
            } else {
                res = try await client.openClawNativeRequest(
                    "sessions.usage", params: .object(params.merging(newer) { _, new in new }), timeout: .seconds(25))
            }
            apply(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func apply(_ res: JSONValue) {
        let totals = res["totals"]
        totalInput = totals?["input"]?.int ?? 0
        totalOutput = totals?["output"]?.int ?? 0
        totalCacheRead = totals?["cacheRead"]?.int ?? 0
        totalCacheWrite = totals?["cacheWrite"]?.int ?? 0
        totalTokens = totals?["totalTokens"]?.int ?? (totalInput + totalOutput + totalCacheRead + totalCacheWrite)
        totalCost = totals?["totalCost"]?.double ?? 0

        let agg = res["aggregates"]
        if let cs = agg?["cacheStatus"] {
            if cs["stale"]?.bool == true || cs["paused"]?.bool == true || cs["warming"]?.bool == true {
                cacheStatusNote = RosterText.trimmed(cs["message"]) ?? "Usage index is still updating in the background."
            } else {
                cacheStatusNote = nil
            }
        } else {
            cacheStatusNote = nil
        }
        avgLatencyMs = agg?["latency"]?["avgMs"]?.int
        p95LatencyMs = agg?["latency"]?["p95Ms"]?.int

        let msgs = agg?["messages"]
        messagesTotal = msgs?["total"]?.int ?? 0
        messagesUser = msgs?["user"]?.int ?? 0
        messagesAssistant = msgs?["assistant"]?.int ?? 0
        messageErrors = msgs?["errors"]?.int ?? 0
        let tools = agg?["tools"]
        toolCallsTotal = tools?["totalCalls"]?.int ?? msgs?["toolCalls"]?.int ?? 0
        uniqueTools = tools?["uniqueTools"]?.int ?? 0
        topTools = (tools?["tools"]?.array ?? []).enumerated().compactMap { idx, row in
            guard let name = RosterText.trimmed(row["name"]) else { return nil }
            return OpenClawUsageBreakdownRow(id: "\(idx)-\(name)", label: name, tokens: row["count"]?.int ?? 0, cost: nil, count: row["count"]?.int)
        }
        .sorted { $0.tokens > $1.tokens }

        byAgent = Self.parseBreakdown(agg?["byAgent"]?.array ?? [], labelKey: "agentId")
        byProvider = Self.parseBreakdown(agg?["byProvider"]?.array ?? [], labelKey: "provider")
        byChannel = Self.parseBreakdown(agg?["byChannel"]?.array ?? [], labelKey: "channel")
        byModel = Self.parseBreakdown(agg?["byModel"]?.array ?? [], labelKey: "model")
        byCreator = (agg?["byCreator"]?.array ?? []).compactMap { row in
            guard let key = RosterText.trimmed(row["key"]) else { return nil }
            let rowTotals = row["totals"]
            let label = RosterText.trimmed(row["actor"]?["name"]) ?? RosterText.trimmed(row["actor"]?["label"]) ?? key
            return OpenClawUsageCreatorRow(
                key: key,
                label: label,
                tokens: rowTotals?["totalTokens"]?.int ?? 0,
                cost: rowTotals?["totalCost"]?.double,
                sessions: row["sessionCount"]?.int ?? 0
            )
        }
        .sorted { $0.tokens > $1.tokens }
        if selectedAgent == "all" {
            let ids = byAgent.map(\.label).filter { !$0.isEmpty }
            if !ids.isEmpty { availableAgents = ids }
        }
        if selectedCreator == "all", !byCreator.isEmpty { availableCreators = byCreator }

        // Days: tokens by type come from `costDaily`; messages, tool calls and errors from `aggregates.daily`.
        var days: [String: OpenClawUsageDayRow] = [:]
        for row in res["costDaily"]?.array ?? [] {
            guard let date = RosterText.trimmed(row["date"]), let day = parseDay(date) else { continue }
            var item = OpenClawUsageDayRow(date: date, day: day)
            item.input = row["input"]?.int ?? 0
            item.output = row["output"]?.int ?? 0
            item.cacheRead = row["cacheRead"]?.int ?? 0
            item.cacheWrite = row["cacheWrite"]?.int ?? 0
            item.totalTokens = row["totalTokens"]?.int ?? (item.input + item.output + item.cacheRead + item.cacheWrite)
            item.cost = row["totalCost"]?.double ?? 0
            days[date] = item
        }
        for row in agg?["daily"]?.array ?? [] {
            guard let date = RosterText.trimmed(row["date"]), let day = parseDay(date) else { continue }
            var item = days[date] ?? OpenClawUsageDayRow(date: date, day: day)
            if item.totalTokens == 0 { item.totalTokens = row["tokens"]?.int ?? 0 }
            if item.cost == 0 { item.cost = row["cost"]?.double ?? 0 }
            item.messages = row["messages"]?.int ?? 0
            item.toolCalls = row["toolCalls"]?.int ?? 0
            item.errors = row["errors"]?.int ?? 0
            days[date] = item
        }
        daily = days.values.sorted { $0.date < $1.date }

        limitReached = res["sessionsLimitReached"]?.bool ?? false
        sessions = (res["sessions"]?.array ?? []).compactMap { row in Self.parseSession(row) }
            .sorted { ($0.cost ?? 0, $0.tokens) > ($1.cost ?? 0, $1.tokens) }
        sessionCount = agg?["sessionCount"]?.int ?? sessions.count
        shownCount = 20
    }

    private static func parseSession(_ row: JSONValue) -> OpenClawUsageSessionRow? {
        guard let key = RosterText.trimmed(row["key"]), !key.isEmpty else { return nil }
        let u = row["usage"]
        func date(_ value: JSONValue?) -> Date? {
            OpenClawTranslation.unixSeconds(value).map { Date(timeIntervalSince1970: $0) }
        }
        var item = OpenClawUsageSessionRow(
            key: key,
            label: RosterText.trimmed(row["label"]) ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: key),
            agentId: RosterText.trimmed(row["agentId"]),
            model: RosterText.trimmed(row["model"]),
            tokens: u?["totalTokens"]?.int ?? ((u?["input"]?.int ?? 0) + (u?["output"]?.int ?? 0)),
            cost: u?["totalCost"]?.double,
            messageCount: u?["messageCounts"]?["total"]?.int ?? 0,
            errorCount: u?["messageCounts"]?["errors"]?.int ?? 0,
            contextWeight: row["contextWeight"]?.double
        )
        item.provider = RosterText.trimmed(row["modelProvider"])
        item.channel = RosterText.trimmed(row["channel"])
        item.updatedAt = date(row["updatedAt"])
        item.firstActivity = date(u?["firstActivity"])
        item.lastActivity = date(u?["lastActivity"])
        item.durationMs = u?["durationMs"]?.double
        item.toolCalls = u?["toolUsage"]?["totalCalls"]?.int ?? 0
        item.tools = (u?["toolUsage"]?["tools"]?.array ?? []).compactMap { RosterText.trimmed($0["name"]) }
        item.days = (u?["dailyBreakdown"]?.array ?? []).compactMap { RosterText.trimmed($0["date"]) }
        return item
    }

    private func startQuotaFetch() {
        quotaTask?.cancel()
        quotaTask = Task { [weak self] in
            let delaysMs = [1_000, 2_000, 4_000, 6_000]
            for attempt in 0...delaysMs.count {
                guard !Task.isCancelled, let self else { return }
                do {
                    let res = try await self.client.openClawNativeRequest("usage.status", params: .object([:]), timeout: .seconds(15))
                    guard !Task.isCancelled else { return }
                    let snap = OpenClawUsageStatusSnapshot.parse(res)
                    self.quotas = snap.providers
                    self.quotasRefreshing = snap.refreshing
                    if !snap.refreshing || attempt == delaysMs.count {
                        self.quotasRefreshing = false
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(delaysMs[attempt]))
                } catch {
                    self.quotasRefreshing = false
                    return
                }
            }
        }
    }

    private static func parseBreakdown(_ rows: [JSONValue], labelKey: String) -> [OpenClawUsageBreakdownRow] {
        rows.enumerated().compactMap { idx, row in
            let label = RosterText.trimmed(row[labelKey] ?? row["name"] ?? row["id"]) ?? ""
            guard !label.isEmpty else { return nil }
            let totals = row["totals"] ?? row
            let tokens = totals["totalTokens"]?.int ?? ((totals["input"]?.int ?? 0) + (totals["output"]?.int ?? 0))
            let cost = totals["totalCost"]?.double ?? row["cost"]?.double
            let count = row["count"]?.int ?? row["sessions"]?.int
            return OpenClawUsageBreakdownRow(id: "\(idx)-\(label)", label: label, tokens: tokens, cost: cost, count: count)
        }
        .sorted { $0.tokens > $1.tokens }
    }

    // MARK: Days

    private func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        if utc, let zone = TimeZone(identifier: "UTC") { f.timeZone = zone }
        return f
    }

    func isoDay(_ date: Date) -> String { dayFormatter().string(from: date) }
    func parseDay(_ text: String) -> Date? { dayFormatter().date(from: text) }

    // MARK: Figures the web page works out

    /// cacheRead / (input + cacheRead + cacheWrite), as the web page counts a cache hit.
    var cacheHitRate: Double? {
        let base = totalInput + totalCacheRead + totalCacheWrite
        return base > 0 ? Double(totalCacheRead) / Double(base) : nil
    }

    var errorRate: Double? { messagesTotal > 0 ? Double(messageErrors) / Double(messagesTotal) : nil }
    var avgTokensPerMessage: Int? { messagesTotal > 0 ? totalTokens / messagesTotal : nil }
    var avgCostPerMessage: Double? { messagesTotal > 0 ? totalCost / Double(messagesTotal) : nil }

    /// Tokens a minute, over the time sessions were active.
    var throughput: Int? {
        let minutes = sessions.reduce(0.0) { $0 + ($1.durationMs ?? 0) } / 60_000
        return minutes > 0 ? Int((Double(totalTokens) / minutes).rounded()) : nil
    }

    var peakErrorDays: [OpenClawUsageBreakdownRow] {
        daily.filter { $0.errors > 0 }.sorted { $0.errors > $1.errors }
            .map { OpenClawUsageBreakdownRow(id: $0.date, label: $0.date, tokens: $0.errors, cost: nil, count: $0.errors) }
    }

    /// Tokens by weekday (Sunday first) and by hour, counted at each session's last activity.
    var activity: (weekdays: [Int], hours: [Int], errorHours: [Int]) {
        var weekdays = Array(repeating: 0, count: 7)
        var hours = Array(repeating: 0, count: 24)
        var errorHours = Array(repeating: 0, count: 24)
        var calendar = Calendar.current
        if utc, let zone = TimeZone(identifier: "UTC") { calendar.timeZone = zone }
        for session in sessions {
            guard let seen = session.lastSeen else { continue }
            let parts = calendar.dateComponents([.weekday, .hour], from: seen)
            if let weekday = parts.weekday, (1...7).contains(weekday) { weekdays[weekday - 1] += session.tokens }
            if let hour = parts.hour, (0..<24).contains(hour) {
                hours[hour] += session.tokens
                errorHours[hour] += session.errorCount
            }
        }
        return (weekdays, hours, errorHours)
    }

    // MARK: Sessions list

    var channelChoices: [String] { Array(Set(sessions.compactMap(\.channel))).sorted() }
    var providerChoices: [String] { Array(Set(sessions.compactMap(\.provider))).sorted() }
    var modelChoices: [String] { Array(Set(sessions.compactMap(\.model))).sorted() }
    var toolChoices: [String] { Array(Set(sessions.flatMap(\.tools))).sorted() }

    var hasFilters: Bool {
        !filterText.trimmingCharacters(in: .whitespaces).isEmpty || filterChannel != nil || filterProvider != nil
            || filterModel != nil || filterTool != nil || filterDay != nil
    }

    func clearFilters() {
        filterText = ""
        filterChannel = nil
        filterProvider = nil
        filterModel = nil
        filterTool = nil
        filterDay = nil
    }

    /// One word of the filter line: `key:agent:main:cron*`, `model:…`, `agent:…`, `channel:…`, `provider:…`, `tool:…`,
    /// `has:errors`, `minTokens:2000`; any other word is looked for in the session's name and key.
    private static func matches(_ session: OpenClawUsageSessionRow, word: String) -> Bool {
        func glob(_ pattern: String, _ text: String?) -> Bool {
            guard let text = text?.lowercased() else { return false }
            let pattern = pattern.lowercased()
            if pattern.hasSuffix("*") { return text.hasPrefix(pattern.dropLast()) }
            if pattern.hasPrefix("*") { return text.hasSuffix(pattern.dropFirst()) }
            return text.contains(pattern)
        }
        guard let colon = word.firstIndex(of: ":") else {
            return glob(word, session.label) || glob(word, session.key)
        }
        let name = word[..<colon].lowercased()
        let value = String(word[word.index(after: colon)...])
        guard !value.isEmpty else { return true }
        switch name {
        case "key": return glob(value, session.key)
        case "model": return glob(value, session.model)
        case "agent": return glob(value, session.agentId)
        case "channel": return glob(value, session.channel)
        case "provider": return glob(value, session.provider)
        case "tool": return session.tools.contains { glob(value, $0) }
        case "has": return value.lowercased() == "errors" ? session.errorCount > 0 : true
        case "mintokens": return session.tokens >= (Int(value) ?? 0)
        default: return glob(word, session.label) || glob(word, session.key)
        }
    }

    var filteredSessions: [OpenClawUsageSessionRow] {
        var rows: [OpenClawUsageSessionRow]
        switch listMode {
        case .recent: rows = sessions
        case .pinned: rows = sessions.filter { pinnedKeys.contains($0.key) }
        case .viewed: rows = viewedKeys.compactMap { key in sessions.first { $0.key == key } }
        }
        if let filterChannel { rows = rows.filter { $0.channel == filterChannel } }
        if let filterProvider { rows = rows.filter { $0.provider == filterProvider } }
        if let filterModel { rows = rows.filter { $0.model == filterModel } }
        if let filterTool { rows = rows.filter { $0.tools.contains(filterTool) } }
        if let filterDay {
            rows = rows.filter { row in
                row.days.isEmpty ? row.lastSeen.map { isoDay($0) } == filterDay : row.days.contains(filterDay)
            }
        }
        let words = filterText.split(whereSeparator: \.isWhitespace).map(String.init)
        if !words.isEmpty {
            rows = rows.filter { row in words.allSatisfy { Self.matches(row, word: $0) } }
        }
        if listMode == .viewed && sortKey == .recent && !ascending { return rows }
        let up = ascending
        func ordered<T: Comparable>(_ a: T, _ b: T) -> Bool { up ? a < b : a > b }
        switch sortKey {
        case .recent: return rows.sorted { ordered($0.lastSeen ?? .distantPast, $1.lastSeen ?? .distantPast) }
        case .tokens: return rows.sorted { ordered($0.tokens, $1.tokens) }
        case .cost: return rows.sorted { ordered($0.cost ?? 0, $1.cost ?? 0) }
        case .messages: return rows.sorted { ordered($0.messageCount, $1.messageCount) }
        case .errors: return rows.sorted { ordered($0.errorCount, $1.errorCount) }
        }
    }

    func togglePin(_ key: String) {
        if pinnedKeys.contains(key) { pinnedKeys.remove(key) } else { pinnedKeys.insert(key) }
        UserDefaults.standard.set(Array(pinnedKeys).sorted(), forKey: Self.pinnedDefaultsKey)
    }

    func inspect(_ session: OpenClawUsageSessionRow) {
        viewedKeys.removeAll { $0 == session.key }
        viewedKeys.insert(session.key, at: 0)
        if viewedKeys.count > 30 { viewedKeys = Array(viewedKeys.prefix(30)) }
        UserDefaults.standard.set(viewedKeys, forKey: Self.viewedDefaultsKey)
        inspectingSession = session
    }

    // MARK: Export

    nonisolated private static func csv(_ fields: [String]) -> String {
        fields.map { field in
            field.contains(",") || field.contains("\"") || field.contains("\n")
                ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                : field
        }
        .joined(separator: ",")
    }

    var dailyCSV: OpenClawUsageExport {
        let days = daily
        return OpenClawUsageExport(name: "openclaw-usage-daily.csv") {
            var lines = ["date,input,output,cacheRead,cacheWrite,totalTokens,totalCost,messages,toolCalls,errors"]
            for d in days {
                lines.append(OpenClawUsageExtraModel.csv([d.date, "\(d.input)", "\(d.output)", "\(d.cacheRead)", "\(d.cacheWrite)", "\(d.totalTokens)",
                                       String(format: "%.4f", d.cost), "\(d.messages)", "\(d.toolCalls)", "\(d.errors)"]))
            }
            return Data(lines.joined(separator: "\n").utf8)
        }
    }

    var sessionsCSV: OpenClawUsageExport {
        let rows = filteredSessions
        return OpenClawUsageExport(name: "openclaw-usage-sessions.csv") {
            var lines = ["key,label,agent,channel,provider,model,totalTokens,totalCost,messages,errors"]
            for s in rows {
                lines.append(OpenClawUsageExtraModel.csv([s.key, s.label, s.agentId ?? "", s.channel ?? "", s.provider ?? "", s.model ?? "", "\(s.tokens)",
                                       s.cost.map { String(format: "%.4f", $0) } ?? "", "\(s.messageCount)", "\(s.errorCount)"]))
            }
            return Data(lines.joined(separator: "\n").utf8)
        }
    }

    var jsonExport: OpenClawUsageExport {
        let days = daily, rows = filteredSessions
        let totals: [String: Double] = [
            "input": Double(totalInput), "output": Double(totalOutput), "cacheRead": Double(totalCacheRead),
            "cacheWrite": Double(totalCacheWrite), "totalTokens": Double(totalTokens), "totalCost": totalCost,
        ]
        return OpenClawUsageExport(name: "openclaw-usage.json") {
            let object: [String: Any] = [
                "totals": totals,
                "daily": days.map { d -> [String: Any] in
                    ["date": d.date, "input": d.input, "output": d.output, "cacheRead": d.cacheRead, "cacheWrite": d.cacheWrite,
                     "totalTokens": d.totalTokens, "totalCost": d.cost, "messages": d.messages, "toolCalls": d.toolCalls, "errors": d.errors]
                },
                "sessions": rows.map { s -> [String: Any] in
                    ["key": s.key, "label": s.label, "agentId": s.agentId ?? "", "channel": s.channel ?? "", "model": s.model ?? "",
                     "totalTokens": s.tokens, "totalCost": s.cost ?? 0, "messages": s.messageCount, "errors": s.errorCount]
                },
            ]
            return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        }
    }
}

// MARK: - Usage page (the OpenClaw side's whole page, drawn with the OpenClaw pages' kit)

/// The OpenClaw side of Usage (usage.html): the head, the Reporting range card, the filter line and chips, the Daily
/// Token Usage card, then Started by, the overview tiles, the Top lists and Sessions. It is the page on an OpenClaw
/// gateway, in place of the Hermes list (Period, three tiles, Daily tokens, By model).
struct OpenClawUsagePage: View {
    @Bindable var model: OpenClawUsageExtraModel
    /// A line over numbers the gateway's plain usage read could not replace (the host page's own note).
    var staleNote: String?
    var retry: () -> Void = {}
    var refresh: () async -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage("Usage", subtitle: "API usage and costs.") {
            if model.loading { ProgressView().controlSize(.small) }
            if wide {
                // The web's Refresh, as the one round button in a wide pane's head (usage.html).
                Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    .ocButton(iconOnly: true)
                    .disabled(model.loading)
                    .accessibilityLabel("Refresh")
                    .accessibilityIdentifier("openclaw.usage.refresh")
            }
        } content: {
            if let staleNote {
                OCNotice(staleNote, tone: .warn) {
                    Button("Try again") { retry() }.ocButton(.ghost)
                }
                .accessibilityIdentifier("more-usage.refresh-failed")
            }
            OpenClawUsageColumn(model: model, wide: wide)
        }
        .refreshable { await refresh() }
        .sheet(item: $model.inspectingSession) { session in
            OpenClawSessionUsageDrilldownSheet(client: model.client, session: session)
        }
        .accessibilityIdentifier("more-usage.list")
    }
}

/// The page's pieces, top to bottom (usage.html, usage-2, usage-3).
private struct OpenClawUsageColumn: View {
    @Bindable var model: OpenClawUsageExtraModel
    var wide: Bool

    var body: some View {
        OpenClawUsageRangeCard(model: model, wide: wide)
        OpenClawUsageFilterBar(model: model)
        if let note = model.cacheStatusNote {
            OCNotice(note, tone: .warn, systemImage: "info.circle")
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        }
        OpenClawUsageDailyCard(model: model)
        people
        OpenClawUsageOverview(model: model, wide: wide)
        OpenClawUsageTopCards(model: model)
        OpenClawUsageActivityCard(model: model)
        OpenClawUsageSessionsList(model: model)
    }

    /// Provider quotas and Started by: quotas first on a phone, side by side in a wide pane.
    @ViewBuilder private var people: some View {
        let showsQuotas = !model.quotas.isEmpty || model.quotasRefreshing
        if wide && showsQuotas && !model.byCreator.isEmpty {
            HStack(alignment: .top, spacing: dp(14)) {
                OpenClawUsageStartedBy(model: model).layoutPriority(1.25)
                OpenClawUsageQuotas(model: model).frame(maxWidth: dp(360))
            }
        } else {
            if showsQuotas { OpenClawUsageQuotas(model: model) }
            if !model.byCreator.isEmpty { OpenClawUsageStartedBy(model: model) }
        }
    }
}

// MARK: Reporting range

private struct OpenClawUsageRangeCard: View {
    @Bindable var model: OpenClawUsageExtraModel
    var wide: Bool

    private var ranges: [(title: String, value: String)] {
        [("Today", "today"), ("7d", "7d"), ("30d", "30d"), ("90d", "90d"), ("1y", "1y"), ("All", "all")]
    }

    /// Pin is an everyday button; once pinned it shows the accent's outline.
    private var pinKind: OCButtonKind { model.viewPinned ? .outline : .secondary }

    var body: some View {
        OCSection("Reporting range") {
            OCCard(spacing: 12) {
                narrowSafe {
                    OCSeg("Range", options: ranges, selection: Binding(get: { model.selectedRange }, set: { model.pickRange($0) }))
                        .accessibilityIdentifier("openclaw.usage.range")
                }
                dates
                OCChipFlow {
                    zoneMenu
                    if !model.availableCreators.isEmpty { creatorMenu }
                    if !model.availableAgents.isEmpty { agentMenu }
                }
                let toggles = wide
                    ? AnyLayout(HStackLayout(spacing: dp(10)))
                    : AnyLayout(VStackLayout(alignment: .leading, spacing: dp(10)))
                toggles {
                    narrowSafe {
                        OCSeg("Scope", options: [(title: "Current instance", value: false), (title: "Historical lineage", value: true)],
                              selection: Binding(get: { model.historical }, set: { model.setHistorical($0) }))
                            .accessibilityIdentifier("openclaw.usage.scope")
                    }
                    OCSeg("Show", options: [(title: "Tokens", value: false), (title: "Cost", value: true)],
                          selection: Binding(get: { model.showsCost }, set: { model.showsCost = $0; model.savePinnedViewIfPinned() }))
                        .accessibilityIdentifier("openclaw.usage.value")
                }
                OCDivider()
                OCGrid(minimum: 96, spacing: 10) {
                    OCStat("Tokens", value: UsageFormat.compact(model.totalTokens))
                    OCStat("Cost", value: UsageFormat.cost(model.totalCost))
                    OCStat("Sessions", value: model.sessionCount.formatted(.number.grouping(.automatic)))
                }
                HStack(spacing: dp(8)) {
                    Text("\(UsageFormat.sessions(model.sessionCount)) in range")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button { model.togglePinnedView() } label: {
                        Label(model.viewPinned ? "Pinned" : "Pin", systemImage: model.viewPinned ? "pin.fill" : "pin")
                    }
                    .ocButton(pinKind)
                    .accessibilityHint("Keeps this range and these filters for the next time you open Usage.")
                    .accessibilityIdentifier("openclaw.usage.pin")
                    exportMenu
                }
            }
        }
    }

    /// A fixed-size pill row that scrolls sideways on a narrow phone instead of running off the card.
    @ViewBuilder private func narrowSafe<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if wide {
            content()
        } else {
            ScrollView(.horizontal, showsIndicators: false) { content() }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
    }

    private var dates: some View {
        HStack(spacing: dp(8)) {
            DatePicker("Start date", selection: Binding(get: { model.customStart }, set: { model.setCustomStart($0) }),
                       in: ...Date(), displayedComponents: .date)
                .labelsHidden()
                .accessibilityIdentifier("openclaw.usage.start")
            Text("to").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            DatePicker("End date", selection: Binding(get: { model.customEnd }, set: { model.setCustomEnd($0) }),
                       in: ...Date(), displayedComponents: .date)
                .labelsHidden()
                .accessibilityIdentifier("openclaw.usage.end")
            Spacer(minLength: 0)
        }
    }

    private var zoneMenu: some View {
        Menu {
            Picker("Time zone", selection: Binding(get: { model.utc }, set: { model.setUTC($0) })) {
                Text("Local").tag(false)
                Text("UTC").tag(true)
            }
        } label: {
            OCMenuLabel(text: model.utc ? "UTC" : "Local", systemImage: "clock")
        }
        .accessibilityLabel("Time zone")
    }

    private var creatorMenu: some View {
        Menu {
            Picker("Identity", selection: Binding(get: { model.selectedCreator }, set: { model.setCreator($0) })) {
                Text("All identities").tag("all")
                ForEach(model.availableCreators) { row in
                    Text(row.label).tag(row.key)
                }
            }
        } label: {
            OCMenuLabel(text: model.availableCreators.first { $0.key == model.selectedCreator }?.label ?? "All identities",
                        systemImage: "person")
        }
        .accessibilityLabel("Identity")
    }

    private var agentMenu: some View {
        Menu {
            Picker("Bot", selection: Binding(get: { model.selectedAgent }, set: { model.setAgent($0) })) {
                Text("All bots").tag("all")
                ForEach(model.availableAgents, id: \.self) { aid in
                    Text(aid).tag(aid)
                }
            }
        } label: {
            OCMenuLabel(text: model.selectedAgent == "all" ? "All bots" : model.selectedAgent, systemImage: "person.2")
        }
        .accessibilityLabel("Bot")
        .accessibilityIdentifier("openclaw.usage.agent")
    }

    private var exportMenu: some View {
        Menu {
            ShareLink(item: model.dailyCSV, preview: SharePreview("openclaw-usage-daily.csv")) { Label("Daily CSV", systemImage: "tablecells") }
            ShareLink(item: model.sessionsCSV, preview: SharePreview("openclaw-usage-sessions.csv")) { Label("Sessions CSV", systemImage: "tablecells") }
            ShareLink(item: model.jsonExport, preview: SharePreview("openclaw-usage.json")) { Label("JSON", systemImage: "curlybraces") }
        } label: {
            OCMenuLabel(text: "Export", systemImage: "square.and.arrow.up")
        }
        .accessibilityIdentifier("openclaw.usage.export")
    }
}

// MARK: Filter line and chips

private struct OpenClawUsageFilterBar: View {
    @Bindable var model: OpenClawUsageExtraModel

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCSearchField(DeviceWord.isMac
                ? "Filter sessions (e.g. key:agent:main:cron* model:example-large has:errors minTokens:2000)"
                : "Filter sessions (e.g. key:agent:main:cron*)", text: $model.filterText)
                .accessibilityIdentifier("openclaw.usage.filter")
            OCChipFlow {
                chip("Channel", model.channelChoices, $model.filterChannel)
                chip("Provider", model.providerChoices, $model.filterProvider)
                chip("Model", model.modelChoices, $model.filterModel)
                chip("Tool", model.toolChoices, $model.filterTool)
                if let day = model.filterDay {
                    Button {
                        model.filterDay = nil
                    } label: {
                        OCChip(day, tone: .accent, systemImage: "xmark", mono: true)
                    }
                    .ocPress()
                    .accessibilityLabel("Clear day \(day)")
                }
                if model.hasFilters {
                    Button("Clear filters") { model.clearFilters() }
                        .ocButton(.ghost)
                }
            }
            OCHint(DeviceWord.isMac ? "Tip: use filters or click bars to refine days." : "Tip: use filters or tap bars to refine days.")
        }
    }

    @ViewBuilder private func chip(_ name: String, _ choices: [String], _ selection: Binding<String?>) -> some View {
        if !choices.isEmpty {
            Menu {
                Picker(name, selection: selection) {
                    Text("All").tag(String?.none)
                    ForEach(choices, id: \.self) { choice in
                        Text(choice).tag(String?.some(choice))
                    }
                }
            } label: {
                // The chip names its kind and its pick ("Channel All"), as the web's chips do.
                OCMenuLabel(text: "\(name): \(selection.wrappedValue ?? "All")")
            }
            .accessibilityLabel(name)
            .accessibilityValue(selection.wrappedValue ?? "All")
        }
    }
}

// MARK: Daily chart and tokens by type

private enum OpenClawUsageTokenType: String, CaseIterable, Identifiable {
    case output = "Output"
    case input = "Input"
    case cacheWrite = "Cache write"
    case cacheRead = "Cache read"
    var id: String { rawValue }

    var color: Color {
        switch self {
        case .output: OCColor.accent
        case .input: Color.hqGreen
        case .cacheWrite: Color.hqOrange
        case .cacheRead: Color.hqLabel3
        }
    }

    func value(_ day: OpenClawUsageDayRow) -> Int {
        switch self {
        case .output: day.output
        case .input: day.input
        case .cacheWrite: day.cacheWrite
        case .cacheRead: day.cacheRead
        }
    }
}

private struct OpenClawUsageDailyCard: View {
    @Bindable var model: OpenClawUsageExtraModel
    @State private var picked: Date?

    private var byType: Bool { model.chartByType && !model.showsCost }

    /// "Nov 9 – Dec 8, 2026": the days the bars cover.
    private var span: String? {
        guard let first = model.daily.first?.day, let last = model.daily.last?.day else { return nil }
        if Calendar.current.isDate(first, inSameDayAs: last) { return first.formatted(.dateTime.month(.abbreviated).day().year()) }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))"
    }

    var body: some View {
        // The card names itself inside (usage.html): the title and its days at the left, Total | By type at the right.
        OCCard(spacing: 12) {
            HStack(alignment: .top, spacing: dp(10)) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(model.showsCost ? "Daily cost" : "Daily token usage")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                    if let span { Text(span).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2) }
                }
                Spacer(minLength: 0)
                if !model.showsCost {
                    OCSeg("Bars", options: [(title: "Total", value: false), (title: "By type", value: true)], selection: $model.chartByType)
                        .accessibilityIdentifier("openclaw.usage.bars")
                }
            }
            if model.daily.isEmpty {
                OCEmpty(model.loading ? "Loading usage…" : "No usage for these dates and filters.", systemImage: "chart.bar")
            } else {
                chart
                if !model.showsCost {
                    OCDivider()
                    typeStrip
                }
            }
        }
    }

    /// One thin capsule a day, stacked by token type; quiet days stay empty. The square-root scale keeps a small day
    /// visible beside a large one (usage.html).
    private var chart: some View {
        Chart {
            ForEach(model.daily) { day in
                let dim = model.filterDay == nil || model.filterDay == day.date ? 1.0 : 0.35
                if byType {
                    ForEach(OpenClawUsageTokenType.allCases) { type in
                        BarMark(x: .value("Day", day.day, unit: .day), y: .value("Tokens", Double(type.value(day))), width: .ratio(0.62))
                            .foregroundStyle(type.color)
                            .opacity(dim)
                    }
                } else {
                    BarMark(x: .value("Day", day.day, unit: .day),
                            y: .value(model.showsCost ? "Cost" : "Tokens", model.showsCost ? day.cost : Double(day.totalTokens)),
                            width: .ratio(0.62))
                        .foregroundStyle(OCColor.accent)
                        .clipShape(Capsule())
                        .opacity(dim)
                }
            }
        }
        .chartLegend(.hidden)
        .chartYScale(type: .squareRoot)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(OCColor.divider)
                AxisValueLabel {
                    if let amount = value.as(Double.self) {
                        Text(model.showsCost ? UsageFormat.cost(amount) : UsageFormat.compact(Int(amount)))
                    }
                }
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel2)
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .chartXSelection(value: $picked)
        .frame(height: dp(180))
        .onChange(of: picked) { _, date in
            guard let date else { return }
            let day = model.isoDay(date)
            guard model.daily.contains(where: { $0.date == day }) else { return }
            model.filterDay = day
        }
        .accessibilityLabel(model.showsCost ? "Daily cost" : "Daily token usage")
    }

    private struct Part: Identifiable {
        var type: OpenClawUsageTokenType
        var value: Int
        var id: String { type.rawValue }
    }

    private var parts: [Part] {
        [Part(type: .output, value: model.totalOutput), Part(type: .input, value: model.totalInput),
         Part(type: .cacheWrite, value: model.totalCacheWrite), Part(type: .cacheRead, value: model.totalCacheRead)]
    }

    private var typeStrip: some View {
        let total = max(1, parts.reduce(0) { $0 + $1.value })
        return VStack(alignment: .leading, spacing: dp(8)) {
            OCLabel("Tokens by type")
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(parts) { part in
                        Rectangle()
                            .fill(part.type.color)
                            .frame(width: geo.size.width * CGFloat(part.value) / CGFloat(total))
                    }
                }
            }
            .frame(height: dp(10))
            .clipShape(Capsule())
            .accessibilityHidden(true)
            OCChipFlow {
                ForEach(parts) { part in
                    HStack(spacing: dp(6)) {
                        Circle().fill(part.type.color).frame(width: dp(8), height: dp(8)).accessibilityHidden(true)
                        Text("\(part.type.rawValue) \(UsageFormat.compact(part.value))")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }
            Text("Total: \(UsageFormat.compact(model.totalTokens))")
                .font(Font.hq(.footnote, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color.hqLabel)
        }
    }
}

// MARK: Provider quotas, Started by

private struct OpenClawUsageQuotas: View {
    var model: OpenClawUsageExtraModel

    var body: some View {
        OCSection("Provider quotas") {
            if model.quotasRefreshing && model.quotas.isEmpty {
                OCCard {
                    HStack(spacing: dp(10)) {
                        ProgressView()
                        Text("Refreshing provider plan quotas…").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    }
                }
            }
            ForEach(model.quotas) { prov in
                OCCard(spacing: 8) {
                    HStack(spacing: dp(8)) {
                        Text(prov.displayName).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                        Spacer(minLength: 0)
                        if let plan = prov.plan { OCChip(plan) }
                    }
                    if let err = prov.error, !err.isEmpty {
                        Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(prov.windows) { w in
                        window(w)
                    }
                }
            }
        }
    }

    private func window(_ w: OpenClawProviderQuotaWindow) -> some View {
        let low = w.leftFraction < 0.15
        let left = "\(Int((w.leftFraction * 100).rounded()))% left"
        let reset = w.resetAt.map { " · Resets \(UsageDates.until($0, now: Date()))" } ?? ""
        return VStack(alignment: .leading, spacing: dp(4)) {
            HStack(spacing: dp(8)) {
                Text(w.label).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
                Text(left + reset)
                    .font(Font.hq(.caption).monospacedDigit())
                    .foregroundStyle(low ? Color.hqRed : Color.hqLabel)
            }
            ProgressView(value: w.leftFraction)
                .tint(low ? Color.hqRed : Color.hqTint)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct OpenClawUsageStartedBy: View {
    var model: OpenClawUsageExtraModel
    @State private var showsAll = false

    var body: some View {
        let rows = showsAll ? model.byCreator : Array(model.byCreator.prefix(5))
        let top = max(1, model.byCreator.map(\.tokens).max() ?? 1)
        OCSection("Started by", count: model.byCreator.count) {
            OCRows {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: dp(6)) {
                        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                            Text(row.label).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel).lineLimit(1)
                            Spacer(minLength: dp(8))
                            Text("\(UsageFormat.compact(row.tokens)) · \(UsageFormat.cost(row.cost)) · \(UsageFormat.sessions(row.sessions))")
                                .font(Font.hq(.caption).monospacedDigit())
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                        OpenClawUsageBar(fraction: Double(row.tokens) / Double(top))
                    }
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(10))
                    .accessibilityElement(children: .combine)
                }
            }
            if model.byCreator.count > 5 {
                Button(showsAll ? "Show less" : "Show more") { showsAll.toggle() }
                    .ocButton(.ghost)
            }
            OCHint("Usage grouped by who started each session. This is session attribution, not per-turn billing.")
        }
    }
}

/// A thin share bar: how much of the largest row this row is.
private struct OpenClawUsageBar: View {
    var fraction: Double
    var color: Color = Color.hqTint

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(OCColor.inset)
                Capsule().fill(color).frame(width: max(dp(2), geo.size.width * CGFloat(min(1, max(0, fraction)))))
            }
        }
        .frame(height: dp(5))
        .accessibilityHidden(true)
    }
}

// MARK: Usage overview tiles

private struct OpenClawUsageOverview: View {
    var model: OpenClawUsageExtraModel
    var wide: Bool

    private func percent(_ value: Double?) -> String {
        value.map { "\(Int(($0 * 100).rounded()))%" } ?? "—"
    }

    private var cacheTone: OCTone {
        guard let rate = model.cacheHitRate else { return .neutral }
        return rate > 0.6 ? .ok : (rate > 0.3 ? .warn : .bad)
    }

    var body: some View {
        OCSection("Usage overview") {
            OCGrid(minimum: wide ? 200 : 140, spacing: 10) {
                OCStat("Messages", value: UsageFormat.compact(model.messagesTotal),
                       note: "\(UsageFormat.compact(model.messagesUser)) user · \(UsageFormat.compact(model.messagesAssistant)) assistant", inCard: true)
                OCStat("Throughput", value: model.throughput.map { "\(UsageFormat.compact($0)) tok/min" } ?? "—", inCard: true)
                OCStat("Tool Calls", value: UsageFormat.compact(model.toolCallsTotal),
                       note: model.uniqueTools > 0 ? "\(model.uniqueTools) tools used" : nil, inCard: true)
                OCStat("Avg Tokens / Msg", value: UsageFormat.compact(model.avgTokensPerMessage), inCard: true)
                OCStat("Cache Hit Rate", value: percent(model.cacheHitRate), tone: cacheTone, inCard: true)
                OCStat("Error Rate", value: percent(model.errorRate), tone: (model.errorRate ?? 0) > 0.05 ? .bad : .neutral, inCard: true)
                OCStat("Avg Cost / Msg", value: UsageFormat.cost(model.avgCostPerMessage), inCard: true)
                OCStat("Sessions", value: model.sessionCount.formatted(.number.grouping(.automatic)), inCard: true)
                OCStat("Errors", value: UsageFormat.compact(model.messageErrors), tone: model.messageErrors > 0 ? .bad : .neutral, inCard: true)
                if let avg = model.avgLatencyMs {
                    OCStat("Latency", value: "\(avg) ms", note: model.p95LatencyMs.map { "p95 \($0) ms" }, inCard: true)
                }
            }
        }
    }
}

// MARK: Top lists

private struct OpenClawUsageTopCard: View {
    var title: String
    var rows: [OpenClawUsageBreakdownRow]
    /// Rows count things (tool calls, errors) instead of tokens.
    var counts = false
    var showsCost = false
    @State private var showsAll = false

    var body: some View {
        let shown = showsAll ? rows : Array(rows.prefix(5))
        let top = max(1, rows.map(\.tokens).max() ?? 1)
        OCCard(spacing: 8) {
            Text(title).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
            ForEach(shown) { row in
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                        Text(row.label).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: dp(8))
                        Text(value(row)).font(Font.hq(.caption).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                    }
                    OpenClawUsageBar(fraction: Double(row.tokens) / Double(top), color: counts && title.contains("Error") ? Color.hqRed : Color.hqTint)
                }
                .accessibilityElement(children: .combine)
            }
            if rows.count > 5 {
                Button(showsAll ? "Show less" : "Show more") { showsAll.toggle() }
                    .ocButton(.ghost)
            }
        }
    }

    private func value(_ row: OpenClawUsageBreakdownRow) -> String {
        if counts { return row.tokens.formatted(.number.grouping(.automatic)) }
        if showsCost, let cost = row.cost { return UsageFormat.cost(cost) }
        return UsageFormat.compact(row.tokens)
    }
}

private struct OpenClawUsageTopCards: View {
    var model: OpenClawUsageExtraModel

    var body: some View {
        let errorDays = model.peakErrorDays
        if !(model.byModel.isEmpty && model.byProvider.isEmpty && model.topTools.isEmpty && model.byAgent.isEmpty
            && model.byChannel.isEmpty && errorDays.isEmpty) {
            OCGrid(minimum: 260, spacing: 10) {
                if !model.byModel.isEmpty { OpenClawUsageTopCard(title: "Top Models", rows: model.byModel, showsCost: model.showsCost) }
                if !model.byProvider.isEmpty { OpenClawUsageTopCard(title: "Top Providers", rows: model.byProvider, showsCost: model.showsCost) }
                if !model.topTools.isEmpty { OpenClawUsageTopCard(title: "Top Tools", rows: model.topTools, counts: true) }
                if !model.byAgent.isEmpty { OpenClawUsageTopCard(title: "Top Agents", rows: model.byAgent, showsCost: model.showsCost) }
                if !model.byChannel.isEmpty { OpenClawUsageTopCard(title: "Top Channels", rows: model.byChannel, showsCost: model.showsCost) }
                if !errorDays.isEmpty { OpenClawUsageTopCard(title: "Peak Error Days", rows: errorDays, counts: true) }
            }
        }
    }
}

// MARK: Activity by time

private struct OpenClawUsageActivityCard: View {
    var model: OpenClawUsageExtraModel

    private let dayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    var body: some View {
        let activity = model.activity
        if activity.hours.contains(where: { $0 > 0 }) {
            if activity.errorHours.contains(where: { $0 > 0 }) {
                OCCard(spacing: 8) {
                    Text("Peak Error Hours").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    hourStrip(activity.errorHours, color: Color.hqRed, unit: "errors")
                }
            }
            OCCard(spacing: 10) {
                Text("Activity by Time").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                weekdays(activity.weekdays)
                hourStrip(activity.hours, color: Color.hqTint, unit: "tokens")
                OCHint("Estimated from session spans (first/last activity). Time zone: \(model.utc ? "UTC" : "Local").")
            }
        }
    }

    private func weekdays(_ values: [Int]) -> some View {
        let top = max(1, values.max() ?? 1)
        return HStack(alignment: .bottom, spacing: dp(8)) {
            ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                VStack(spacing: dp(4)) {
                    RoundedRectangle(cornerRadius: dp(4), style: .continuous)
                        .fill(Color.hqTint.opacity(value > 0 ? 0.9 : 0.15))
                        .frame(height: max(dp(3), dp(56) * CGFloat(value) / CGFloat(top)))
                    Text(dayNames[index]).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                }
                .frame(maxWidth: .infinity, alignment: .bottom)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(dayNames[index]), \(UsageFormat.compact(value)) tokens")
            }
        }
        .frame(height: dp(78), alignment: .bottom)
    }

    private func hourStrip(_ values: [Int], color: Color, unit: String) -> some View {
        let top = max(1, values.max() ?? 1)
        return VStack(alignment: .leading, spacing: dp(4)) {
            HStack(spacing: dp(2)) {
                ForEach(Array(values.enumerated()), id: \.offset) { hour, value in
                    RoundedRectangle(cornerRadius: dp(2), style: .continuous)
                        .fill(color.opacity(value > 0 ? 0.2 + 0.8 * Double(value) / Double(top) : 0.08))
                        .frame(maxWidth: .infinity)
                        .frame(height: dp(18))
                        .accessibilityLabel("\(hour):00, \(UsageFormat.compact(value)) \(unit)")
                }
            }
            HStack {
                Text("0:00")
                Spacer()
                Text("12:00")
                Spacer()
                Text("23:00")
            }
            .font(Font.hq(.caption2))
            .foregroundStyle(Color.hqLabel3)
            .accessibilityHidden(true)
        }
    }
}

// MARK: Sessions

private struct OpenClawUsageSessionsList: View {
    @Bindable var model: OpenClawUsageExtraModel

    var body: some View {
        let rows = model.filteredSessions
        let shown = Array(rows.prefix(model.shownCount))
        OCSection("Sessions", count: rows.count) {
            sortMenu
        } content: {
            OCSeg("List", options: OpenClawUsageExtraModel.ListMode.allCases.map { (title: $0.rawValue, value: $0) }, selection: $model.listMode)
                .accessibilityIdentifier("openclaw.usage.sessions-mode")
            if model.limitReached {
                OCNotice("Showing first 1,000 sessions. Narrow date range for complete results.", tone: .warn)
            }
            if rows.isEmpty {
                OCCard {
                    OCEmpty(model.sessions.isEmpty ? "No sessions in range" : emptyTitle,
                            message: model.sessions.isEmpty ? nil : "No usage for these dates and filters.", systemImage: "bubble.left.and.bubble.right")
                }
            } else {
                OCRows {
                    ForEach(shown) { session in
                        OpenClawUsageSessionRowView(model: model, session: session)
                    }
                }
                if rows.count > shown.count {
                    Button("Show more") { model.shownCount += 20 }
                        .ocButton(fullWidth: true)
                }
                OCHint("Showing \(shown.count) of \(rows.count) · Select a session to see its per-turn chart and usage logs.")
            }
        }
    }

    private var emptyTitle: String {
        switch model.listMode {
        case .recent: "No sessions match"
        case .viewed: "No recently viewed sessions"
        case .pinned: "No pinned sessions"
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: $model.sortKey) {
                ForEach(OpenClawUsageExtraModel.SortKey.allCases) { key in
                    Text(key.rawValue).tag(key)
                }
            }
            Picker("Order", selection: $model.ascending) {
                Text("Descending").tag(false)
                Text("Ascending").tag(true)
            }
        } label: {
            OCMenuLabel(text: model.sortKey.rawValue, systemImage: model.ascending ? "arrow.up" : "arrow.down")
        }
        .accessibilityLabel("Sort sessions")
    }
}

private struct OpenClawUsageSessionRowView: View {
    var model: OpenClawUsageExtraModel
    var session: OpenClawUsageSessionRow

    private var pinned: Bool { model.pinnedKeys.contains(session.key) }

    private var detail: String {
        let age = session.lastSeen.map { $0.formatted(.relative(presentation: .named)) }
        return [session.agentId, session.model, session.channel, age].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: dp(10)) {
            Button { model.inspect(session) } label: { label }
                .ocPress()
            Button {
                Haptics.play(.selection)
                model.togglePin(session.key)
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(pinned ? OCColor.accentText : Color.hqLabel3)
                    .frame(width: dp(32), height: dp(32))
                    .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityLabel(pinned ? "Unpin \(session.label)" : "Pin \(session.label)")
        }
        .padding(.horizontal, dp(14))
        .padding(.vertical, dp(10))
        .contextMenu {
            Button { model.inspect(session) } label: { Label("Show Usage", systemImage: "chart.bar") }
            Button { model.togglePin(session.key) } label: {
                Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
            }
            Button {
                UIPasteboard.general.string = session.key
            } label: { Label("Copy Session Key", systemImage: "doc.on.doc") }
        }
    }

    private var label: some View {
        HStack(spacing: dp(10)) {
            Text(String((session.agentId ?? session.label).prefix(1)).uppercased())
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(OCColor.accentText)
                .frame(width: dp(28), height: dp(28))
                .background(OCColor.accent.opacity(0.18), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(session.label).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel).lineLimit(1)
                Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if session.errorCount > 0 {
                OCChip(session.errorCount == 1 ? "1 error" : "\(session.errorCount) errors", tone: .bad)
            }
            VStack(alignment: .trailing, spacing: dp(2)) {
                Text(UsageFormat.compact(session.tokens)).font(Font.hq(.footnote).monospacedDigit()).foregroundStyle(Color.hqLabel)
                if let cost = session.cost {
                    Text(UsageFormat.cost(cost)).font(Font.hq(.caption2).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Session Usage Drilldown (`sessions.usage.timeseries` + `sessions.usage.logs`)

private struct OpenClawSessionUsageDrilldownSheet: View {
    let client: any GatewayClient
    let session: OpenClawUsageSessionRow
    @Environment(\.dismiss) private var dismiss

    struct Point: Identifiable {
        var id: Int
        var index: Int
        var tokens: Int
        var cumulativeTokens: Int
        var cost: Double
    }
    struct LogEntry: Identifiable {
        var id: Int
        var role: String
        var content: String
        var tokens: Int?
        var cost: Double?
    }

    @State private var points: [Point] = []
    @State private var logs: [LogEntry] = []
    @State private var loading = true
    @State private var errorMessage: String?

    private var subtitle: String {
        [session.agentId, session.model, session.channel].compactMap { $0 }.joined(separator: " · ")
    }

    private var export: OpenClawUsageExport {
        let key = session.key, label = session.label, tokens = session.tokens, cost = session.cost ?? 0
        let turns = points.map { ["turn": $0.index, "tokens": $0.tokens, "cumulativeTokens": $0.cumulativeTokens] }
        let entries = logs.map { ["role": $0.role, "content": $0.content] }
        return OpenClawUsageExport(name: "openclaw-session-usage.json") {
            let object: [String: Any] = ["key": key, "label": label, "totalTokens": tokens, "totalCost": cost, "turns": turns, "logs": entries]
            return (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        }
    }

    var body: some View {
        NavigationStack {
            OCPage(session.label, subtitle: subtitle.isEmpty ? nil : subtitle) {
                OCGrid(minimum: 110, spacing: 10) {
                    OCStat("Total tokens", value: UsageFormat.compact(session.tokens), inCard: true)
                    OCStat("Est. cost", value: UsageFormat.cost(session.cost), inCard: true)
                    OCStat("Context", value: session.contextWeight.map { String(format: "%.1f%%", $0 * 100) } ?? "—", inCard: true)
                }
                if let err = errorMessage {
                    OCNotice(err, tone: .bad)
                }
                if !points.isEmpty {
                    OCSection("Per-turn token timeseries") {
                        OCCard {
                            Chart(points) { pt in
                                BarMark(x: .value("Turn", pt.index), y: .value("Tokens", pt.tokens))
                                    .foregroundStyle(Color.hqTint)
                            }
                            .frame(height: dp(170))
                            .accessibilityLabel("Tokens per turn")
                        }
                    }
                }
                OCSection("Usage logs", count: logs.isEmpty ? nil : logs.count) {
                    if loading && logs.isEmpty {
                        OCCard { ProgressView() }
                    } else if logs.isEmpty {
                        OCCard { OCEmpty("No usage log entries returned for this session.", systemImage: "list.bullet.rectangle") }
                    } else {
                        OCRows {
                            ForEach(logs) { log in
                                logRow(log)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Session Usage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    ShareLink(item: export, preview: SharePreview("openclaw-session-usage.json")) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("Share usage")
                    .disabled(loading)
                }
            }
            .task { await load() }
        }
    }

    private func logRow(_ log: LogEntry) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(spacing: dp(8)) {
                Text(log.role.capitalized).font(Font.hq(.caption, weight: .semibold)).foregroundStyle(OCColor.accentText)
                Spacer(minLength: 0)
                if let t = log.tokens {
                    Text("\(UsageFormat.compact(t)) tok").font(Font.hq(.caption2).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                }
                if let c = log.cost {
                    Text(UsageFormat.cost(c)).font(Font.hq(.caption2).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                }
            }
            Text(log.content).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel).lineLimit(4)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        var base: [String: JSONValue] = ["key": .string(session.key)]
        if let aid = session.agentId, !aid.isEmpty { base["agentId"] = .string(aid) }
        var logParams = base
        logParams["limit"] = .number(50)

        do {
            async let tsTask = client.openClawNativeRequest("sessions.usage.timeseries", params: .object(base), timeout: .seconds(20))
            async let logTask = client.openClawNativeRequest("sessions.usage.logs", params: .object(logParams), timeout: .seconds(20))
            let (tsRes, logRes) = try await (tsTask, logTask)
            points = (tsRes["points"]?.array ?? []).enumerated().map { idx, p in
                Point(
                    id: idx,
                    index: idx + 1,
                    tokens: p["totalTokens"]?.int ?? ((p["input"]?.int ?? 0) + (p["output"]?.int ?? 0)),
                    cumulativeTokens: p["cumulativeTokens"]?.int ?? 0,
                    cost: p["cost"]?.double ?? 0
                )
            }
            logs = (logRes["logs"]?.array ?? []).enumerated().map { idx, l in
                LogEntry(
                    id: idx,
                    role: l["role"]?.string ?? "assistant",
                    content: l["content"]?.string ?? "",
                    tokens: l["tokens"]?.int,
                    cost: l["cost"]?.double
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}
