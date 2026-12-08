// OpenClaw 2026.10.2 Usage enhancements & Mac Sidebar Plan Usage source:
// - `usage.status` provider quota windows with backoff polling while `refreshing == true`
// - Extended ranges (`Today`/`7d`/`30d`/`90d`/`1y`/`All`), per-agent filter (`agentScope: "all"` ONLY when no `agentId`!),
//   cache token breakdown (`cacheRead`/`cacheWrite`), `cacheStatus` banner, multi-dimensional breakdowns
//   (`byAgent`/`byProvider`/`byChannel`/`byCreator`/latency/tools), and session drilldown (`sessions.usage.timeseries` & `logs`).
// - `OpenClawPlanUsageSource` for Mac Sidebar Plan Usage (`SidebarUsageStore`) with zero edits to Hermes `SidebarUsageEngine`.

import Charts
import SwiftUI
import UIKit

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
}

@MainActor @Observable
final class OpenClawUsageExtraModel {
    @ObservationIgnored let client: any GatewayClient

    var quotas: [OpenClawProviderQuota] = []
    var quotasRefreshing = false
    var cacheStatusNote: String?

    var selectedRange: String = "30d" // today | 7d | 30d | 90d | 1y | all
    var selectedAgent: String = "all"
    var availableAgents: [String] = []

    var totalInput = 0
    var totalOutput = 0
    var totalCacheRead = 0
    var totalCacheWrite = 0
    var totalTokens = 0
    var totalCost: Double = 0
    var avgLatencyMs: Int?
    var p95LatencyMs: Int?

    var byAgent: [OpenClawUsageBreakdownRow] = []
    var byProvider: [OpenClawUsageBreakdownRow] = []
    var byChannel: [OpenClawUsageBreakdownRow] = []
    var sessions: [OpenClawUsageSessionRow] = []

    var inspectingSession: OpenClawUsageSessionRow?
    var loading = false
    var errorMessage: String?

    @ObservationIgnored private var quotaTask: Task<Void, Never>?

    init(client: any GatewayClient) {
        self.client = client
    }

    isolated deinit {
        quotaTask?.cancel()
    }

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
            let today = Self.isoDay(Date())
            params["startDate"] = .string(today)
            params["endDate"] = .string(today)
        } else {
            params["range"] = .string(selectedRange)
        }
        // Per OpenClaw 2026.10.2 rule: NEVER combine `agentScope: "all"` with `agentId`!
        if selectedAgent == "all" {
            params["agentScope"] = .string("all")
        } else {
            params["agentId"] = .string(selectedAgent)
        }

        do {
            let res = try await client.openClawNativeRequest("sessions.usage", params: .object(params), timeout: .seconds(25))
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

            byAgent = Self.parseBreakdown(agg?["byAgent"]?.array ?? [], labelKey: "agentId")
            byProvider = Self.parseBreakdown(agg?["byProvider"]?.array ?? [], labelKey: "provider")
            byChannel = Self.parseBreakdown(agg?["byChannel"]?.array ?? [], labelKey: "channel")
            if selectedAgent == "all" {
                let ids = byAgent.map(\.label).filter { !$0.isEmpty }
                if !ids.isEmpty { availableAgents = ids }
            }

            sessions = (res["sessions"]?.array ?? []).prefix(50).compactMap { row in
                guard let key = RosterText.trimmed(row["key"]), !key.isEmpty else { return nil }
                let u = row["usage"]
                let tok = u?["totalTokens"]?.int ?? ((u?["input"]?.int ?? 0) + (u?["output"]?.int ?? 0))
                let cost = u?["totalCost"]?.double
                let msgs = u?["messageCounts"]?["total"]?.int ?? 0
                let errs = u?["messageCounts"]?["errors"]?.int ?? 0
                return OpenClawUsageSessionRow(
                    key: key,
                    label: RosterText.trimmed(row["label"]) ?? OpenClawWorkspaceParser.fallbackDisplayName(forKey: key),
                    agentId: RosterText.trimmed(row["agentId"]),
                    model: RosterText.trimmed(row["model"]),
                    tokens: tok,
                    cost: cost,
                    messageCount: msgs,
                    errorCount: errs,
                    contextWeight: row["contextWeight"]?.double
                )
            }
            .sorted { ($0.cost ?? 0, $0.tokens) > ($1.cost ?? 0, $1.tokens) }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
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

    private static func isoDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }
}

struct OpenClawUsageExtraSections: View {
    @Bindable var model: OpenClawUsageExtraModel

    var body: some View {
        // Provider Plan Quotas (`usage.status`)
        if !model.quotas.isEmpty || model.quotasRefreshing {
            Section {
                if model.quotasRefreshing && model.quotas.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Refreshing provider plan quotas…").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    }
                }
                ForEach(model.quotas) { prov in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(prov.displayName).font(Font.hq(.body).weight(.semibold)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            if let plan = prov.plan {
                                Text(plan).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                        if let err = prov.error, !err.isEmpty {
                            Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                        }
                        ForEach(prov.windows) { w in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(w.label).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    Spacer()
                                    Text("\(Int((w.leftFraction * 100).rounded()))% left")
                                        .font(Font.hq(.caption).monospacedDigit())
                                        .foregroundStyle(w.leftFraction < 0.15 ? Color.hqRed : Color.hqLabel)
                                }
                                ProgressView(value: w.leftFraction)
                                    .tint(w.leftFraction < 0.15 ? Color.hqRed : Color.hqTint)
                                if let reset = w.resetAt {
                                    Text("Resets \(UsageDates.until(reset, now: Date()))")
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                HQSectionLabel { Text("Provider Quotas") }
            }
        }

        // OpenClaw Filters, Cache Breakdown & Latency
        Section {
            Picker("Range", selection: $model.selectedRange) {
                Text("Today").tag("today")
                Text("7 Days").tag("7d")
                Text("30 Days").tag("30d")
                Text("90 Days").tag("90d")
                Text("1 Year").tag("1y")
                Text("All Time").tag("all")
            }
            .onChange(of: model.selectedRange) { _, _ in Task { await model.loadAll() } }

            if !model.availableAgents.isEmpty {
                Picker("Bot Filter", selection: $model.selectedAgent) {
                    Text("All Bots").tag("all")
                    ForEach(model.availableAgents, id: \.self) { aid in
                        Text(aid).tag(aid)
                    }
                }
                .onChange(of: model.selectedAgent) { _, _ in Task { await model.loadAll() } }
            }

            if let note = model.cacheStatusNote {
                Label(note, systemImage: "info.circle")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqOrange)
            }
            if let err = model.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqRed)
            }

            LabeledContent("Total (incl. Cache)", value: UsageFormat.compact(model.totalTokens))
            LabeledContent("Input / Output", value: "\(UsageFormat.compact(model.totalInput)) / \(UsageFormat.compact(model.totalOutput))")
            LabeledContent("Cache Read / Write", value: "\(UsageFormat.compact(model.totalCacheRead)) / \(UsageFormat.compact(model.totalCacheWrite))")
            if let avg = model.avgLatencyMs {
                let p95 = model.p95LatencyMs.map { " · p95 \($0)ms" } ?? ""
                LabeledContent("Latency", value: "avg \(avg)ms\(p95)")
            }
        } header: {
            HQSectionLabel { Text("OpenClaw Token & Cache Breakdown") }
        }

        if !model.byAgent.isEmpty {
            Section {
                ForEach(model.byAgent.prefix(8)) { row in
                    LabeledContent(row.label, value: "\(UsageFormat.compact(row.tokens))\(row.cost.map { " · \(UsageFormat.cost($0))" } ?? "")")
                }
            } header: { HQSectionLabel { Text("By Agent") } }
        }

        if !model.byProvider.isEmpty {
            Section {
                ForEach(model.byProvider.prefix(8)) { row in
                    LabeledContent(row.label, value: "\(UsageFormat.compact(row.tokens))\(row.cost.map { " · \(UsageFormat.cost($0))" } ?? "")")
                }
            } header: { HQSectionLabel { Text("By Provider") } }
        }

        if !model.byChannel.isEmpty {
            Section {
                ForEach(model.byChannel.prefix(8)) { row in
                    LabeledContent(row.label, value: "\(UsageFormat.compact(row.tokens))\(row.count.map { " · \($0)" } ?? "")")
                }
            } header: { HQSectionLabel { Text("By Channel") } }
        }

        if !model.sessions.isEmpty {
            Section {
                ForEach(model.sessions.prefix(20)) { s in
                    Button {
                        model.inspectingSession = s
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel).lineLimit(1)
                                Text([s.agentId, s.model, "\(s.messageCount) msgs", s.errorCount > 0 ? "\(s.errorCount) err" : nil].compactMap { $0 }.joined(separator: " · "))
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(UsageFormat.compact(s.tokens)).font(Font.hq(.footnote).monospacedDigit()).foregroundStyle(Color.hqLabel)
                                if let cost = s.cost {
                                    Text(UsageFormat.cost(cost)).font(Font.hq(.caption2).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HQSectionLabel { Text("Top Sessions (Tap for Timeseries & Logs)") }
            }
            .sheet(item: $model.inspectingSession) { session in
                OpenClawSessionUsageDrilldownSheet(client: model.client, session: session)
            }
        }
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

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Total Tokens", value: UsageFormat.compact(session.tokens))
                    if let cost = session.cost { LabeledContent("Estimated Cost", value: UsageFormat.cost(cost)) }
                    if let cw = session.contextWeight { LabeledContent("Context Weight", value: String(format: "%.1f%%", cw * 100)) }
                } header: { HQSectionLabel { Text("Session Summary") } }

                if let err = errorMessage {
                    Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
                }

                if !points.isEmpty {
                    Section {
                        Chart(points) { pt in
                            BarMark(x: .value("Turn", pt.index), y: .value("Tokens", pt.tokens))
                                .foregroundStyle(Color.hqTint)
                        }
                        .frame(height: 170)
                    } header: { HQSectionLabel { Text("Per-Turn Token Timeseries") } }
                }

                Section {
                    if loading && logs.isEmpty {
                        ProgressView()
                    } else if logs.isEmpty {
                        Text("No usage log entries returned for this session.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(logs) { log in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(log.role.capitalized).font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqTint)
                                    Spacer()
                                    if let t = log.tokens {
                                        Text("\(UsageFormat.compact(t)) tok").font(Font.hq(.caption2).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                                    }
                                    if let c = log.cost {
                                        Text(UsageFormat.cost(c)).font(Font.hq(.caption2).monospacedDigit()).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                Text(log.content).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel).lineLimit(4)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: { HQSectionLabel { Text("Usage Logs") } }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle(session.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .task { await load() }
        }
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
