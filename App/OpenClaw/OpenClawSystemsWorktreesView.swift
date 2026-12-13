// OpenClaw-native Systems, Backups & Storage, Cloud Workers & Crabbox, Git Worktrees & Projects, and Portals
// backed by `system.info`, `node.list`, `backup.status`, `storage.locations.{list,probe}`,
// `environments.{list,create,prepare,destroy}`, `crabbox.images.{list,pin,rollback,delete,recover}`,
// `worktrees.{list,create,branches,remove,restore,recoverRemoval,gc}`, `projects.{list,add,register,searchRemote,remove}`,
// and `portal.{list,open,close}` + live `portal.changed` WS updates.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSystemsWorktreesScreen {
    static func make(
        client: any GatewayClient,
        account: GatewayAccount,
        initialTab: OpenClawSystemsWorktreesModel.Tab = .systems
    ) -> UIViewController {
        let model = OpenClawSystemsWorktreesModel(client: client, account: account, initialTab: initialTab)
        // Each page has its own name. Opened as Systems it still carries the family's tabs, so Cloud workers and
        // Worktrees stay reachable until they have rows of their own in More and Tools.
        let page = MorePageController(title: initialTab.title, identifier: initialTab.pageIdentifier, OpenClawSystemsWorktreesView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        if !DeviceWord.isMac {
            // The round refresh button in the bar, on every page of the family (the Mac refreshes with ⌘R and the pull).
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.loadAll() }
            })
            refresh.accessibilityLabel = "Refresh"
            page.navigationItem.rightBarButtonItem = refresh
        }
        return page
    }
}

@MainActor @Observable
final class OpenClawSystemsWorktreesModel {
    enum Tab: String, CaseIterable, Identifiable {
        case systems = "Systems"
        case workers = "Workers"
        case worktrees = "Worktrees"
        case portals = "Portals"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .systems: OpenClawPageTitle.systems
            case .workers: "Cloud Workers"
            case .worktrees: "Worktrees"
            case .portals: OpenClawPageTitle.portals
            }
        }

        var pageIdentifier: String {
            switch self {
            case .systems: "openclaw.systems.page"
            case .workers: "openclaw.cloud-workers.page"
            case .worktrees: "openclaw.worktrees.page"
            case .portals: "openclaw.portals.page"
            }
        }
    }

    /// The Cloud workers page's three views.
    enum WorkersView: String, CaseIterable, Identifiable {
        case profiles, pool, snapshots
        var id: String { rawValue }
        var title: String {
            switch self {
            case .profiles: "Profiles"
            case .pool: "Pool"
            case .snapshots: "Snapshots"
            }
        }
    }

    /// What a machine last reported about itself (`system.info` for the gateway host, `hostStats` for a node).
    struct MachineStats: Hashable {
        var load1: Double?
        var loads: [Double] = []
        var cores: Int?
        var memUsed: Double?
        var memTotal: Double?
        var diskAvailable: Double?
        var diskTotal: Double?
        var updatedAtMs: Double?
    }

    struct StatSample: Hashable {
        var at: Double
        var load: Double?
        var memUsed: Double?
        var diskAvailable: Double?
    }

    struct Machine: Identifiable, Hashable {
        enum Kind: Hashable { case host, worker, node }
        var id: String
        var name: String
        var kind: Kind
        var status: String
        var online: Bool
        var platform: String
        var identifier: String
        var capabilities: [String]
        var attachedCount: Int
        var stats: MachineStats?

        var kindWord: String {
            switch kind {
            case .host: "Gateway host"
            case .worker: "Worker"
            case .node: "Paired node"
            }
        }

        var hasDesktop: Bool { capabilities.contains { $0.lowercased().contains("desktop") } }
    }

    /// One cloud worker profile as the gateway's config holds it (`cloudWorkers.profiles.<id>`).
    struct ConfigProfile: Identifiable, Hashable {
        var id: String
        var providerId: String
        var install: String
        var backend: String
        var target: String
        var machineClass: String
        var ttl: String
        var idleTimeout: String
        var setup: String
        /// auto | on | off
        var warmImage: String
        var readyWorkers: String
        var suspendAfter: String
        var desktop: Bool
    }

    /// A profile as the Profiles view lists it: from the config, from what the gateway advertises, or both.
    struct ProfileRow: Identifiable, Hashable {
        var id: String
        var advertised: Bool
        var readyWorkers: Int?
        var config: ConfigProfile?
    }

    struct ProfileDraft: Identifiable, Hashable {
        let id = UUID()
        /// The profile being edited; nil for a new one.
        var originalId: String?
        var profileId = ""
        var backend = ""
        var target = ""
        var machineClass = ""
        var ttl = "8h"
        var idleTimeout = "45m"
        var setup = ""
        var warmImage = "auto"
        var readyWorkers = ""
        var suspendAfter = ""
        var desktop = false
    }

    struct RepoDefault: Identifiable, Hashable {
        var id: String { repository }
        var repository: String
        var profileId: String
    }

    struct RepoDraft: Identifiable, Hashable {
        let id = UUID()
        var original: RepoDefault?
        var repository = ""
        var profileId = ""
    }

    struct RetentionPolicy: Hashable {
        var refreshAfter = "24h"
        var retainUnused = "14d"
        var keepPrevious = false
    }

    /// A prepared worker waiting in the ready pool.
    struct PoolWorker: Identifiable, Hashable {
        var id: String
        var project: String
        var profileId: String
        /// reserve | build
        var purpose: String
        /// ready | preparing | releasing | attention
        var state: String
        var label: String
        var ageMs: Double?
        var expiresAtMs: Double?
        var expired: Bool
        var error: String?
    }

    struct DiskRow: Identifiable, Hashable {
        var id: String { mount }
        var mount: String
        var usedPercent: Double
        var summary: String
    }

    struct NodeHostRow: Identifiable, Hashable {
        var id: String
        var name: String
        var platform: String
        var connected: Bool
        var statsText: String?
        var stats: MachineStats?
    }

    struct EnvItem: Identifiable, Hashable {
        var id: String
        var label: String
        var type: String
        var status: String
        var platform: String?
        var attachedCount: Int
        var capabilities: [String] = []
    }

    struct WorkerProfileRow: Identifiable, Hashable {
        var id: String
        var label: String
        var readyWorkers: Int
    }

    struct CrabboxImageRow: Identifiable, Hashable {
        var id: String
        var checkpointId: String
        var selector: String
        var state: String
        var pinned: Bool
        var held: Bool
        var allocationCount: Int
        var profileId = ""
        var projectLabel: String?
        var isProject = false
        var createdAtMs: Double?
        var lastDemandAtMs: Double?
        var baseCommit: String?
        var runtimeDigest: String?
        var capturePhase: String?
        var retiring = false
        var previousCheckpointId: String?
        var previousCreatedAtMs: Double?
        var previousPinned = false
    }

    struct ProjectItem: Identifiable, Hashable {
        var id: String
        var displayName: String
        var source: String
        var repoRoot: String?
        var observed: Bool
        /// The repository's remote, when the gateway reports one (drawn as "git · example.com/owner/repo").
        var remote: String? = nil
    }

    struct RemoteRepoItem: Identifiable, Hashable {
        var id: String { gitUrl }
        var name: String
        var gitUrl: String
        var description: String?
    }

    struct ForceRemoveWorktreePrompt: Identifiable, Hashable {
        var id: String { worktree.id }
        var worktree: OpenClawSystemsSupport.WorktreeRecord
        var snapshotError: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab
    /// Opened as its own page (Portals today): no family tabs at the top.
    @ObservationIgnored let standalone: Bool
    var handshake: OpenClawHandshakeInfo?
    private var loadingTabs: Set<Tab> = []
    private var loadedTabs: Set<Tab> = []
    var loading: Bool { loadingTabs.contains(tab) }
    var firstLoad: Bool { !loadedTabs.contains(tab) }
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Systems, Backups & Storage
    var machineName = ""
    var osLabel = ""
    var arch = ""
    var nodeVersion = ""
    var cpuCount = 0
    var loadAvgText = ""
    var memUsedText = ""
    var uptimeText = ""
    var lanAddress: String?
    var disks: [DiskRow] = []
    var companionNodes: [NodeHostRow] = []
    var desktopSetupAvailable = false
    var desktopSetupEnabled = false
    var backups: [OpenClawSystemsSupport.BackupTarget] = []
    var backupSchedules: [OpenClawSystemsSupport.BackupSchedule] = []
    var storageLocations: [OpenClawSystemsSupport.StorageLocation] = []
    var probeResults: [String: String] = [:]
    private var systemsRead = 0
    var hostStats: MachineStats?
    var hostSampledAt: Date?
    var desktopSetupState: String?
    var selectedMachineId = "gateway"
    var showStats = true
    var showingMachineDetails = false
    var machineQuery = ""
    var statHistory: [String: [StatSample]] = [:]

    // Cloud Workers & Crabbox
    var environments: [EnvItem] = []
    var workerProfiles: [WorkerProfileRow] = []
    var workersView: WorkersView = .profiles
    var poolKnown = false
    var poolMaxTotal: Int?
    var poolReservedCount = 0
    var poolWorkers: [PoolWorker] = []
    var configLoaded = false
    var configProfiles: [ConfigProfile] = []
    var repoDefaults: [RepoDefault] = []
    var poolLimitDraft = ""
    var retention = RetentionPolicy()
    var retentionDraft = RetentionPolicy()
    var showingRetention = false
    var profileEditor: ProfileDraft?
    var repoEditor: RepoDraft?
    var confirmDeleteProfile: ProfileRow?
    var confirmDeleteRepo: RepoDefault?
    var crabboxImages: [CrabboxImageRow] = []
    var crabboxLegacyLeases: [String] = []
    var confirmDestroyWorker: EnvItem?
    var confirmDeleteImage: CrabboxImageRow?
    /// Roll back asks first, as on the web page.
    var confirmRollbackImage: CrabboxImageRow?
    var showingPrepareSheet = false
    var prepareProfileId = ""
    var prepareProjectPath = ""

    // Worktrees & Projects
    var worktrees: [OpenClawSystemsSupport.WorktreeRecord] = []
    /// `lastActiveAt` per worktree id (the list is drawn newest first, as on the web page).
    var worktreeLastActive: [String: Double] = [:]
    /// What the last clean-up did: a result, not an error.
    var gcSummary: String?
    var projects: [ProjectItem] = []
    var observedProjects: [ProjectItem] = []
    var confirmRemoveWorktree: OpenClawSystemsSupport.WorktreeRecord?
    var forceRemovePrompt: ForceRemoveWorktreePrompt?
    var confirmRemoveProject: ProjectItem?
    var deleteProjectCheckout = false
    var showingCreateWorktree = false
    var wtRepoRoot = ""
    var wtNameDraft = ""
    var wtBaseRefDraft = ""
    var wtBranches: [String] = []

    var showingAddProject = false
    var addProjectMode = 0 // 0: Git URL, 1: Local Path, 2: Search Remote
    var gitUrlDraft = ""
    var localPathDraft = ""
    var projectNameDraft = ""
    var remoteSearchQuery = ""
    var remoteSearchResults: [RemoteRepoItem] = []
    var remoteSearchCompleted: String?
    var remoteSearching = false

    // Portals
    var portals: [OpenClawSystemsSupport.PortalRecord] = []
    var selectedPortalId: String?
    var portalReloadNonce = 0
    var portalsUnsupported = false
    var showingOpenPortal = false
    var portalPortDraft = "3000"
    var portalTitleDraft = ""
    var portalPathDraft = "/"
    var confirmClosePortal: OpenClawSystemsSupport.PortalRecord?

    init(client: any GatewayClient, account: GatewayAccount, initialTab: Tab = .systems) {
        self.client = client
        self.account = account
        self.tab = initialTab
        self.standalone = initialTab != .systems
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }
    var canWrite: Bool { handshake?.hasScope("operator.write") ?? isAdmin }
    var activeWorktrees: [OpenClawSystemsSupport.WorktreeRecord] { worktrees.filter { !$0.isRemoved } }
    var removedWorktrees: [OpenClawSystemsSupport.WorktreeRecord] { worktrees.filter(\.isRemoved) }

    func supports(_ method: String) -> Bool {
        handshake?.supportsMethod(method) ?? true
    }

    func loadAll() async {
        let page = tab
        guard loadingTabs.insert(page).inserted else { return }
        errorMessage = nil
        defer {
            loadingTabs.remove(page)
            loadedTabs.insert(page)
        }
        handshake = client.openClawHandshakeInfo

        // Each destination can be opened directly. A portal should not wait for machine
        // statistics, worker configuration and every repository on the gateway.
        switch page {
        case .systems:
            async let machines: Void = loadSystemsAndBackups()
            await loadEnvironments()
            await machines
        case .workers: await loadWorkersAndCrabbox()
        case .worktrees: await loadWorktreesAndProjects()
        case .portals: await loadPortals()
        }
    }

    // MARK: Systems, Backups & Storage

    func loadSystemsAndBackups() async {
        systemsRead &+= 1
        let read = systemsRead
        do {
            let info = try await client.openClawNativeRequest("system.info", params: .object([:]), timeout: .seconds(15))
            guard !Task.isCancelled, read == systemsRead else { return }
            machineName = info["machineName"]?.string ?? info["hostname"]?.string ?? ""
            osLabel = info["osLabel"]?.string ?? info["platform"]?.string ?? ""
            arch = info["arch"]?.string ?? ""
            nodeVersion = info["nodeVersion"]?.string ?? ""
            cpuCount = info["cpuCount"]?.int ?? 0
            lanAddress = RosterText.trimmed(info["lanAddress"])
            hostStats = Self.parseStats(info)
            hostSampledAt = hostStats == nil ? nil : Date()
            loadAvgText = (hostStats?.loads ?? []).map { String(format: "%.2f", $0) }.joined(separator: " / ")
            uptimeText = ""
            if let up = info["uptimeMs"]?.double, up.isFinite, up >= 0 {
                let totalMins = SafeInt.clamped((up / 60_000).rounded(.down), min: 0)
                let hrs = totalMins / 60
                let mins = totalMins % 60
                uptimeText = hrs > 0 ? "\(hrs)h \(mins)m" : "\(mins)m"
            }
            let fmt = ByteCountFormatter()
            fmt.countStyle = .memory
            memUsedText = ""
            if let total = hostStats?.memTotal, let used = hostStats?.memUsed,
               let totalExact = SafeInt.exact(total), let usedExact = SafeInt.exact(used) {
                memUsedText = "\(fmt.string(fromByteCount: Int64(usedExact))) / \(fmt.string(fromByteCount: Int64(totalExact)))"
            }
            disks = (info["disks"]?.array ?? []).compactMap { d in
                guard let mount = RosterText.trimmed(d["mount"]) ?? RosterText.trimmed(d["path"]) else { return nil }
                let freeBytes = d["freeBytes"]?.double ?? d["availableBytes"]?.double
                let totalBytes = d["totalBytes"]?.double
                let pct: Double
                if let used = d["usedPercent"]?.double, used.isFinite {
                    pct = min(100, max(0, used))
                } else if let freeBytes, let totalBytes, totalBytes > 0, freeBytes >= 0, freeBytes <= totalBytes {
                    pct = (totalBytes - freeBytes) / totalBytes * 100
                } else {
                    return nil
                }
                let free = freeBytes.flatMap { $0 >= 0 ? SafeInt.exact($0) : nil }.map { fmt.string(fromByteCount: Int64($0)) } ?? "?"
                let tot = totalBytes.flatMap { $0 >= 0 ? SafeInt.exact($0) : nil }.map { fmt.string(fromByteCount: Int64($0)) } ?? "?"
                return DiskRow(mount: mount, usedPercent: pct, summary: "\(free) free of \(tot)")
            }
        } catch {
            guard !Task.isCancelled, read == systemsRead else { return }
            hostStats = nil
            hostSampledAt = nil
            loadAvgText = ""
            uptimeText = ""
            memUsedText = ""
            disks = []
            if tab == .systems, !OpenClawErrors.isUnknownMethod(error) { errorMessage = OpenClawErrors.message(for: error) }
        }

        let nodeList = try? await client.openClawNativeRequest("node.list", params: .object([:]), timeout: .seconds(12))
        guard !Task.isCancelled, read == systemsRead else { return }
        if let nl = nodeList {
            companionNodes = (nl["nodes"]?.array ?? []).compactMap { n in
                guard let id = n["nodeId"]?.string else { return nil }
                var stats: String?
                if let hs = n["hostStats"]?.object {
                    var parts: [String] = []
                    if let cpu = hs["cpu"]?.double ?? hs["cpuPercent"]?.double { parts.append(String(format: "CPU %.0f%%", cpu)) }
                    if let tot = hs["memoryTotalBytes"]?.double ?? hs["memTotal"]?.double,
                       let free = hs["memoryFreeBytes"]?.double ?? hs["memFree"]?.double, tot > 0 {
                        parts.append(String(format: "RAM %.0f%%", ((tot - free) / tot) * 100))
                    }
                    if !parts.isEmpty { stats = parts.joined(separator: " · ") }
                }
                return NodeHostRow(
                    id: id,
                    name: RosterText.trimmed(n["displayName"]) ?? id,
                    platform: n["platform"]?.string ?? "node",
                    connected: n["connected"]?.bool ?? false,
                    statsText: stats,
                    stats: Self.parseStats(n["hostStats"])
                )
            }
        }

        do {
            let bk = try await client.openClawNativeRequest("backup.status", params: .object([:]), timeout: .seconds(15))
            guard !Task.isCancelled, read == systemsRead else { return }
            let snap = OpenClawSystemsSupport.parseBackupStatus(bk)
            backups = snap.targets
            backupSchedules = snap.schedules
            storageLocations = snap.locations
        } catch {
            guard !Task.isCancelled, read == systemsRead else { return }
            backups = []
            backupSchedules = []
            storageLocations = []
            if tab == .systems, !OpenClawErrors.isUnknownMethod(error) { errorMessage = OpenClawErrors.message(for: error) }
        }

        // Fallback to `storage.locations.list` only if `backup.status.locations` was empty.
        if storageLocations.isEmpty,
           let locsRes = try? await client.openClawNativeRequest("storage.locations.list", params: .object([:]), timeout: .seconds(12)) {
            guard !Task.isCancelled, read == systemsRead else { return }
            storageLocations = (locsRes["locations"]?.array ?? []).compactMap { l in
                guard let name = RosterText.trimmed(l["name"]) else { return nil }
                return OpenClawSystemsSupport.StorageLocation(
                    name: name,
                    provider: l["provider"]?.string ?? "local",
                    displayTarget: RosterText.trimmed(l["displayTarget"]),
                    encrypted: l["encrypted"]?.bool ?? false
                )
            }
        }
        guard !Task.isCancelled, read == systemsRead else { return }
        recordStatSamples(includeNodes: nodeList != nil)
    }

    // MARK: Machines

    static func parseStats(_ value: JSONValue?) -> MachineStats? {
        guard let value, value.object != nil else { return nil }
        let loads = (value["loadAverage"]?.array ?? value["loadAvg"]?.array ?? []).compactMap(\.double)
        let total = value["memoryTotalBytes"]?.double ?? value["memTotal"]?.double
        let free = value["memoryFreeBytes"]?.double ?? value["memFree"]?.double
        var available = value["diskAvailableBytes"]?.double
        var diskTotal = value["diskTotalBytes"]?.double
        if available == nil, let first = value["disks"]?.array?.first {
            available = first["availableBytes"]?.double ?? first["freeBytes"]?.double
            diskTotal = first["totalBytes"]?.double
        }
        var used: Double?
        if let total, let free, total > 0 { used = max(0, total - free) }
        let stats = MachineStats(
            load1: loads.first,
            loads: Array(loads.prefix(3)),
            cores: value["cpuCount"]?.int,
            memUsed: used,
            memTotal: total,
            diskAvailable: available,
            diskTotal: diskTotal,
            updatedAtMs: value["updatedAtMs"]?.double
        )
        if stats.load1 == nil, stats.memTotal == nil, stats.diskAvailable == nil { return nil }
        return stats
    }

    static func statusWord(_ status: String) -> (word: String, online: Bool) {
        switch status.lowercased() {
        case "available", "running", "ready", "online", "idle": ("Online", true)
        case "starting": ("Starting", true)
        case "stopping": ("Stopping", false)
        case "error": ("Error", false)
        default: ("Offline", false)
        }
    }

    /// The gateway host first, then workers, then paired nodes (the machine picker's order).
    var machines: [Machine] {
        let host = environments.first { $0.type == "local" }
        var out: [Machine] = [Machine(
            id: "gateway",
            name: machineName.isEmpty ? "Gateway host" : machineName,
            kind: .host,
            status: "Online",
            online: true,
            platform: arch.isEmpty ? osLabel : "\(osLabel) (\(arch))",
            identifier: host?.id ?? "gateway",
            capabilities: host?.capabilities ?? [],
            attachedCount: 0,
            stats: hostStats
        )]
        for env in environments where env.type == "worker" {
            let state = Self.statusWord(env.status)
            out.append(Machine(
                id: env.id, name: env.label, kind: .worker, status: state.word, online: state.online,
                platform: env.platform ?? "", identifier: env.id, capabilities: env.capabilities,
                attachedCount: env.attachedCount, stats: nil
            ))
        }
        for node in companionNodes {
            let env = environments.first { $0.id == "node:\(node.id)" }
            out.append(Machine(
                id: "node:\(node.id)", name: node.name, kind: .node,
                status: node.connected ? "Online" : "Offline", online: node.connected,
                platform: node.platform, identifier: node.id, capabilities: env?.capabilities ?? [],
                attachedCount: env?.attachedCount ?? 0, stats: node.stats
            ))
        }
        return out
    }

    var selectedMachine: Machine {
        let all = machines
        return all.first { $0.id == selectedMachineId } ?? all[0]
    }

    /// When a machine's figures were taken.
    func sampledAt(_ machine: Machine) -> Date? {
        if machine.kind == .host { return hostSampledAt }
        return machine.stats?.updatedAtMs.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    private func recordStatSamples(includeNodes: Bool) {
        let now = Date().timeIntervalSince1970 * 1000
        let all = machines
        let known = Set(all.map(\.id))
        statHistory = statHistory.filter { known.contains($0.key) }
        for machine in all {
            guard let stats = machine.stats, includeNodes || machine.kind != .node else { continue }
            let at = sampledAt(machine).map { $0.timeIntervalSince1970 * 1000 } ?? now
            var samples = statHistory[machine.id] ?? []
            if let last = samples.last, at <= last.at { continue }
            samples.append(StatSample(at: at, load: stats.load1, memUsed: stats.memUsed, diskAvailable: stats.diskAvailable))
            statHistory[machine.id] = Array(samples.suffix(120))
        }
    }

    func probeStorageLocation(_ name: String) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("storage.locations.probe", params: .object(["name": .string(name)]), timeout: .seconds(20))
            let state = res["state"]?.string ?? "unknown"
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            let free = res["freeBytes"]?.double.flatMap { $0 >= 0 ? SafeInt.exact($0) : nil }.map { fmt.string(fromByteCount: Int64($0)) }
            let msg = RosterText.trimmed(res["message"])
            let summary = [state.uppercased(), free.map { "\($0) free" }, msg].compactMap { $0 }.joined(separator: " · ")
            probeResults[name] = summary
            noticeMessage = "Probed storage \"\(name)\": \(state)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func enableHostDesktop() async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12))
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: .object(["desktop": .object(["host": .object(["enabled": .bool(true)])])]),
                note: "systems: enable host desktop",
                baseHash: snap.hash
            )
            desktopSetupEnabled = true
            noticeMessage = "Enabled Host Desktop on gateway."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Workers & Crabbox

    func loadWorkersAndCrabbox() async {
        async let inventory: Void = loadEnvironments()
        async let images: Void = loadCrabboxImages()
        await loadCloudConfig()
        _ = await (inventory, images)
    }

    /// `environments.list` alone: what the Pool view asks for again every 10 seconds.
    func loadEnvironments() async {
        do {
            let env = try await client.openClawNativeRequest("environments.list", params: .object([
                "includeDesktopSetup": .bool(true),
                "includePreparedDetails": .bool(true),
            ]), timeout: .seconds(15))
            desktopSetupAvailable = false
            desktopSetupEnabled = false
            desktopSetupState = nil
            environments = (env["environments"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string else { return nil }
                let type = e["type"]?.string ?? "local"
                if type == "local", let ds = e["desktopSetup"]?.object {
                    desktopSetupAvailable = ds["supported"]?.bool ?? true
                    desktopSetupEnabled = ds["enabled"]?.bool ?? false
                    desktopSetupState = RosterText.trimmed(ds["state"])
                }
                let fallbackLabel = RosterText.trimmed(e["displayName"]) ?? RosterText.trimmed(e["label"]) ?? id
                return EnvItem(
                    id: id,
                    label: fallbackLabel,
                    type: type,
                    status: e["status"]?.string ?? "unknown",
                    platform: RosterText.trimmed(e["platform"]),
                    attachedCount: e["worker"]?["attachedSessionIds"]?.array?.count ?? 0,
                    capabilities: (e["capabilities"]?.array ?? []).compactMap(\.string)
                )
            }
            workerProfiles = (env["profiles"]?.array ?? []).compactMap { p in
                guard let id = RosterText.trimmed(p["id"]) else { return nil }
                return WorkerProfileRow(
                    id: id,
                    label: RosterText.trimmed(p["label"]) ?? RosterText.trimmed(p["name"]) ?? id,
                    readyWorkers: p["readyWorkers"]?.int ?? 0
                )
            }
            applyPreparedPool(env)
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .workers { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}
    }

    /// The ready pool, read the way the web page reads it: prepared workers nobody has taken yet.
    private func applyPreparedPool(_ env: JSONValue) {
        guard let pool = env["preparedPool"], pool.object != nil else {
            poolKnown = false
            poolMaxTotal = nil
            poolReservedCount = 0
            poolWorkers = []
            return
        }
        poolKnown = true
        poolMaxTotal = pool["maxTotal"]?.int
        let reserved = Set((pool["reservedEnvironmentIds"]?.array ?? []).compactMap(\.string))
        poolReservedCount = reserved.count
        let now = Date().timeIntervalSince1970 * 1000
        poolWorkers = (env["environments"]?.array ?? []).compactMap { e in
            guard let id = e["id"]?.string, let worker = e["worker"], worker.object != nil,
                  let details = e["preparation"]?["details"], details.object != nil else { return nil }
            let workerState = worker["state"]?.string ?? ""
            guard workerState != "destroyed" else { return nil }
            let attached = worker["attachedSessionIds"]?.array?.count ?? 0
            let unconsumed = details["consumedAtMs"]?.double == nil
            guard reserved.contains(id) || (unconsumed && attached == 0) else { return nil }
            let status = e["status"]?.string ?? ""
            let expires = details["expiresAtMs"]?.double
            let expired = expires.map { $0 <= now } ?? false
            let state: String
            if status == "error" {
                state = "attention"
            } else if worker["destroyRequestedAtMs"]?.double != nil || status == "stopping" {
                state = "releasing"
            } else if expired || status == "unavailable" {
                state = "attention"
            } else if workerState == "ready" {
                state = "ready"
            } else if status == "starting" {
                state = "preparing"
            } else {
                state = "attention"
            }
            let label: String
            switch state {
            case "releasing": label = "Releasing"
            case "ready": label = "Ready"
            case "preparing": label = "Preparing"
            default: label = expired ? "Expired" : "Needs attention"
            }
            return PoolWorker(
                id: id,
                project: RosterText.trimmed(details["project"]?["label"]) ?? "Unknown project",
                profileId: RosterText.trimmed(worker["profileId"]) ?? "",
                purpose: e["preparation"]?["purpose"]?.string ?? "",
                state: state,
                label: label,
                ageMs: worker["ageMs"]?.double,
                expiresAtMs: expires,
                expired: expired,
                error: RosterText.trimmed(worker["error"])
            )
        }
    }

    func loadCrabboxImages() async {
        if isAdmin && supports("crabbox.images.list") {
            do {
                let cb = try await client.openClawNativeRequest("crabbox.images.list", params: .object([:]), timeout: .seconds(15))
                crabboxImages = (cb["images"]?.array ?? []).enumerated().compactMap { idx, img in
                    let cpId = RosterText.trimmed(img["checkpointId"]) ?? ""
                    let selector = RosterText.trimmed(img["selector"]) ?? RosterText.trimmed(img["profileId"]) ?? "image-\(idx)"
                    guard !cpId.isEmpty || !selector.isEmpty else { return nil }
                    return CrabboxImageRow(
                        id: cpId.isEmpty ? "\(selector)-\(idx)" : cpId,
                        checkpointId: cpId,
                        selector: selector,
                        state: img["state"]?.string ?? "ready",
                        pinned: img["pinned"]?.bool ?? false,
                        held: img["held"]?.bool ?? false,
                        allocationCount: img["allocationCount"]?.int ?? 0,
                        profileId: RosterText.trimmed(img["profileId"]) ?? "",
                        projectLabel: RosterText.trimmed(img["projectLabel"]),
                        isProject: RosterText.trimmed(img["projectKey"]) != nil,
                        createdAtMs: img["createdAtMs"]?.double,
                        lastDemandAtMs: img["lastDemandAtMs"]?.double,
                        baseCommit: RosterText.trimmed(img["baseCommit"]),
                        runtimeDigest: RosterText.trimmed(img["runtimeIdentity"]?["nodeBootstrapSha256"]).map { String($0.prefix(12)) },
                        capturePhase: RosterText.trimmed(img["capture"]?["phase"]),
                        retiring: cpId.isEmpty ? false : RosterText.trimmed(img["retirement"]?["checkpointId"]) == cpId,
                        previousCheckpointId: RosterText.trimmed(img["previous"]?["checkpointId"]),
                        previousCreatedAtMs: img["previous"]?["createdAtMs"]?.double,
                        previousPinned: img["previous"]?["pinned"]?.bool ?? false
                    )
                }
                crabboxLegacyLeases = (cb["legacyLeases"]?.array ?? []).compactMap { RosterText.trimmed($0["selector"]) }
            } catch let err where !OpenClawErrors.isUnknownMethod(err) {
                if tab == .workers { errorMessage = OpenClawErrors.message(for: err) }
            } catch {}
        }
    }

    func destroyWorker(_ env: EnvItem) async {
        // Strictly gated on `type == "worker"` and NEVER sends `force: true`!
        guard isAdmin, OpenClawSystemsSupport.canDestroyEnvironment(type: env.type) else { return }
        confirmDestroyWorker = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let params = OpenClawSystemsSupport.buildDestroyEnvironmentParams(environmentId: env.id)
            _ = try await client.openClawNativeRequest("environments.destroy", params: params, timeout: .seconds(25))
            noticeMessage = "Destroyed worker \(env.label)."
            await loadWorkersAndCrabbox()
        } catch {
            let msg = OpenClawErrors.message(for: error)
            if msg.lowercased().contains("invalid_state") || msg.lowercased().contains("attached") {
                errorMessage = "Worker \"\(env.label)\" still has attached sessions. Reclaim or close those sessions before destroying it."
            } else {
                errorMessage = msg
            }
        }
    }

    func createWorker(profileId: String) async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("environments.create", params: .object([
                "profileId": .string(profileId),
                "idempotencyKey": .string(UUID().uuidString),
            ]), timeout: .seconds(45))
            noticeMessage = "Created cloud worker from profile \(profileId)."
            await loadWorkersAndCrabbox()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func prepareWorkerSnapshot() async {
        let prof = prepareProfileId.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = prepareProjectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !prof.isEmpty, !path.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("environments.prepare", params: .object([
                "profileId": .string(prof),
                "projectPath": .string(path),
            ]), timeout: .seconds(45))
            showingPrepareSheet = false
            noticeMessage = "Started warm snapshot prepare for \(prof)."
            await loadWorkersAndCrabbox()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func pinCrabboxImage(_ img: CrabboxImageRow, pinned: Bool) async {
        guard isAdmin, !img.checkpointId.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest(
                "crabbox.images.pin",
                params: OpenClawSystemsSupport.buildCrabboxPinParams(checkpointId: img.checkpointId, pinned: pinned),
                timeout: .seconds(20)
            )
            noticeMessage = pinned ? "Pinned warm image." : "Unpinned warm image."
            await loadWorkersAndCrabbox()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    /// Restores the image's previous checkpoint as the current one (the checkpoint the web page sends).
    func rollbackCrabboxImage(_ img: CrabboxImageRow) async {
        confirmRollbackImage = nil
        guard isAdmin, let previous = img.previousCheckpointId, !previous.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest(
                "crabbox.images.rollback",
                params: OpenClawSystemsSupport.buildCrabboxCheckpointParams(checkpointId: previous),
                timeout: .seconds(30)
            )
            noticeMessage = "Rolled back to snapshot \(previous.prefix(12))."
            await loadWorkersAndCrabbox()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func deleteCrabboxImage(_ img: CrabboxImageRow) async {
        guard isAdmin, !img.checkpointId.isEmpty else { return }
        confirmDeleteImage = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest(
                "crabbox.images.delete",
                params: OpenClawSystemsSupport.buildCrabboxCheckpointParams(checkpointId: img.checkpointId),
                timeout: .seconds(30)
            )
            noticeMessage = "Deleted warm image \(img.checkpointId.prefix(12))."
            await loadWorkersAndCrabbox()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func recoverCrabboxCapture(selector: String) async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest(
                "crabbox.images.recover",
                params: OpenClawSystemsSupport.buildCrabboxRecoverParams(selector: selector),
                timeout: .seconds(25)
            )
            noticeMessage = "Recovered Crabbox capture state for \(selector)."
            await loadWorkersAndCrabbox()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    // MARK: Cloud worker settings (the gateway's config: `cloudWorkers.*`, as the web page writes them)

    /// Profiles, repository defaults and the pool limit can be changed: an administrator with the config loaded.
    var canManageCloud: Bool { isAdmin && configLoaded }

    /// Config profiles first (by id), then profiles the gateway advertises that the config does not hold.
    var profileRows: [ProfileRow] {
        var rows = configProfiles.map { profile in
            let live = workerProfiles.first { $0.id == profile.id }
            return ProfileRow(id: profile.id, advertised: live != nil, readyWorkers: live?.readyWorkers, config: profile)
        }
        for live in workerProfiles where !rows.contains(where: { $0.id == live.id }) {
            rows.append(ProfileRow(id: live.id, advertised: true, readyWorkers: live.readyWorkers, config: nil))
        }
        return rows
    }

    func loadCloudConfig() async {
        guard isAdmin else { return }
        guard let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) else {
            configLoaded = false
            if tab == .workers { errorMessage = "Couldn’t refresh worker settings. Editing is unavailable until they load." }
            return
        }
        let config = snap.effectiveConfig
        let cloud = config["cloudWorkers"]
        configProfiles = (cloud?["profiles"]?.object ?? [:]).compactMap { id, value -> ConfigProfile? in
            guard value.object != nil else { return nil }
            let settings = value["settings"]
            func text(_ key: String) -> String { RosterText.trimmed(settings?[key]) ?? "" }
            let warm: String = switch settings?["warmImage"]?.bool {
            case .some(true): "on"
            case .some(false): "off"
            case .none: "auto"
            }
            return ConfigProfile(
                id: id,
                providerId: RosterText.trimmed(value["provider"]) ?? "",
                install: value["install"]?.string == "npm" ? "npm" : "bundle",
                backend: text("provider"),
                target: text("target"),
                machineClass: text("class"),
                ttl: text("ttl"),
                idleTimeout: text("idleTimeout"),
                setup: text("setup"),
                warmImage: warm,
                readyWorkers: value["readyWorkers"]?.int.map(String.init) ?? "",
                suspendAfter: RosterText.trimmed(value["suspendAfter"]) ?? "",
                desktop: settings?["desktop"]?.bool == true
            )
        }
        .sorted { $0.id < $1.id }
        repoDefaults = (cloud?["projectProfiles"]?.object ?? [:]).compactMap { repository, value in
            value.string.map { RepoDefault(repository: repository, profileId: $0) }
        }
        .sorted { $0.repository < $1.repository }
        poolLimitDraft = cloud?["preparedPool"]?["maxTotal"]?.int.map(String.init) ?? ""
        let warm = config["plugins"]?["entries"]?["crabbox"]?["config"]?["warmImages"]
        retention = RetentionPolicy(
            refreshAfter: warm?["refreshAfter"]?.string ?? "24h",
            retainUnused: warm?["retainUnused"]?.string ?? "14d",
            keepPrevious: warm?["keepPrevious"]?.int == 1
        )
        configLoaded = true
    }

    /// One merge patch to the gateway's config, on a fresh hash (the call `enableHostDesktop` makes).
    private func patchCloudConfig(_ patch: JSONValue, note: String, success: String) async -> Bool {
        guard isAdmin else {
            errorMessage = "Administrator access is required to manage cloud worker profiles."
            return false
        }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12))
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patch, note: note, baseHash: snap.hash)
            noticeMessage = success
            await loadCloudConfig()
            await loadEnvironments()
            return true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            return false
        }
    }

    func savePoolLimit() async {
        let text = poolLimitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty, Int(text) == nil || !text.allSatisfy(\.isNumber) {
            errorMessage = "Enter a whole number for the prepared pool, or leave it empty for the default."
            return
        }
        let value: JSONValue = Int(text).map { .number(Double($0)) } ?? .null
        _ = await patchCloudConfig(
            .object(["cloudWorkers": .object(["preparedPool": .object(["maxTotal": value])])]),
            note: "cloud workers: update repository defaults or prepared pool",
            success: "Saved the prepared pool."
        )
    }

    func draft(for profile: ConfigProfile) -> ProfileDraft {
        ProfileDraft(
            originalId: profile.id, profileId: profile.id, backend: profile.backend, target: profile.target,
            machineClass: profile.machineClass, ttl: profile.ttl.isEmpty ? "8h" : profile.ttl,
            idleTimeout: profile.idleTimeout.isEmpty ? "45m" : profile.idleTimeout, setup: profile.setup,
            warmImage: profile.warmImage, readyWorkers: profile.readyWorkers, suspendAfter: profile.suspendAfter,
            desktop: profile.desktop
        )
    }

    /// What is wrong with a profile draft, in plain words; nil when it can be saved.
    func problem(in draft: ProfileDraft) -> String? {
        let id = draft.profileId
        let idOK = id.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil
        if !idOK { return "The profile ID needs letters, numbers, dashes or underscores, and must start with a letter or number." }
        if draft.originalId == nil, configProfiles.contains(where: { $0.id == id }) { return "A profile with this ID already exists." }
        if let original = draft.originalId, !configProfiles.contains(where: { $0.id == original }) { return "This profile is no longer in the config." }
        if draft.backend.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the Crabbox backend." }
        if draft.target.count > 64 { return "The operating system is too long." }
        if draft.warmImage == "on", !draft.target.isEmpty, draft.target != "linux" { return "Warm images need the linux operating system." }
        let machineClass = draft.machineClass.trimmingCharacters(in: .whitespaces)
        if machineClass.isEmpty || machineClass.count > 128 { return "Enter the machine class." }
        let duration = "^\\+?((\\d+(\\.\\d*)?|\\.\\d+)(ns|us|ms|s|m|h))+$"
        for (name, value) in [("Max lifetime", draft.ttl), ("Idle stop", draft.idleTimeout)] {
            let text = value.trimmingCharacters(in: .whitespaces)
            let valid = text.range(of: duration, options: .regularExpression) != nil && text.contains(where: { $0.isNumber && $0 != "0" })
            if !valid { return "\(name) needs a duration such as 8h or 45m." }
        }
        let ready = draft.readyWorkers.trimmingCharacters(in: .whitespaces)
        if !ready.isEmpty, Int(ready) == nil || !ready.allSatisfy(\.isNumber) { return "Ready workers needs a whole number." }
        let suspend = draft.suspendAfter.trimmingCharacters(in: .whitespaces)
        if !suspend.isEmpty, suspend.range(of: "^\\d+(\\.\\d+)?(ms|s|m|h|d)$", options: .regularExpression) == nil {
            return "Suspend after needs a duration such as 30m."
        }
        return nil
    }

    /// Adds or changes a profile. Keys this sheet does not show (setup environment, binary) are left as they are.
    func saveProfile(_ draft: ProfileDraft) async -> Bool {
        if let problem = self.problem(in: draft) {
            errorMessage = problem
            return false
        }
        let id = draft.originalId ?? draft.profileId
        let existing = configProfiles.first { $0.id == id }
        func optional(_ text: String) -> JSONValue {
            let cut = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return cut.isEmpty ? .null : .string(cut)
        }
        let settings: [String: JSONValue] = [
            "provider": .string(draft.backend.trimmingCharacters(in: .whitespaces)),
            "target": optional(draft.target),
            "class": .string(draft.machineClass.trimmingCharacters(in: .whitespaces)),
            "ttl": .string(draft.ttl.trimmingCharacters(in: .whitespaces)),
            "idleTimeout": .string(draft.idleTimeout.trimmingCharacters(in: .whitespaces)),
            "setup": optional(draft.setup),
            "warmImage": draft.warmImage == "auto" ? .null : .bool(draft.warmImage == "on"),
            "desktop": draft.desktop ? .bool(true) : .null,
        ]
        let ready = draft.readyWorkers.trimmingCharacters(in: .whitespaces)
        let provider = existing.map { $0.providerId.isEmpty ? "crabbox" : $0.providerId } ?? "crabbox"
        let profile: [String: JSONValue] = [
            "provider": .string(provider),
            "install": .string(existing?.install == "npm" ? "npm" : "bundle"),
            "readyWorkers": Int(ready).map { .number(Double($0)) } ?? .null,
            "suspendAfter": optional(draft.suspendAfter),
            "settings": .object(settings),
        ]
        let saved = await patchCloudConfig(
            .object(["cloudWorkers": .object(["profiles": .object([id: .object(profile)])])]),
            note: "cloud workers: update profile",
            success: draft.originalId == nil ? "Added profile \(id)." : "Saved profile \(id)."
        )
        if saved { profileEditor = nil }
        return saved
    }

    /// Removes a profile, and the repository defaults that point at it (as the web page does).
    func deleteProfile(_ row: ProfileRow) async {
        confirmDeleteProfile = nil
        guard configProfiles.contains(where: { $0.id == row.id }) else {
            errorMessage = "This profile is no longer in the config."
            return
        }
        var cloud: [String: JSONValue] = ["profiles": .object([row.id: .null])]
        let orphans = repoDefaults.filter { $0.profileId == row.id }
        if !orphans.isEmpty {
            cloud["projectProfiles"] = .object(Dictionary(uniqueKeysWithValues: orphans.map { ($0.repository, JSONValue.null) }))
        }
        _ = await patchCloudConfig(.object(["cloudWorkers": .object(cloud)]), note: "cloud workers: delete profile", success: "Deleted profile \(row.id).")
    }

    /// `host/owner/repo`, lower case: how the config names a repository.
    static func repositoryIdentity(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("git@") {
            text = String(text.dropFirst(4)).replacingOccurrences(of: ":", with: "/")
        } else if let scheme = text.range(of: "://") {
            text = String(text[scheme.upperBound...])
            if let at = text.firstIndex(of: "@"), let slash = text.firstIndex(of: "/"), at < slash {
                text = String(text[text.index(after: at)...])
            }
        }
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count >= 3, let host = parts.first, host.contains(".") || host == "localhost" else { return nil }
        if parts.contains(where: { $0 == "." || $0 == ".." || $0.contains("\\") || $0.contains(" ") }) { return nil }
        return parts.joined(separator: "/").lowercased()
    }

    func saveRepository(_ draft: RepoDraft) async -> Bool {
        guard let repository = Self.repositoryIdentity(draft.repository) else {
            errorMessage = "Enter a repository such as github.com/example/storefront."
            return false
        }
        guard configProfiles.contains(where: { $0.id == draft.profileId }) else {
            errorMessage = "Choose a profile for this repository."
            return false
        }
        if repository != draft.original?.repository, repoDefaults.contains(where: { $0.repository == repository }) {
            errorMessage = "This repository already has a default profile."
            return false
        }
        var entries: [String: JSONValue] = [repository: .string(draft.profileId)]
        if let old = draft.original?.repository, old != repository { entries[old] = .null }
        let saved = await patchCloudConfig(
            .object(["cloudWorkers": .object(["projectProfiles": .object(entries)])]),
            note: "cloud workers: update repository defaults or prepared pool",
            success: "Saved the default profile for \(repository)."
        )
        if saved { repoEditor = nil }
        return saved
    }

    func deleteRepository(_ repo: RepoDefault) async {
        confirmDeleteRepo = nil
        let saved = await patchCloudConfig(
            .object(["cloudWorkers": .object(["projectProfiles": .object([repo.repository: .null])])]),
            note: "cloud workers: update repository defaults or prepared pool",
            success: "Removed the default profile for \(repo.repository)."
        )
        if saved { repoEditor = nil }
    }

    func saveRetention() async {
        let draft = retentionDraft
        let fields = [draft.refreshAfter, draft.retainUnused].map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.allSatisfy({ !$0.isEmpty }) else {
            errorMessage = "Enter both durations, such as 24h and 14d."
            return
        }
        let warm: [String: JSONValue] = [
            "refreshAfter": .string(fields[0]),
            "retainUnused": .string(fields[1]),
            "keepPrevious": .number(draft.keepPrevious ? 1 : 0),
        ]
        let patch: JSONValue = .object(["plugins": .object(["entries": .object(["crabbox": .object(["config": .object(["warmImages": .object(warm)])])])])])
        if await patchCloudConfig(patch, note: "cloud workers: update snapshot retention policy", success: "Saved the retention policy.") {
            showingRetention = false
        }
    }

    // MARK: Worktrees & Projects

    func loadWorktreesAndProjects() async {
        do {
            let wt = try await client.openClawNativeRequest("worktrees.list", params: .object([:]), timeout: .seconds(15))
            worktrees = OpenClawSystemsSupport.parseWorktrees(wt)
            var active: [String: Double] = [:]
            for record in wt["worktrees"]?.array ?? [] {
                if let id = RosterText.trimmed(record["id"]), let at = record["lastActiveAt"]?.double { active[id] = at }
            }
            worktreeLastActive = active
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .worktrees { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

        do {
            let pr = try await client.openClawNativeRequest("projects.list", params: .object(["includeObserved": .bool(true)]), timeout: .seconds(15))
            projects = (pr["projects"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return ProjectItem(
                    id: id,
                    displayName: p["displayName"]?.string ?? id,
                    source: p["source"]?.string ?? "workspace",
                    repoRoot: RosterText.trimmed(p["repoRoot"]) ?? RosterText.trimmed(p["root"]) ?? RosterText.trimmed(p["path"]),
                    observed: false,
                    remote: RosterText.trimmed(p["remote"]) ?? RosterText.trimmed(p["gitUrl"])
                )
            }
            observedProjects = (pr["observedProjects"]?.array ?? []).compactMap { p in
                guard let root = RosterText.trimmed(p["repoRoot"]) ?? RosterText.trimmed(p["path"]) else { return nil }
                return ProjectItem(
                    id: root,
                    displayName: RosterText.trimmed(p["displayName"]) ?? (root as NSString).lastPathComponent,
                    source: "observed",
                    repoRoot: root,
                    observed: true
                )
            }
            if wtRepoRoot.isEmpty, let first = projects.compactMap(\.repoRoot).first {
                wtRepoRoot = first
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .worktrees { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}
    }

    func loadBranchesForWorktreeRepo() async {
        let root = wtRepoRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return }
        if let res = try? await client.openClawNativeRequest("worktrees.branches", params: .object(["repoRoot": .string(root)]), timeout: .seconds(15)) {
            // The base branch may stay empty ("Remote default"); the branches only feed the suggestions.
            wtBranches = (res["branches"]?.array ?? []).compactMap { RosterText.trimmed($0["name"]) }
        } else {
            wtBranches = []
        }
    }

    /// Active and restorable worktrees in one list, newest activity first.
    var sortedWorktrees: [OpenClawSystemsSupport.WorktreeRecord] {
        worktrees.sorted { (worktreeLastActive[$0.id] ?? 0) > (worktreeLastActive[$1.id] ?? 0) }
    }

    /// Opens or closes the New worktree rows at the top of the card.
    func toggleCreateWorktree() {
        guard isAdmin else { return }
        showingCreateWorktree.toggle()
        if showingCreateWorktree { Task { await loadBranchesForWorktreeRepo() } }
    }

    func openSession(_ key: String) {
        guard !key.isEmpty else { return }
        NotificationHub.shared.openChat?(key, nil)
    }

    func createWorktree() async {
        let root = wtRepoRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !root.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = ["repoRoot": .string(root)]
        let name = wtNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { params["name"] = .string(name) }
        let baseRef = wtBaseRefDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !baseRef.isEmpty { params["baseRef"] = .string(baseRef) }
        do {
            _ = try await client.openClawNativeRequest("worktrees.create", params: .object(params), timeout: .seconds(30))
            showingCreateWorktree = false
            wtNameDraft = ""
            noticeMessage = "Created worktree."
            await loadWorktreesAndProjects()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeWorktree(_ wt: OpenClawSystemsSupport.WorktreeRecord, force: Bool = false) async {
        guard isAdmin else { return }
        confirmRemoveWorktree = nil
        forceRemovePrompt = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = ["id": .string(wt.id)]
        if force { params["force"] = .bool(true) }
        do {
            let res = try await client.openClawNativeRequest("worktrees.remove", params: .object(params), timeout: .seconds(25))
            let outcome = OpenClawSystemsSupport.evaluateWorktreeRemoveResult(res)
            if outcome.removed {
                noticeMessage = "Removed worktree \(wt.name)."
                await loadWorktreesAndProjects()
            } else if let snapErr = outcome.snapshotError, !force {
                // Explicitly prompt for user data-loss confirmation naming `snapshotError` before `force: true`!
                forceRemovePrompt = ForceRemoveWorktreePrompt(worktree: wt, snapshotError: snapErr)
            } else {
                errorMessage = outcome.snapshotError ?? "Worktree \(wt.name) was not removed."
            }
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func restoreWorktree(_ wt: OpenClawSystemsSupport.WorktreeRecord) async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("worktrees.restore", params: .object(["id": .string(wt.id)]), timeout: .seconds(30))
            noticeMessage = "Restored worktree \(wt.name)."
            await loadWorktreesAndProjects()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func gcWorktrees() async {
        guard isAdmin else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; gcSummary = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("worktrees.gc", params: .object([:]), timeout: .seconds(30))
            let gc = OpenClawSystemsSupport.parseWorktreesGcResult(res)
            let summary = "Clean up finished: \(gc.removedCount) removed, \(gc.orphansDeleted) orphans deleted, \(gc.snapshotsPruned) snapshots pruned, \(gc.protectedCount) protected."
            // A result, not an error: it shows as a plain note above the card.
            gcSummary = gc.issues.isEmpty ? summary : "\(summary) Issues: \(gc.issues.prefix(2).joined(separator: "; "))"
            await loadWorktreesAndProjects()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func addProjectByGitUrl(_ url: String? = nil, name: String? = nil) async {
        let target = (url ?? gitUrlDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = ["gitUrl": .string(target)]
        let cleanName = (name ?? projectNameDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty { params["name"] = .string(cleanName) }
        do {
            _ = try await client.openClawNativeRequest("projects.add", params: .object(params), timeout: .seconds(45))
            showingAddProject = false; gitUrlDraft = ""; projectNameDraft = ""
            noticeMessage = "Added Git repository."
            await loadWorktreesAndProjects()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func registerLocalProject(path: String? = nil, name: String? = nil) async {
        let target = (path ?? localPathDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !target.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = ["path": .string(target)]
        let cleanName = (name ?? projectNameDraft).trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanName.isEmpty { params["name"] = .string(cleanName) }
        do {
            _ = try await client.openClawNativeRequest("projects.register", params: .object(params), timeout: .seconds(25))
            showingAddProject = false; localPathDraft = ""; projectNameDraft = ""
            noticeMessage = "Registered local repository."
            await loadWorktreesAndProjects()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func searchRemoteProjects() async {
        let q = remoteSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        busy = true
        remoteSearching = true
        remoteSearchCompleted = nil
        errorMessage = nil
        defer {
            remoteSearching = false
            busy = false
        }
        do {
            let res = try await client.openClawNativeRequest("projects.searchRemote", params: .object(["query": .string(q)]), timeout: .seconds(20))
            guard !Task.isCancelled, q == remoteSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            if res["credential"]?.string == "missing" {
                errorMessage = "GitHub remote search credential is not configured on this gateway."
                remoteSearchResults = []
                return
            }
            remoteSearchCompleted = q
            remoteSearchResults = (res["projects"]?.array ?? []).compactMap { p in
                guard let url = RosterText.trimmed(p["gitUrl"]) ?? RosterText.trimmed(p["cloneUrl"]) else { return nil }
                return RemoteRepoItem(
                    name: RosterText.trimmed(p["fullName"]) ?? RosterText.trimmed(p["name"]) ?? url,
                    gitUrl: url,
                    description: RosterText.trimmed(p["description"])
                )
            }
        } catch {
            guard !Task.isCancelled, q == remoteSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func removeProject(_ project: ProjectItem) async {
        guard isAdmin else { return }
        confirmRemoveProject = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("projects.remove", params: .object([
                "id": .string(project.id),
                "deleteCheckout": .bool(deleteProjectCheckout),
            ]), timeout: .seconds(25))
            deleteProjectCheckout = false
            noticeMessage = "Removed project \(project.displayName)."
            await loadWorktreesAndProjects()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    // MARK: Portals

    func loadPortals() async {
        do {
            let pt = try await client.openClawNativeRequest("portal.list", params: .object([:]), timeout: .seconds(15))
            portals = OpenClawSystemsSupport.parsePortals(pt)
            portalsUnsupported = false
            // Keep the selection while its portal lives; otherwise show the first one.
            if !portals.contains(where: { $0.id == selectedPortalId }) { selectedPortalId = portals.first?.id }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .portals { errorMessage = OpenClawErrors.message(for: err) }
        } catch {
            portalsUnsupported = true
        }
    }

    var selectedPortal: OpenClawSystemsSupport.PortalRecord? {
        portals.first { $0.id == selectedPortalId } ?? portals.first
    }

    func openNewPortal() async {
        guard canWrite, let port = Int(portalPortDraft.trimmingCharacters(in: .whitespacesAndNewlines)), (1...65535).contains(port) else {
            errorMessage = "Enter a valid TCP port (1–65535)."
            return
        }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = ["port": .number(Double(port))]
        let title = portalTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { params["title"] = .string(title) }
        let path = portalPathDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("/") && path.count > 1 { params["path"] = .string(path) }
        do {
            _ = try await client.openClawNativeRequest("portal.open", params: .object(params), timeout: .seconds(20))
            showingOpenPortal = false
            portalTitleDraft = ""
            noticeMessage = "Opened portal on port \(port)."
            await loadPortals()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func closePortal(_ portal: OpenClawSystemsSupport.PortalRecord) async {
        confirmClosePortal = nil
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("portal.close", params: .object(["id": .string(portal.id)]), timeout: .seconds(15))
            noticeMessage = "Closed portal \(portal.title)."
            await loadPortals()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }
}


// MARK: - The family's root

/// One of four pages (Systems, Cloud workers, Worktrees, Portals), each laid out once from the look kit.
struct OpenClawSystemsWorktreesView: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        page
            .onChange(of: model.tab) { _, _ in
                model.noticeMessage = nil
                model.errorMessage = nil
                Task { await model.loadAll() }
            }
            .onOpenClawEvents(client: model.client, matching: ["portal.changed", "node.hostStats", "node.presence"]) { ev in
                if ev.name == "portal.changed" {
                    if model.tab == .portals { await model.loadPortals() }
                } else if model.tab == .systems {
                    await model.loadSystemsAndBackups()
                }
            }
    }

    @ViewBuilder private var page: some View {
        switch model.tab {
        case .systems: OCSystemsPage(model: model)
        case .workers: OCCloudWorkersPage(model: model)
        case .worktrees: OCWorktreesPage(model: model)
        case .portals: OCPortalsPage(model: model)
        }
    }
}

/// The top of every page in the family: the tabs (only when the page was opened as Systems, which is still the one
/// way in to Cloud workers and Worktrees), then the green and red notes.
struct OCSystemsFamilyHeader: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        if !model.standalone {
            OCTabs(OpenClawSystemsWorktreesModel.Tab.allCases, selection: $model.tab, identifier: "openclaw.systems.tabs") { $0.title }
        }
        if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok).accessibilityIdentifier("openclaw.systems.notice")
        }
        if let error = model.errorMessage {
            OCNotice(error, tone: .bad) {
                Button("Refresh") { Task { await model.loadAll() } }
                    .ocButton()
                    .disabled(model.busy || model.loading)
            }
            .accessibilityIdentifier("openclaw.systems.error")
        }
        if model.firstLoad {
            HQDelayedProgressView(label: "Loading \(model.tab.title.lowercased())…")
        }
    }
}

/// A section's head on these pages: the name (small caps in the look, sentence case off), an optional grey line, and a
/// trailing button flush with the card's right edge. The name starts at the page's edge, as the cards do.
struct OCSystemsSectionHead<Trailing: View>: View {
    var title: String
    var count: Int?
    var hint: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, count: Int? = nil, hint: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.hint = hint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                OCLabel(title, count: count)
                if let hint { OCHint(hint) }
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

/// The red note inside a sheet (the page's own note is hidden behind it).
struct OCSystemsSheetError: View {
    var message: String?

    var body: some View {
        if let message { OCNotice(message, tone: .bad) }
    }
}

extension View {
    /// The room a hand-laid row takes inside `OCRows` (an `OCRow` brings its own).
    func ocSystemsRowRoom() -> some View {
        padding(.horizontal, dp(16)).padding(.vertical, dp(12)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor enum OCSystemsText {
    /// "5 minutes ago", from epoch milliseconds.
    static func ago(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        return Date(timeIntervalSince1970: ms / 1000).formatted(.relative(presentation: .named))
    }

    /// The web's short age: "2h ago", "in 6h", "just now", from epoch milliseconds.
    static func shortAgo(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        let delta = Date().timeIntervalSince1970 * 1000 - ms
        guard abs(delta) >= 60_000, let span = span(abs(delta)) else { return "just now" }
        return delta >= 0 ? "\(span) ago" : "in \(span)"
    }

    static func ago(_ date: Date?) -> String? {
        date.map { $0.formatted(.relative(presentation: .named)) }
    }

    static func bytes(_ value: Double?, style: ByteCountFormatter.CountStyle = .file) -> String {
        guard let value, value >= 0, let exact = SafeInt.exact(value) else { return "?" }
        return ByteCountFormatter.string(fromByteCount: Int64(exact), countStyle: style)
    }

    /// "12m", "3h", "2d" from a span in milliseconds.
    static func span(_ ms: Double?) -> String? {
        guard let ms, ms.isFinite, ms >= 0 else { return nil }
        let minutes = SafeInt.clamped((ms / 60_000).rounded(.down), min: 0)
        if minutes < 60 { return "\(max(minutes, 0))m" }
        if minutes < 60 * 48 { return "\(minutes / 60)h" }
        return "\(minutes / (60 * 24))d"
    }

    /// A home folder drawn as `~`.
    static func shortPath(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 2, parts[0] == "Users" || parts[0] == "home" else { return path }
        return "~/" + parts.dropFirst(2).joined(separator: "/")
    }
}
