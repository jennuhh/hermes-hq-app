// OpenClaw-native Debug & Diagnostics Console (raw RPC caller bypassing Hermes wrappers & enforcing A7 denylist,
// advertisedMethods autocomplete, live redacted event stream, 3s live command lanes & raw JSON snapshots,
// diagnostics.stability / cpuProfile / heapProfile / guarded heapSnapshot, set-heartbeats, system-event, wake,
// commands.list with includeArgs) + Interactive Live Workspace (SwiftTerm Terminal with explicit takeover confirm,
// live BrowserStageView Screencast, and Desktop Viewer with closed-object credentials & auto-release).

import Observation
import SwiftUI
import UIKit

// MARK: - Debug & Diagnostics Console

@MainActor
enum OpenClawDebugScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawDebugModel(client: client, account: account)
        let page = MorePageController(title: "Debug & Diagnostics", identifier: "openclaw.debug.page", OpenClawDebugView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadDiagnostics() } }
        page.onAppear = { [weak model] in model?.start() }
        page.onDisappear = { [weak model] in model?.stop() }
        return page
    }
}

@MainActor @Observable
final class OpenClawDebugModel {
    enum Tab: String, CaseIterable, Identifiable {
        case rpc = "RPC"
        case events = "Events"
        case lanes = "Lanes"
        case tools = "Profiles"
        case commands = "Commands"
        var id: String { rawValue }
    }

    struct EventRow: Identifiable, Hashable {
        var id: String
        var name: String
        var summary: String
        var fullJSON: String
    }

    struct LaneRow: Identifiable, Hashable {
        var id: String
        var active: Int
        var queued: Int
        var maxConcurrent: Int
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
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    var tab: Tab = .rpc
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
    var heartbeatSummary = ""
    var presenceCount = 0
    var rawSnapshotKind = "status"
    var rawSnapshotJSON = ""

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

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }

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
                    fullJSON: Self.prettyJSON(payload ?? .null)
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
                    fullJSON: Self.prettyJSON(item["payload"] ?? .null)
                )
            }
        }
        await refreshLanesAndVitals()
        await loadCommands()
    }

    func refreshLanesAndVitals() async {
        if let ln = try? await client.openClawNativeRequest("diagnostics.lanes", params: .object([:]), timeout: .seconds(15)) {
            totalQueued = ln["totalQueued"]?.int ?? 0
            activeTasks = ln["activeTasks"]?.int ?? 0
            saturatedLaneCount = ln["saturatedLaneCount"]?.int ?? 0
            if let dyn = ln["dynamic"]?.object {
                let c = dyn["laneCount"]?.int ?? 0
                let a = dyn["active"]?.int ?? 0
                let q = dyn["queued"]?.int ?? 0
                dynamicLaneSummary = "\(c) dynamic lanes (\(a) active · \(q) queued)"
            } else {
                dynamicLaneSummary = nil
            }
            lanes = (ln["lanes"]?.array ?? []).compactMap { l in
                guard let name = l["lane"]?.string else { return nil }
                return LaneRow(
                    id: name,
                    active: l["active"]?.int ?? l["activeCount"]?.int ?? 0,
                    queued: l["queued"]?.int ?? l["queuedCount"]?.int ?? 0,
                    maxConcurrent: l["maxConcurrent"]?.int ?? 1,
                    group: RosterText.trimmed(l["group"]),
                    blockedBy: RosterText.trimmed(l["blockedBy"])
                )
            }
        }
        if let hb = try? await client.openClawNativeRequest("last-heartbeat", params: .object([:]), timeout: .seconds(10)) {
            let st = hb["status"]?.string ?? "ok"
            let ms = hb["durationMs"]?.int.map { " (\($0) ms)" } ?? ""
            heartbeatSummary = "\(st)\(ms)"
        }
        if let pres = try? await client.openClawNativeRequest("system-presence", params: .object([:]), timeout: .seconds(10)) {
            presenceCount = pres.array?.count ?? 0
        }
    }

    func loadRawSnapshot() async {
        running = true; errorMessage = nil; defer { running = false }
        do {
            let res = try await client.openClawNativeRequest(rawSnapshotKind, params: .object([:]), timeout: .seconds(15))
            rawSnapshotJSON = Self.prettyJSON(OpenClawSafetyPolicy.redact(res))
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func loadCommands() async {
        if let cmds = try? await client.openClawNativeRequest("commands.list", params: .object(["includeArgs": .bool(true)]), timeout: .seconds(15)) {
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
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return "{}"
        }
        return String(decoding: pretty, as: UTF8.self)
    }

    private static func compactJSON(_ value: JSONValue?) -> String {
        guard let value, let data = try? value.encoded() else { return "" }
        let text = String(decoding: data, as: UTF8.self)
        return text.count > 220 ? String(text.prefix(220)) + "…" : text
    }
}

struct OpenClawDebugView: View {
    @Bindable var model: OpenClawDebugModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawDebugModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }
            if let notice = model.noticeMessage {
                Section { Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen) }
            }
            if let err = model.errorMessage {
                Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
            }

            switch model.tab {
            case .rpc:
                Section {
                    TextField("RPC method (e.g. health, status, config.get)", text: $model.rpcMethod)
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !model.advertisedMethodSuggestions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(model.advertisedMethodSuggestions, id: \.self) { name in
                                    Button(name) { model.rpcMethod = name }
                                        .font(Font.hqSystem(.caption2, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.hqFill3, in: Capsule())
                                }
                            }
                        }
                    }
                    TextEditor(text: $model.rpcParamsText)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .frame(minHeight: 80)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button(model.running ? "Calling…" : "Call Native OpenClaw RPC") {
                        Task { await model.invokeRPC() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running || model.rpcMethod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: { HQSectionLabel { Text("Manual RPC Caller (Raw Protocol v4)") } }

                if !model.rpcOutput.isEmpty {
                    Section {
                        Text(model.rpcOutput)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel)
                            .textSelection(.enabled)
                        Button("Copy Response") { UIPasteboard.general.string = model.rpcOutput }
                            .font(Font.hq(.footnote))
                    } header: { HQSectionLabel { Text("Redacted Response") } }
                }

            case .events:
                Section {
                    TextField("Filter events by name or payload…", text: $model.eventNameFilter)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack(spacing: 10) {
                        Button(model.eventsPaused ? "Resume" : "Pause") { model.eventsPaused.toggle() }
                            .buttonStyle(.bordered).font(Font.hq(.caption))
                        Button("Clear") { model.events = [] }
                            .buttonStyle(.bordered).font(Font.hq(.caption))
                    }
                }
                Section {
                    if model.filteredEvents.isEmpty {
                        Text("No gateway events received yet.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.filteredEvents) { ev in
                            VStack(alignment: .leading, spacing: 4) {
                                Button {
                                    model.expandedEventId = model.expandedEventId == ev.id ? nil : ev.id
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ev.name).font(Font.hqSystem(.caption, design: .monospaced).weight(.semibold)).foregroundStyle(Color.hqTint)
                                        Text(model.expandedEventId == ev.id ? ev.fullJSON : ev.summary)
                                            .font(Font.hqSystem(.caption2, design: .monospaced))
                                            .foregroundStyle(Color.hqLabel2)
                                            .lineLimit(model.expandedEventId == ev.id ? nil : 3)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Live Redacted Event Stream (\(model.filteredEvents.count))") } }

            case .lanes:
                Section {
                    if !model.heartbeatSummary.isEmpty { LabeledContent("Last Heartbeat", value: model.heartbeatSummary) }
                    LabeledContent("Active Connections", value: "\(model.presenceCount)")
                    LabeledContent("Active / Queued Tasks", value: "\(model.activeTasks) active · \(model.totalQueued) queued")
                    if model.saturatedLaneCount > 0 {
                        LabeledContent("Saturated Lanes") {
                            Text("\(model.saturatedLaneCount)").foregroundStyle(Color.hqOrange)
                        }
                    }
                    if let dyn = model.dynamicLaneSummary {
                        LabeledContent("Dynamic Lanes", value: dyn)
                    }
                } header: { HQSectionLabel { Text("Gateway Vitals (3s Live)") } }

                Section {
                    if model.lanes.isEmpty {
                        Text("No command lanes reported.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.lanes) { lane in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(lane.id).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    Text("\(lane.active)/\(lane.maxConcurrent) active · \(lane.queued) queued")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(lane.queued > 0 ? Color.hqOrange : Color.hqLabel2)
                                }
                                if let grp = lane.group ?? lane.blockedBy {
                                    Text(grp).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Command Lanes") } }

                Section {
                    Picker("Snapshot", selection: $model.rawSnapshotKind) {
                        Text("status").tag("status")
                        Text("health").tag("health")
                        Text("models.list").tag("models.list")
                        Text("last-heartbeat").tag("last-heartbeat")
                    }
                    Button("Fetch Raw JSON Snapshot") { Task { await model.loadRawSnapshot() } }.disabled(model.running)
                    if !model.rawSnapshotJSON.isEmpty {
                        Text(model.rawSnapshotJSON)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } header: { HQSectionLabel { Text("Raw Snapshots") } }

            case .tools:
                Section {
                    Button("Load Stability Ring (`diagnostics.stability`)") {
                        Task { await model.loadStabilityEvents() }
                    }
                    .disabled(model.running)
                    ForEach(model.stabilityEvents) { ev in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(ev.severity.uppercased()) · \(ev.type)")
                                .font(Font.hqSystem(.caption2, design: .monospaced).weight(.semibold))
                                .foregroundStyle(ev.severity == "error" ? Color.hqRed : Color.hqOrange)
                            Text(ev.summary).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel)
                        }
                    }
                } header: { HQSectionLabel { Text("Stability Events") } }

                if model.isAdmin {
                    Section {
                        Button(model.running ? "Capturing…" : "Capture 5s CPU Profile") {
                            Task { await model.captureCPUProfile() }
                        }
                        .disabled(model.running)
                        if let cpu = model.cpuProfileJSON {
                            ShareLink(item: cpu) { Label("Export CPU Profile JSON", systemImage: "square.and.arrow.up") }
                        }

                        Button(model.running ? "Capturing…" : "Capture 5s Heap Profile") {
                            Task { await model.captureHeapProfile() }
                        }
                        .disabled(model.running)
                        if let sum = model.heapProfileSummary {
                            Text(sum).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        }
                        if let heap = model.heapProfileJSON {
                            ShareLink(item: heap) { Label("Export Heap Profile JSON", systemImage: "square.and.arrow.up") }
                        }

                        if let warn = OpenClawLiveSupport.heapSnapshotPayloadWarning(maxPayloadBytes: model.handshake?.maxPayload) {
                            Label(warn, systemImage: "exclamationmark.triangle")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqOrange)
                        }
                        Button("Write Heap Snapshot on Gateway…", role: .destructive) {
                            model.confirmHeapSnapshot = true
                        }
                        .disabled(model.running)
                        if let res = model.heapSnapshotResult {
                            Text(res).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        }
                    } header: { HQSectionLabel { Text("V8 Profiling (Admin)") } }

                    Section {
                        Toggle("Gateway Heartbeats", isOn: Binding(
                            get: { model.heartbeatsEnabled },
                            set: { next in Task { await model.setHeartbeats(next) } }
                        ))
                        .disabled(model.running)

                        HStack {
                            TextField("Enqueue system-event text…", text: $model.systemEventText)
                            Button("Send") { Task { await model.sendSystemEvent() } }
                                .disabled(model.running || model.systemEventText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        Picker("Wake Mode", selection: $model.wakeMode) {
                            Text("Now").tag("now")
                            Text("Next Heartbeat").tag("next-heartbeat")
                        }
                        HStack {
                            TextField("Wake trigger text…", text: $model.wakeText)
                            Button("Wake") { Task { await model.sendWake() } }
                                .disabled(model.running || model.wakeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    } header: { HQSectionLabel { Text("Heartbeat, System Event & Wake") } }
                } else {
                    Section {
                        Label("Profiling, heartbeats, system-event, and wake require operator.admin scope.", systemImage: "lock.shield")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }

            case .commands:
                Section {
                    TextField("Search commands…", text: $model.commandSearch)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                Section {
                    if model.filteredCommands.isEmpty {
                        Text("No slash commands advertised.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.filteredCommands) { cmd in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(cmd.name).font(Font.hqSystem(.body, design: .monospaced).weight(.medium)).foregroundStyle(Color.hqTint)
                                    Spacer()
                                    Text(cmd.source).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                                }
                                if !cmd.description.isEmpty {
                                    Text(cmd.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                }
                                if let args = cmd.argsSummary {
                                    Text("Args: \(args)").font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Gateway Slash Commands (\(model.filteredCommands.count))") } }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadDiagnostics() }
        .task(id: model.tab) {
            guard model.tab == .lanes else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, model.tab == .lanes else { break }
                await model.refreshLanesAndVitals()
            }
        }
        .confirmationDialog("Write a V8 heap snapshot on the gateway host?", isPresented: $model.confirmHeapSnapshot, titleVisibility: .visible) {
            Button("Write Heap Snapshot", role: .destructive) { Task { await model.requestHeapSnapshot() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Taking a heap snapshot briefly pauses the gateway main event loop and writes a large snapshot file to disk.")
        }
    }
}

// MARK: - OpenClaw Live Terminal, Browser & Remote Desktop

@MainActor
enum OpenClawLiveWorkspaceScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawLiveWorkspaceModel(client: client, account: account)
        let page = MorePageController(title: "Terminal, Browser & Desktop", identifier: "openclaw.live-workspace.page", OpenClawLiveWorkspaceView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        page.onDisappear = { [weak model] in Task { await model?.releaseDesktopIfActive() } }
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
    var activeTerminalSession: OpenClawTerminalSessionModel?

    var browserRunning = false
    var browserStatusText = "Not checked"
    var activeBrowserModel: OpenClawBrowserControllerModel?

    // Desktop (`desktop.observe` / `launch` / `release`)
    var desktopSourceKind = "host" // host | node | environment
    var desktopNodes: [NamedTarget] = []
    var desktopWorkers: [NamedTarget] = []
    var selectedNodeId = ""
    var selectedWorkerId = ""
    var desktopControl = true
    var desktopWsPath: String?
    var desktopAuthMode: String?
    var desktopHasAudio = false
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
                    owner: RosterText.trimmed(s["owner"])
                )
            }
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
            let available = cs["available"]?.bool == true ? "Available" : "Ready"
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
            activeTerminalSession = OpenClawTerminalSessionModel(
                client: client,
                sessionId: sid,
                title: title,
                shell: res["shell"]?.string ?? "",
                cwd: res["cwd"]?.string ?? ""
            )
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func attachToTerminal(_ t: TerminalRow) {
        confirmTakeoverTerminal = nil
        activeTerminalSession = OpenClawTerminalSessionModel(
            client: client,
            sessionId: t.id,
            title: t.title,
            shell: t.shell,
            cwd: t.cwd
        )
    }

    func closeTerminal(_ t: TerminalRow) async {
        confirmCloseTerminal = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("terminal.close", params: .object(["sessionId": .string(t.id)]), timeout: .seconds(15))
            noticeMessage = "Closed terminal \(t.title)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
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

    func openInteractiveBrowser() {
        activeBrowserModel = OpenClawBrowserControllerModel(client: client, account: account)
    }

    // MARK: Desktop (`desktop.observe` / `launch` / auto `desktop.release`)

    func observeDesktop() async {
        guard isAdmin else { return }
        // Always release any active desktop lease BEFORE starting a new observe!
        await releaseDesktopIfActive()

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

        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("desktop.observe", params: params, timeout: .seconds(25))
            // SECURITY: Immediately clear password draft & NEVER log or store `vncPassword`!
            desktopPasswordDraft = ""
            desktopNeedsCredentials = false
            desktopAuthHint = nil
            desktopWsPath = RosterText.trimmed(res["wsPath"])
            desktopAuthMode = RosterText.trimmed(res["auth"])
            desktopHasAudio = res["audio"] != nil && res["audio"] != .null
            noticeMessage = "Remote desktop session ready (will auto-release on close/background)."
        } catch {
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

    func releaseDesktopIfActive() async {
        guard let wsPath = desktopWsPath else { return }
        desktopWsPath = nil
        desktopAuthMode = nil
        desktopHasAudio = false
        _ = try? await client.openClawNativeRequest("desktop.release", params: .object(["wsPath": .string(wsPath)]), timeout: .seconds(12))
    }

    func releaseDesktopExplicit() async {
        guard let wsPath = desktopWsPath else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("desktop.release", params: .object(["wsPath": .string(wsPath)]), timeout: .seconds(15))
            desktopWsPath = nil
            desktopAuthMode = nil
            desktopHasAudio = false
            noticeMessage = "Released desktop session."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }
}

struct OpenClawLiveWorkspaceView: View {
    @Bindable var model: OpenClawLiveWorkspaceModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawLiveWorkspaceModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }
            if let notice = model.noticeMessage {
                Section { Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen) }
            }
            if let err = model.errorMessage {
                Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
            }

            if !model.isAdmin {
                Section {
                    Label("Interactive Terminal, Managed Browser, and Remote Desktop require operator.admin scope.", systemImage: "lock.shield")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else {
                switch model.tab {
                case .terminal:
                    Section {
                        Button {
                            Task { await model.openNewTerminal() }
                        } label: {
                            Label("New Gateway Terminal", systemImage: "plus.rectangle.on.rectangle")
                                .font(Font.hq(.body))
                                .foregroundStyle(Color.hqTint)
                        }
                        .disabled(model.busy)
                    }
                    Section {
                        if model.terminals.isEmpty {
                            Text("No active terminal sessions on this OpenClaw gateway.")
                                .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        } else {
                            ForEach(model.terminals) { t in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(t.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        Text("\(t.shell) · \(t.cwd)").font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                                        if t.attached {
                                            Text("Attached by active operator").font(Font.hq(.caption2)).foregroundStyle(Color.hqOrange)
                                        }
                                    }
                                    Spacer()
                                    Button("Attach") { model.confirmTakeoverTerminal = t }
                                        .buttonStyle(.borderedProminent).font(Font.hq(.caption)).disabled(model.busy)
                                    Button("Close", role: .destructive) { model.confirmCloseTerminal = t }
                                        .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                                }
                            }
                        }
                    } header: { HQSectionLabel { Text("Gateway Terminals (\(model.terminals.count))") } }

                case .browser:
                    Section {
                        LabeledContent("Browser Status") {
                            Text(model.browserStatusText)
                                .font(Font.hq(.body))
                                .foregroundStyle(model.browserRunning ? Color.hqGreen : Color.hqLabel2)
                        }
                        if model.browserRunning {
                            Button("Open Interactive Live Browser…") {
                                model.openInteractiveBrowser()
                            }
                            .buttonStyle(.borderedProminent)
                            Button("Stop Managed Browser", role: .destructive) { Task { await model.toggleBrowser(start: false) } }
                                .disabled(model.busy)
                        } else {
                            Button("Start Managed Browser") { Task { await model.toggleBrowser(start: true) } }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.busy)
                        }
                    } header: { HQSectionLabel { Text("OpenClaw Managed Browser") } }

                case .desktop:
                    Section {
                        Picker("Source", selection: $model.desktopSourceKind) {
                            Text("Gateway Host").tag("host")
                            if !model.desktopNodes.isEmpty { Text("Companion Node").tag("node") }
                            if !model.desktopWorkers.isEmpty { Text("Cloud Worker").tag("environment") }
                        }
                        if model.desktopSourceKind == "node" && !model.desktopNodes.isEmpty {
                            Picker("Node", selection: $model.selectedNodeId) {
                                ForEach(model.desktopNodes) { n in Text(n.label).tag(n.id) }
                            }
                        } else if model.desktopSourceKind == "environment" && !model.desktopWorkers.isEmpty {
                            Picker("Worker", selection: $model.selectedWorkerId) {
                                ForEach(model.desktopWorkers) { w in Text(w.label).tag(w.id) }
                            }
                        }
                        Toggle("Interactive Control", isOn: $model.desktopControl)

                        if model.desktopNeedsCredentials && model.desktopSourceKind != "environment" {
                            if model.desktopAuthHint == "ard-account" {
                                TextField("Username", text: $model.desktopUsernameDraft)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                            }
                            SecureField("Desktop Password", text: $model.desktopPasswordDraft)
                        }

                        if let path = model.desktopWsPath {
                            LabeledContent("RFB Path") {
                                Text(path).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                            }
                            if let auth = model.desktopAuthMode { LabeledContent("Auth", value: auth) }
                            LabeledContent("Audio Stream", value: model.desktopHasAudio ? "Available (48 kHz PCM)" : "Unavailable")
                            if model.desktopSourceKind == "environment" {
                                HStack(spacing: 10) {
                                    Button("Launch Browser") { Task { await model.launchWorkerDesktopApp("browser") } }
                                        .buttonStyle(.bordered).font(Font.hq(.caption))
                                    Button("Launch Terminal") { Task { await model.launchWorkerDesktopApp("terminal") } }
                                        .buttonStyle(.bordered).font(Font.hq(.caption))
                                }
                            }
                            Button("Release Desktop Session", role: .destructive) { Task { await model.releaseDesktopExplicit() } }
                                .disabled(model.busy)
                        } else {
                            Button(model.busy ? "Connecting…" : "Start Remote Desktop Session") {
                                Task { await model.observeDesktop() }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy)
                        }
                        if let cs = model.computerStatusSummary {
                            LabeledContent("Computer Control", value: cs)
                        }
                    } header: { HQSectionLabel { Text("Remote Desktop (RFB)") } } footer: {
                        Text("Active desktop leases are automatically released when you leave this page or background Hermes HQ.")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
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
        .fullScreenCover(isPresented: Binding(get: { model.activeTerminalSession != nil }, set: { if !$0 { model.activeTerminalSession = nil } })) {
            if let session = model.activeTerminalSession {
                OpenClawInteractiveTerminalSheet(model: session) {
                    model.activeTerminalSession = nil
                    Task { await model.loadAll() }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(get: { model.activeBrowserModel != nil }, set: { if !$0 { model.activeBrowserModel = nil } })) {
            if let browser = model.activeBrowserModel {
                OpenClawInteractiveBrowserSheet(model: browser)
            }
        }
    }
}
