// OpenClaw-native Gateway Control & Maintenance:
// - Status & Connection Vitals (`status`, `health`, live RTT `last-heartbeat` ping monitor, `system.info` event loop/memory, `usage.status` windows)
// - Paired Devices & Connected Nodes (`device.pair.*` with `operatorLabel`, `tokens[]`, safe self-rotation, QR setup with `bootstrapProfile`, `node.list`/`describe`/`rename`/`pair.*`, live WS)
// - Updates (`update.status` + `refreshCheckout`, `update.run`/`hold` strict `ok` checks, campaign countdown, policy editor, `update.runs.{list,get}`, `update.report`, admin-gated)
// - Live Structured Logs (2s cursor-tailing `logs.tail`, 2000-line ring, tslog JSON/ANSI parser, 6 severity chips, search, follow-tail, export).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawGatewayControlScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, initialTab: OpenClawGatewayControlModel.Tab = .status) -> UIViewController {
        let model = OpenClawGatewayControlModel(client: client, account: account, initialTab: initialTab)
        let page = MorePageController(title: "Devices & Status", identifier: "openclaw.status.page", OpenClawGatewayControlView(model: model))
        model.host = page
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
        /// The tab's name on the page (the health view is "Gateway", as on OpenClaw's own page).
        var title: String { self == .status ? "Gateway" : rawValue }
    }

    struct PendingDevice: Identifiable, Hashable {
        var id: String
        var displayName: String
        var platform: String?
        var remoteIp: String?
        var deviceId: String? = nil
        var requestedAtMs: Int? = nil
        var roles: [String] = []
        var scopes: [String] = []
        var isRepair = false
        var isNode = false
    }

    /// A machine's load, memory and disk, as `node.list` and `system.info` report them.
    struct HostStats: Hashable {
        var cpuCount: Int
        var load: Double?
        var memoryTotal: Double
        var memoryFree: Double
        var diskTotal: Double?
        var diskAvailable: Double?

        var loadFraction: Double? {
            guard let load, cpuCount > 0 else { return nil }
            return load / Double(cpuCount)
        }
        var memoryFraction: Double? { memoryTotal > 0 ? (memoryTotal - memoryFree) / memoryTotal : nil }
        var diskFraction: Double? {
            guard let diskTotal, let diskAvailable, diskTotal > 0 else { return nil }
            return 1 - diskAvailable / diskTotal
        }
    }

    /// One live connection from `system-presence`.
    struct PresenceRow: Hashable {
        var deviceId: String?
        var instanceId: String?
        var mode: String?
        var host: String?
        var platform: String?
        var deviceFamily: String?
        var modelIdentifier: String?
        var version: String?
        var lastInputSeconds: Int?
        var ts: Int?
    }

    /// One machine on the Devices list: its pairing record and its node, matched by id (either may be missing).
    struct DeviceEntry: Identifiable, Hashable {
        var id: String
        var name: String
        var device: PairedDevice?
        var node: NodeRow?
        var platform: String?
        var deviceFamily: String?
        var modelIdentifier: String?
        var version: String?
        var remoteIp: String?
        var roles: [String]
        var connected: Bool
        var autoApproved: Bool
        var lastSeenAtMs: Int?
        var approvedAtMs: Int?
        var lastInputSeconds: Int?
        var groupKey: String

        var isSelf: Bool { device?.isSelf ?? false }
    }

    /// The newest pairing of a machine, and the older pairings of the same machine under it.
    struct DeviceGroup: Identifiable, Hashable {
        var id: String
        var name: String
        var primary: DeviceEntry
        var duplicates: [DeviceEntry]
    }

    struct HostDisk: Hashable {
        var path: String?
        var total: Double
        var available: Double
    }

    /// The gateway's own machine, from `system.info`.
    struct GatewayHost: Hashable {
        var machineName: String?
        var hostname: String?
        var osLabel: String?
        var arch: String?
        var nodeVersion: String?
        var uptimeMs: Int?
        var lanAddress: String?
        var stats: HostStats?
        var disks: [HostDisk] = []
    }

    struct UpdateStep: Identifiable, Hashable {
        var id: String
        var name: String
        var status: String
        var detail: String?
    }

    /// The newest update run in full, from `update.runs.get`.
    struct UpdateRunDetail: Hashable {
        var id: String
        var status: String
        var phase: String?
        var steps: [UpdateStep]
        var serviceRunning: Bool?
        var pluginsOk: Bool?
        var channelsReady: Bool?
        var targetVersion: String?
        var startedAtMs: Int?
        var reason: String?
    }

    struct PairedDevice: Identifiable, Hashable {
        var id: String
        var label: String
        var platform: String?
        var remoteIp: String?
        var connected: Bool
        var isSelf: Bool
        var tokens: [OpenClawDevicesUpdatesSupport.DeviceTokenRow]
        var roles: [String] = []
        var scopes: [String] = []
        var displayName: String? = nil
        var operatorLabel: String? = nil
        var clientId: String? = nil
        var clientMode: String? = nil
        var deviceFamily: String? = nil
        var modelIdentifier: String? = nil
        var version: String? = nil
        var approvedVia: String? = nil
        var lastSeenAtMs: Int? = nil
        var approvedAtMs: Int? = nil
    }

    struct NodeRow: Identifiable, Hashable {
        var id: String
        var name: String
        var platform: String
        var version: String?
        var connected: Bool
        var caps: [String]
        var commands: [String]
        var hostStatsSummary: String?
        var workerSlotsSummary: String?
        var hostStats: HostStats? = nil
        var paired = false
        var displayName: String? = nil
        var clientId: String? = nil
        var clientMode: String? = nil
        var deviceFamily: String? = nil
        var modelIdentifier: String? = nil
        var remoteIp: String? = nil
        var lastSeenAtMs: Int? = nil
        var connectedAtMs: Int? = nil
        var approvedAtMs: Int? = nil
    }

    struct UsageWindowItem: Identifiable, Hashable {
        var id: String
        var label: String
        var usedPercent: Double
        var resetAt: String?
    }

    struct ProviderWindow: Identifiable, Hashable {
        var id: String
        var displayName: String
        var plan: String?
        var error: String?
        var windows: [UsageWindowItem]
    }

    struct UpdateCommit: Identifiable, Hashable {
        var id: String { sha }
        var sha: String
        var subject: String
    }

    struct UpdateRunRow: Identifiable, Hashable {
        var id: String
        var status: String
        var mode: String?
        var startedAtMs: Int?
        var summary: String?
        var targetVersion: String? = nil
        var finishedAtMs: Int? = nil
    }

    struct UpdateReportPreview: Identifiable, Hashable {
        var id: String { attemptId }
        var attemptId: String
        var title: String
        var body: String
        var previewDigest: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    /// The page this model draws on, for pushing Approvals and a desktop from the Devices list.
    @ObservationIgnored weak var host: UIViewController?

    var tab: Tab
    var handshake: OpenClawHandshakeInfo?
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Status & Vitals
    var runtimeVersion = ""
    var healthOk = false
    var activeSessions = 0
    var defaultModel: String?
    var channelSummary: [String] = []
    var degradedPlugins: [String] = []
    var statusWarnings: [String] = []
    var eventLoopSummary: String?
    var processMemorySummary: String?
    var usageRefreshing = false
    var providerWindows: [ProviderWindow] = []
    var latencySamplesMs: [Double] = []
    var pingMonitorActive = false
    var gatewayHost: GatewayHost?
    var gatewayCpuRatio: Double?
    var hostCpuUtilization: Double?
    var heapBytes: Double?
    var rssBytes: Double?
    var delayP99Ms: Double?
    var delayMaxMs: Double?
    var cpuHistory: [Double] = []
    var heapHistory: [Double] = []
    var delayHistory: [Double] = []

    // Devices & Nodes
    var pendingDevices: [PendingDevice] = []
    var pairedDevices: [PairedDevice] = []
    var pendingNodes: [PendingDevice] = []
    var nodes: [NodeRow] = []
    var presenceCount = 0
    var presence: [PresenceRow] = []
    var deviceGroups: [DeviceGroup] = []
    var selectedEntry: DeviceEntry?
    var renamingDevice: PairedDevice?
    var renamingNode: NodeRow?
    var renameDraft = ""

    // Setup Code QR Sheet
    var showingSetupQR = false
    var setupProfile: OpenClawDevicesUpdatesSupport.SetupProfile = .limited
    var setupPreferRemoteUrl = false
    var generatedSetupId: String?
    var generatedSetupCode: String?
    var generatedJoinUrl: String?
    var generatedQRImage: UIImage?
    var setupExpiresAtMs: Int?
    var setupAccessDowngraded = false
    var setupStatus: OpenClawDevicesUpdatesSupport.SetupStatusState?

    // Updates (admin-gated)
    var currentVersion = ""
    var latestVersion: String?
    var updateChannel = "stable"
    var updateAutoEnabled = false
    var updateCheckOnStart = true
    var configBaseHash: String?
    var installKind: String?
    var gitStatusSummary: String?
    var gitUpstreamRef: String?
    var gitUpstreamSha: String?
    var commitsBehind: Int?
    var updateCommits: [UpdateCommit] = []
    var updateAvailable = false
    var campaignState: String?
    var campaignApplyAtMs: Int?
    var hasDeferrableCampaign = false
    var updateRuns: [UpdateRunRow] = []
    var latestRun: UpdateRunDetail?
    var confirmRunUpdate = false
    var updateReportPreview: UpdateReportPreview?

    // Logs (2s cursor-tailing, 2,000-line ring)
    var logEntries: [OpenClawLogSupport.LogEntry] = []
    var logFile = ""
    var logCursor: Int?
    var logTruncatedWarning: String?
    var enabledLogLevels: Set<OpenClawLogSupport.Level> = Set(OpenClawLogSupport.Level.allCases)
    var logSearch = ""
    var logAutoFollow = true
    var logTailPaused = false
    @ObservationIgnored private var nextLogId = 1

    init(client: any GatewayClient, account: GatewayAccount, initialTab: Tab = .status) {
        self.client = client
        self.account = account
        self.tab = initialTab
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }
    var canPair: Bool { handshake?.hasScope("operator.pairing") ?? isAdmin }
    var latencyStats: OpenClawGatewayVitalsSupport.LatencyStats? {
        OpenClawGatewayVitalsSupport.computeLatencyStats(latencySamplesMs)
    }

    func loadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        handshake = client.openClawHandshakeInfo
        await loadStatusAndVitals(probeHealth: false)
        await loadDevicesAndNodes()
        if isAdmin {
            await loadUpdates(refreshCheckout: false)
        }
        if tab == .logs {
            await pollLogsTail(reset: false)
        }
    }

    // MARK: Status & Connection Vitals

    func loadStatusAndVitals(probeHealth: Bool) async {
        var errors: [String] = []
        do {
            let st = try await client.openClawNativeRequest("status", params: .object(["includeChannelSummary": .bool(true)]), timeout: .seconds(15))
            runtimeVersion = st["runtimeVersion"]?.string ?? runtimeVersion
            activeSessions = st["sessions"]?["count"]?.int ?? activeSessions
            defaultModel = st["sessions"]?["defaults"]?["model"]?.string
            channelSummary = st["channelSummary"]?.array?.compactMap(\.string) ?? []
            degradedPlugins = (st["degradedPlugins"]?.array ?? []).compactMap { p in
                guard let id = p["pluginId"]?.string else { return nil }
                return "\(id): \(p["state"]?.string ?? "degraded")"
            }
            var warns: [String] = []
            for key in ["startupMigrationWarning", "startupRecoveryWarning", "installationReplacementWarning"] {
                if let w = RosterText.trimmed(st[key]) { warns.append(w) }
            }
            statusWarnings = warns
            parseVitals(from: st)
        } catch {
            errors.append("status: \(OpenClawErrors.message(for: error))")
        }

        do {
            let h = try await client.openClawNativeRequest("health", params: .object(["probe": .bool(probeHealth)]), timeout: probeHealth ? .seconds(25) : .seconds(15))
            healthOk = h["ok"]?.bool ?? true
            parseVitals(from: h)
        } catch {
            errors.append("health: \(OpenClawErrors.message(for: error))")
        }

        await pollSystemInfo()

        do {
            let usage = try await client.openClawNativeRequest("usage.status", params: .object([:]), timeout: .seconds(15))
            usageRefreshing = usage["refreshing"]?.bool ?? false
            providerWindows = (usage["providers"]?.array ?? []).compactMap { p in
                guard let id = p["provider"]?.string else { return nil }
                let wins: [UsageWindowItem] = (p["windows"]?.array ?? []).enumerated().compactMap { idx, w in
                    guard let label = RosterText.trimmed(w["label"]) else { return nil }
                    return UsageWindowItem(
                        id: "\(id)-\(idx)-\(label)",
                        label: label,
                        usedPercent: w["usedPercent"]?.double ?? 0,
                        resetAt: RosterText.trimmed(w["resetAt"])
                    )
                }
                return ProviderWindow(
                    id: id,
                    displayName: p["displayName"]?.string ?? id.capitalized,
                    plan: RosterText.trimmed(p["plan"]),
                    error: RosterText.trimmed(p["error"]),
                    windows: wins
                )
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            errors.append("usage: \(OpenClawErrors.message(for: err))")
        } catch {}

        if !errors.isEmpty && tab == .status {
            errorMessage = errors.joined(separator: " · ")
        }
    }

    /// The gateway's host and process figures (`system.info`); each read adds a point to the activity charts.
    func pollSystemInfo() async {
        guard let sys = try? await client.openClawNativeRequest("system.info", params: .object([:]), timeout: .seconds(10)) else { return }
        parseVitals(from: sys)
        var host = GatewayHost(
            machineName: RosterText.trimmed(sys["machineName"]),
            hostname: RosterText.trimmed(sys["hostname"]),
            osLabel: RosterText.trimmed(sys["osLabel"]) ?? RosterText.trimmed(sys["platform"]),
            arch: RosterText.trimmed(sys["arch"]),
            nodeVersion: RosterText.trimmed(sys["nodeVersion"]),
            uptimeMs: sys["uptimeMs"]?.int,
            lanAddress: RosterText.trimmed(sys["lanAddress"])
        )
        host.disks = (sys["disks"]?.array ?? []).compactMap { d in
            guard let total = d["totalBytes"]?.double, total > 0, let free = d["availableBytes"]?.double else { return nil }
            return HostDisk(path: RosterText.trimmed(d["path"]), total: total, available: free)
        }
        if let total = sys["memoryTotalBytes"]?.double, total > 0 {
            host.stats = HostStats(
                cpuCount: sys["cpuCount"]?.int ?? 0,
                load: sys["loadAverage"]?.array?.first?.double,
                memoryTotal: total,
                memoryFree: sys["memoryFreeBytes"]?.double ?? 0,
                diskTotal: host.disks.first?.total,
                diskAvailable: host.disks.first?.available
            )
        }
        gatewayHost = host
        if let cpu = gatewayCpuRatio { Self.push(cpu, onto: &cpuHistory) }
        if let heap = heapBytes { Self.push(heap, onto: &heapHistory) }
        if let delay = delayP99Ms { Self.push(delay, onto: &delayHistory) }
    }

    private static func push(_ value: Double, onto history: inout [Double]) {
        history.append(value)
        if history.count > 60 { history.removeFirst(history.count - 60) }
    }

    private func parseVitals(from obj: JSONValue) {
        if let el = obj["eventLoop"]?.object {
            let mean = el["meanMs"]?.double ?? 0
            let p99 = el["delayP99Ms"]?.double ?? el["p99Ms"]?.double ?? 0
            if el["delayP99Ms"] != nil || el["p99Ms"] != nil { delayP99Ms = p99 }
            if let top = el["delayMaxMs"]?.double ?? el["maxMs"]?.double { delayMaxMs = top }
            if let ratio = el["cpuCoreRatio"]?.double { gatewayCpuRatio = ratio }
            if let hostUse = obj["eventLoop"]?["cpuBreakdown"]?["hostUtilization"]?.double { hostCpuUtilization = hostUse }
            let util = el["utilization"]?.double
            let utilStr = util.map { String(format: " · %.0f%% util", $0 * 100) } ?? ""
            eventLoopSummary = String(format: "mean %.1f ms · p99 %.1f ms%@", mean, p99, utilStr)
        }
        if let pm = obj["processMemory"]?.object {
            let fmt = ByteCountFormatter()
            fmt.countStyle = .memory
            if let bytes = pm["rssBytes"]?.double { rssBytes = bytes }
            if let bytes = pm["heapUsedBytes"]?.double { heapBytes = bytes }
            let rss = pm["rssBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) }
            let heap = pm["heapUsedBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) }
            let parts = [rss.map { "RSS \($0)" }, heap.map { "Heap \($0)" }].compactMap { $0 }
            if !parts.isEmpty { processMemorySummary = parts.joined(separator: " · ") }
        }
    }

    /// How many pings the chart and the four figures are worked out from.
    static let pingSampleLimit = 100

    func pingLatencyOnce() async {
        let start = ContinuousClock.now
        do {
            _ = try await client.openClawNativeRequest("last-heartbeat", params: .object([:]), timeout: .seconds(8))
            let elapsed = start.duration(to: .now)
            let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
            latencySamplesMs.append(max(0.1, ms))
            if latencySamplesMs.count > Self.pingSampleLimit {
                latencySamplesMs.removeFirst(latencySamplesMs.count - Self.pingSampleLimit)
            }
        } catch {}
    }

    // MARK: Devices & Nodes

    func loadDevicesAndNodes() async {
        let selfId = client.openClawSelfDeviceId
        if canPair {
            do {
                let dev = try await client.openClawNativeRequest("device.pair.list", params: .object([:]), timeout: .seconds(15))
                pendingDevices = (dev["pending"]?.array ?? []).compactMap { p in
                    guard let id = p["requestId"]?.string ?? p["id"]?.string else { return nil }
                    return PendingDevice(
                        id: id,
                        displayName: p["displayName"]?.string ?? p["clientId"]?.string ?? id,
                        platform: p["platform"]?.string,
                        remoteIp: p["remoteIp"]?.string,
                        deviceId: RosterText.trimmed(p["deviceId"]),
                        requestedAtMs: p["ts"]?.int,
                        roles: Self.roleList(p),
                        scopes: p["scopes"]?.array?.compactMap(\.string) ?? [],
                        isRepair: p["isRepair"]?.bool ?? false
                    )
                }
                pairedDevices = (dev["paired"]?.array ?? []).compactMap { d in
                    guard let id = d["deviceId"]?.string ?? d["id"]?.string else { return nil }
                    return PairedDevice(
                        id: id,
                        label: OpenClawDevicesUpdatesSupport.resolvedDeviceLabel(d, fallbackId: id),
                        platform: d["platform"]?.string,
                        remoteIp: d["remoteIp"]?.string,
                        connected: d["connected"]?.bool ?? false,
                        isSelf: !selfId.isEmpty && id == selfId,
                        tokens: OpenClawDevicesUpdatesSupport.parseDeviceTokens(d["tokens"]),
                        roles: Self.roleList(d),
                        scopes: d["scopes"]?.array?.compactMap(\.string) ?? [],
                        displayName: RosterText.trimmed(d["displayName"]),
                        operatorLabel: RosterText.trimmed(d["operatorLabel"]),
                        clientId: RosterText.trimmed(d["clientId"]),
                        clientMode: RosterText.trimmed(d["clientMode"]),
                        deviceFamily: RosterText.trimmed(d["deviceFamily"]),
                        modelIdentifier: RosterText.trimmed(d["modelIdentifier"]),
                        version: RosterText.trimmed(d["version"]),
                        approvedVia: RosterText.trimmed(d["approvedVia"]),
                        lastSeenAtMs: d["lastSeenAtMs"]?.int,
                        approvedAtMs: d["approvedAtMs"]?.int
                    )
                }
            } catch {
                if tab == .devices { errorMessage = OpenClawErrors.message(for: error) }
            }

            if let np = try? await client.openClawNativeRequest("node.pair.list", params: .object([:]), timeout: .seconds(15)) {
                pendingNodes = (np["pending"]?.array ?? []).compactMap { p in
                    guard let id = p["requestId"]?.string else { return nil }
                    return PendingDevice(
                        id: id,
                        displayName: p["displayName"]?.string ?? p["nodeId"]?.string ?? id,
                        platform: p["platform"]?.string,
                        remoteIp: p["remoteIp"]?.string,
                        deviceId: RosterText.trimmed(p["nodeId"]),
                        requestedAtMs: p["ts"]?.int,
                        roles: ["node"],
                        isNode: true
                    )
                }
            }
        }

        do {
            let nl = try await client.openClawNativeRequest("node.list", params: .object([:]), timeout: .seconds(15))
            nodes = (nl["nodes"]?.array ?? []).compactMap { n in
                guard let id = n["nodeId"]?.string else { return nil }
                var statsSummary: String?
                if let hs = n["hostStats"]?.object {
                    var parts: [String] = []
                    if let cpu = hs["cpu"]?.double ?? hs["cpuPercent"]?.double { parts.append(String(format: "CPU %.0f%%", cpu)) }
                    if let total = hs["memTotal"]?.double ?? hs["memoryTotalBytes"]?.double,
                       let free = hs["memFree"]?.double ?? hs["memoryFreeBytes"]?.double, total > 0 {
                        let pct = ((total - free) / total) * 100
                        parts.append(String(format: "RAM %.0f%%", pct))
                    }
                    if !parts.isEmpty { statsSummary = parts.joined(separator: " · ") }
                }
                let stats = Self.parseHostStats(n["hostStats"])
                if let stats { statsSummary = OpenClawGatewayText.hostStatsLine(stats) ?? statsSummary }
                var slotsSummary: String?
                if let ws = n["workerSlots"]?.object {
                    let cap = ws["capacity"]?.int ?? ws["total"]?.int ?? 0
                    let used = ws["used"]?.int ?? ws["active"]?.int ?? ws["available"]?.int.map { max(0, cap - $0) } ?? 0
                    if cap > 0 { slotsSummary = "\(used) of \(cap) in use" }
                }
                return NodeRow(
                    id: id,
                    name: RosterText.trimmed(n["displayName"]) ?? id,
                    platform: n["platform"]?.string ?? "unknown",
                    version: RosterText.trimmed(n["version"]) ?? RosterText.trimmed(n["coreVersion"]),
                    connected: n["connected"]?.bool ?? false,
                    caps: n["caps"]?.array?.compactMap(\.string) ?? [],
                    commands: n["commands"]?.array?.compactMap(\.string) ?? [],
                    hostStatsSummary: statsSummary,
                    workerSlotsSummary: slotsSummary,
                    hostStats: stats,
                    paired: n["paired"]?.bool ?? false,
                    displayName: RosterText.trimmed(n["displayName"]),
                    clientId: RosterText.trimmed(n["clientId"]),
                    clientMode: RosterText.trimmed(n["clientMode"]),
                    deviceFamily: RosterText.trimmed(n["deviceFamily"]),
                    modelIdentifier: RosterText.trimmed(n["modelIdentifier"]),
                    remoteIp: RosterText.trimmed(n["remoteIp"]),
                    lastSeenAtMs: n["lastSeenAtMs"]?.int,
                    connectedAtMs: n["connectedAtMs"]?.int,
                    approvedAtMs: n["approvedAtMs"]?.int
                )
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .devices { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

        if let pres = try? await client.openClawNativeRequest("system-presence", params: .object([:]), timeout: .seconds(10)) {
            presenceCount = pres.array?.count ?? 0
            presence = (pres.array ?? []).map { p in
                PresenceRow(
                    deviceId: RosterText.trimmed(p["deviceId"]),
                    instanceId: RosterText.trimmed(p["instanceId"]),
                    mode: RosterText.trimmed(p["mode"]),
                    host: RosterText.trimmed(p["host"]),
                    platform: RosterText.trimmed(p["platform"]),
                    deviceFamily: RosterText.trimmed(p["deviceFamily"]),
                    modelIdentifier: RosterText.trimmed(p["modelIdentifier"]),
                    version: RosterText.trimmed(p["version"]),
                    lastInputSeconds: p["lastInputSeconds"]?.int,
                    ts: p["ts"]?.int
                )
            }
        }
        rebuildDeviceGroups()
    }

    private static func roleList(_ raw: JSONValue) -> [String] {
        var roles = raw["roles"]?.array?.compactMap(\.string) ?? []
        if let one = RosterText.trimmed(raw["role"]), !roles.contains(one) { roles.append(one) }
        return roles
    }

    private static func parseHostStats(_ raw: JSONValue?) -> HostStats? {
        guard let raw, let total = raw["memoryTotalBytes"]?.double, total > 0 else { return nil }
        return HostStats(
            cpuCount: raw["cpuCount"]?.int ?? 0,
            load: raw["loadAverage"]?.array?.first?.double,
            memoryTotal: total,
            memoryFree: min(total, max(0, raw["memoryFreeBytes"]?.double ?? 0)),
            diskTotal: raw["diskTotalBytes"]?.double,
            diskAvailable: raw["diskAvailableBytes"]?.double
        )
    }

    // MARK: One list of machines (the web page's inventory: a device and its node are one row)

    /// The gateway's own line in the presence list.
    var gatewayPresence: PresenceRow? { presence.first { $0.mode?.lowercased() == "gateway" } }

    var allEntries: [DeviceEntry] { deviceGroups.flatMap { [$0.primary] + $0.duplicates } }

    /// Older pairings of a machine that are safe to clear: offline, and paired without a person's approval.
    var staleEntries: [DeviceEntry] {
        deviceGroups.flatMap { group in
            group.duplicates.filter { entry in
                guard !entry.connected, !entry.isSelf else { return false }
                return entry.autoApproved || (entry.device != nil && entry.device?.approvedVia == nil)
            }
        }
    }

    func entry(id: String) -> DeviceEntry? { allEntries.first { $0.id == id } }

    private func rebuildDeviceGroups() {
        let nodeById = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var presenceById: [String: PresenceRow] = [:]
        for row in presence {
            for key in [row.deviceId, row.instanceId] {
                if let key = key?.lowercased(), !key.isEmpty { presenceById[key] = row }
            }
        }
        var entries: [DeviceEntry] = []
        var seen = Set<String>()
        for device in pairedDevices where seen.insert(device.id).inserted {
            entries.append(Self.makeEntry(id: device.id, device: device, node: nodeById[device.id], presence: presenceById[device.id.lowercased()]))
        }
        for node in nodes where seen.insert(node.id).inserted {
            entries.append(Self.makeEntry(id: node.id, device: nil, node: node, presence: presenceById[node.id.lowercased()]))
        }
        var buckets: [String: [DeviceEntry]] = [:]
        for entry in entries { buckets[entry.groupKey, default: []].append(entry) }
        let groups: [DeviceGroup] = buckets.compactMap { key, members in
            let sorted = members.sorted(by: Self.entryComesFirst)
            guard let first = sorted.first else { return nil }
            return DeviceGroup(id: key, name: first.name, primary: first, duplicates: Array(sorted.dropFirst()))
        }
        deviceGroups = groups.sorted { a, b in
            if a.primary.id == b.primary.id { return a.name < b.name }
            return Self.entryComesFirst(a.primary, b.primary)
        }
        if let open = selectedEntry, let fresh = entry(id: open.id), fresh != open { selectedEntry = fresh }
    }

    private static func entryComesFirst(_ a: DeviceEntry, _ b: DeviceEntry) -> Bool {
        if a.connected != b.connected { return a.connected }
        let seenA = a.lastSeenAtMs ?? a.approvedAtMs ?? 0
        let seenB = b.lastSeenAtMs ?? b.approvedAtMs ?? 0
        if seenA != seenB { return seenA > seenB }
        return a.id < b.id
    }

    private static func makeEntry(id: String, device: PairedDevice?, node: NodeRow?, presence: PresenceRow?) -> DeviceEntry {
        var roles = device?.roles ?? []
        if node?.paired == true, !roles.contains("node") { roles.append("node") }
        let displayName = device?.displayName ?? node?.displayName
        let clientId = device?.clientId ?? node?.clientId
        let clientMode = device?.clientMode ?? node?.clientMode
        let name = device?.operatorLabel ?? displayName ?? clientId ?? (device.map(\.label) ?? node?.name ?? id)
        let groupKey: String
        if let shown = displayName?.lowercased(), !shown.isEmpty {
            groupKey = "name:\(shown)"
        } else if clientId != nil || clientMode != nil {
            groupKey = "client:\(clientId?.lowercased() ?? ""):\(clientMode?.lowercased() ?? "")"
        } else {
            groupKey = "id:\(id)"
        }
        let via = device?.approvedVia
        let nodePlatform = node.flatMap { $0.platform == "unknown" ? nil : $0.platform }
        return DeviceEntry(
            id: id,
            name: name,
            device: device,
            node: node,
            platform: presence?.platform ?? device?.platform ?? nodePlatform,
            deviceFamily: presence?.deviceFamily ?? device?.deviceFamily ?? node?.deviceFamily,
            modelIdentifier: presence?.modelIdentifier ?? device?.modelIdentifier ?? node?.modelIdentifier,
            version: presence?.version ?? device?.version ?? node?.version,
            remoteIp: device?.remoteIp ?? node?.remoteIp,
            roles: roles,
            connected: node?.connected == true || device?.connected == true,
            autoApproved: via == "silent" || via == "trusted-cidr" || via == "ssh-verified",
            lastSeenAtMs: [device?.lastSeenAtMs, node?.lastSeenAtMs, node?.connectedAtMs, presence?.ts].compactMap { $0 }.max(),
            approvedAtMs: [device?.approvedAtMs, node?.approvedAtMs].compactMap { $0 }.max(),
            lastInputSeconds: presence?.lastInputSeconds,
            groupKey: groupKey
        )
    }

    /// The web page's rule for what a row's removal takes away: the node pairing, the device pairing, or both.
    private func removeRecords(of entry: DeviceEntry) async throws {
        guard !entry.isSelf else { return }
        let other = entry.roles.filter { $0 != "node" }
        if entry.roles.contains("node") || entry.node?.paired == true {
            _ = try await client.openClawNativeRequest("node.pair.remove", params: .object(["nodeId": .string(entry.id)]), timeout: .seconds(15))
        }
        if entry.device != nil, !other.isEmpty || entry.roles.isEmpty {
            _ = try await client.openClawNativeRequest("device.pair.remove", params: .object(["deviceId": .string(entry.id)]), timeout: .seconds(15))
        }
    }

    func removeEntry(_ entry: DeviceEntry) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            try await removeRecords(of: entry)
            noticeMessage = "Removed \(entry.name)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeStaleEntries() async {
        let stale = staleEntries
        guard !stale.isEmpty else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        var removed = 0
        var failure: String?
        for entry in stale {
            do {
                try await removeRecords(of: entry)
                removed += 1
            } catch { failure = OpenClawErrors.message(for: error) }
        }
        if removed > 0 { noticeMessage = removed == 1 ? "Removed 1 stale pairing." : "Removed \(removed) stale pairings." }
        if let failure { errorMessage = failure }
        await loadDevicesAndNodes()
    }

    // MARK: Pages this one opens

    func openApprovals() {
        host?.navigationController?.pushViewController(OpenClawExecApprovalsScreen.make(client: client, account: account), animated: true)
    }

    /// Terminal, Browser & Desktop on its Desktop tab, looking at this node (or at the gateway's own machine).
    func openDesktop(nodeId: String?) {
        let workspace = OpenClawLiveWorkspaceModel(client: client, account: account)
        workspace.tab = .desktop
        if let nodeId {
            workspace.desktopSourceKind = "node"
            workspace.selectedNodeId = nodeId
        } else {
            workspace.desktopSourceKind = "host"
        }
        let page = MorePageController(title: "Terminal, Browser & Desktop", identifier: "openclaw.live-workspace.page", OpenClawLiveWorkspaceView(model: workspace))
        page.retained = [workspace]
        page.keyRefresh = { [weak workspace] in Task { await workspace?.loadAll() } }
        page.onAppear = { [weak workspace] in Task { await workspace?.loadAll() } }
        page.onDisappear = { [weak workspace] in Task { await workspace?.releaseDesktopIfActive() } }
        host?.navigationController?.pushViewController(page, animated: true)
    }

    func approveDevice(_ d: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("device.pair.approve", params: .object(["requestId": .string(d.id)]), timeout: .seconds(15))
            noticeMessage = "Approved \(d.displayName)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func rejectDevice(_ d: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("device.pair.reject", params: .object(["requestId": .string(d.id)]), timeout: .seconds(15))
            noticeMessage = "Rejected \(d.displayName)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeDevice(_ d: PairedDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("device.pair.remove", params: .object(["deviceId": .string(d.id)]), timeout: .seconds(15))
            noticeMessage = "Removed \(d.label)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func renameDevice(_ d: PairedDevice, to label: String) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("device.pair.rename", params: .object([
                "deviceId": .string(d.id),
                "label": .string(label),
            ]), timeout: .seconds(15))
            renamingDevice = nil
            noticeMessage = "Renamed device to \(label)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func rotateDeviceToken(_ d: PairedDevice, role: String) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            // Note: Wave 1 A4 in OpenClawConnection automatically persists rotated in-band self operator tokens
            // to live credentials + Keychain BEFORE resuming here (even if gateway closes the socket right after).
            let res = try await client.openClawNativeRequest("device.token.rotate", params: .object([
                "deviceId": .string(d.id),
                "role": .string(role),
            ]), timeout: .seconds(15))
            let delivery = res["tokenDelivery"]?.string ?? "in-band"
            if d.isSelf && role == "operator" {
                noticeMessage = "Rotated your operator token and saved it securely to Keychain. Session will reconnect automatically."
            } else if delivery == "withheld-cross-device" {
                noticeMessage = "Rotated \(role) token for \(d.label). The new token is withheld on cross-device rotation for security; the device will re-authenticate."
            } else {
                noticeMessage = "Rotated \(role) token for \(d.label)."
            }
            await loadDevicesAndNodes()
        } catch let err as RPCError where d.isSelf && role == "operator" && err.isConnectionLost {
            // Self-rotation disconnects the socket right after replying; treat socket drop calmly.
            noticeMessage = "Operator token rotation triggered; reconnecting session…"
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func revokeDeviceToken(_ d: PairedDevice, role: String) async {
        guard !(d.isSelf && role == "operator") else {
            errorMessage = "Revoking your own active operator token is blocked to prevent session lockout."
            return
        }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("device.token.revoke", params: .object([
                "deviceId": .string(d.id),
                "role": .string(role),
            ]), timeout: .seconds(15))
            noticeMessage = "Revoked \(role) token for \(d.label)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func approveNode(_ n: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("node.pair.approve", params: .object(["requestId": .string(n.id)]), timeout: .seconds(15))
            noticeMessage = "Approved node \(n.displayName)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func rejectNode(_ n: PendingDevice) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("node.pair.reject", params: .object(["requestId": .string(n.id)]), timeout: .seconds(15))
            noticeMessage = "Rejected node \(n.displayName)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeNode(_ n: NodeRow) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("node.pair.remove", params: .object(["nodeId": .string(n.id)]), timeout: .seconds(15))
            // Also clean paired device record if it shares the same id.
            if pairedDevices.contains(where: { $0.id == n.id && !$0.isSelf }) {
                _ = try? await client.openClawNativeRequest("device.pair.remove", params: .object(["deviceId": .string(n.id)]), timeout: .seconds(10))
            }
            noticeMessage = "Removed node \(n.name)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func renameNode(_ n: NodeRow, to displayName: String) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("node.rename", params: .object([
                "nodeId": .string(n.id),
                "displayName": .string(displayName),
            ]), timeout: .seconds(15))
            renamingNode = nil
            noticeMessage = "Renamed node to \(displayName)."
            await loadDevicesAndNodes()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func describeNode(_ nodeId: String) async -> String? {
        guard let res = try? await client.openClawNativeRequest("node.describe", params: .object(["nodeId": .string(nodeId)]), timeout: .seconds(12)),
              let data = try? res.encoded(),
              let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(decoding: pretty, as: UTF8.self)
    }

    // MARK: Setup Code QR (`device.pair.setupCode` — admin-only, NOT in advertisedMethods!)

    func generateSetupCode() async {
        guard isAdmin else {
            errorMessage = "Generating pairing setup codes requires operator.admin scope."
            return
        }
        busy = true; errorMessage = nil; setupStatus = nil; defer { busy = false }
        let params = OpenClawDevicesUpdatesSupport.buildSetupCodeParams(
            profile: setupProfile,
            includeQr: true,
            preferRemoteUrl: setupPreferRemoteUrl,
            joinUrl: true
        )
        do {
            let res = try await client.openClawNativeRequest("device.pair.setupCode", params: params, timeout: .seconds(15))
            generatedSetupId = RosterText.trimmed(res["setupId"])
            generatedSetupCode = RosterText.trimmed(res["setupCode"])
            generatedJoinUrl = RosterText.trimmed(res["joinUrl"])
            setupExpiresAtMs = res["expiresAtMs"]?.int
            setupAccessDowngraded = res["accessDowngraded"]?.bool ?? false
            if let dataUrl = RosterText.trimmed(res["qrDataUrl"]) {
                generatedQRImage = OpenClawChannelsModel.decodeDataURLImage(dataUrl)
            } else {
                generatedQRImage = nil
            }
            showingSetupQR = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func pollSetupStatus() async {
        guard let setupId = generatedSetupId else { return }
        if let res = try? await client.openClawNativeRequest("device.pair.setupStatus", params: .object(["setupId": .string(setupId)]), timeout: .seconds(10)) {
            let parsed = OpenClawDevicesUpdatesSupport.parseSetupStatus(res)
            setupStatus = parsed
            if parsed.completed {
                await loadDevicesAndNodes()
            }
        }
    }

    // MARK: Updates (Admin-gated)

    /// What the Updates view needs when it stands on another page (About & Updates): the handshake, the running
    /// version, then the update state.
    func loadForUpdatesOnly() async {
        loading = true
        defer { loading = false }
        handshake = client.openClawHandshakeInfo
        if let st = try? await client.openClawNativeRequest("status", params: .object([:]), timeout: .seconds(10)) {
            runtimeVersion = st["runtimeVersion"]?.string ?? runtimeVersion
        }
        await loadUpdates(refreshCheckout: false)
    }

    func loadUpdates(refreshCheckout: Bool) async {
        guard isAdmin else { return }
        do {
            let up = try await client.openClawNativeRequest(
                "update.status",
                params: .object(refreshCheckout ? ["refreshCheckout": .bool(true)] : [:]),
                timeout: refreshCheckout ? .seconds(30) : .seconds(15)
            )
            updateChannel = RosterText.trimmed(up["effectiveChannel"]) ?? RosterText.trimmed(up["schedule"]?["channel"]) ?? "stable"
            updateAutoEnabled = up["schedule"]?["autoEnabled"]?.bool ?? false

            if let inst = up["schedule"]?["install"]?.object {
                installKind = inst["kind"]?.string
                if let git = inst["git"]?.object {
                    let st = git["status"]?.string ?? "unknown"
                    let cur = git["currentSha"]?.string.map { String($0.prefix(8)) } ?? ""
                    let upSha = git["upstreamSha"]?.string.map { String($0.prefix(8)) } ?? ""
                    gitStatusSummary = [st, cur.isEmpty ? nil : cur, upSha.isEmpty ? nil : "-> \(upSha)"].compactMap { $0 }.joined(separator: " ")
                } else {
                    gitStatusSummary = nil
                }
            }

            if let camp = up["schedule"]?["campaign"]?.object {
                let st = camp["state"]?.string ?? "unknown"
                campaignState = st
                campaignApplyAtMs = camp["applyAtMs"]?.int
                hasDeferrableCampaign = (st == "waiting-for-idle" || st == "countdown")
            } else {
                campaignState = nil
                campaignApplyAtMs = nil
                hasDeferrableCampaign = false
            }

            if let avail = up["updateAvailable"]?.object {
                updateAvailable = true
                currentVersion = avail["currentVersion"]?.string ?? runtimeVersion
                latestVersion = RosterText.trimmed(avail["latestVersion"])
                commitsBehind = avail["commitsBehind"]?.int
                gitUpstreamRef = RosterText.trimmed(avail["upstreamRef"])
                gitUpstreamSha = RosterText.trimmed(avail["upstreamSha"])
                updateCommits = (avail["commits"]?.array ?? []).compactMap { c in
                    guard let sha = RosterText.trimmed(c["sha"]), let subj = RosterText.trimmed(c["subject"]) else { return nil }
                    return UpdateCommit(sha: sha, subject: subj)
                }
            } else {
                updateAvailable = false
                currentVersion = runtimeVersion
                latestVersion = nil
                commitsBehind = nil
                gitUpstreamRef = nil
                gitUpstreamSha = nil
                updateCommits = []
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .updates { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

        if let runsRes = try? await client.openClawNativeRequest("update.runs.list", params: .object(["limit": .number(15)]), timeout: .seconds(15)) {
            updateRuns = (runsRes["runs"]?.array ?? []).compactMap { r in
                guard let id = RosterText.trimmed(r["runId"]) ?? RosterText.trimmed(r["id"]) else { return nil }
                return UpdateRunRow(
                    id: id,
                    status: r["status"]?.string ?? r["phase"]?.string ?? "unknown",
                    mode: RosterText.trimmed(r["mode"]),
                    startedAtMs: r["startedAtMs"]?.int ?? r["createdAtMs"]?.int,
                    summary: RosterText.trimmed(r["reason"]) ?? RosterText.trimmed(r["error"]),
                    targetVersion: RosterText.trimmed(r["target"]?["version"]) ?? RosterText.trimmed(r["targetVersion"]),
                    finishedAtMs: r["finishedAtMs"]?.int ?? r["updatedAtMs"]?.int
                )
            }
        }

        if let newest = updateRuns.first,
           let res = try? await client.openClawNativeRequest("update.runs.get", params: .object(["runId": .string(newest.id)]), timeout: .seconds(15)),
           let run = res["run"], run["runId"]?.string != nil || run["status"]?.string != nil {
            let steps: [UpdateStep] = (run["steps"]?.array ?? []).enumerated().compactMap { index, step in
                guard let name = RosterText.trimmed(step["step"]) else { return nil }
                return UpdateStep(id: "\(index)-\(name)", name: name, status: step["status"]?.string ?? "pending", detail: RosterText.trimmed(step["detail"]))
            }
            let checks = run["verification"]
            latestRun = UpdateRunDetail(
                id: RosterText.trimmed(run["runId"]) ?? newest.id,
                status: run["status"]?.string ?? newest.status,
                phase: RosterText.trimmed(run["phase"]),
                steps: steps,
                serviceRunning: checks?["serviceRunning"]?.bool,
                pluginsOk: checks?["pluginErrors"]?.array.map(\.isEmpty),
                channelsReady: checks?["channelsReady"]?.bool,
                targetVersion: RosterText.trimmed(run["target"]?["version"]) ?? newest.targetVersion,
                startedAtMs: run["startedAtMs"]?.int ?? run["createdAtMs"]?.int ?? newest.startedAtMs,
                reason: RosterText.trimmed(run["reason"]) ?? RosterText.trimmed(run["error"]) ?? newest.summary
            )
        } else if updateRuns.isEmpty {
            latestRun = nil
        }

        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(10)) {
            configBaseHash = snap.hash
            if let ch = RosterText.trimmed(snap.effectiveConfig["update"]?["channel"]) { updateChannel = ch }
            if let cos = snap.effectiveConfig["update"]?["checkOnStart"]?.bool { updateCheckOnStart = cos }
            if let ae = snap.effectiveConfig["update"]?["auto"]?["enabled"]?.bool { updateAutoEnabled = ae }
        }
    }

    func saveUpdatePolicy() async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        let patch: JSONValue = .object([
            "update": .object([
                "channel": .string(updateChannel),
                "checkOnStart": .bool(updateCheckOnStart),
                "auto": .object(["enabled": .bool(updateAutoEnabled)]),
            ]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patch, note: "update: policy", baseHash: configBaseHash)
            noticeMessage = "Saved update policy."
            await loadUpdates(refreshCheckout: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runUpdate() async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = [:]
        if installKind == "git", let ref = gitUpstreamRef, let sha = gitUpstreamSha {
            params["target"] = .object([
                "kind": .string("git"),
                "upstreamRef": .string(ref),
                "upstreamSha": .string(sha),
            ])
        }
        do {
            let res = try await client.openClawNativeRequest("update.run", params: .object(params), timeout: .seconds(90))
            let outcome = OpenClawDevicesUpdatesSupport.evaluateUpdateRunResult(res)
            if outcome.ok {
                noticeMessage = outcome.message
            } else {
                errorMessage = outcome.message
            }
            await loadUpdates(refreshCheckout: false)
        } catch let err as RPCError where err.isConnectionLost || err.isTimeout {
            // Gateway restarts during/after `update.run`, dropping the WebSocket even when the update started cleanly.
            noticeMessage = "Update triggered; the gateway is restarting and will reconnect shortly."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func holdUpdate() async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("update.hold", params: .object([:]), timeout: .seconds(15))
            if OpenClawDevicesUpdatesSupport.evaluateUpdateHoldResult(res) {
                noticeMessage = "Postponed scheduled OpenClaw update."
            } else {
                errorMessage = "No deferrable update campaign is active."
            }
            await loadUpdates(refreshCheckout: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func previewUpdateReport(attemptId: String) async {
        guard let params = OpenClawDevicesUpdatesSupport.buildUpdateReportParams(action: "preview", attemptId: attemptId) else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("update.report", params: params, timeout: .seconds(20))
            if let digest = RosterText.trimmed(res["previewDigest"]) {
                updateReportPreview = UpdateReportPreview(
                    attemptId: attemptId,
                    title: RosterText.trimmed(res["title"]) ?? "Update failure report",
                    body: res["body"]?.string ?? "",
                    previewDigest: digest
                )
            } else {
                errorMessage = RosterText.trimmed(res["message"]) ?? "Could not build update failure report preview."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func submitUpdateReport(_ preview: UpdateReportPreview) async {
        guard let params = OpenClawDevicesUpdatesSupport.buildUpdateReportParams(
            action: "submit",
            attemptId: preview.attemptId,
            previewDigest: preview.previewDigest
        ) else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("update.report", params: params, timeout: .seconds(25))
            if let url = RosterText.trimmed(res["url"]) ?? RosterText.trimmed(res["fallbackUrl"]) {
                let status = RosterText.trimmed(res["status"])
                let prefix = status == "fallback" ? "Open manual failure report link:" : "Failure report link:"
                noticeMessage = "\(prefix) \(url)"
            } else {
                noticeMessage = RosterText.trimmed(res["message"]) ?? "Update failure report processed."
            }
            updateReportPreview = nil
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Structured 2s Auto-Tailing Logs (`logs.tail`)

    func pollLogsTail(reset: Bool) async {
        var params: [String: JSONValue] = [
            "limit": .number(500),
            "maxBytes": .number(250_000),
        ]
        if !reset, let cursor = logCursor {
            params["cursor"] = .number(Double(cursor))
        }
        do {
            let tail = try await client.openClawNativeRequest("logs.tail", params: .object(params), timeout: .seconds(15))
            let file = tail["file"]?.string ?? "openclaw-gateway.log"
            let rotated = reset || tail["reset"]?.bool == true || (!logFile.isEmpty && file != logFile)
            logFile = file
            if let nextCursor = tail["cursor"]?.int { logCursor = nextCursor }
            let truncated = tail["truncated"]?.bool == true
            let skipped = tail["skippedBytes"]?.int ?? 0
            if truncated || skipped > 0 {
                logTruncatedWarning = skipped > 0
                    ? "Log stream truncated (\(skipped) bytes skipped)."
                    : "Log response truncated; showing newest lines."
            } else if rotated {
                logTruncatedWarning = nil
            }
            let rawLines = tail["lines"]?.array?.compactMap(\.string) ?? []
            if rotated {
                logEntries = []
            }
            if !rawLines.isEmpty {
                let parsed = rawLines.map { line -> OpenClawLogSupport.LogEntry in
                    let id = nextLogId
                    nextLogId += 1
                    return OpenClawLogSupport.parseLogLine(line, id: id)
                }
                logEntries.append(contentsOf: parsed)
                if logEntries.count > 2_000 {
                    logEntries.removeFirst(logEntries.count - 2_000)
                }
            }
        } catch {
            if tab == .logs { errorMessage = OpenClawErrors.message(for: error) }
        }
    }

    var filteredLogs: [OpenClawLogSupport.LogEntry] {
        let q = logSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return logEntries.filter { entry in
            guard enabledLogLevels.contains(entry.level) else { return false }
            if q.isEmpty { return true }
            return entry.message.lowercased().contains(q)
                || (entry.subsystem?.lowercased().contains(q) ?? false)
                || entry.raw.lowercased().contains(q)
        }
    }

    func exportFilteredLogsText() -> String {
        filteredLogs.map(\.raw).joined(separator: "\n")
    }
}

struct OpenClawGatewayControlView: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private typealias Tab = OpenClawGatewayControlModel.Tab
    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage(maxWidth: model.tab == .logs ? 1200 : 980) {
            OpenClawGatewayBanners(notice: model.noticeMessage, error: model.errorMessage)
            head
            OCTabs(Tab.allCases, selection: $model.tab, identifier: "openclaw.status.tabs") { $0.title }
            tabContent
        }
        .refreshable { await model.loadAll() }
        .onOpenClawEvents(
            client: model.client,
            matching: [
                "device.pair.requested", "device.pair.resolved", "device.pair.changed",
                "device.pair.setup.completed", "device.pair.setup.deliveryUncertain",
                "node.pair.requested", "node.pair.resolved", "node.hostStats", "node.presence", "node.runnerInventory.changed",
                "update.available", "update.run.changed", "shutdown",
            ]
        ) { ev in
            if ev.name.hasPrefix("device.pair.setup.") {
                await model.pollSetupStatus()
            } else if ev.name.hasPrefix("device.") || ev.name.hasPrefix("node.") {
                await model.loadDevicesAndNodes()
            } else if ev.name.hasPrefix("update.") && model.isAdmin {
                await model.loadUpdates(refreshCheckout: false)
            } else if ev.name == "shutdown" {
                model.noticeMessage = "Gateway signaled shutdown/restart."
            }
        }
        .task(id: "\(model.tab.rawValue)|\(model.logTailPaused)") {
            if model.tab == .logs && !model.logTailPaused {
                await model.pollLogsTail(reset: model.logCursor == nil)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, model.tab == .logs, !model.logTailPaused else { break }
                    await model.pollLogsTail(reset: false)
                }
            } else if model.tab == .status {
                // One clock for the Gateway view: a ping every 2 s while Live is on, the host's figures every 5 s.
                var tick = 0
                while !Task.isCancelled {
                    if model.pingMonitorActive, tick.isMultiple(of: 2) { await model.pingLatencyOnce() }
                    if tick > 0, tick.isMultiple(of: 5) { await model.pollSystemInfo() }
                    try? await Task.sleep(for: .seconds(1))
                    tick += 1
                }
            }
        }
        .sheet(item: $model.renamingDevice) { device in
            OpenClawAliasSheet(name: device.label, draft: $model.renameDraft, busy: model.busy, error: model.errorMessage) {
                model.renamingDevice = nil
            } onSave: { name in
                Task { await model.renameDevice(device, to: name) }
            }
        }
        .sheet(item: $model.renamingNode) { node in
            OpenClawAliasSheet(name: node.name, draft: $model.renameDraft, busy: model.busy, error: model.errorMessage) {
                model.renamingNode = nil
            } onSave: { name in
                Task { await model.renameNode(node, to: name) }
            }
        }
        .sheet(item: $model.selectedEntry) { entry in
            OpenClawDeviceDetailsSheet(model: model, entry: entry)
        }
        .sheet(isPresented: $model.showingSetupQR) {
            OpenClawSetupCodeSheet(model: model)
        }
    }

    // MARK: Head

    @ViewBuilder
    private var head: some View {
        switch model.tab {
        case .status:
            OpenClawGatewayHead(
                title: "Gateway",
                subtitle: "Gateway endpoint, credentials, and handshake status.",
                learnMore: URL(string: "https://docs.openclaw.ai/gateway/remote")
            ) {
                pingButton
                refreshButton
            }
        case .devices:
            OpenClawGatewayHead(
                title: "Devices",
                subtitle: "Paired devices, pairing approvals, and exec bindings.",
                learnMore: URL(string: "https://docs.openclaw.ai/nodes")
            ) { refreshButton }
        case .updates:
            OpenClawGatewayHead(
                title: "Updates",
                subtitle: "Manage the connected Gateway's release channel and update policy.",
                learnMore: nil
            ) { refreshButton }
        case .logs:
            OpenClawGatewayHead(
                title: "Logs",
                subtitle: "The gateway's log as it is written, newest first.",
                learnMore: nil
            ) { refreshButton }
        }
    }

    private var refreshButton: some View {
        OpenClawGatewayRefreshButton(busy: model.loading) { Task { await model.loadAll() } }
    }

    @ViewBuilder
    private var pingButton: some View {
        if wide {
            Button {
                Task { await model.pingLatencyOnce() }
            } label: {
                Label("Ping once", systemImage: "waveform.path.ecg")
            }
            .ocButton()
            .accessibilityIdentifier("openclaw.status.ping")
        } else {
            Button {
                Task { await model.pingLatencyOnce() }
            } label: {
                Image(systemName: "waveform.path.ecg")
            }
            .ocButton(iconOnly: true)
            .accessibilityLabel("Ping once")
            .accessibilityIdentifier("openclaw.status.ping")
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch model.tab {
        case .status: OpenClawGatewayStatusTab(model: model)
        case .devices: OpenClawDevicesTab(model: model)
        case .updates: OpenClawUpdatesView(model: model)
        case .logs: logsTab
        }
    }

    // MARK: Structured 2s Auto-Tailing Logs Tab

    @ViewBuilder
    private var logsTab: some View {
        OCSection(model.logFile.isEmpty ? "Gateway logs" : model.logFile) {
            OCSearchField("Filter logs (message or subsystem)", text: $model.logSearch)
                .accessibilityIdentifier("openclaw.logs.search")
            logLevelChips
            logButtons
            if let warn = model.logTruncatedWarning {
                OCNotice(warn, tone: .warn)
            }
        }

        let visible = model.filteredLogs
        OCSection("Live stream", hint: "\(visible.count) of \(model.logEntries.count) buffered · 2 s tail") {
            if visible.isEmpty {
                OCCard { OCEmpty("No log lines match the active filters.") }
            } else {
                OCCard(spacing: 0) {
                    LazyVStack(alignment: .leading, spacing: dp(8)) {
                        ForEach(Array(visible.suffix(250).reversed())) { entry in
                            logLine(entry)
                        }
                    }
                }
            }
        }
    }

    private var logLevelChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: dp(6)) {
                ForEach(OpenClawLogSupport.Level.allCases) { level in
                    let on = model.enabledLogLevels.contains(level)
                    Button {
                        if on { model.enabledLogLevels.remove(level) } else { model.enabledLogLevels.insert(level) }
                    } label: {
                        OCChip(level.label, tone: on ? logLevelTone(level) : .neutral, mono: true)
                            .opacity(on ? 1 : 0.5)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
        }
    }

    private var logButtons: some View {
        HStack(spacing: dp(8)) {
            Button(model.logTailPaused ? "Resume tail" : "Pause tail") {
                model.logTailPaused.toggle()
            }
            .ocButton()

            Button("Reload") {
                Task { await model.pollLogsTail(reset: true) }
            }
            .ocButton()

            ShareLink(item: model.exportFilteredLogsText()) {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .ocButton()
            .disabled(model.filteredLogs.isEmpty)
        }
    }

    private func logLine(_ entry: OpenClawLogSupport.LogEntry) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            HStack(spacing: dp(6)) {
                Text(entry.level.label)
                    .font(Font.hqSystem(.caption2, design: .monospaced).weight(.bold))
                    .foregroundStyle(logLevelTone(entry.level) == .neutral ? Color.hqLabel3 : logLevelTone(entry.level).color)
                if let sub = entry.subsystem {
                    Text(sub)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(OCColor.accentText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if let ts = entry.timestamp {
                    Text(ts.suffix(12))
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                }
            }
            Text(entry.message)
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func logLevelTone(_ level: OpenClawLogSupport.Level) -> OCTone {
        switch level {
        case .trace, .debug: .neutral
        case .info: .accent
        case .warn: .warn
        case .error, .fatal: .bad
        }
    }
}
