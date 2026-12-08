// OpenClaw-native Gateway Status & Maintenance: Health/Status (`health`, `status`, `usage.status`),
// Paired Devices & Connected Nodes (`device.pair.*`, `node.list`), Updates (`update.status`, `update.run`),
// and Live Gateway Logs (`logs.tail`).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawGatewayControlScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, initialTab: OpenClawGatewayControlModel.Tab = .status) -> UIViewController {
        let model = OpenClawGatewayControlModel(client: client, account: account, initialTab: initialTab)
        let page = MorePageController(title: "Status & Maintenance", identifier: "openclaw.status.page", OpenClawGatewayControlView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawGatewayControlModel {
    enum Tab: String, CaseIterable, Identifiable {
        case status = "Status"
        case devices = "Devices"
        case updates = "Updates"
        case logs = "Logs"
        var id: String { rawValue }
    }

    struct PendingDevice: Identifiable, Hashable {
        var id: String
        var displayName: String
        var platform: String?
        var remoteIp: String?
    }

    struct PairedDevice: Identifiable, Hashable {
        var id: String
        var label: String
        var platform: String?
        var connected: Bool
    }

    struct NodeRow: Identifiable, Hashable {
        var id: String
        var name: String
        var platform: String
        var version: String?
        var connected: Bool
        var capsCount: Int
        var commandsCount: Int
    }

    struct ProviderWindow: Identifiable, Hashable {
        var id: String
        var displayName: String
        var plan: String?
        var error: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Status
    var runtimeVersion = ""
    var healthOk = false
    var activeSessions = 0
    var defaultModel: String?
    var channelSummary: [String] = []
    var degradedPlugins: [String] = []
    var providerWindows: [ProviderWindow] = []

    // Devices & Nodes
    var pendingDevices: [PendingDevice] = []
    var pairedDevices: [PairedDevice] = []
    var pendingNodes: [PendingDevice] = []
    var nodes: [NodeRow] = []
    var renamingDevice: PairedDevice?
    var renameDraft = ""
    var generatedSetupCode: String?
    var generatedQRImage: UIImage?
    var showingSetupQR = false

    // Updates
    var currentVersion = ""
    var latestVersion: String?
    var updateChannel: String?
    var commitsBehind: Int?
    var updateAvailable = false

    // Logs
    var logLines: [String] = []
    var logFile = ""
    var logFilter = "ALL"

    init(client: any GatewayClient, account: GatewayAccount, initialTab: Tab = .status) {
        self.client = client
        self.account = account
        self.tab = initialTab
    }

    func loadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        if let st = try? await client.call("status", .object(["includeChannelSummary": .bool(true)]), timeout: .seconds(15)) {
            runtimeVersion = st["runtimeVersion"]?.string ?? runtimeVersion
            activeSessions = st["sessions"]?["count"]?.int ?? activeSessions
            defaultModel = st["sessions"]?["defaults"]?["model"]?.string
            channelSummary = st["channelSummary"]?.array?.compactMap(\.string) ?? []
            degradedPlugins = (st["degradedPlugins"]?.array ?? []).compactMap { p in
                guard let id = p["pluginId"]?.string else { return nil }
                return "\(id): \(p["state"]?.string ?? "degraded")"
            }
        }

        if let h = try? await client.call("health", .object(["probe": .bool(false)]), timeout: .seconds(15)) {
            healthOk = h["ok"]?.bool ?? true
        }

        if let usage = try? await client.call("usage.status", .object([:]), timeout: .seconds(15)) {
            providerWindows = (usage["providers"]?.array ?? []).compactMap { p in
                guard let id = p["provider"]?.string else { return nil }
                return ProviderWindow(
                    id: id,
                    displayName: p["displayName"]?.string ?? id.capitalized,
                    plan: p["plan"]?.string,
                    error: p["error"]?.string
                )
            }
        }

        if let dev = try? await client.call("device.pair.list", .object([:]), timeout: .seconds(15)) {
            pendingDevices = (dev["pending"]?.array ?? []).compactMap { p in
                guard let id = p["requestId"]?.string ?? p["id"]?.string else { return nil }
                return PendingDevice(
                    id: id,
                    displayName: p["displayName"]?.string ?? p["clientId"]?.string ?? id,
                    platform: p["platform"]?.string,
                    remoteIp: p["remoteIp"]?.string
                )
            }
            pairedDevices = (dev["paired"]?.array ?? []).compactMap { d in
                guard let id = d["deviceId"]?.string ?? d["id"]?.string else { return nil }
                return PairedDevice(
                    id: id,
                    label: d["label"]?.string ?? d["displayName"]?.string ?? id,
                    platform: d["platform"]?.string,
                    connected: d["connected"]?.bool ?? false
                )
            }
        }

        if let np = try? await client.call("node.pair.list", .object([:]), timeout: .seconds(15)) {
            pendingNodes = (np["pending"]?.array ?? []).compactMap { p in
                guard let id = p["requestId"]?.string else { return nil }
                return PendingDevice(
                    id: id,
                    displayName: p["displayName"]?.string ?? p["nodeId"]?.string ?? id,
                    platform: p["platform"]?.string,
                    remoteIp: p["remoteIp"]?.string
                )
            }
        }

        if let nl = try? await client.call("node.list", .object([:]), timeout: .seconds(15)) {
            nodes = (nl["nodes"]?.array ?? []).compactMap { n in
                guard let id = n["nodeId"]?.string else { return nil }
                return NodeRow(
                    id: id,
                    name: n["displayName"]?.string ?? id,
                    platform: n["platform"]?.string ?? "unknown",
                    version: n["version"]?.string ?? n["coreVersion"]?.string,
                    connected: n["connected"]?.bool ?? false,
                    capsCount: n["caps"]?.array?.count ?? 0,
                    commandsCount: n["commands"]?.array?.count ?? 0
                )
            }
        }

        if let up = try? await client.call("update.status", .object([:]), timeout: .seconds(15)) {
            updateChannel = up["effectiveChannel"]?.string ?? up["schedule"]?["channel"]?.string
            if let avail = up["updateAvailable"]?.object {
                updateAvailable = true
                currentVersion = avail["currentVersion"]?.string ?? runtimeVersion
                latestVersion = avail["latestVersion"]?.string
                commitsBehind = avail["commitsBehind"]?.int
            } else {
                updateAvailable = false
                currentVersion = runtimeVersion
                latestVersion = nil
                commitsBehind = nil
            }
        }

        await loadLogs()
    }

    func loadLogs() async {
        do {
            let tail = try await client.call("logs.tail", .object(["limit": .number(300)]), timeout: .seconds(15))
            logFile = tail["file"]?.string ?? "openclaw-gateway.log"
            logLines = tail["lines"]?.array?.compactMap(\.string) ?? []
        } catch {
            if tab == .logs { errorMessage = OpenClawErrors.message(for: error) }
        }
    }

    var filteredLogs: [String] {
        switch logFilter {
        case "ERROR":
            return logLines.filter { let u = $0.uppercased(); return u.contains("ERROR") || u.contains("FATAL") || u.contains("ERR ") }
        case "WARN":
            return logLines.filter { let u = $0.uppercased(); return u.contains("WARN") || u.contains("ERROR") }
        default:
            return logLines
        }
    }

    func approveDevice(_ d: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("device.pair.approve", .object(["requestId": .string(d.id)]), timeout: .seconds(15))
            noticeMessage = "Approved \(d.displayName)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func rejectDevice(_ d: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("device.pair.reject", .object(["requestId": .string(d.id)]), timeout: .seconds(15))
            noticeMessage = "Rejected \(d.displayName)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeDevice(_ d: PairedDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("device.pair.remove", .object(["deviceId": .string(d.id)]), timeout: .seconds(15))
            noticeMessage = "Removed \(d.label)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func renameDevice(_ d: PairedDevice, to label: String) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("device.pair.rename", .object([
                "deviceId": .string(d.id),
                "label": .string(label),
            ]), timeout: .seconds(15))
            renamingDevice = nil
            noticeMessage = "Renamed device to \(label)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func runUpdate() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("update.run", .object([:]), timeout: .seconds(60))
            noticeMessage = res["message"]?.string ?? res["acknowledgement"]?.string ?? "OpenClaw update started."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func holdUpdate() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("update.hold", .object([:]), timeout: .seconds(15))
            noticeMessage = "Postponed scheduled OpenClaw update."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func approveNode(_ n: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("node.pair.approve", .object(["requestId": .string(n.id)]), timeout: .seconds(15))
            noticeMessage = "Approved node \(n.displayName)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func rejectNode(_ n: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("node.pair.reject", .object(["requestId": .string(n.id)]), timeout: .seconds(15))
            noticeMessage = "Rejected node \(n.displayName)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeNode(_ n: NodeRow) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("node.pair.remove", .object(["nodeId": .string(n.id)]), timeout: .seconds(15))
            noticeMessage = "Removed node \(n.name)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func rotateDeviceToken(_ d: PairedDevice) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("device.token.rotate", .object([
                "deviceId": .string(d.id),
                "role": .string("operator"),
            ]), timeout: .seconds(15))
            noticeMessage = "Rotated token for \(d.label)."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func generateSetupCode() async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("device.pair.setupCode", .object(["includeQr": .bool(true)]), timeout: .seconds(15))
            generatedSetupCode = res["setupCode"]?.string
            if let dataUrl = res["qrDataUrl"]?.string {
                generatedQRImage = OpenClawChannelsModel.decodeDataURLImage(dataUrl)
            } else {
                generatedQRImage = nil
            }
            showingSetupQR = true
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }
}

struct OpenClawGatewayControlView: View {
    @Bindable var model: OpenClawGatewayControlModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawGatewayControlModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }

            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            switch model.tab {
            case .status: statusTab
            case .devices: devicesTab
            case .updates: updatesTab
            case .logs: logsTab
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .sheet(item: $model.renamingDevice) { device in
            NavigationStack {
                Form {
                    TextField("Device Name", text: $model.renameDraft)
                        .font(Font.hq(.body))
                }
                .hqGroupedPage()
                .navigationTitle("Rename Device")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.renamingDevice = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let name = model.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !name.isEmpty else { return }
                            Task { await model.renameDevice(device, to: name) }
                        }
                        .disabled(model.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                    }
                }
            }
        }
        .sheet(isPresented: $model.showingSetupQR) {
            NavigationStack {
                VStack(spacing: 16) {
                    if let img = model.generatedQRImage {
                        Image(uiImage: img)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 240, height: 240)
                            .padding(12)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                    }
                    if let code = model.generatedSetupCode {
                        Text(code)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(3)
                            .textSelection(.enabled)
                        Button("Copy Setup Code") { UIPasteboard.general.string = code }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.hqGroupedPage)
                .navigationTitle("Pair Another Device")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showingSetupQR = false } } }
            }
        }
    }

    @ViewBuilder
    private var statusTab: some View {
        Section {
            LabeledContent("Health") {
                Text(model.healthOk ? "Healthy" : (model.loading ? "Checking…" : "Unavailable"))
                    .font(Font.hq(.body))
                    .foregroundStyle(model.healthOk ? Color.hqGreen : Color.hqOrange)
            }
            if !model.runtimeVersion.isEmpty {
                LabeledContent("OpenClaw Version") {
                    Text(model.runtimeVersion).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
            LabeledContent("Active Sessions") {
                Text("\(model.activeSessions)").font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
            }
            if let defModel = model.defaultModel, !defModel.isEmpty {
                LabeledContent("Default Model") {
                    Text(defModel).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
        } header: {
            HQSectionLabel { Text("OpenClaw Gateway") }
        }

        if !model.channelSummary.isEmpty {
            Section {
                ForEach(model.channelSummary, id: \.self) { line in
                    Text(line).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                }
            } header: {
                HQSectionLabel { Text("Channel Summary") }
            }
        }

        if !model.providerWindows.isEmpty {
            Section {
                ForEach(model.providerWindows) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.displayName).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                            if let err = p.error, !err.isEmpty {
                                Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                            }
                        }
                        Spacer()
                        if let plan = p.plan, !plan.isEmpty {
                            Text(plan).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Model Providers") }
            }
        }

        if !model.degradedPlugins.isEmpty {
            Section {
                ForEach(model.degradedPlugins, id: \.self) { p in
                    Text(p).font(Font.hq(.footnote)).foregroundStyle(Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("Degraded Plugins") }
            }
        }
    }

    @ViewBuilder
    private var devicesTab: some View {
        if !model.pendingDevices.isEmpty {
            Section {
                ForEach(model.pendingDevices) { dev in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(dev.displayName).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                        let detail = [dev.platform, dev.remoteIp].compactMap { $0 }.joined(separator: " · ")
                        if !detail.isEmpty {
                            Text(detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        HStack(spacing: 10) {
                            Button("Approve") { Task { await model.approveDevice(dev) } }
                                .buttonStyle(.borderedProminent).disabled(model.busy)
                            Button("Reject", role: .destructive) { Task { await model.rejectDevice(dev) } }
                                .buttonStyle(.bordered).disabled(model.busy)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                HQSectionLabel { Text("Pending Pairing Requests") }
            }
        }

        Section {
            Button {
                Task { await model.generateSetupCode() }
            } label: {
                Label("Generate Setup QR Code to Pair Another Device…", systemImage: "qrcode")
                    .font(Font.hq(.body))
                    .foregroundStyle(Color.hqTint)
            }
            .disabled(model.busy)
        }

        if !model.pendingNodes.isEmpty {
            Section {
                ForEach(model.pendingNodes) { node in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(node.displayName).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                        HStack(spacing: 10) {
                            Button("Approve") { Task { await model.approveNode(node) } }
                                .buttonStyle(.borderedProminent).disabled(model.busy)
                            Button("Reject", role: .destructive) { Task { await model.rejectNode(node) } }
                                .buttonStyle(.bordered).disabled(model.busy)
                        }
                    }
                }
            } header: { HQSectionLabel { Text("Pending Node Pairing") } }
        }

        Section {
            if model.pairedDevices.isEmpty {
                Text("No paired devices listed.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.pairedDevices) { dev in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dev.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                            Text([dev.platform, dev.connected ? "Connected" : "Offline"].compactMap { $0 }.joined(separator: " · "))
                                .font(Font.hq(.caption))
                                .foregroundStyle(dev.connected ? Color.hqGreen : Color.hqLabel2)
                        }
                        Spacer()
                        Button("Rotate") { Task { await model.rotateDeviceToken(dev) } }
                            .font(Font.hq(.caption)).disabled(model.busy)
                        Button("Rename") {
                            model.renameDraft = dev.label
                            model.renamingDevice = dev
                        }
                        .font(Font.hq(.caption))
                        Button("Remove", role: .destructive) { Task { await model.removeDevice(dev) } }
                            .font(Font.hq(.caption))
                            .disabled(model.busy)
                    }
                }
            }
        } header: {
            HQSectionLabel { Text("Paired Devices (\(model.pairedDevices.count))") }
        }

        Section {
            if model.nodes.isEmpty {
                Text("No companion nodes connected.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.nodes) { node in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(node.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(node.connected ? "Online" : "Offline")
                                    .font(Font.hq(.caption).weight(.medium))
                                    .foregroundStyle(node.connected ? Color.hqGreen : Color.hqLabel3)
                            }
                            Text("\(node.platform)" + (node.version.map { " · v\($0)" } ?? "") + " · \(node.capsCount) caps · \(node.commandsCount) cmds")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                        Button("Remove", role: .destructive) { Task { await model.removeNode(node) } }
                            .font(Font.hq(.caption)).disabled(model.busy)
                    }
                }
            }
        } header: {
            HQSectionLabel { Text("Connected Nodes (\(model.nodes.count))") }
        }
    }

    @ViewBuilder
    private var updatesTab: some View {
        Section {
            LabeledContent("Current Version") {
                Text(model.currentVersion.isEmpty ? "Unknown" : model.currentVersion)
                    .font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
            }
            if let ch = model.updateChannel {
                LabeledContent("Channel") {
                    Text(ch).font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
                }
            }
            if model.updateAvailable {
                LabeledContent("Available") {
                    Text(model.latestVersion ?? "Update ready")
                        .font(Font.hq(.body).weight(.medium))
                        .foregroundStyle(Color.hqGreen)
                }
                if let behind = model.commitsBehind, behind > 0 {
                    LabeledContent("Commits Behind") {
                        Text("\(behind)").font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
                    }
                }
                Button(model.busy ? "Updating…" : "Update OpenClaw Gateway") {
                    Task { await model.runUpdate() }
                }
                .disabled(model.busy)
                Button("Hold Scheduled Update") {
                    Task { await model.holdUpdate() }
                }
                .disabled(model.busy)
            } else {
                Text("OpenClaw is up to date.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqGreen)
            }
        } header: {
            HQSectionLabel { Text("Gateway Updates") }
        }
    }

    @ViewBuilder
    private var logsTab: some View {
        Section {
            HQSegmentedPicker("Level", options: [("All", "ALL"), ("Warnings", "WARN"), ("Errors", "ERROR")], selection: $model.logFilter)
                .labelsHidden()
            if !model.filteredLogs.isEmpty {
                Button("Copy Filtered Logs") {
                    UIPasteboard.general.string = model.filteredLogs.joined(separator: "\n")
                    model.noticeMessage = "Copied \(model.filteredLogs.count) log lines."
                }
                .font(Font.hq(.footnote))
            }
        }
        Section {
            if model.filteredLogs.isEmpty {
                Text("No matching log lines.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(Array(model.filteredLogs.suffix(150).enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(lineColor(line))
                        .textSelection(.enabled)
                }
            }
        } header: {
            HQSectionLabel { Text(model.logFile.isEmpty ? "Recent Logs" : model.logFile) }
        }
    }

    private func lineColor(_ line: String) -> Color {
        let up = line.uppercased()
        if up.contains("ERROR") || up.contains("FATAL") { return Color.hqRed }
        if up.contains("WARN") { return Color.hqOrange }
        return Color.hqLabel
    }
}
