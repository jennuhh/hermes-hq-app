// OpenClaw-native Debug & Diagnostics Console (raw RPC caller, live event stream, lanes/heartbeat/presence,
// slash commands catalog), Session Workspace (Diff & GitHub PR, Companion, Branches/Fork/Rewind, Storage),
// and Terminal / Browser / Remote Desktop controls.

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
        case commands = "Commands"
        var id: String { rawValue }
    }

    struct EventRow: Identifiable, Hashable {
        var id: String
        var name: String
        var summary: String
    }

    struct LaneRow: Identifiable, Hashable {
        var id: String
        var active: Int
        var queued: Int
        var maxConcurrent: Int
        var draining: Bool
    }

    struct CommandRow: Identifiable, Hashable {
        var id: String
        var name: String
        var description: String
        var source: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private var streamTask: Task<Void, Never>?

    var tab: Tab = .rpc
    var rpcMethod = "health"
    var rpcParamsText = "{}"
    var rpcOutput = ""
    var running = false
    var errorMessage: String?

    var events: [EventRow] = []
    var lanes: [LaneRow] = []
    var workerCount = 0
    var heartbeatSummary = ""
    var presenceCount = 0
    var commands: [CommandRow] = []

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func start() {
        Task { await loadDiagnostics() }
        streamTask?.cancel()
        streamTask = Task { [weak self, client] in
            for await ev in client.events(matching: ["openclaw.raw_event"]) {
                guard let self, !Task.isCancelled else { return }
                let name = ev.payload["event"]?.string ?? "event"
                let summary = Self.compactJSON(ev.payload["payload"])
                self.events.insert(EventRow(id: UUID().uuidString, name: name, summary: summary), at: 0)
                if self.events.count > 100 { self.events.removeLast(self.events.count - 100) }
            }
        }
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
    }

    func loadDiagnostics() async {
        if let raw = try? await client.call("openclaw.debug.events", .object([:]), timeout: .seconds(10)) {
            events = (raw["events"]?.array ?? []).reversed().enumerated().map { idx, item in
                EventRow(
                    id: "\(idx)-\(item["ts"]?.double ?? 0)",
                    name: item["event"]?.string ?? "event",
                    summary: Self.compactJSON(item["payload"])
                )
            }
        }
        if let ln = try? await client.call("diagnostics.lanes", .object([:]), timeout: .seconds(15)) {
            workerCount = ln["workerCount"]?.int ?? 0
            lanes = (ln["lanes"]?.array ?? []).compactMap { l in
                guard let name = l["lane"]?.string else { return nil }
                return LaneRow(
                    id: name,
                    active: l["activeCount"]?.int ?? 0,
                    queued: l["queuedCount"]?.int ?? 0,
                    maxConcurrent: l["maxConcurrent"]?.int ?? 1,
                    draining: l["draining"]?.bool ?? false
                )
            }
        }
        if let hb = try? await client.call("last-heartbeat", .object([:]), timeout: .seconds(10)) {
            let st = hb["status"]?.string ?? "none"
            let ms = hb["durationMs"]?.int.map { " (\($0) ms)" } ?? ""
            heartbeatSummary = "\(st)\(ms)"
        }
        if let pres = try? await client.call("system-presence", .object([:]), timeout: .seconds(10)) {
            presenceCount = pres.array?.count ?? 0
        }
        if let cmds = try? await client.call("commands.list", .object([:]), timeout: .seconds(15)) {
            commands = (cmds["commands"]?.array ?? []).compactMap { c in
                guard let name = c["name"]?.string else { return nil }
                return CommandRow(
                    id: name,
                    name: "/\(name)",
                    description: c["description"]?.string ?? "",
                    source: c["source"]?.string ?? "native"
                )
            }
        }
    }

    func invokeRPC() async {
        let method = rpcMethod.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !method.isEmpty else { return }
        running = true; errorMessage = nil; defer { running = false }
        let params: JSONValue
        if let data = rpcParamsText.data(using: .utf8), let parsed = try? JSONValue.parse(data) {
            params = parsed
        } else {
            errorMessage = "Invalid JSON in params."
            return
        }
        do {
            let res = try await client.call(method, params, timeout: .seconds(30))
            rpcOutput = Self.prettyJSON(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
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
            if let err = model.errorMessage {
                Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
            }

            switch model.tab {
            case .rpc:
                Section {
                    TextField("RPC method (e.g. health, status, models.list)", text: $model.rpcMethod)
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextEditor(text: $model.rpcParamsText)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .frame(minHeight: 80)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button(model.running ? "Calling…" : "Call Gateway RPC") {
                        Task { await model.invokeRPC() }
                    }
                    .disabled(model.running || model.rpcMethod.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: { HQSectionLabel { Text("Manual RPC Caller") } }

                if !model.rpcOutput.isEmpty {
                    Section {
                        Text(model.rpcOutput)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel)
                            .textSelection(.enabled)
                        Button("Copy Response") { UIPasteboard.general.string = model.rpcOutput }
                            .font(Font.hq(.footnote))
                    } header: { HQSectionLabel { Text("Response") } }
                }

            case .events:
                Section {
                    if model.events.isEmpty {
                        Text("No gateway events received yet.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.events) { ev in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ev.name).font(Font.hqSystem(.caption, design: .monospaced).weight(.semibold)).foregroundStyle(Color.hqTint)
                                Text(ev.summary).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2).lineLimit(3)
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Live Event Stream (\(model.events.count))") } }

            case .lanes:
                Section {
                    if !model.heartbeatSummary.isEmpty { LabeledContent("Last Heartbeat", value: model.heartbeatSummary) }
                    LabeledContent("Active Connections", value: "\(model.presenceCount)")
                    LabeledContent("Workers", value: "\(model.workerCount)")
                } header: { HQSectionLabel { Text("Gateway Vitals") } }

                Section {
                    if model.lanes.isEmpty {
                        Text("No command lanes reported.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.lanes) { lane in
                            HStack {
                                Text(lane.id).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text("\(lane.active)/\(lane.maxConcurrent) active · \(lane.queued) queued")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(lane.queued > 0 ? Color.hqOrange : Color.hqLabel2)
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Command Lanes") } }

            case .commands:
                Section {
                    if model.commands.isEmpty {
                        Text("No slash commands advertised.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.commands) { cmd in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(cmd.name).font(Font.hqSystem(.body, design: .monospaced).weight(.medium)).foregroundStyle(Color.hqTint)
                                    Spacer()
                                    Text(cmd.source).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                                }
                                if !cmd.description.isEmpty {
                                    Text(cmd.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Gateway Slash Commands (\(model.commands.count))") } }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadDiagnostics() }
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
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .terminal
    var terminals: [TerminalRow] = []
    var attachedTitle = ""
    var attachedBuffer = ""
    var showingBuffer = false

    var browserRunning = false
    var browserStatusText = "Not checked"
    var desktopWsPath: String?
    var desktopAuthMode: String?
    var desktopHasAudio = false

    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func loadAll() async {
        errorMessage = nil
        if let res = try? await client.call("terminal.list", .object([:]), timeout: .seconds(15)) {
            terminals = (res["sessions"]?.array ?? []).compactMap { s in
                guard let id = s["sessionId"]?.string else { return nil }
                return TerminalRow(
                    id: id,
                    title: s["title"]?.string ?? id,
                    shell: s["shell"]?.string ?? "sh",
                    cwd: s["cwd"]?.string ?? "",
                    attached: s["attached"]?.bool ?? false
                )
            }
        }
        if let br = try? await client.call("browser.request", .object(["method": .string("GET"), "path": .string("/")]), timeout: .seconds(10)) {
            browserRunning = br["running"]?.bool ?? false
            browserStatusText = browserRunning ? "Running" : "Stopped"
        }
    }

    func attachTerminal(_ t: TerminalRow) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("terminal.attach", .object(["sessionId": .string(t.id)]), timeout: .seconds(15))
            attachedTitle = t.title
            attachedBuffer = res["buffer"]?.string ?? "(empty buffer)"
            showingBuffer = true
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func closeTerminal(_ t: TerminalRow) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("terminal.close", .object(["sessionId": .string(t.id)]), timeout: .seconds(15))
            noticeMessage = "Closed terminal \(t.title)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func toggleBrowser(start: Bool) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("browser.request", .object([
                "method": .string("POST"),
                "path": .string(start ? "/start" : "/stop"),
            ]), timeout: .seconds(25))
            browserRunning = start
            browserStatusText = start ? "Running" : "Stopped"
            noticeMessage = start ? "Started OpenClaw browser." : "Stopped OpenClaw browser."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func observeDesktop() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("desktop.observe", .object([
                "source": .object(["kind": .string("host")]),
                "control": .bool(true),
            ]), timeout: .seconds(25))
            desktopWsPath = res["wsPath"]?.string
            desktopAuthMode = res["auth"]?.string
            desktopHasAudio = res["audio"] != nil
            noticeMessage = "Host desktop RFB session ready."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func releaseDesktop() async {
        guard let wsPath = desktopWsPath else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("desktop.release", .object(["wsPath": .string(wsPath)]), timeout: .seconds(15))
            desktopWsPath = nil
            noticeMessage = "Released desktop session."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }
}

struct OpenClawLiveWorkspaceView: View {
    @Bindable var model: OpenClawLiveWorkspaceModel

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

            switch model.tab {
            case .terminal:
                Section {
                    if model.terminals.isEmpty {
                        Text("No active terminal sessions on this OpenClaw gateway.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.terminals) { t in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(t.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Text("\(t.shell) · \(t.cwd)").font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                                }
                                Spacer()
                                Button("View") { Task { await model.attachTerminal(t) } }.font(Font.hq(.caption)).disabled(model.busy)
                                Button("Close", role: .destructive) { Task { await model.closeTerminal(t) } }.font(Font.hq(.caption)).disabled(model.busy)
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
                        Button("Stop Managed Browser", role: .destructive) { Task { await model.toggleBrowser(start: false) } }
                            .disabled(model.busy)
                    } else {
                        Button("Start Managed Browser") { Task { await model.toggleBrowser(start: true) } }
                            .disabled(model.busy)
                    }
                } header: { HQSectionLabel { Text("OpenClaw Managed Browser") } }

            case .desktop:
                Section {
                    if let path = model.desktopWsPath {
                        LabeledContent("RFB Path", value: path)
                        if let auth = model.desktopAuthMode { LabeledContent("Auth", value: auth) }
                        LabeledContent("Audio Stream", value: model.desktopHasAudio ? "Available (48 kHz PCM)" : "Unavailable")
                        Button("Release Desktop Session", role: .destructive) { Task { await model.releaseDesktop() } }
                            .disabled(model.busy)
                    } else {
                        Text("Start an RFB remote desktop observation session on your OpenClaw host.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        Button(model.busy ? "Connecting…" : "Start Host Desktop Session") {
                            Task { await model.observeDesktop() }
                        }
                        .disabled(model.busy)
                    }
                } header: { HQSectionLabel { Text("Remote Desktop (RFB / noVNC)") } }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .sheet(isPresented: $model.showingBuffer) {
            NavigationStack {
                ScrollView {
                    Text(model.attachedBuffer)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(model.attachedTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showingBuffer = false } } }
            }
        }
    }
}
