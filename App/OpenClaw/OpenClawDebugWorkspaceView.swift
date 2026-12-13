// OpenClaw-native Debug & Diagnostics Console (raw RPC caller bypassing Hermes wrappers & enforcing A7 denylist,
// advertisedMethods autocomplete, live redacted event stream, 3s live command lanes & raw JSON snapshots,
// diagnostics.stability / cpuProfile / heapProfile / guarded heapSnapshot, set-heartbeats, system-event, wake,
// commands.list with includeArgs) + Interactive Live Workspace (SwiftTerm Terminal with explicit takeover confirm,
// live BrowserStageView Screencast, and Desktop Viewer with closed-object credentials & auto-release).

// [openclaw-look] Both pages are laid out once from the look kit (`OpenClawLookKit.swift`), which draws them for the
// Native look and for the OpenClaw Look. Debug & Logs is the web's one scrolling Debug page (Snapshots, Lanes, Manual
// RPC, Models, Event Log, then HQ's Diagnostics, Stability and Commands) with the gateway log as its second tab. Live
// Workspace has the terminal, the browser and the desktop on the page itself, under three tabs.

import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Debug & Diagnostics Console

@MainActor
enum OpenClawDebugScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawDebugModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.debug, identifier: "openclaw.debug.page", OpenClawDebugView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.refresh() } }
        // The round refresh button and the "sections" jump menu sit in the bar on iPhone and iPad; the Mac has the
        // refresh button in the page's head and both columns on screen at once.
        if !DeviceWord.isMac {
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.refresh() }
            })
            refresh.accessibilityLabel = "Refresh"
            refresh.accessibilityIdentifier = "openclaw.debug.refresh"
            let jumps = OpenClawDebugModel.Part.allCases.map { part in
                UIAction(title: part.rawValue) { [weak model] _ in model?.jump(to: part) }
            }
            let parts = UIBarButtonItem(image: UIImage(systemName: "list.bullet"), menu: UIMenu(title: "Jump to", children: jumps))
            parts.accessibilityLabel = "Sections"
            parts.accessibilityIdentifier = "openclaw.debug.sections"
            page.navigationItem.rightBarButtonItems = [parts, refresh]
        }
        page.onAppear = { [weak model] in model?.start() }
        page.onDisappear = { [weak model] in model?.stop() }
        return page
    }
}

@MainActor @Observable
final class OpenClawDebugModel {
    enum Tab: String, CaseIterable, Identifiable {
        case debug = "Debug"
        case logs = "Logs"
        var id: String { rawValue }
    }

    /// The Debug tab's sections, in the page's order (the bar's "sections" menu jumps to one).
    enum Part: String, CaseIterable, Identifiable {
        case snapshots = "Snapshots"
        case lanes = "Lanes"
        case rpc = "Manual RPC"
        case models = "Models"
        case events = "Event Log"
        case diagnostics = "Diagnostics"
        case commands = "Commands"
        var id: String { rawValue }
    }

    struct EventRow: Identifiable, Hashable {
        var id: String
        var name: String
        var summary: String
        var fullJSON: String
        var time: Date?
    }

    struct LaneRow: Identifiable, Hashable {
        var id: String
        var active: Int
        var queued: Int
        var maxConcurrent: Int
        /// The limit counts per session (the web writes "4 · 8/session").
        var perSession = false
        var group: String?
        var blockedBy: String?
    }

    struct StabilityRow: Identifiable, Hashable {
        var id: String
        var type: String
        var severity: String
        var summary: String
    }

    struct CommandRow: Identifiable, Hashable {
        var id: String
        var name: String
        var description: String
        var source: String
        var aliases: [String]
        var argsSummary: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    /// The gateway log (the Logs tab): the same model Devices & Status › Logs tails with.
    @ObservationIgnored let logs: OpenClawGatewayControlModel
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    var tab: Tab = .debug
    var jumpTarget: Part?
    var jumpTick = 0
    var handshake: OpenClawHandshakeInfo?
    var rpcMethod = "health"
    var rpcMethodFilter = ""
    var rpcParamsText = "{}"
    var rpcOutput = ""
    var running = false
    var errorMessage: String?
    var noticeMessage: String?

    var events: [EventRow] = []
    var eventNameFilter = ""
    var eventsPaused = false
    var expandedEventId: String?

    var lanes: [LaneRow] = []
    var totalQueued = 0
    var activeTasks = 0
    var saturatedLaneCount = 0
    var dynamicLaneSummary: String?
    var dynamicLaneCount: Int?
    var dynamicActive = 0
    var dynamicQueued = 0
    var heartbeatSummary = ""
    var heartbeatAt: Date?
    var presenceCount = 0

    // Snapshots (read together on load and on Refresh; the heartbeat also with the 3 s vitals). Secrets hidden.
    var statusJSON = ""
    var healthJSON = ""
    var heartbeatJSON = ""
    var modelsJSON = ""
    var loadingSnapshots = false

    // Diagnostics Tools (admin-gated)
    var stabilityEvents: [StabilityRow] = []
    var cpuProfileJSON: String?
    var heapProfileSummary: String?
    var heapProfileJSON: String?
    var heapSnapshotResult: String?
    var confirmHeapSnapshot = false
    var heartbeatsEnabled = true
    var systemEventText = ""
    var wakeText = ""
    var wakeMode = "now"

    var commands: [CommandRow] = []
    var commandSearch = ""
    var commandError: String?
    var readingCommands = false

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
        self.logs = OpenClawGatewayControlModel(client: client, account: account, initialTab: .logs)
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }

    /// "12s ago" for the last heartbeat's tile.
    var heartbeatAgo: String? {
        guard let heartbeatAt else { return nil }
        let seconds = max(0, Int(Date().timeIntervalSince(heartbeatAt)))
        if seconds < 60 { return "\(seconds)s ago" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        return "\(seconds / 3600)h ago"
    }

    func jump(to part: Part) {
        tab = .debug
        jumpTarget = part
        jumpTick += 1
    }

    /// The round refresh button, pull to refresh and ⌘R: the tab in front reads again.
    func refresh() async {
        if tab == .logs {
            await logs.pollLogsTail(reset: true)
        } else {
            await loadDiagnostics()
        }
    }

    var advertisedMethodSuggestions: [String] {
        let all = (handshake?.advertisedMethods ?? []).sorted()
        let q = rpcMethod.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return Array(all.prefix(20)) }
        return all.filter { $0.lowercased().contains(q) }.prefix(12).map { $0 }
    }

    var filteredEvents: [EventRow] {
        let q = eventNameFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return events }
        return events.filter { $0.name.lowercased().contains(q) || $0.summary.lowercased().contains(q) }
    }

    var filteredCommands: [CommandRow] {
        let q = commandSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return commands }
        return commands.filter { $0.name.lowercased().contains(q) || $0.description.lowercased().contains(q) }
    }

    func start() {
        handshake = client.openClawHandshakeInfo
        Task { await loadDiagnostics() }
        streamTask?.cancel()
        streamTask = Task { [weak self, client] in
            for await ev in client.events(matching: ["openclaw.raw_event"]) {
                guard let self, !Task.isCancelled else { return }
                guard !self.eventsPaused else { continue }
                let name = ev.payload["event"]?.string ?? "event"
                let payload = ev.payload["payload"]
                let row = EventRow(
                    id: UUID().uuidString,
                    name: name,
                    summary: Self.compactJSON(payload),
                    fullJSON: Self.prettyJSON(payload ?? .null),
                    time: Date()
                )
                self.events.insert(row, at: 0)
                if self.events.count > 150 { self.events.removeLast(self.events.count - 150) }
            }
        }
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
    }

    func loadDiagnostics() async {
        handshake = client.openClawHandshakeInfo
        if let native = client as? any OpenClawNativeRPC {
            events = native.openClawRecentEvents().reversed().enumerated().map { idx, item in
                EventRow(
                    id: "\(idx)-\(item["ts"]?.double ?? 0)",
                    name: item["event"]?.string ?? "event",
                    summary: Self.compactJSON(item["payload"]),
                    fullJSON: Self.prettyJSON(item["payload"] ?? .null),
                    time: Self.date(fromStamp: item["ts"]?.double)
                )
            }
        }
        await loadSnapshots()
        await refreshLanesAndVitals()
        await loadCommands()
    }

    /// Status, health and the model catalog, read together.
    func loadSnapshots() async {
        loadingSnapshots = true
        defer { loadingSnapshots = false }
        async let status = snapshot("status")
        async let health = snapshot("health")
        async let models = snapshot("models.list")
        // One await per value (no tuple of awaits: see scripts/check-tuple-try-await.py for the Release miscompile).
        let statusText = await status
        let healthText = await health
        let modelsText = await models
        if let statusText { statusJSON = statusText }
        if let healthText { healthJSON = healthText }
        if let modelsText { modelsJSON = modelsText }
    }

    private func snapshot(_ method: String) async -> String? {
        do {
            let res = try await client.openClawNativeRequest(method, params: .object([:]), timeout: .seconds(15))
            return Self.prettyJSON(OpenClawSafetyPolicy.redact(res))
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            return nil
        }
    }

    /// A gateway time stamp (milliseconds, or seconds from an older gateway) as a date.
    private static func date(fromStamp stamp: Double?) -> Date? {
        guard let stamp, stamp > 0 else { return nil }
        return Date(timeIntervalSince1970: stamp > 100_000_000_000 ? stamp / 1000 : stamp)
    }

    func refreshLanesAndVitals() async {
        if let ln = try? await client.openClawNativeRequest("diagnostics.lanes", params: .object([:]), timeout: .seconds(15)) {
            totalQueued = ln["totalQueued"]?.int ?? 0
            activeTasks = ln["activeTasks"]?.int ?? 0
            saturatedLaneCount = ln["saturatedLaneCount"]?.int ?? 0
            if let dyn = ln["dynamic"]?.object {
                let c = dyn["laneCount"]?.int ?? 0
                let a = dyn["active"]?.int ?? dyn["activeCount"]?.int ?? 0
                let q = dyn["queued"]?.int ?? dyn["queuedCount"]?.int ?? 0
                dynamicLaneSummary = "\(c) dynamic lanes (\(a) active · \(q) queued)"
                dynamicLaneCount = c
                dynamicActive = a
                dynamicQueued = q
            } else {
                dynamicLaneSummary = nil
                dynamicLaneCount = nil
            }
            lanes = (ln["lanes"]?.array ?? []).compactMap { l in
                guard let name = l["lane"]?.string else { return nil }
                return LaneRow(
                    id: name,
                    active: l["active"]?.int ?? l["activeCount"]?.int ?? 0,
                    queued: l["queued"]?.int ?? l["queuedCount"]?.int ?? 0,
                    maxConcurrent: l["maxConcurrent"]?.int ?? 1,
                    perSession: l["concurrencyScope"]?.string == "session",
                    group: RosterText.trimmed(l["group"]).map { name in
                        guard let budget = l["groupBudget"]?.int else { return name }
                        return "\(name) · \(l["groupActive"]?.int ?? 0)/\(budget)"
                    },
                    blockedBy: RosterText.trimmed(l["blockedBy"])
                )
            }
        }
        if let hb = try? await client.openClawNativeRequest("last-heartbeat", params: .object([:]), timeout: .seconds(10)) {
            let st = hb["status"]?.string ?? "ok"
            let ms = hb["durationMs"]?.int.map { " (\($0) ms)" } ?? ""
            heartbeatSummary = "\(st)\(ms)"
            heartbeatAt = Self.date(fromStamp: hb["ts"]?.double)
            heartbeatJSON = Self.prettyJSON(OpenClawSafetyPolicy.redact(hb))
        }
        if let pres = try? await client.openClawNativeRequest("system-presence", params: .object([:]), timeout: .seconds(10)) {
            presenceCount = pres.array?.count ?? 0
        }
    }

    func loadCommands() async {
        guard !readingCommands else { return }
        readingCommands = true
        defer { readingCommands = false }
        do {
            let cmds = try await client.openClawNativeRequest("commands.list", params: .object(["includeArgs": .bool(true)]), timeout: .seconds(15))
            commandError = nil
            commands = (cmds["commands"]?.array ?? []).compactMap { c in
                guard let name = c["name"]?.string else { return nil }
                let aliases = c["aliases"]?.array?.compactMap(\.string) ?? []
                let args = (c["args"]?.array ?? []).compactMap { RosterText.trimmed($0["name"]) }.joined(separator: ", ")
                return CommandRow(
                    id: name,
                    name: "/\(name)",
                    description: c["description"]?.string ?? "",
                    source: RosterText.trimmed(c["category"]) ?? c["source"]?.string ?? "native",
                    aliases: aliases,
                    argsSummary: args.isEmpty ? nil : args
                )
            }
        } catch {
            if !Task.isCancelled { commandError = OpenClawErrors.message(for: error) }
        }
    }

    /// Raw Manual RPC Caller bypassing Hermes translation adapters & enforcing A7 safety denylist!
    func invokeRPC() async {
        let method = rpcMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !method.isEmpty else { return }
        running = true; errorMessage = nil; noticeMessage = nil; defer { running = false }
        let params: JSONValue
        if let data = rpcParamsText.data(using: .utf8), let parsed = try? JSONValue.parse(data) {
            params = parsed
        } else {
            errorMessage = "Invalid JSON in params."
            return
        }
        do {
            let res = try await client.openClawNativeRequest(method, params: params, timeout: .seconds(30))
            rpcOutput = Self.prettyJSON(OpenClawSafetyPolicy.redact(res))
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Diagnostics Actions

    func loadStabilityEvents() async {
        running = true; errorMessage = nil; defer { running = false }
        do {
            let res = try await client.openClawNativeRequest("diagnostics.stability", params: .object(["limit": .number(40)]), timeout: .seconds(15))
            stabilityEvents = (res["events"]?.array ?? []).enumerated().map { idx, e in
                StabilityRow(
                    id: "\(e["seq"]?.int ?? idx)",
                    type: e["type"]?.string ?? "event",
                    severity: e["severity"]?.string ?? "info",
                    summary: e["summary"]?.string ?? ""
                )
            }
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func captureCPUProfile() async {
        guard isAdmin else { return }
        running = true; errorMessage = nil; noticeMessage = nil; defer { running = false }
        do {
            let res = try await client.openClawNativeRequest("diagnostics.cpuProfile", params: .object([:]), timeout: .seconds(25))
            cpuProfileJSON = Self.prettyJSON(res)
            let ms = res["actualDurationMs"]?.int ?? 5000
            noticeMessage = "Captured \(ms) ms CPU profile."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func captureHeapProfile() async {
        guard isAdmin else { return }
        running = true; errorMessage = nil; noticeMessage = nil; defer { running = false }
        do {
            let res = try await client.openClawNativeRequest("diagnostics.heapProfile", params: .object([
                "durationMs": .number(5_000),
            ]), timeout: .seconds(25))
            heapProfileJSON = Self.prettyJSON(res)
            let top = (res["summary"]?.array ?? []).prefix(5).compactMap { item -> String? in
                let bytes = item["selfBytes"]?.int ?? item["totalBytes"]?.int ?? 0
                let frame = item["stack"]?.array?.first?.string ?? "unknown"
                return "\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)) · \(frame)"
            }
            heapProfileSummary = top.isEmpty ? "Heap profile captured." : top.joined(separator: "\n")
            noticeMessage = "Captured 5s heap allocation profile."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func requestHeapSnapshot() async {
        guard isAdmin else { return }
        running = true; errorMessage = nil; noticeMessage = nil; defer { running = false }
        do {
            let res = try await client.openClawNativeRequest("diagnostics.heapSnapshot", params: .object([
                "reason": .string("hermes-hq-diagnostics"),
            ]), timeout: .seconds(45))
            let path = RosterText.trimmed(res["path"]) ?? "saved on gateway"
            let bytes = res["bytes"]?.int.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""
            heapSnapshotResult = bytes.isEmpty ? path : "\(path) (\(bytes))"
            noticeMessage = "Heap snapshot written on gateway host."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func setHeartbeats(_ enabled: Bool) async {
        guard isAdmin else { return }
        running = true; errorMessage = nil; defer { running = false }
        do {
            _ = try await client.openClawNativeRequest("set-heartbeats", params: .object(["enabled": .bool(enabled)]), timeout: .seconds(15))
            heartbeatsEnabled = enabled
            noticeMessage = enabled ? "Enabled gateway heartbeats." : "Paused gateway heartbeats."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func sendSystemEvent() async {
        let text = systemEventText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !text.isEmpty else { return }
        running = true; errorMessage = nil; defer { running = false }
        do {
            _ = try await client.openClawNativeRequest("system-event", params: .object([
                "text": .string(text),
                "idempotencyKey": .string(UUID().uuidString),
            ]), timeout: .seconds(15))
            systemEventText = ""
            noticeMessage = "Enqueued system event."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func sendWake() async {
        let text = wakeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !text.isEmpty else { return }
        running = true; errorMessage = nil; defer { running = false }
        do {
            _ = try await client.openClawNativeRequest("wake", params: .object([
                "mode": .string(wakeMode),
                "text": .string(text),
            ]), timeout: .seconds(15))
            wakeText = ""
            noticeMessage = "Sent wake trigger (\(wakeMode))."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    private static func prettyJSON(_ value: JSONValue) -> String {
        guard let data = try? value.encoded(),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(
                  withJSONObject: obj, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            return "{}"
        }
        // JSONSerialization writes `"key" : value`; the web page (and everyone) writes `"key": value`. Only the
        // separator right after a line's key changes, never text inside a value.
        return String(decoding: pretty, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let start = line.firstIndex(where: { $0 != " " }) ?? line.endIndex
                guard start < line.endIndex, line[start] == "\"", let sep = line.range(of: "\" : ") else { return String(line) }
                return String(line[..<sep.lowerBound]) + "\": " + String(line[sep.upperBound...])
            }
            .joined(separator: "\n")
    }

    private static func compactJSON(_ value: JSONValue?) -> String {
        guard let value, let data = try? value.encoded() else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        return text.count > 220 ? String(text.prefix(220)) + "…" : text
    }
}

struct OpenClawDebugView: View {
    @Bindable var model: OpenClawDebugModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        ScrollViewReader { proxy in
            OCPage(maxWidth: 1280) {
                HStack(spacing: dp(12)) {
                    OCTabs(OpenClawDebugModel.Tab.allCases, selection: $model.tab, identifier: "openclaw.debug.tabs") { $0.rawValue }
                    headActions
                }
                switch model.tab {
                case .debug:
                    notices
                    debugSections
                case .logs:
                    OpenClawLogStreamView(logs: model.logs, wide: wide)
                }
            }
            .refreshable { await model.refresh() }
            .onChange(of: model.jumpTick) { _, _ in
                guard let target = model.jumpTarget else { return }
                Task {
                    // The Debug tab may have only just come forward: let it lay out before the jump.
                    try? await Task.sleep(for: .milliseconds(60))
                    if HQMotion.reduced {
                        proxy.scrollTo(target.rawValue, anchor: .top)
                    } else {
                        withAnimation(.easeOut(duration: HQMotion.pane)) { proxy.scrollTo(target.rawValue, anchor: .top) }
                    }
                }
            }
        }
        .task(id: "\(model.tab.rawValue)|\(model.logs.logTailPaused)") {
            switch model.tab {
            case .debug:
                // Lanes, connections and the heartbeat, every 3 s while the Debug tab shows.
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(3))
                    guard !Task.isCancelled, model.tab == .debug else { break }
                    await model.refreshLanesAndVitals()
                }
            case .logs:
                // The 2 s live tail, unless Auto-follow is off.
                guard !model.logs.logTailPaused else { return }
                await model.logs.pollLogsTail(reset: model.logs.logCursor == nil)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, model.tab == .logs, !model.logs.logTailPaused else { break }
                    await model.logs.pollLogsTail(reset: false)
                }
            }
        }
        .confirmationDialog("Write a V8 heap snapshot on the gateway host?", isPresented: $model.confirmHeapSnapshot, titleVisibility: .visible) {
            Button("Write Heap Snapshot", role: .destructive) { Task { await model.requestHeapSnapshot() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Taking a heap snapshot briefly pauses the gateway main event loop and writes a large snapshot file to disk.")
        }
    }

    /// The Mac's round refresh button (iPhone and iPad have it in the bar).
    @ViewBuilder private var headActions: some View {
        if DeviceWord.isMac {
            Button { Task { await model.refresh() } } label: {
                Image(systemName: "arrow.clockwise")
            }
            .ocButton(.secondary, iconOnly: true)
            .disabled(model.loadingSnapshots)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("openclaw.debug.refresh")
        }
    }

    @ViewBuilder private var notices: some View {
        if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        }
    }

    /// One long page. On a wide pane the sections sit two by two, so a call and its events (or the snapshots and
    /// the lanes) are on screen at once; on a phone they stack in the same order.
    @ViewBuilder private var debugSections: some View {
        if wide {
            columns { snapshots } right: { lanes }
            columns {
                rpc
                models
            } right: { events }
            columns {
                diagnostics
                stability
            } right: { commands }
        } else {
            snapshots
            lanes
            rpc
            models
            events
            diagnostics
            stability
            commands
        }
    }

    private func columns<Left: View, Right: View>(@ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) -> some View {
        HStack(alignment: .top, spacing: dp(20)) {
            VStack(alignment: .leading, spacing: dp(16)) { left() }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            VStack(alignment: .leading, spacing: dp(16)) { right() }
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func part<Content: View>(_ part: OpenClawDebugModel.Part, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: dp(10)) { content() }
            .id(part.rawValue)
    }

    // MARK: Snapshots

    private var snapshots: some View {
        part(.snapshots) {
            OpenClawDebugSectionHead("Snapshots", hint: "Refresh to update status and health snapshots. Heartbeat data updates live.")
            OCCard(spacing: 12) {
                OpenClawDebugJSONBlock(title: "Status", text: model.statusJSON)
                OpenClawDebugJSONBlock(title: "Health", text: model.healthJSON)
                OpenClawDebugJSONBlock(title: "Last heartbeat", text: model.heartbeatJSON)
            }
        }
    }

    // MARK: Lanes

    private var lanes: some View {
        part(.lanes) {
            OpenClawDebugSectionHead("Lanes", hint: wide ? "Live command-lane capacity and queue pressure · every 3 s"
                                                         : "Live command-lane capacity and queue pressure.")
            OCGrid(minimum: wide ? 140 : 96) {
                OCStat(wide ? "Last heartbeat" : "Heartbeat", value: model.heartbeatAgo ?? (model.heartbeatSummary.isEmpty ? "—" : model.heartbeatSummary),
                       note: model.heartbeatAgo == nil ? nil : model.heartbeatSummary)
                OCStat(wide ? "Connections" : "Conns", value: "\(model.presenceCount)")
                OCStat(wide ? "Active / queued" : "Tasks", value: "\(model.activeTasks) / \(model.totalQueued)")
                OCStat(wide ? "Saturated lanes" : "Saturated", value: "\(model.saturatedLaneCount)",
                       tone: model.saturatedLaneCount > 0 ? .warn : .neutral)
                if let count = model.dynamicLaneCount {
                    OCStat(wide ? "Dynamic lanes" : "Dynamic", value: "\(count)", note: model.dynamicLaneSummary)
                }
            }
            if model.lanes.isEmpty && model.dynamicLaneCount == nil {
                OCEmpty("No command lanes reported.").ocCardBack()
            } else {
                OpenClawDebugLanesTable(model: model, wide: wide)
            }
        }
    }

    // MARK: Manual RPC

    private var rpc: some View {
        part(.rpc) {
            OpenClawDebugSectionHead("Manual RPC", hint: "Send a raw gateway method with JSON params.")
            OCCard(spacing: 12) {
                OCFieldGroup("Method") {
                    HStack(spacing: dp(8)) {
                        TextField("health, status, config.get…", text: $model.rpcMethod)
                            .ocField(mono: true)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityLabel("Method")
                        if !model.advertisedMethodSuggestions.isEmpty {
                            Menu {
                                ForEach(model.advertisedMethodSuggestions, id: \.self) { name in
                                    Button(name) { model.rpcMethod = name }
                                }
                            } label: {
                                OpenClawLiveIconFace(systemName: "chevron.up.chevron.down")
                            }
                            .accessibilityLabel("Select a method")
                        }
                    }
                    methodChips
                }
                OCFieldGroup("Params (JSON)") {
                    TextEditor(text: $model.rpcParamsText)
                        .font(OCLook.mono)
                        .foregroundStyle(Color.hqLabel)
                        .scrollContentBackground(.hidden)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .padding(.horizontal, dp(6))
                        .padding(.vertical, dp(2))
                        .frame(minHeight: dp(72))
                        .ocFieldBack()
                        .accessibilityLabel("Params (JSON)")
                }
                HStack(spacing: dp(10)) {
                    Text("Call").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Button(model.running ? "Calling…" : "Call") {
                        Task { await model.invokeRPC() }
                    }
                    .ocButton(.primary)
                    .disabled(model.running || model.rpcMethod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !model.rpcOutput.isEmpty {
                    OCDivider()
                    HStack(spacing: dp(6)) {
                        Text("Response").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel)
                        OCHint("· secrets hidden")
                        Spacer(minLength: 0)
                        Button("Copy response") { UIPasteboard.general.string = model.rpcOutput }
                            .ocButton()
                    }
                    OpenClawDebugJSONBlock(title: nil, text: model.rpcOutput)
                }
            }
        }
    }

    /// The gateway's advertised methods that match what is typed, one tap each.
    @ViewBuilder private var methodChips: some View {
        if !model.advertisedMethodSuggestions.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: dp(6)) {
                    ForEach(model.advertisedMethodSuggestions, id: \.self) { name in
                        Button { model.rpcMethod = name } label: { OCChip(name, mono: true) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Models

    private var models: some View {
        part(.models) {
            OpenClawDebugSectionHead("Models", hint: "Model catalog captured by the latest diagnostic refresh.")
            OCCard {
                OpenClawDebugJSONBlock(title: "models.list", text: model.modelsJSON)
            }
        }
    }

    // MARK: Event Log

    private var events: some View {
        part(.events) {
            OpenClawDebugSectionHead("Event Log", hint: "Latest gateway events.") {
                Button(model.eventsPaused ? "Resume" : "Pause") { model.eventsPaused.toggle() }
                    .ocButton()
                Button("Clear") {
                    model.events = []
                    model.expandedEventId = nil
                }
                .ocButton()
                .disabled(model.events.isEmpty)
            }
            OCSearchField("Filter events by name or payload…", text: $model.eventNameFilter)
            let shown = model.filteredEvents
            if model.events.isEmpty {
                OCEmpty(model.eventsPaused ? "Event stream paused" : "No events yet",
                        message: model.eventsPaused ? "Resume to receive new events." : "New gateway events will appear here.",
                        systemImage: model.eventsPaused ? "pause.circle" : "waveform.path.ecg")
                    .ocCardBack()
            } else if shown.isEmpty {
                OCEmpty("No matching events", systemImage: "magnifyingglass") {
                    Button("Clear Search") { model.eventNameFilter = "" }.ocButton()
                }
                .ocCardBack()
            } else {
                OCRows {
                    ForEach(shown) { event in
                        OpenClawDebugEventRow(event: event, open: model.expandedEventId == event.id) {
                            model.expandedEventId = model.expandedEventId == event.id ? nil : event.id
                        }
                    }
                }
            }
        }
    }

    // MARK: Diagnostics

    private var diagnostics: some View {
        part(.diagnostics) {
            OpenClawDebugSectionHead("Diagnostics", hint: wide ? "Admin tools for a slow or stuck gateway. Needs operator.admin."
                                                               : "Admin tools for a slow or stuck gateway.")
            if !model.isAdmin {
                OCNotice("Profiling, heartbeats, system event and wake need the operator.admin scope.", tone: .warn, systemImage: "lock.shield")
            }
            profilingCard.disabled(!model.isAdmin)
            signalsCard.disabled(!model.isAdmin)
        }
    }

    private var profilingCard: some View {
        OCRows {
            OpenClawDebugToolRow(title: "CPU profile", help: "Capture 5 s of gateway CPU, then export the JSON.") {
                Button(model.running ? "Capturing…" : "Capture") { Task { await model.captureCPUProfile() } }
                    .ocButton()
                    .disabled(model.running)
                    .accessibilityLabel(model.running ? "Capturing" : "Capture CPU profile")
                if let cpu = model.cpuProfileJSON {
                    ShareLink(item: cpu) { Image(systemName: "square.and.arrow.up") }
                        .ocButton(.secondary, iconOnly: true)
                        .accessibilityLabel("Export CPU profile JSON")
                }
            }
            OpenClawDebugToolRow(title: "Heap profile", help: "Capture 5 s of memory allocations, then export the JSON.",
                                 result: model.heapProfileSummary) {
                Button(model.running ? "Capturing…" : "Capture") { Task { await model.captureHeapProfile() } }
                    .ocButton()
                    .disabled(model.running)
                    .accessibilityLabel(model.running ? "Capturing" : "Capture heap profile")
                if let heap = model.heapProfileJSON {
                    ShareLink(item: heap) { Image(systemName: "square.and.arrow.up") }
                        .ocButton(.secondary, iconOnly: true)
                        .accessibilityLabel("Export heap profile JSON")
                }
            }
            OpenClawDebugToolRow(title: "Heap snapshot", help: "Pauses the gateway briefly and writes a large file on its disk.",
                                 result: model.heapSnapshotResult,
                                 warning: OpenClawLiveSupport.heapSnapshotPayloadWarning(maxPayloadBytes: model.handshake?.maxPayload)) {
                Button("Write…") { model.confirmHeapSnapshot = true }
                    .ocButton(.danger)
                    .disabled(model.running)
                    .accessibilityLabel("Write heap snapshot on gateway")
            }
        }
    }

    private var signalsCard: some View {
        OCRows {
            OCToggleRow("Gateway heartbeats", subtitle: "Turn the regular heartbeat on or off.", isOn: Binding(
                get: { model.heartbeatsEnabled },
                set: { next in Task { await model.setHeartbeats(next) } }
            ))
            .disabled(model.running)

            VStack(alignment: .leading, spacing: dp(8)) {
                Text("System event").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                HStack(spacing: dp(8)) {
                    TextField("Enqueue system-event text…", text: $model.systemEventText)
                        .ocField()
                        .accessibilityLabel("System event text")
                    Button("Send") { Task { await model.sendSystemEvent() } }
                        .ocButton()
                        .disabled(model.running || model.systemEventText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(10))

            VStack(alignment: .leading, spacing: dp(8)) {
                HStack(spacing: dp(10)) {
                    Text("Wake").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    Spacer(minLength: 0)
                    OCSeg("Wake mode", options: [(title: "Now", value: "now"), (title: "Next heartbeat", value: "next-heartbeat")],
                          selection: $model.wakeMode)
                }
                HStack(spacing: dp(8)) {
                    TextField("Wake trigger text…", text: $model.wakeText)
                        .ocField()
                        .accessibilityLabel("Wake trigger text")
                    Button("Wake") { Task { await model.sendWake() } }
                        .ocButton()
                        .disabled(model.running || model.wakeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(10))
        }
    }

    // MARK: Stability

    private var stability: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            OpenClawDebugSectionHead("Stability", hint: "Recent events from the gateway’s stability ring.") {
                Button("Load") { Task { await model.loadStabilityEvents() } }
                    .ocButton()
                    .disabled(model.running)
                    .accessibilityLabel("Load stability events")
            }
            if model.stabilityEvents.isEmpty {
                OCCard { OCHint("Load reads the latest events from the stability ring.") }
            } else {
                OCRows {
                    ForEach(model.stabilityEvents) { event in
                        HStack(alignment: .top, spacing: dp(10)) {
                            OCChip(event.severity.lowercased(), tone: event.severity.lowercased() == "error" ? .bad : .warn)
                            VStack(alignment: .leading, spacing: dp(2)) {
                                Text(event.type).font(OCLook.mono).foregroundStyle(Color.hqLabel)
                                if !event.summary.isEmpty {
                                    Text(event.summary).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(10))
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }

    // MARK: Commands

    private var commands: some View {
        part(.commands) {
            let shown = model.filteredCommands
            OpenClawDebugSectionHead("Commands", hint: "Slash commands this gateway offers · \(shown.count)")
            OCSearchField("Search commands…", text: $model.commandSearch)
            if let error = model.commandError {
                OCNotice(error, tone: .bad) {
                    Button("Try Again") { Task { await model.loadCommands() } }.ocButton().disabled(model.readingCommands)
                }
            }
            if model.commands.isEmpty {
                if model.readingCommands {
                    ProgressView("Loading commands…").frame(maxWidth: .infinity)
                } else if model.commandError == nil {
                    OCEmpty("No slash commands advertised.").ocCardBack()
                }
            } else if shown.isEmpty {
                OCEmpty("No matching commands", systemImage: "magnifyingglass") {
                    Button("Clear Search") { model.commandSearch = "" }.ocButton()
                }
                .ocCardBack()
            } else {
                OCRows {
                    ForEach(shown) { command in
                        HStack(alignment: .top, spacing: dp(10)) {
                            VStack(alignment: .leading, spacing: dp(2)) {
                                Text(command.name).font(OCLook.mono.weight(.medium)).foregroundStyle(Color.hqLabel)
                                if !command.description.isEmpty {
                                    Text(command.description).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                if let args = command.argsSummary {
                                    Text("Args: \(args)").font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                                }
                                if !command.aliases.isEmpty {
                                    Text("Also: \(command.aliases.joined(separator: ", "))")
                                        .font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            OCChip(command.source)
                        }
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(10))
                    }
                }
            }
        }
    }
}

// MARK: Debug page pieces

/// A section's name with its one grey line under it, and small buttons at the right.
private struct OpenClawDebugSectionHead<Trailing: View>: View {
    var title: String
    var hint: String
    @ViewBuilder var trailing: Trailing

    init(_ title: String, hint: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.hint = hint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .top, spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                OCLabel(title)
                OCHint(hint)
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, dp(OCLook.on ? 2 : 16))
        .padding(.top, dp(4))
    }
}

extension OpenClawDebugSectionHead where Trailing == EmptyView {
    init(_ title: String, hint: String) {
        self.init(title, hint: hint, trailing: { EmptyView() })
    }
}

/// A block of JSON: the code face, keys, numbers and true/false in their own colours, and a copy button. A long block
/// scrolls inside its own box on a wide pane; on a phone it shows its first lines and a tap opens the rest.
private struct OpenClawDebugJSONBlock: View {
    var title: String?
    var text: String
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var open = false

    private static let cappedLines = 5
    /// Colouring stops here; Copy still takes the whole text.
    private static let drawnLines = 400

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if let title {
                HStack(spacing: dp(8)) {
                    Text(title).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    Spacer(minLength: 0)
                    if !text.isEmpty {
                        Button { UIPasteboard.general.string = text } label: {
                            Image(systemName: "square.on.square")
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                                .frame(minWidth: dp(30), minHeight: dp(30))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Copy \(title)")
                    }
                }
            }
            box
        }
    }

    @ViewBuilder private var box: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if text.isEmpty {
            OCHint("Nothing loaded yet.")
        } else if lines.count <= Self.cappedLines {
            code(lines[...], limit: nil).ocCardBack(.control, fill: OCColor.inset)
        } else if sizeClass == .regular {
            ScrollView {
                code(lines.prefix(Self.drawnLines), limit: nil)
            }
            .frame(height: dp(170))
            .ocCardBack(.control, fill: OCColor.inset)
        } else {
            VStack(alignment: .leading, spacing: dp(6)) {
                code(lines.prefix(open ? Self.drawnLines : Self.cappedLines), limit: nil)
                    .ocCardBack(.control, fill: OCColor.inset)
                    .onTapGesture { open.toggle() }
                // A small link under the box, lined up with its edge (a ghost button read as a section name).
                Button { open.toggle() } label: {
                    Text(open ? "Show less" : "Show all \(lines.count) lines")
                        .font(Font.hq(.caption))
                        .foregroundStyle(OCColor.accentText)
                        .frame(minHeight: dp(DeviceWord.isMac ? 20 : 30), alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func code(_ lines: ArraySlice<Substring>, limit: Int?) -> some View {
        Text(Self.colored(lines))
            .font(Font.hqSystem(sizeClass == .regular ? .caption : .caption2, design: .monospaced))
            .lineLimit(limit)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(10))
    }

    /// Pretty-printed JSON, a line at a time: the key, then the value in the colour of its kind.
    private static func colored(_ lines: ArraySlice<Substring>) -> AttributedString {
        var out = AttributedString()
        var first = true
        for line in lines {
            if !first { out.append(AttributedString("\n")) }
            first = false
            var value = line
            let start = line.firstIndex(where: { $0 != " " }) ?? line.endIndex
            if start < line.endIndex, line[start] == "\"", let colon = line.range(of: "\": ") {
                out.append(piece(String(line[..<colon.lowerBound]) + "\"", Color.hqGreen))
                out.append(piece(": ", Color.hqLabel2))
                value = line[colon.upperBound...]
            }
            let token = value.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            let ink: Color
            // As the web page colours them: green keys, blue numbers, the accent on true/false/null.
            if token == "true" || token == "false" || token == "null" {
                ink = OCColor.accentText
            } else if Double(token) != nil {
                ink = Color(uiColor: SyntaxPalette.constant)
            } else {
                ink = Color.hqLabel
            }
            out.append(piece(String(value), ink))
        }
        return out
    }

    private static func piece(_ text: String, _ color: Color) -> AttributedString {
        var made = AttributedString(text)
        made.swiftUI.foregroundColor = color
        return made
    }
}

/// The lanes as a table in the code face: Lane, Active, Queued, Group (wide panes only), Blocked.
private struct OpenClawDebugLanesTable: View {
    var model: OpenClawDebugModel
    var wide: Bool

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: dp(12), verticalSpacing: 0) {
            GridRow {
                head("Lane").frame(maxWidth: .infinity, alignment: .leading)
                head("Active")
                head("Queued")
                if wide { head("Group") }
                head("Blocked")
            }
            ForEach(model.lanes) { lane in
                OCDivider()
                GridRow {
                    cell(lane.id).frame(maxWidth: .infinity, alignment: .leading)
                    cell(lane.perSession ? "\(lane.active) · \(lane.maxConcurrent)/session" : "\(lane.active)/\(lane.maxConcurrent)")
                    cell("\(lane.queued)", tone: lane.queued > 0 ? .warn : nil)
                    if wide { cell(lane.group ?? "", tone: .neutral) }
                    cell(lane.blockedBy ?? "—", tone: lane.blockedBy == nil ? nil : .warn)
                }
            }
            if let count = model.dynamicLaneCount {
                OCDivider()
                GridRow {
                    cell("Session lanes · \(count)", tone: .neutral).frame(maxWidth: .infinity, alignment: .leading)
                    cell("\(model.dynamicActive)")
                    cell("\(model.dynamicQueued)", tone: model.dynamicQueued > 0 ? .warn : nil)
                    if wide { cell("") }
                    cell("—")
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    private func head(_ text: String) -> some View {
        Text(OCLook.on ? text.uppercased() : text)
            .font(Font.hq(.caption2, weight: .semibold))
            .foregroundStyle(Color.hqLabel2)
            .lineLimit(1)
            .padding(.vertical, dp(8))
    }

    private func cell(_ text: String, tone: OCTone? = nil) -> some View {
        Text(text)
            .font(Font.hqSystem(.caption, design: .monospaced))
            .foregroundStyle(tone?.color ?? Color.hqLabel)
            .lineLimit(2)
            .padding(.vertical, dp(8))
    }
}

/// One event: its name and time, then one line of its payload; a tap swaps the line for the whole redacted JSON.
private struct OpenClawDebugEventRow: View {
    var event: OpenClawDebugModel.EventRow
    var open: Bool
    var toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                        Text(event.name)
                            .font(Font.hqSystem(.footnote, design: .monospaced).weight(.semibold))
                            .foregroundStyle(OCColor.accentText)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if let time = event.time {
                            Text(time.formatted(date: .omitted, time: .standard))
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .foregroundStyle(Color.hqLabel3)
                        }
                    }
                    if !open {
                        Text(event.summary)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityValue(open ? "Open" : "Closed")
            if open {
                OCCode(event.fullJSON)
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
    }
}

/// A Diagnostics row: its name, one grey line, what the last run said, and its buttons at the right.
private struct OpenClawDebugToolRow<Controls: View>: View {
    var title: String
    var help: String
    var result: String?
    var warning: String?
    @ViewBuilder var controls: Controls

    init(title: String, help: String, result: String? = nil, warning: String? = nil, @ViewBuilder controls: () -> Controls) {
        self.title = title
        self.help = help
        self.result = result
        self.warning = warning
        self.controls = controls()
    }

    var body: some View {
        HStack(alignment: .center, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                Text(help).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if let result, !result.isEmpty {
                    Text(result).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let warning {
                    Text(warning).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: dp(6)) { controls }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
    }
}

// MARK: Logs tab

/// The gateway's file log, as the web's Logs page: Export visible, the Filter card (file, search, the six levels,
/// Auto-follow) and the lines in one card. The 2 s tail and the 2,000-line buffer are the model's.
struct OpenClawLogStreamView: View {
    @Bindable var logs: OpenClawGatewayControlModel
    var wide: Bool

    private static let shownLines = 250

    var body: some View {
        let visible = logs.filteredLogs
        let shown = Array(visible.suffix(Self.shownLines).reversed())
        VStack(alignment: .leading, spacing: dp(14)) {
            if let err = logs.logError {
                OCNotice(err, tone: .bad) {
                    Button("Try Again") { Task { await logs.pollLogsTail(reset: logs.logCursor == nil) } }
                        .ocButton().disabled(logs.readingLogs)
                }
            }
            if let warn = logs.logTruncatedWarning {
                OCNotice(warn, tone: .warn)
            }
            filterCard(visible: visible)
            if logs.logEntries.isEmpty {
                if logs.logError == nil {
                    emptyStream.ocCardBack()
                }
            } else if shown.isEmpty {
                OCEmpty("No matching log entries", message: "Try a different search or include more levels.", systemImage: "line.3.horizontal.decrease") {
                    Button("Clear Filters") { clearFilters() }.ocButton()
                }
                .ocCardBack()
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { entry in
                        if entry.id != shown.first?.id { OCDivider().padding(.leading, dp(16)) }
                        row(entry)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .ocCardBack()
            }
        }
    }

    @ViewBuilder private var emptyStream: some View {
        if logs.readingLogs && logs.logFile.isEmpty {
            OCEmpty("Loading gateway logs…") { ProgressView() }
        } else if logs.logTailPaused {
            OCEmpty("Log updates paused", systemImage: "pause.circle") {
                Button("Resume") { logs.logTailPaused = false }.ocButton()
            }
        } else {
            OCEmpty("No log entries yet", message: "New entries will appear here, newest first.", systemImage: "text.alignleft")
        }
    }

    private func clearFilters() {
        logs.logSearch = ""
        logs.enabledLogLevels = Set(OpenClawLogSupport.Level.allCases)
    }

    private func filterCard(visible: [OpenClawLogSupport.LogEntry]) -> some View {
        OCCard(spacing: 10) {
            OCChipFlow {
                Toggle("Auto-follow", isOn: Binding(get: { !logs.logTailPaused }, set: { logs.logTailPaused = !$0 }))
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .ocSwitch()
                    .fixedSize()
                ShareLink(item: visible.map(\.raw).joined(separator: "\n")) {
                    Label("Export (\(visible.count.formatted()))", systemImage: "square.and.arrow.up")
                }
                .ocButton()
                .disabled(visible.isEmpty)
                .accessibilityLabel("Export all \(visible.count) matching log entries")
            }
            if !logs.logFile.isEmpty {
                Text("File: \(logs.logFile)")
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            OCSearchField("Search logs", text: $logs.logSearch)
                .accessibilityIdentifier("openclaw.logs.search")
            OCChipFlow {
                ForEach(OpenClawLogSupport.Level.allCases) { level in
                    let on = logs.enabledLogLevels.contains(level)
                    Button {
                        if on { logs.enabledLogLevels.remove(level) } else { logs.enabledLogLevels.insert(level) }
                    } label: {
                        OCChip(level.rawValue, tone: on ? tone(level) : .neutral, systemImage: on ? "checkmark.square.fill" : "square")
                            .opacity(on ? 1 : 0.56)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(level.rawValue)
                    .accessibilityValue(on ? "On" : "Off")
                }
            }
            if visible.count > Self.shownLines {
                OCHint("Showing the newest \(Self.shownLines) of \(visible.count.formatted()) matches. Export includes all matches.")
            } else {
                OCHint("\(visible.count.formatted()) of \(logs.logEntries.count.formatted()) buffered · \(logs.logTailPaused ? "Paused" : "Updates every 2 seconds")")
            }
        }
    }

    @ViewBuilder private func row(_ entry: OpenClawLogSupport.LogEntry) -> some View {
        let message = Text(entry.message)
            .font(Font.hqSystem(.caption, design: .monospaced))
            .foregroundStyle(Color.hqLabel)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        Group {
            if wide {
                HStack(alignment: .firstTextBaseline, spacing: dp(10)) {
                    tags(entry)
                    message
                }
            } else {
                // On a phone the message wraps under its tags, so nothing is cut off at the right.
                VStack(alignment: .leading, spacing: dp(4)) {
                    tags(entry)
                    message
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(8))
    }

    private func tags(_ entry: OpenClawLogSupport.LogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            if let stamp = entry.timestamp {
                Text(String(stamp.suffix(12)))
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel3)
                    .lineLimit(1)
            }
            OCChip(entry.level.rawValue, tone: tone(entry.level), mono: true)
            if let subsystem = entry.subsystem {
                Text(subsystem)
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(OCColor.accentText)
                    .lineLimit(1)
            }
        }
    }

    /// The level's colour (HQ's own: grey trace and debug, the accent for info, amber warn, red error and fatal).
    private func tone(_ level: OpenClawLogSupport.Level) -> OCTone {
        switch level {
        case .trace, .debug: .neutral
        case .info: .accent
        case .warn: .warn
        case .error, .fatal: .bad
        }
    }
}

// MARK: - OpenClaw Live Terminal, Browser & Remote Desktop

@MainActor
enum OpenClawLiveWorkspaceScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawLiveWorkspaceModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.live, identifier: "openclaw.live-workspace.page", OpenClawLiveWorkspaceView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in
            Task {
                await model?.loadAll()
                await model?.resumeBrowserIfPaused()
            }
        }
        page.onDisappear = { [weak model] in
            model?.pauseBrowser()
            Task { await model?.releaseDesktopIfActive() }
        }
        // iPhone and iPad: the sessions list and the ⋯ menu (Keyboard, New terminal session, Add files, Refresh) sit
        // in the bar. The Mac has the list as a pop-over on the tab strip.
        if !DeviceWord.isMac {
            let sessions = UIBarButtonItem(image: UIImage(systemName: "list.bullet"), primaryAction: UIAction { [weak model] _ in
                model?.tab = .terminal
                model?.showingSessions = true
            })
            sessions.accessibilityLabel = "Terminal sessions"
            sessions.accessibilityIdentifier = "openclaw.live.sessions"
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
                UIDeferredMenuElement.uncached { [weak model] done in
                    MainActor.assumeIsolated { done(model?.moreMenu() ?? []) }
                },
            ]))
            more.accessibilityLabel = "More"
            more.accessibilityIdentifier = "openclaw.live.more"
            page.navigationItem.rightBarButtonItems = [more, sessions]
        }
        return page
    }
}

@MainActor @Observable
final class OpenClawLiveWorkspaceModel {
    enum Tab: String, CaseIterable, Identifiable {
        case terminal = "Terminal"
        case browser = "Browser"
        case desktop = "Desktop"
        var id: String { rawValue }
    }

    struct TerminalRow: Identifiable, Hashable {
        var id: String
        var title: String
        var shell: String
        var cwd: String
        var attached: Bool
        var owner: String?
        var agentId: String?
        /// A bot opened this shell (the web's rule: the owner starts with "agent:").
        var agentOwned: Bool { owner?.hasPrefix("agent:") == true }
    }

    /// One tab of the strip above the terminal: every live shell on the gateway, and a shell open here that has ended.
    struct TerminalTab: Identifiable, Hashable {
        var id: String
        var title: String
        var agentOwned: Bool
        var status: String?
        var isOpen: Bool
        var row: TerminalRow?
    }

    struct NamedTarget: Identifiable, Hashable {
        var id: String
        var label: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .terminal
    var handshake: OpenClawHandshakeInfo?
    var terminals: [TerminalRow] = []
    var confirmTakeoverTerminal: TerminalRow?
    var confirmCloseTerminal: TerminalRow?
    /// The shells open on this page (one terminal model each), and the one in front.
    var openTerminals: [OpenClawTerminalSessionModel] = []
    var currentTerminalId: String?
    var showingSessions = false
    var showingFilePicker = false

    var browserRunning = false
    var browserStatusText = "Not checked"
    /// The Browser tab's browser (made the first time the tab shows).
    var browser: OpenClawBrowserControllerModel?
    @ObservationIgnored private var browserPausedByPage = false

    // Desktop (`desktop.observe` / `launch` / `release`)
    var desktopSourceKind = "host" // host | node | environment
    var desktopNodes: [NamedTarget] = []
    var desktopWorkers: [NamedTarget] = []
    var selectedNodeId = ""
    var selectedWorkerId = ""
    var desktopControl = true
    // The observer path contains a single-use token. Never expose it in a label, log or error.
    @ObservationIgnored private var desktopWsPath: String?
    @ObservationIgnored private var desktopAttempt = UUID()
    private(set) var desktopDisplay: OpenClawDesktopDisplay?
    var desktopNeedsCredentials = false
    var desktopAuthHint: String?
    var desktopUsernameDraft = ""
    var desktopPasswordDraft = ""
    var computerStatusSummary: String?

    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }

    func loadAll() async {
        errorMessage = nil
        handshake = client.openClawHandshakeInfo
        guard isAdmin else { return }

        if let res = try? await client.openClawNativeRequest("terminal.list", params: .object([:]), timeout: .seconds(15)) {
            terminals = (res["sessions"]?.array ?? []).compactMap { s in
                guard let id = s["sessionId"]?.string else { return nil }
                return TerminalRow(
                    id: id,
                    title: RosterText.trimmed(s["title"]) ?? id,
                    shell: s["shell"]?.string ?? "sh",
                    cwd: s["cwd"]?.string ?? "",
                    attached: s["attached"]?.bool ?? false,
                    owner: RosterText.trimmed(s["owner"]),
                    agentId: RosterText.trimmed(s["agentId"])
                )
            }
            for session in openTerminals {
                if let row = terminals.first(where: { $0.id == session.sessionId }) { session.agentOwned = row.agentOwned }
            }
            openFirstTerminalIfNone()
        }
        if let br = try? await client.openClawNativeRequest("browser.request", params: .object(["method": .string("GET"), "path": .string("/")]), timeout: .seconds(10)) {
            browserRunning = br["running"]?.bool ?? false
            browserStatusText = browserRunning ? "Running" : "Stopped"
        }
        if let nl = try? await client.openClawNativeRequest("node.list", params: .object([:]), timeout: .seconds(10)) {
            desktopNodes = (nl["nodes"]?.array ?? []).compactMap { n in
                guard let id = n["nodeId"]?.string else { return nil }
                return NamedTarget(id: id, label: RosterText.trimmed(n["displayName"]) ?? id)
            }
            if selectedNodeId.isEmpty, let first = desktopNodes.first?.id { selectedNodeId = first }
        }
        if let envs = try? await client.openClawNativeRequest("environments.list", params: .object([:]), timeout: .seconds(10)) {
            desktopWorkers = (envs["environments"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string, e["type"]?.string == "worker" else { return nil }
                return NamedTarget(id: id, label: RosterText.trimmed(e["displayName"]) ?? RosterText.trimmed(e["label"]) ?? id)
            }
            if selectedWorkerId.isEmpty, let first = desktopWorkers.first?.id { selectedWorkerId = first }
        }
        if let cs = try? await client.openClawNativeRequest("computer.status", params: .object([:]), timeout: .seconds(10)) {
            let gen = cs["generation"]?.int.map { "gen \($0)" } ?? ""
            let available = cs["available"]?.bool == true ? "Available" : "Unavailable"
            computerStatusSummary = gen.isEmpty ? available : "\(available) · \(gen)"
        }
    }

    // MARK: Terminal (`terminal.open` / `attach` takeover / `close`)

    func openNewTerminal() async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("terminal.open", params: .object([
                "cols": .number(80),
                "rows": .number(24),
            ]), timeout: .seconds(20))
            guard let sid = RosterText.trimmed(res["sessionId"]) else {
                errorMessage = "Gateway did not return a terminal sessionId."
                return
            }
            let title = RosterText.trimmed(res["title"]) ?? RosterText.trimmed(res["shell"]) ?? "Terminal"
            show(OpenClawTerminalSessionModel(
                client: client,
                sessionId: sid,
                title: title,
                shell: res["shell"]?.string ?? "",
                cwd: res["cwd"]?.string ?? ""
            ))
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func attachToTerminal(_ t: TerminalRow) {
        confirmTakeoverTerminal = nil
        showingSessions = false
        if openTerminals.contains(where: { $0.sessionId == t.id }) {
            bringForward(t.id)
            return
        }
        let session = OpenClawTerminalSessionModel(
            client: client,
            sessionId: t.id,
            title: t.title,
            shell: t.shell,
            cwd: t.cwd
        )
        session.agentOwned = t.agentOwned
        show(session)
    }

    /// The page opens on a shell, as the web page does: the first time it finds sessions and none is open here, it
    /// brings the first one nobody else holds to the front (yours before an agent's). A shell held elsewhere still
    /// asks before it is taken over, so with only those the page keeps its empty state. Once only, so closing every
    /// tab leaves the strip empty.
    @ObservationIgnored private var openedFirstTerminal = false

    private func openFirstTerminalIfNone() {
        guard !openedFirstTerminal, currentTerminalId == nil, openTerminals.isEmpty else { return }
        let free = terminals.filter { !$0.attached }
        guard let first = free.first(where: { !$0.agentOwned }) ?? free.first else { return }
        openedFirstTerminal = true
        attachToTerminal(first)
    }

    // MARK: Open terminals (one model per tab)

    var currentTerminal: OpenClawTerminalSessionModel? {
        openTerminals.first { $0.sessionId == currentTerminalId }
    }

    var terminalTabs: [TerminalTab] {
        var tabs: [TerminalTab] = terminals.map { row in
            let open = openTerminals.first { $0.sessionId == row.id }
            return TerminalTab(id: row.id, title: open?.title ?? row.title, agentOwned: row.agentOwned,
                               status: open?.exitLabel, isOpen: open != nil, row: row)
        }
        for session in openTerminals where !terminals.contains(where: { $0.id == session.sessionId }) {
            tabs.append(TerminalTab(id: session.sessionId, title: session.title, agentOwned: session.agentOwned,
                                    status: session.exitLabel, isOpen: true, row: nil))
        }
        return tabs
    }

    private func show(_ session: OpenClawTerminalSessionModel) {
        openTerminals.append(session)
        bringForward(session.sessionId)
    }

    private func bringForward(_ id: String) {
        for session in openTerminals where session.sessionId != id { session.needsKeyboard = false }
        currentTerminalId = id
    }

    /// A tap on a tab: a shell open here comes forward; another asks before it takes the shell over.
    func selectTab(_ tab: TerminalTab) {
        if tab.isOpen {
            bringForward(tab.id)
        } else if let row = tab.row {
            confirmTakeoverTerminal = row
        }
    }

    /// A tab's ✕: a live shell asks first; one that has already ended just leaves the strip.
    func closeTab(_ tab: TerminalTab) {
        if let row = tab.row {
            confirmCloseTerminal = row
        } else {
            removeOpenTerminal(tab.id)
        }
    }

    func removeOpenTerminal(_ id: String) {
        guard let index = openTerminals.firstIndex(where: { $0.sessionId == id }) else { return }
        openTerminals[index].stop()
        openTerminals.remove(at: index)
        if currentTerminalId == id { currentTerminalId = openTerminals.last?.sessionId }
    }

    /// The bar's ⋯ menu, read when it opens.
    func moreMenu() -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if isAdmin && tab == .terminal {
            if let session = currentTerminal {
                items.append(UIAction(title: session.needsKeyboard ? "Hide Keys" : "Keyboard", image: UIImage(systemName: "keyboard")) { _ in
                    session.needsKeyboard.toggle()
                })
                items.append(UIAction(title: "Add files to terminal", image: UIImage(systemName: "paperclip")) { [weak self] _ in
                    self?.showingFilePicker = true
                })
            }
            items.append(UIAction(title: "New terminal session", image: UIImage(systemName: "plus")) { [weak self] _ in
                Task { await self?.openNewTerminal() }
            })
        }
        items.append(UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in
            Task { await self?.loadAll() }
        })
        return items
    }

    func closeTerminal(_ t: TerminalRow) async {
        confirmCloseTerminal = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("terminal.close", params: .object(["sessionId": .string(t.id)]), timeout: .seconds(15))
            removeOpenTerminal(t.id)
            noticeMessage = "Closed terminal \(t.title)."
            await loadAll()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            // A shell that had already ended has nothing left to close on the gateway: its tab still goes.
            if openTerminals.first(where: { $0.sessionId == t.id })?.exited == true { removeOpenTerminal(t.id) }
        }
    }

    // MARK: Browser

    func toggleBrowser(start: Bool) async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("browser.request", params: .object([
                "method": .string("POST"),
                "path": .string(start ? "/start" : "/stop"),
            ]), timeout: .seconds(25))
            browserRunning = start
            browserStatusText = start ? "Running" : "Stopped"
            noticeMessage = start ? "Started OpenClaw browser." : "Stopped OpenClaw browser."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    /// The Browser tab's model, made once.
    func ensureBrowser() -> OpenClawBrowserControllerModel {
        if let browser { return browser }
        let made = OpenClawBrowserControllerModel(client: client, account: account)
        browser = made
        return made
    }

    /// The page went away with the Browser tab in front: its live picture stops until the page is back.
    func pauseBrowser() {
        guard tab == .browser, let browser else { return }
        browser.stop()
        browserPausedByPage = true
    }

    func resumeBrowserIfPaused() async {
        guard browserPausedByPage else { return }
        browserPausedByPage = false
        if tab == .browser { await browser?.start() }
    }

    /// Start or Stop on the Browser tab: the gateway's browser, then the pane's tabs and live picture.
    func setBrowserRunning(_ start: Bool) async {
        await toggleBrowser(start: start)
        await browser?.start()
    }

    // MARK: Desktop (`desktop.observe` / `launch` / auto `desktop.release`)

    func observeDesktop() async {
        guard isAdmin, !busy, desktopDisplay == nil else { return }
        let attempt = UUID()
        desktopAttempt = attempt
        let requestedControl = desktopControl

        guard let params = OpenClawLiveSupport.buildDesktopObserveParams(
            sourceKind: desktopSourceKind,
            nodeId: desktopSourceKind == "node" ? selectedNodeId : nil,
            environmentId: desktopSourceKind == "environment" ? selectedWorkerId : nil,
            control: desktopControl,
            username: desktopUsernameDraft,
            password: desktopPasswordDraft
        ) else {
            errorMessage = "Select a valid desktop target before connecting."
            return
        }

        busy = true
        errorMessage = nil
        noticeMessage = nil
        desktopPasswordDraft = ""
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("desktop.observe", params: params, timeout: .seconds(25))
            guard let path = RosterText.trimmed(res["wsPath"]) else {
                if attempt == desktopAttempt { errorMessage = "The gateway didn’t return a desktop stream." }
                return
            }
            guard attempt == desktopAttempt, !Task.isCancelled else {
                await releaseObserver(path)
                return
            }
            guard res["transport"]?.string == "rfb",
                  let url = OpenClawDesktopDisplay.observerURL(base: account.baseURL, path: path) else {
                errorMessage = "The gateway returned an unsupported desktop stream."
                await releaseObserver(path)
                return
            }
            desktopNeedsCredentials = false
            desktopAuthHint = nil
            desktopWsPath = path
            let control = requestedControl && res["control"]?.bool == true
            let socket = ScreenSocket(OpenClawWebSurfacePolicy.noRedirectSession.webSocketTask(with: url))
            desktopDisplay = OpenClawDesktopDisplay(socket: socket, control: control) { [weak self] failure in
                guard let self, self.desktopAttempt == attempt else { return }
                self.errorMessage = failure
                Task { await self.releaseDesktopIfActive() }
            }
        } catch {
            guard attempt == desktopAttempt, !Task.isCancelled else { return }
            let req = OpenClawLiveSupport.desktopCredentialsRequirement(from: error)
            if req.required {
                desktopNeedsCredentials = true
                desktopAuthHint = req.authHint
                errorMessage = "Remote desktop requires credentials (\(req.authHint ?? "VNC / ARD"))."
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func launchWorkerDesktopApp(_ app: String) async {
        guard isAdmin, desktopSourceKind == "environment", !selectedWorkerId.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("desktop.launch", params: .object([
                "source": .object(["kind": .string("environment"), "environmentId": .string(selectedWorkerId)]),
                "app": .string(app),
            ]), timeout: .seconds(20))
            noticeMessage = "Launched \(app) on cloud worker desktop."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    private func releaseObserver(_ path: String) async {
        _ = try? await client.openClawNativeRequest("desktop.release", params: .object(["wsPath": .string(path)]), timeout: .seconds(12))
    }

    func clearDesktopCredentials() {
        desktopUsernameDraft = ""
        desktopPasswordDraft = ""
        desktopNeedsCredentials = false
        desktopAuthHint = nil
    }

    func releaseDesktopIfActive() async {
        desktopAttempt = UUID()
        clearDesktopCredentials()
        desktopDisplay?.stop()
        desktopDisplay = nil
        guard let path = desktopWsPath else { return }
        desktopWsPath = nil
        await releaseObserver(path)
    }

    func releaseDesktopExplicit() async {
        guard desktopDisplay != nil else { return }
        busy = true
        defer { busy = false }
        await releaseDesktopIfActive()
        noticeMessage = "Desktop disconnected."
    }
}

struct OpenClawLiveWorkspaceView: View {
    @Bindable var model: OpenClawLiveWorkspaceModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: dp(12)) {
                if wide {
                    OCPageHead(subtitle: "A terminal, browser and desktop on the gateway that you and your agents share.") { EmptyView() }
                }
                OCTabs(OpenClawLiveWorkspaceModel.Tab.allCases, selection: $model.tab, identifier: "openclaw.live.tabs") { $0.rawValue }
                if let notice = model.noticeMessage {
                    OCNotice(notice, tone: .ok)
                }
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
            }
            .padding(.horizontal, OCLook.gutter(wide))
            .padding(.top, dp(wide ? 20 : 8))
            .padding(.bottom, dp(10))

            if !model.isAdmin {
                // Without operator.admin the page shows the lock note instead of the terminal.
                OpenClawScopeGateView(symbol: "lock.shield", title: "Admin access needed",
                                      message: "The terminal, browser and desktop need the operator.admin scope.")
            } else {
                switch model.tab {
                case .terminal: OpenClawLiveTerminalTab(model: model, wide: wide)
                case .browser: OpenClawLiveBrowserTab(model: model, wide: wide)
                case .desktop: OpenClawLiveDesktopTab(model: model, wide: wide)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(OCColor.page.ignoresSafeArea())
        .tint(OCColor.accentText)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                model.desktopDisplay?.cover()
                Task { await model.releaseDesktopIfActive() }
            }
        }
        .confirmationDialog(
            "Take over terminal \"\(model.confirmTakeoverTerminal?.title ?? "")\"?",
            isPresented: Binding(get: { model.confirmTakeoverTerminal != nil }, set: { if !$0 { model.confirmTakeoverTerminal = nil } }),
            titleVisibility: .visible
        ) {
            if let t = model.confirmTakeoverTerminal {
                Button("Attach & Take Over") { model.attachToTerminal(t) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Attaching to an operator-owned terminal detaches any other open Control UI viewer currently attached to it.")
        }
        .confirmationDialog(
            "Close terminal \"\(model.confirmCloseTerminal?.title ?? "")\"?",
            isPresented: Binding(get: { model.confirmCloseTerminal != nil }, set: { if !$0 { model.confirmCloseTerminal = nil } }),
            titleVisibility: .visible
        ) {
            if let t = model.confirmCloseTerminal {
                Button("Close Terminal", role: .destructive) { Task { await model.closeTerminal(t) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        // The sessions list: a sheet from the bar's list button (iPhone, iPad); the Mac shows it as a pop-over on the strip.
        .sheet(isPresented: Binding(get: { !DeviceWord.isMac && model.showingSessions }, set: { model.showingSessions = $0 })) {
            NavigationStack {
                ScrollView {
                    OpenClawLiveSessionsList(model: model)
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(12))
                }
                .background(OCColor.page.ignoresSafeArea())
                .tint(OCColor.accentText)
                .navigationTitle("Terminal sessions")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.showingSessions = false }
                    }
                }
            }
        }
        // The paperclip: files go to the gateway and their paths are typed into the shell in front.
        .fileImporter(isPresented: $model.showingFilePicker, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, let session = model.currentTerminal else { return }
            Task { await session.uploadFiles(urls) }
        }
    }
}

// MARK: Terminal tab

/// The terminal on the page: the strip of session tabs (✕ on each, + for a new one, the paperclip), then the shell in
/// front filling the rest. Every shell opened here keeps its own terminal model and screen while another is in front.
private struct OpenClawLiveTerminalTab: View {
    @Bindable var model: OpenClawLiveWorkspaceModel
    var wide: Bool

    var body: some View {
        VStack(spacing: 0) {
            strip
                .padding(.horizontal, OCLook.gutter(wide))
            // The strip ends in a hairline, as on the web page, so the chips sit on a line rather than float.
            OCDivider()
                .padding(.horizontal, OCLook.gutter(wide))
                .padding(.bottom, dp(8))
            ZStack {
                Color(TerminalViewController.background)
                ForEach(model.openTerminals, id: \.sessionId) { session in
                    let front = session.sessionId == model.currentTerminalId
                    OpenClawTerminalPane(model: session, showsKeys: front, gutter: OCLook.gutter(wide))
                        .opacity(front ? 1 : 0)
                        .allowsHitTesting(front)
                        .accessibilityHidden(!front)
                }
                if model.currentTerminal == nil { nothingOpen }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var strip: some View {
        HStack(alignment: .center, spacing: dp(6)) {
            OpenClawLiveTabs(selection: model.currentTerminalId) {
                ForEach(model.terminalTabs) { tab in
                    OpenClawLiveTabChip(
                        title: tab.title,
                        systemImage: "apple.terminal",
                        badge: tab.agentOwned ? "agent" : nil,
                        status: tab.status,
                        selected: tab.id == model.currentTerminalId,
                        closeLabel: "Close terminal session: \(tab.title)",
                        onSelect: { model.selectTab(tab) },
                        onClose: { model.closeTab(tab) }
                    )
                    .id(tab.id)
                }
            }
            stripButton("plus", "New terminal session") { Task { await model.openNewTerminal() } }
                .disabled(model.busy)
            stripButton("paperclip", "Add files to terminal") { model.showingFilePicker = true }
                .disabled(model.currentTerminal == nil || model.currentTerminal?.uploading == true)
            if DeviceWord.isMac {
                stripButton("list.bullet", "Terminal sessions") { model.showingSessions = true }
                    .popover(isPresented: Binding(get: { DeviceWord.isMac && model.showingSessions }, set: { model.showingSessions = $0 })) {
                        OpenClawLiveSessionsList(model: model)
                            .padding(dp(16))
                            .frame(width: dp(380))
                            .background(OCColor.page)
                    }
            }
        }
    }

    private func stripButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .frame(minWidth: dp(DeviceWord.isMac ? 30 : 44), minHeight: dp(DeviceWord.isMac ? 30 : 44))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var nothingOpen: some View {
        OCEmpty(model.terminals.isEmpty ? "No live terminal sessions" : "No terminal open here",
                message: model.terminals.isEmpty ? "Start a shell on the gateway." : "Pick a session above, or start a new one.",
                systemImage: "apple.terminal") {
            Button(model.busy ? "Starting…" : "New terminal session") { Task { await model.openNewTerminal() } }
                .ocButton(.primary)
                .disabled(model.busy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(OCColor.page)
    }
}

/// "Terminal sessions": every live shell on the gateway, with Attach session (it asks before taking one over) and
/// Close (it asks too).
private struct OpenClawLiveSessionsList: View {
    @Bindable var model: OpenClawLiveWorkspaceModel
    @State private var takeover: OpenClawLiveWorkspaceModel.TerminalRow?
    @State private var closing: OpenClawLiveWorkspaceModel.TerminalRow?

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .firstTextBaseline) {
                OCLabel("Terminal sessions", count: model.terminals.count)
                Spacer(minLength: 0)
                Button("Refresh") { Task { await model.loadAll() } }
                    .ocButton(.ghost)
                    .accessibilityLabel("Refresh terminal sessions")
            }
            if model.terminals.isEmpty {
                OCEmpty("No live terminal sessions").ocCardBack()
            } else {
                OCRows {
                    ForEach(model.terminals) { row in sessionRow(row) }
                }
            }
            OCHint("Attaching to a session someone else has open detaches their view. HQ asks first.")
        }
        .confirmationDialog(
            "Take over terminal \"\(takeover?.title ?? "")\"?",
            isPresented: Binding(get: { takeover != nil }, set: { if !$0 { takeover = nil } }),
            titleVisibility: .visible
        ) {
            if let row = takeover {
                Button("Attach & Take Over") {
                    takeover = nil
                    model.attachToTerminal(row)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Attaching to an operator-owned terminal detaches any other open Control UI viewer currently attached to it.")
        }
        .confirmationDialog(
            "Close terminal \"\(closing?.title ?? "")\"?",
            isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }),
            titleVisibility: .visible
        ) {
            if let row = closing {
                Button("Close Terminal", role: .destructive) {
                    closing = nil
                    Task { await model.closeTerminal(row) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func sessionRow(_ row: OpenClawLiveWorkspaceModel.TerminalRow) -> some View {
        let current = model.openTerminals.contains { $0.sessionId == row.id }
        return HStack(spacing: dp(10)) {
            OCDot(row.attached && !current ? .warn : .ok)
            VStack(alignment: .leading, spacing: dp(2)) {
                HStack(spacing: dp(6)) {
                    Text(row.title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel).lineLimit(1)
                    if current { OCChip("current") }
                    if row.agentOwned { OCChip("agent", tone: .ok) }
                    if row.attached && !current { OCChip("attached", tone: .warn) }
                }
                Text("\(row.agentId ?? row.shell) · \(row.cwd)")
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if current {
                Button("Close") { closing = row }
                    .ocButton(.danger)
                    .disabled(model.busy)
                    .accessibilityLabel("Close \(row.title)")
            } else {
                Button("Attach session") { takeover = row }
                    .ocButton()
                    .disabled(model.busy)
                    .accessibilityLabel("Attach session \(row.title)")
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .contextMenu {
            if !current {
                Button("Attach session") { takeover = row }
            }
            Button("Close", role: .destructive) { closing = row }
        }
    }
}

// MARK: Browser tab

/// The gateway's browser on the page (`OpenClawBrowserPane`). Its live picture runs while this tab shows.
private struct OpenClawLiveBrowserTab: View {
    @Bindable var model: OpenClawLiveWorkspaceModel
    var wide: Bool

    var body: some View {
        Group {
            if let browser = model.browser {
                OpenClawBrowserPane(model: browser, setRunning: { start in await model.setBrowserRunning(start) })
            } else {
                Color.clear
            }
        }
        .padding(.horizontal, OCLook.gutter(wide))
        .padding(.bottom, dp(10))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task {
            let browser = model.ensureBrowser()
            await browser.start()
        }
        .onDisappear { model.browser?.stop() }
    }
}

// MARK: Desktop tab

/// A machine's screen: where it comes from (gateway host, paired node, cloud worker), the control switch, the sign-in
/// block until a session is open, then the session's facts and Release. Top to bottom on a phone; one toolbar row
/// above the picture on a wide pane.
private struct OpenClawLiveDesktopTab: View {
    @Bindable var model: OpenClawLiveWorkspaceModel
    var wide: Bool

    private var connected: Bool { model.desktopDisplay != nil }
    private var onWorker: Bool { model.desktopSourceKind == "environment" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dp(14)) {
                if wide { wideLayout } else { phoneLayout }
            }
            .frame(maxWidth: 980, alignment: .leading)
            .padding(.horizontal, OCLook.gutter(wide))
            .padding(.bottom, dp(28))
            .frame(maxWidth: .infinity, alignment: wide ? .top : .topLeading)
        }
        .refreshable { await model.loadAll() }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: model.desktopSourceKind) { _, _ in model.clearDesktopCredentials() }
        .onChange(of: model.selectedNodeId) { _, _ in model.clearDesktopCredentials() }
        .onDisappear {
            model.desktopDisplay?.cover()
            Task { await model.releaseDesktopIfActive() }
        }
    }

    // MARK: Phone

    @ViewBuilder private var phoneLayout: some View {
        if !connected {
            OCSeg("Source", options: sourceOptions, selection: $model.desktopSourceKind, fills: true)
                .labelsHidden()
                .disabled(model.busy)
            OCRows {
                machineRow
                OCToggleRow("Interactive control", subtitle: "Off means watch only.", isOn: $model.desktopControl)
            }
            .disabled(model.busy)
        }
        picture
        if connected && onWorker {
            HStack(spacing: dp(10)) {
                Button("Launch Browser") { Task { await model.launchWorkerDesktopApp("browser") } }
                    .ocButton(.secondary, fullWidth: true)
                Button("Launch Terminal") { Task { await model.launchWorkerDesktopApp("terminal") } }
                    .ocButton(.secondary, fullWidth: true)
            }
            .disabled(model.busy)
        }
        if let status = model.computerStatusSummary {
            OCRows { OCRow("Computer control", value: status) }
        }
        if connected {
            Button("Release") { Task { await model.releaseDesktopExplicit() } }
                .ocButton(.danger, fullWidth: true)
                .disabled(model.busy)
                .accessibilityLabel("Release desktop session")
        }
        OCHint("Leaving Desktop or putting HQ in the background disconnects the session.")
            .frame(maxWidth: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
    }

    // MARK: Wide

    @ViewBuilder private var wideLayout: some View {
        HStack(spacing: dp(10)) {
            if !connected {
                Group {
                    OCSeg("Source", options: sourceOptions, selection: $model.desktopSourceKind)
                    machineMenu(bare: false)
                    Spacer(minLength: 0)
                    HStack(spacing: dp(8)) {
                        Text("Control").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel).accessibilityHidden(true)
                        Toggle("Interactive control", isOn: $model.desktopControl)
                            .labelsHidden()
                            .ocSwitch()
                            .accessibilityLabel("Interactive control")
                            .accessibilityHint("Off means watch only")
                    }
                    .fixedSize()
                }
                .disabled(model.busy)
            } else {
                Spacer(minLength: 0)
            }
            if connected {
                if onWorker {
                    Button("Launch Browser") { Task { await model.launchWorkerDesktopApp("browser") } }
                        .ocButton()
                        .disabled(model.busy)
                    Button("Launch Terminal") { Task { await model.launchWorkerDesktopApp("terminal") } }
                        .ocButton()
                        .disabled(model.busy)
                }
                Button("Release") { Task { await model.releaseDesktopExplicit() } }
                    .ocButton(.danger)
                    .disabled(model.busy)
                    .accessibilityLabel("Release desktop session")
            }
        }
        picture
        HStack(alignment: .firstTextBaseline, spacing: dp(12)) {
            Text(factsLine)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            OCHint("Released when you leave this page.")
        }
    }

    private var factsLine: String {
        model.computerStatusSummary.map { "Computer control · \($0)" } ?? ""
    }

    // MARK: Shared pieces

    private var sourceOptions: [(title: String, value: String)] {
        var options: [(title: String, value: String)] = [(title: "Gateway host", value: "host")]
        if !model.desktopNodes.isEmpty { options.append((title: "Paired node", value: "node")) }
        if !model.desktopWorkers.isEmpty { options.append((title: "Cloud worker", value: "environment")) }
        return options
    }

    @ViewBuilder private var machineRow: some View {
        switch model.desktopSourceKind {
        case "node" where !model.desktopNodes.isEmpty:
            OCRow("Node", trailing: { machineMenu(bare: true) })
        case "environment" where !model.desktopWorkers.isEmpty:
            OCRow("Worker", trailing: { machineMenu(bare: true) })
        default:
            OCRow("Machine", value: "Gateway host")
        }
    }

    @ViewBuilder private func machineMenu(bare: Bool) -> some View {
        if model.desktopSourceKind == "node" && !model.desktopNodes.isEmpty {
            targetMenu(model.desktopNodes, selection: $model.selectedNodeId, name: "Node", bare: bare)
        } else if onWorker && !model.desktopWorkers.isEmpty {
            targetMenu(model.desktopWorkers, selection: $model.selectedWorkerId, name: "Worker", bare: bare)
        }
    }

    private func targetMenu(_ targets: [OpenClawLiveWorkspaceModel.NamedTarget], selection: Binding<String>, name: String,
                            bare: Bool) -> some View {
        let picked = targets.first { $0.id == selection.wrappedValue }?.label ?? "Choose"
        return Menu {
            ForEach(targets) { target in
                Button {
                    selection.wrappedValue = target.id
                } label: {
                    if target.id == selection.wrappedValue { Label(target.label, systemImage: "checkmark") } else { Text(target.label) }
                }
            }
        } label: {
            OCMenuLabel(text: picked, bare: bare)
        }
        .accessibilityLabel(name)
        .accessibilityValue(picked)
    }

    /// Where the screen goes: the sign-in block until a session is open, then the open session.
    @ViewBuilder private var picture: some View {
        if let display = model.desktopDisplay {
            OpenClawDesktopPicture(display: display)
        } else {
            signIn
                .frame(maxWidth: wide ? dp(420) : .infinity)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    /// The web's desktop sign-in block from Systems. A cloud worker needs no account, so it shows only Connect.
    private var signIn: some View {
        OCCard(spacing: 12) {
            if model.desktopNeedsCredentials && !onWorker {
                if model.desktopAuthHint == "ard-account" {
                    Text("Enter a macOS account allowed in System Settings → General → Sharing. Remote Management also requires Observe/Control permissions.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                    OCFieldGroup("macOS username") {
                        TextField("macOS username", text: $model.desktopUsernameDraft)
                            .ocField()
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    OCFieldGroup("macOS password") {
                        SecureField("macOS password", text: $model.desktopPasswordDraft)
                            .ocField()
                    }
                } else {
                    OCFieldGroup("Desktop password") {
                        SecureField("Desktop password", text: $model.desktopPasswordDraft)
                            .ocField()
                    }
                }
            }
            Button(model.busy ? "Connecting…" : "Connect") {
                Task { await model.observeDesktop() }
            }
            .ocButton(.outline, fullWidth: true)
            .disabled(model.busy)
            .accessibilityLabel(model.busy ? "Connecting" : "Connect to desktop")
        }
    }
}

// MARK: - OpenClaw desktop observer

/// Gateway-authenticated RFB uses the same binary frames as HQ's native screen viewer. The gateway
/// performs the login. HQ never reads the optional VNC secret or sends a new set of HTTP credentials.
@MainActor @Observable
final class OpenClawDesktopDisplay {
    @ObservationIgnored let stage = ScreenStageView(frame: .zero)
    @ObservationIgnored private var stream: ScreenStream?
    @ObservationIgnored private var releasePointer: Data?
    let control: Bool
    private(set) var ready = false
    private(set) var aspect: CGFloat = 1.6

    nonisolated static func observerURL(base: URL, path: String) -> URL? {
        guard let parts = URLComponents(string: path),
              parts.percentEncodedPath == "/desktop/observe", parts.scheme == nil, parts.host == nil,
              parts.fragment == nil, let query = parts.queryItems, query.count == 1,
              query.first?.name == "token", query.first?.value?.isEmpty == false else { return nil }
        return OpenClawBrowserControllerModel.resolveWebSocketURL(base: base, pathOrURL: path)
    }

    init(socket: any ScreenSocketing, control: Bool, onFailure: @escaping @MainActor @Sendable (String) -> Void) {
        self.control = control
        stage.screenLabel = "OpenClaw desktop"
        stage.accessibilityIdentifier = "openclaw.desktop.screen"
        stage.onPointer = { [weak self] mask, x, y in
            guard let self, self.control, self.ready, !self.stage.covered else { return }
            self.releasePointer = mask == 0 ? nil : RFBMessage.pointer(mask: 0, x: x, y: y)
            self.stream?.send(RFBMessage.pointer(mask: mask, x: x, y: y))
        }
        let stream = ScreenStream(socket: socket, onReady: { _, _ in }, onFrame: { [weak self] image, width, height, _ in
            guard let self, self.stream != nil else { return }
            self.stage.show(image, width: width, height: height)
            if !self.ready {
                self.ready = true
                self.stage.control = self.control
            }
            let aspect = CGFloat(width) / CGFloat(max(1, height))
            if aspect != self.aspect { self.aspect = aspect }
        }, onEnd: { [weak self] end in
            guard let self, self.stream != nil else { return }
            self.stop()
            switch end {
            case .failed("no-security"):
                onFailure("This desktop requires a separate VNC login. Open it in the OpenClaw Control UI.")
            case .stuck, .noPicture:
                onFailure("The desktop stopped responding. Connect again to resume.")
            default:
                onFailure("The desktop stream ended. Check the connection and connect again.")
            }
        })
        self.stream = stream
        stream.start()
    }

    func cover() {
        stage.covered = true
        stage.control = false
    }

    func stop() {
        cover()
        stage.clearPicture()
        stream?.stop(handBack: true, flush: releasePointer.map { [$0] } ?? [])
        stream = nil
        ready = false
    }

    func send(_ messages: [Data]) {
        guard ready, control, !stage.covered else { return }
        for message in messages { stream?.send(message) }
    }
}

private struct OpenClawDesktopPicture: View {
    let display: OpenClawDesktopDisplay
    @State private var typing = ""

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            OCChip(display.control ? "Interactive control" : "View only", tone: .accent, dot: true)
            OpenClawDesktopStage(display: display)
                .aspectRatio(min(2.4, max(0.75, display.aspect)), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous))
                .overlay {
                    if !display.ready {
                        ProgressView("Connecting to desktop…")
                            .tint(.white).foregroundStyle(.white)
                    }
                }
            if display.ready && display.control {
                OCHint("Drag to move the pointer. Tap to click or scroll with two fingers.")
                HStack(spacing: dp(8)) {
                    TextField("Type on desktop", text: $typing)
                        .ocField()
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.send)
                        .onSubmit(send)
                    Button("Send", action: send).ocButton().disabled(!canSend)
                    Button("Enter") { display.send(ScreenKeys.chord(ScreenKeys.Named.enter.keysym)) }.ocButton()
                }
                if !typing.isEmpty && !canSend { OCHint("Send up to \(ScreenKeys.typingSlice) characters at a time.") }
            } else if display.ready {
                OCHint("Pinch to zoom. Drag to pan around the desktop.")
            }
        }
    }

    private var canSend: Bool { !typing.isEmpty && typing.unicodeScalars.count <= ScreenKeys.typingSlice }

    private func send() {
        guard canSend else { return }
        display.send(ScreenKeys.text(typing))
        typing = ""
    }
}

private struct OpenClawDesktopStage: UIViewRepresentable {
    let display: OpenClawDesktopDisplay

    func makeUIView(context: Context) -> ScreenStageView { display.stage }
    func updateUIView(_ uiView: ScreenStageView, context: Context) {}
}
