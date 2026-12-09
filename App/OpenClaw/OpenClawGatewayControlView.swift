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
        var remoteIp: String?
        var connected: Bool
        var isSelf: Bool
        var tokens: [OpenClawDevicesUpdatesSupport.DeviceTokenRow]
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

    // Devices & Nodes
    var pendingDevices: [PendingDevice] = []
    var pairedDevices: [PairedDevice] = []
    var pendingNodes: [PendingDevice] = []
    var nodes: [NodeRow] = []
    var presenceCount = 0
    var selectedDevice: PairedDevice?
    var selectedNode: NodeRow?
    var renamingDevice: PairedDevice?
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

        if let sys = try? await client.openClawNativeRequest("system.info", params: .object([:]), timeout: .seconds(10)) {
            parseVitals(from: sys)
        }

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

    private func parseVitals(from obj: JSONValue) {
        if let el = obj["eventLoop"]?.object {
            let mean = el["meanMs"]?.double ?? 0
            let p99 = el["p99Ms"]?.double ?? 0
            let util = el["utilization"]?.double
            let utilStr = util.map { String(format: " · %.0f%% util", $0 * 100) } ?? ""
            eventLoopSummary = String(format: "mean %.1f ms · p99 %.1f ms%@", mean, p99, utilStr)
        }
        if let pm = obj["processMemory"]?.object {
            let fmt = ByteCountFormatter()
            fmt.countStyle = .memory
            let rss = pm["rssBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) }
            let heap = pm["heapUsedBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) }
            let parts = [rss.map { "RSS \($0)" }, heap.map { "Heap \($0)" }].compactMap { $0 }
            if !parts.isEmpty { processMemorySummary = parts.joined(separator: " · ") }
        }
    }

    func pingLatencyOnce() async {
        let start = ContinuousClock.now
        do {
            _ = try await client.openClawNativeRequest("last-heartbeat", params: .object([:]), timeout: .seconds(8))
            let elapsed = start.duration(to: .now)
            let ms = Double(elapsed.components.seconds) * 1000.0 + Double(elapsed.components.attoseconds) / 1e15
            latencySamplesMs.append(max(0.1, ms))
            if latencySamplesMs.count > 40 {
                latencySamplesMs.removeFirst(latencySamplesMs.count - 40)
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
                        remoteIp: p["remoteIp"]?.string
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
                        tokens: OpenClawDevicesUpdatesSupport.parseDeviceTokens(d["tokens"])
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
                        remoteIp: p["remoteIp"]?.string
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
                var slotsSummary: String?
                if let ws = n["workerSlots"]?.object {
                    let used = ws["used"]?.int ?? ws["active"]?.int ?? 0
                    let cap = ws["capacity"]?.int ?? ws["total"]?.int ?? 0
                    if cap > 0 { slotsSummary = "\(used)/\(cap)" }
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
                    workerSlotsSummary: slotsSummary
                )
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .devices { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

        if let pres = try? await client.openClawNativeRequest("system-presence", params: .object([:]), timeout: .seconds(10)) {
            presenceCount = pres.array?.count ?? 0
        }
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
                    summary: RosterText.trimmed(r["reason"]) ?? RosterText.trimmed(r["error"])
                )
            }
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
        .task(id: "\(model.tab.rawValue)|\(model.logTailPaused)|\(model.pingMonitorActive)") {
            if model.tab == .logs && !model.logTailPaused {
                await model.pollLogsTail(reset: model.logCursor == nil)
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, model.tab == .logs, !model.logTailPaused else { break }
                    await model.pollLogsTail(reset: false)
                }
            } else if model.tab == .status && model.pingMonitorActive {
                while !Task.isCancelled {
                    await model.pingLatencyOnce()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
        .sheet(item: $model.renamingDevice) { device in
            NavigationStack {
                Form {
                    TextField("Device Name (max 64 chars)", text: $model.renameDraft).font(Font.hq(.body))
                }
                .hqGroupedPage()
                .navigationTitle("Rename Device")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.renamingDevice = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let name = String(model.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
                            guard !name.isEmpty else { return }
                            Task { await model.renameDevice(device, to: name) }
                        }
                        .disabled(model.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).count > 64 || model.busy)
                    }
                }
            }
        }
        .sheet(item: $model.selectedDevice) { dev in
            OpenClawDeviceDetailSheet(model: model, device: dev)
        }
        .sheet(item: $model.selectedNode) { node in
            OpenClawNodeDetailSheet(model: model, node: node)
        }
        .sheet(isPresented: $model.showingSetupQR) {
            OpenClawSetupCodeSheet(model: model)
        }
        .sheet(item: $model.updateReportPreview) { _ in
            OpenClawUpdateReportSheet(model: model)
        }
        .confirmationDialog("Install OpenClaw update now?", isPresented: $model.confirmRunUpdate, titleVisibility: .visible) {
            Button("Install & Restart Gateway", role: .destructive) {
                Task { await model.runUpdate() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The gateway will restart briefly during installation and reconnect automatically.")
        }
    }

    // MARK: Status Tab

    @ViewBuilder
    private var statusTab: some View {
        Section {
            LabeledContent("Health") {
                Text(model.healthOk ? "Healthy" : (model.loading ? "Checking…" : "Unavailable"))
                    .font(Font.hq(.body))
                    .foregroundStyle(model.healthOk ? Color.hqGreen : Color.hqOrange)
            }
            if let sv = model.handshake?.serverVersion, !sv.isEmpty {
                LabeledContent("Server Version") {
                    Text(sv).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
            if !model.runtimeVersion.isEmpty {
                LabeledContent("Runtime Version") {
                    Text(model.runtimeVersion).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
            if let auth = model.handshake?.authMethod, !auth.isEmpty {
                LabeledContent("Auth Method", value: auth)
            }
            LabeledContent("Active Sessions", value: "\(model.activeSessions)")
            if let defModel = model.defaultModel, !defModel.isEmpty {
                LabeledContent("Default Model") {
                    Text(defModel).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
            if let el = model.eventLoopSummary {
                LabeledContent("Event Loop") {
                    Text(el).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
            if let pm = model.processMemorySummary {
                LabeledContent("Process Memory") {
                    Text(pm).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                }
            }
            Button("Probe Gateway Health") {
                Task { await model.loadStatusAndVitals(probeHealth: true) }
            }
            .disabled(model.loading)
        } header: {
            HQSectionLabel { Text("OpenClaw Gateway") }
        }

        Section {
            Toggle("Live RTT Latency Monitor (2s)", isOn: $model.pingMonitorActive)
            if let stats = model.latencyStats {
                HStack(spacing: 12) {
                    metricChip("Now", String(format: "%.0f ms", stats.latestMs))
                    metricChip("Avg", String(format: "%.0f ms", stats.avgMs))
                    metricChip("p50", String(format: "%.0f ms", stats.p50Ms))
                    metricChip("p95", String(format: "%.0f ms", stats.p95Ms))
                }
                let maxMs = max(10.0, model.latencySamplesMs.max() ?? 10.0)
                HStack(alignment: .bottom, spacing: 2) {
                    ForEach(Array(model.latencySamplesMs.enumerated()), id: \.offset) { _, sample in
                        let h = max(3, CGFloat(sample / maxMs) * 28)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(sample > 500 ? Color.hqOrange : Color.hqTint)
                            .frame(maxWidth: .infinity, minHeight: h, maxHeight: h)
                    }
                }
                .frame(height: 30)
            } else {
                Button("Ping Gateway Once") {
                    Task { await model.pingLatencyOnce() }
                }
            }
        } header: {
            HQSectionLabel { Text("Connection Latency") }
        }

        if !model.statusWarnings.isEmpty {
            Section {
                ForEach(model.statusWarnings, id: \.self) { w in
                    Label(w, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("Startup & Runtime Warnings") }
            }
        }

        if !model.degradedPlugins.isEmpty {
            Section {
                ForEach(model.degradedPlugins, id: \.self) { item in
                    Label(item, systemImage: "exclamationmark.triangle")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("Degraded Plugins") }
            }
        }

        if !model.providerWindows.isEmpty {
            Section {
                if model.usageRefreshing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Refreshing provider quota windows…").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
                ForEach(model.providerWindows) { p in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(p.displayName).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            if let plan = p.plan {
                                Text(plan).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                        if let err = p.error {
                            Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                        }
                        ForEach(p.windows) { w in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(w.label).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    Spacer()
                                    Text(String(format: "%.0f%%", w.usedPercent))
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(w.usedPercent >= 90 ? Color.hqRed : Color.hqLabel)
                                }
                                ProgressView(value: min(100, max(0, w.usedPercent)), total: 100)
                                    .tint(w.usedPercent >= 90 ? Color.hqRed : Color.hqTint)
                                if let reset = w.resetAt {
                                    Text("Resets \(reset)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                HQSectionLabel { Text("Provider Usage Windows") }
            }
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
    }

    // MARK: Devices & Nodes Tab

    @ViewBuilder
    private var devicesTab: some View {
        Section {
            if model.isAdmin {
                Button {
                    model.showingSetupQR = true
                } label: {
                    Label("Pair Another Device (QR / Setup Code)…", systemImage: "qrcode")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqTint)
                }
                .disabled(model.busy)
            } else {
                Text("Generating setup codes requires operator.admin scope.")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
            LabeledContent("Live Connections (Presence)", value: "\(model.presenceCount)")
        } header: {
            HQSectionLabel { Text("Device Pairing") }
        }

        if !model.pendingDevices.isEmpty {
            Section {
                ForEach(model.pendingDevices) { d in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(d.displayName).font(Font.hq(.headline))
                        if let meta = [d.platform, d.remoteIp].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                            Text(meta).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        HStack(spacing: 10) {
                            Button("Approve") { Task { await model.approveDevice(d) } }
                                .buttonStyle(.borderedProminent).font(Font.hq(.caption)).disabled(model.busy)
                            Button("Reject", role: .destructive) { Task { await model.rejectDevice(d) } }
                                .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Pending Device Requests") }
            }
        }

        Section {
            if model.pairedDevices.isEmpty {
                Text(model.canPair ? "No paired devices reported." : "Device list requires operator.pairing scope.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.pairedDevices) { d in
                    Button {
                        model.selectedDevice = d
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(d.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    if d.isSelf {
                                        Text("This Device")
                                            .font(Font.hq(.caption2).weight(.semibold))
                                            .foregroundStyle(Color.hqTint)
                                    }
                                }
                                Text("\(d.platform ?? "client") · \(d.connected ? "Connected" : "Offline") · \(d.tokens.count) token(s)")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(d.connected ? Color.hqGreen : Color.hqLabel2)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                        }
                    }
                }
            }
        } header: {
            HQSectionLabel { Text("Paired Devices (\(model.pairedDevices.count))") }
        }

        if !model.pendingNodes.isEmpty {
            Section {
                ForEach(model.pendingNodes) { n in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(n.displayName).font(Font.hq(.headline))
                        HStack(spacing: 10) {
                            Button("Approve Node") { Task { await model.approveNode(n) } }
                                .buttonStyle(.borderedProminent).font(Font.hq(.caption)).disabled(model.busy)
                            Button("Reject", role: .destructive) { Task { await model.rejectNode(n) } }
                                .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Pending Companion Nodes") }
            }
        }

        Section {
            if model.nodes.isEmpty {
                Text("No companion nodes connected.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.nodes) { n in
                    Button {
                        model.selectedNode = n
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(n.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Text("\(n.platform)\(n.version.map { " · \($0)" } ?? "") · \(n.caps.count) caps · \(n.commands.count) cmds")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                                if let stats = n.hostStatsSummary {
                                    Text(stats).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                            Spacer()
                            Text(n.connected ? "Online" : "Offline")
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(n.connected ? Color.hqGreen : Color.hqLabel3)
                            Image(systemName: "chevron.right").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                        }
                    }
                }
            }
        } header: {
            HQSectionLabel { Text("Companion Nodes (\(model.nodes.count))") }
        }
    }

    // MARK: Updates Tab (Admin-gated)

    @ViewBuilder
    private var updatesTab: some View {
        if !model.isAdmin {
            Section {
                Label("Gateway updates require operator.admin scope.", systemImage: "lock.shield")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            Section {
                if !model.currentVersion.isEmpty { LabeledContent("Current Version", value: model.currentVersion) }
                LabeledContent("Channel", value: model.updateChannel)
                if let kind = model.installKind { LabeledContent("Install Kind", value: kind) }
                if let git = model.gitStatusSummary {
                    LabeledContent("Git Checkout") {
                        Text(git).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                    }
                }
                if let latest = model.latestVersion {
                    LabeledContent("Available Version") {
                        Text(latest).font(Font.hq(.body).weight(.semibold)).foregroundStyle(Color.hqGreen)
                    }
                }
                if let behind = model.commitsBehind, behind > 0 {
                    LabeledContent("Commits Behind", value: "\(behind)")
                }
                if let camp = model.campaignState {
                    LabeledContent("Scheduled Campaign", value: camp)
                }

                HStack(spacing: 10) {
                    Button("Check for Updates") {
                        Task { await model.loadUpdates(refreshCheckout: true) }
                    }
                    .buttonStyle(.bordered)
                    .font(Font.hq(.caption))
                    .disabled(model.busy)

                    if model.updateAvailable {
                        Button(model.busy ? "Updating…" : "Install Update…") {
                            model.confirmRunUpdate = true
                        }
                        .buttonStyle(.borderedProminent)
                        .font(Font.hq(.caption))
                        .disabled(model.busy)
                    }

                    if model.hasDeferrableCampaign {
                        Button("Postpone") {
                            Task { await model.holdUpdate() }
                        }
                        .buttonStyle(.bordered)
                        .font(Font.hq(.caption))
                        .disabled(model.busy)
                    }
                }
                .padding(.vertical, 2)
            } header: {
                HQSectionLabel { Text("OpenClaw Updates") }
            }

            if !model.updateCommits.isEmpty {
                Section {
                    ForEach(model.updateCommits.prefix(8)) { c in
                        HStack(alignment: .top, spacing: 8) {
                            Text(String(c.sha.prefix(7)))
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .foregroundStyle(Color.hqTint)
                            Text(c.subject)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Pending Commits") }
                }
            }

            Section {
                Picker("Update Channel", selection: $model.updateChannel) {
                    Text("Stable").tag("stable")
                    Text("Extended Stable").tag("extended-stable")
                    Text("Beta").tag("beta")
                    Text("Dev").tag("dev")
                }
                Toggle("Check on Startup", isOn: $model.updateCheckOnStart)
                Toggle("Automatic Updates", isOn: $model.updateAutoEnabled)
                Button("Save Update Policy") {
                    Task { await model.saveUpdatePolicy() }
                }
                .disabled(model.busy)
            } header: {
                HQSectionLabel { Text("Update Policy") }
            }

            if !model.updateRuns.isEmpty {
                Section {
                    ForEach(Array(model.updateRuns.enumerated()), id: \.element.id) { idx, run in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(run.id).font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(run.status)
                                    .font(Font.hq(.caption).weight(.medium))
                                    .foregroundStyle(run.status == "ok" ? Color.hqGreen : (run.status == "error" || run.status == "failed" ? Color.hqRed : Color.hqOrange))
                            }
                            if let summary = run.summary {
                                Text(summary).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                            // OpenClaw `update.report` uses `runId` as `attemptId` and only accepts the latest failed run (`update-Ds4NPApl.mjs:533`).
                            if idx == 0 && (run.status == "failed" || run.status == "error") {
                                Button("Preview Failure Report…") {
                                    Task { await model.previewUpdateReport(attemptId: run.id) }
                                }
                                .font(Font.hq(.caption))
                                .disabled(model.busy)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HQSectionLabel { Text("Recent Update Runs") }
                }
            }
        }
    }

    // MARK: Structured 2s Auto-Tailing Logs Tab

    @ViewBuilder
    private var logsTab: some View {
        Section {
            TextField("Filter logs (message or subsystem)…", text: $model.logSearch)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(OpenClawLogSupport.Level.allCases) { level in
                        let on = model.enabledLogLevels.contains(level)
                        Button(level.label) {
                            if on { model.enabledLogLevels.remove(level) } else { model.enabledLogLevels.insert(level) }
                        }
                        .font(Font.hq(.caption2).weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(on ? logLevelColor(level).opacity(0.18) : Color.hqFill3, in: Capsule())
                        .foregroundStyle(on ? logLevelColor(level) : Color.hqLabel3)
                    }
                }
            }

            HStack(spacing: 10) {
                Button(model.logTailPaused ? "Resume Tail" : "Pause Tail") {
                    model.logTailPaused.toggle()
                }
                .buttonStyle(.bordered)
                .font(Font.hq(.caption))

                Button("Reload") {
                    Task { await model.pollLogsTail(reset: true) }
                }
                .buttonStyle(.bordered)
                .font(Font.hq(.caption))

                ShareLink(item: model.exportFilteredLogsText()) {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .font(Font.hq(.caption))
                }
                .buttonStyle(.bordered)
                .disabled(model.filteredLogs.isEmpty)
            }

            if let warn = model.logTruncatedWarning {
                Label(warn, systemImage: "exclamationmark.triangle")
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqOrange)
            }
        } header: {
            HQSectionLabel { Text(model.logFile.isEmpty ? "Gateway Logs" : model.logFile) }
        }

        Section {
            let visible = model.filteredLogs
            if visible.isEmpty {
                Text("No log lines match the active filters.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(Array(visible.suffix(250).reversed())) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(entry.level.label)
                                .font(Font.hqSystem(.caption2, design: .monospaced).weight(.bold))
                                .foregroundStyle(logLevelColor(entry.level))
                            if let sub = entry.subsystem {
                                Text(sub)
                                    .font(Font.hqSystem(.caption2, design: .monospaced))
                                    .foregroundStyle(Color.hqTint)
                                    .lineLimit(1)
                            }
                            Spacer()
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
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            HQSectionLabel { Text("Live Stream (\(model.filteredLogs.count) / \(model.logEntries.count) buffered · 2s tail)") }
        }
    }

    private func metricChip(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
            Text(value).font(Font.hqSystem(.caption, design: .monospaced).weight(.semibold)).foregroundStyle(Color.hqLabel)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func logLevelColor(_ level: OpenClawLogSupport.Level) -> Color {
        switch level {
        case .trace, .debug: Color.hqLabel3
        case .info: Color.hqTint
        case .warn: Color.hqOrange
        case .error, .fatal: Color.hqRed
        }
    }
}
