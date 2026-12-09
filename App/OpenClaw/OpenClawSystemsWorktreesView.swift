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
        let title = initialTab == .portals ? "Portals" : "Systems & Worktrees"
        let page = MorePageController(title: title, identifier: initialTab == .portals ? "openclaw.portals.page" : "openclaw.systems.page", OpenClawSystemsWorktreesView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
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
    }

    struct EnvItem: Identifiable, Hashable {
        var id: String
        var label: String
        var type: String
        var status: String
        var platform: String?
        var attachedCount: Int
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
    }

    struct ProjectItem: Identifiable, Hashable {
        var id: String
        var displayName: String
        var source: String
        var repoRoot: String?
        var observed: Bool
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
    var handshake: OpenClawHandshakeInfo?
    var loading = false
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

    // Cloud Workers & Crabbox
    var environments: [EnvItem] = []
    var workerProfiles: [WorkerProfileRow] = []
    var preparedPoolSummary: String?
    var crabboxImages: [CrabboxImageRow] = []
    var crabboxLegacyLeases: [String] = []
    var confirmDestroyWorker: EnvItem?
    var confirmDeleteImage: CrabboxImageRow?
    var showingPrepareSheet = false
    var prepareProfileId = ""
    var prepareProjectPath = ""

    // Worktrees & Projects
    var worktrees: [OpenClawSystemsSupport.WorktreeRecord] = []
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

    // Portals
    var portals: [OpenClawSystemsSupport.PortalRecord] = []
    var previewingPortal: OpenClawSystemsSupport.PortalRecord?
    var showingOpenPortal = false
    var portalPortDraft = "3000"
    var portalTitleDraft = ""
    var portalPathDraft = "/"
    var confirmClosePortal: OpenClawSystemsSupport.PortalRecord?

    init(client: any GatewayClient, account: GatewayAccount, initialTab: Tab = .systems) {
        self.client = client
        self.account = account
        self.tab = initialTab
    }

    var isAdmin: Bool { handshake?.hasScope("operator.admin") ?? false }
    var canWrite: Bool { handshake?.hasScope("operator.write") ?? isAdmin }
    var activeWorktrees: [OpenClawSystemsSupport.WorktreeRecord] { worktrees.filter { !$0.isRemoved } }
    var removedWorktrees: [OpenClawSystemsSupport.WorktreeRecord] { worktrees.filter(\.isRemoved) }

    func supports(_ method: String) -> Bool {
        handshake?.supportsMethod(method) ?? true
    }

    func loadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        handshake = client.openClawHandshakeInfo

        await loadSystemsAndBackups()
        await loadWorkersAndCrabbox()
        await loadWorktreesAndProjects()
        await loadPortals()
    }

    // MARK: Systems, Backups & Storage

    func loadSystemsAndBackups() async {
        do {
            let info = try await client.openClawNativeRequest("system.info", params: .object([:]), timeout: .seconds(15))
            machineName = info["machineName"]?.string ?? info["hostname"]?.string ?? ""
            osLabel = info["osLabel"]?.string ?? info["platform"]?.string ?? ""
            arch = info["arch"]?.string ?? ""
            nodeVersion = info["nodeVersion"]?.string ?? ""
            cpuCount = info["cpuCount"]?.int ?? 0
            lanAddress = RosterText.trimmed(info["lanAddress"])
            if let load = info["loadAvg"]?.array?.compactMap(\.double), !load.isEmpty {
                loadAvgText = load.prefix(3).map { String(format: "%.2f", $0) }.joined(separator: " / ")
            }
            if let up = info["uptimeMs"]?.double, up > 0 {
                let hrs = Int(up / 3_600_000)
                let mins = Int((up.truncatingRemainder(dividingBy: 3_600_000)) / 60_000)
                uptimeText = hrs > 0 ? "\(hrs)h \(mins)m" : "\(mins)m"
            }
            let fmt = ByteCountFormatter()
            fmt.countStyle = .memory
            if let total = info["memoryTotalBytes"]?.double, let free = info["memoryFreeBytes"]?.double, total > 0 {
                let used = max(0, total - free)
                memUsedText = "\(fmt.string(fromByteCount: Int64(used))) / \(fmt.string(fromByteCount: Int64(total)))"
            }
            disks = (info["disks"]?.array ?? []).compactMap { d in
                guard let mount = RosterText.trimmed(d["mount"]) else { return nil }
                let pct = d["usedPercent"]?.double ?? 0
                let free = d["freeBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) } ?? "?"
                let tot = d["totalBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) } ?? "?"
                return DiskRow(mount: mount, usedPercent: pct, summary: "\(free) free of \(tot)")
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .systems { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

        if let nl = try? await client.openClawNativeRequest("node.list", params: .object([:]), timeout: .seconds(12)) {
            companionNodes = (nl["nodes"]?.array ?? []).compactMap { n in
                guard let id = n["nodeId"]?.string else { return nil }
                var stats: String?
                if let hs = n["hostStats"]?.object {
                    var parts: [String] = []
                    if let cpu = hs["cpu"]?.double ?? hs["cpuPercent"]?.double { parts.append(String(format: "CPU %.0f%%", cpu)) }
                    if let tot = hs["memTotal"]?.double, let free = hs["memFree"]?.double, tot > 0 {
                        parts.append(String(format: "RAM %.0f%%", ((tot - free) / tot) * 100))
                    }
                    if !parts.isEmpty { stats = parts.joined(separator: " · ") }
                }
                return NodeHostRow(
                    id: id,
                    name: RosterText.trimmed(n["displayName"]) ?? id,
                    platform: n["platform"]?.string ?? "node",
                    connected: n["connected"]?.bool ?? false,
                    statsText: stats
                )
            }
        }

        do {
            let bk = try await client.openClawNativeRequest("backup.status", params: .object([:]), timeout: .seconds(15))
            let snap = OpenClawSystemsSupport.parseBackupStatus(bk)
            backups = snap.targets
            backupSchedules = snap.schedules
            storageLocations = snap.locations
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .systems { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

        // Fallback to `storage.locations.list` only if `backup.status.locations` was empty.
        if storageLocations.isEmpty,
           let locsRes = try? await client.openClawNativeRequest("storage.locations.list", params: .object([:]), timeout: .seconds(12)) {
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
    }

    func probeStorageLocation(_ name: String) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("storage.locations.probe", params: .object(["name": .string(name)]), timeout: .seconds(20))
            let state = res["state"]?.string ?? "unknown"
            let fmt = ByteCountFormatter()
            fmt.countStyle = .file
            let free = res["freeBytes"]?.double.map { fmt.string(fromByteCount: Int64($0)) }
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
        do {
            let env = try await client.openClawNativeRequest("environments.list", params: .object([
                "includeDesktopSetup": .bool(true),
                "includePreparedDetails": .bool(true),
            ]), timeout: .seconds(15))
            environments = (env["environments"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string else { return nil }
                let type = e["type"]?.string ?? "local"
                if type == "local", let ds = e["desktopSetup"]?.object {
                    desktopSetupAvailable = ds["supported"]?.bool ?? true
                    desktopSetupEnabled = ds["enabled"]?.bool ?? false
                }
                let fallbackLabel = RosterText.trimmed(e["displayName"]) ?? RosterText.trimmed(e["label"]) ?? id
                return EnvItem(
                    id: id,
                    label: fallbackLabel,
                    type: type,
                    status: e["status"]?.string ?? "unknown",
                    platform: RosterText.trimmed(e["platform"]),
                    attachedCount: e["worker"]?["attachedSessionIds"]?.array?.count ?? 0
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
            if let pool = env["preparedPool"]?.object {
                let ready = pool["ready"]?.int ?? pool["readyCount"]?.int ?? 0
                let preparing = pool["preparing"]?.int ?? pool["preparingCount"]?.int ?? 0
                preparedPoolSummary = "\(ready) ready · \(preparing) preparing"
            } else {
                preparedPoolSummary = nil
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .workers { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}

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
                        allocationCount: img["allocationCount"]?.int ?? 0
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

    func rollbackCrabboxImage(_ img: CrabboxImageRow) async {
        guard isAdmin, !img.checkpointId.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest(
                "crabbox.images.rollback",
                params: OpenClawSystemsSupport.buildCrabboxCheckpointParams(checkpointId: img.checkpointId),
                timeout: .seconds(30)
            )
            noticeMessage = "Rolled back warm image \(img.checkpointId.prefix(12))."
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

    // MARK: Worktrees & Projects

    func loadWorktreesAndProjects() async {
        do {
            let wt = try await client.openClawNativeRequest("worktrees.list", params: .object([:]), timeout: .seconds(15))
            worktrees = OpenClawSystemsSupport.parseWorktrees(wt)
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
                    repoRoot: RosterText.trimmed(p["repoRoot"]),
                    observed: false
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
            wtBranches = (res["branches"]?.array ?? []).compactMap { RosterText.trimmed($0["name"]) }
            if wtBaseRefDraft.isEmpty, let def = RosterText.trimmed(res["defaultBranch"]) ?? wtBranches.first {
                wtBaseRefDraft = def
            }
        }
    }

    func createWorktree() async {
        let root = wtRepoRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return }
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
            noticeMessage = "Created git worktree."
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
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("worktrees.gc", params: .object([:]), timeout: .seconds(30))
            let gc = OpenClawSystemsSupport.parseWorktreesGcResult(res)
            let summary = "GC finished: \(gc.removedCount) removed, \(gc.orphansDeleted) orphans deleted, \(gc.snapshotsPruned) snapshots pruned, \(gc.protectedCount) protected."
            if !gc.issues.isEmpty {
                errorMessage = "\(summary) Issues: \(gc.issues.prefix(2).joined(separator: "; "))"
            } else {
                noticeMessage = summary
            }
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
        guard !q.isEmpty else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("projects.searchRemote", params: .object(["query": .string(q)]), timeout: .seconds(20))
            if res["credential"]?.string == "missing" {
                errorMessage = "GitHub remote search credential is not configured on this gateway."
                remoteSearchResults = []
                return
            }
            remoteSearchResults = (res["projects"]?.array ?? []).compactMap { p in
                guard let url = RosterText.trimmed(p["gitUrl"]) ?? RosterText.trimmed(p["cloneUrl"]) else { return nil }
                return RemoteRepoItem(
                    name: RosterText.trimmed(p["fullName"]) ?? RosterText.trimmed(p["name"]) ?? url,
                    gitUrl: url,
                    description: RosterText.trimmed(p["description"])
                )
            }
        } catch { errorMessage = OpenClawErrors.message(for: error) }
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
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            if tab == .portals { errorMessage = OpenClawErrors.message(for: err) }
        } catch {}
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

struct OpenClawSystemsWorktreesView: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawSystemsWorktreesModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }

            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
                }
            }

            switch model.tab {
            case .systems: systemsTab
            case .workers: workersTab
            case .worktrees: worktreesTab
            case .portals: portalsTab
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .onOpenClawEvents(client: model.client, matching: ["portal.changed", "node.hostStats", "node.presence"]) { ev in
            if ev.name == "portal.changed" {
                await model.loadPortals()
            } else {
                await model.loadSystemsAndBackups()
            }
        }
        .sheet(item: $model.previewingPortal) { portal in
            NavigationStack {
                Group {
                    if let raw = portal.authenticatedUrl, let url = URL(string: raw) {
                        OpenClawAuthenticatedWebSurface(
                            title: portal.title,
                            url: url,
                            headers: model.client.openClawHTTPHeaders,
                            allowExternalOpen: false
                        )
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "lock.shield").font(Font.hq(.largeTitle)).foregroundStyle(Color.hqOrange)
                            Text("Write access (operator.write) is required to view authenticated portal previews.")
                                .font(Font.hq(.subheadline))
                                .foregroundStyle(Color.hqLabel2)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                    }
                }
                .navigationTitle(portal.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { model.previewingPortal = nil } }
                }
            }
        }
        .sheet(isPresented: $model.showingOpenPortal) {
            NavigationStack {
                Form {
                    Section("Open Local Port Preview") {
                        TextField("Port (e.g. 3000)", text: $model.portalPortDraft).keyboardType(.numberPad)
                        TextField("Title (optional)", text: $model.portalTitleDraft)
                        TextField("Path (starts with /)", text: $model.portalPathDraft)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Open Portal")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingOpenPortal = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Open") { Task { await model.openNewPortal() } }.disabled(model.busy)
                    }
                }
            }
        }
        .sheet(isPresented: $model.showingPrepareSheet) {
            NavigationStack {
                Form {
                    Section("Prepare Warm Snapshot") {
                        Picker("Profile", selection: $model.prepareProfileId) {
                            ForEach(model.workerProfiles) { p in Text(p.label).tag(p.id) }
                        }
                        TextField("Project Path (e.g. /Users/me/app)", text: $model.prepareProjectPath)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Prepare Snapshot")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingPrepareSheet = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Prepare") { Task { await model.prepareWorkerSnapshot() } }
                            .disabled(model.prepareProfileId.isEmpty || model.prepareProjectPath.isEmpty || model.busy)
                    }
                }
            }
        }
        .sheet(isPresented: $model.showingCreateWorktree) {
            NavigationStack {
                Form {
                    Section("Repository & Branch") {
                        TextField("Repository Root", text: $model.wtRepoRoot)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("Load Branches") { Task { await model.loadBranchesForWorktreeRepo() } }
                        if !model.wtBranches.isEmpty {
                            Picker("Base Branch", selection: $model.wtBaseRefDraft) {
                                ForEach(model.wtBranches, id: \.self) { b in Text(b).tag(b) }
                            }
                        } else {
                            TextField("Base ref (optional, e.g. main)", text: $model.wtBaseRefDraft)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                        TextField("Worktree name (optional)", text: $model.wtNameDraft)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("New Worktree")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingCreateWorktree = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Create") { Task { await model.createWorktree() } }
                            .disabled(model.wtRepoRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                    }
                }
                .task { await model.loadBranchesForWorktreeRepo() }
            }
        }
        .sheet(isPresented: $model.showingAddProject) {
            NavigationStack {
                Form {
                    HQSegmentedPicker("Source", options: model.isAdmin ? [
                        ("Git URL", 0),
                        ("Local Path", 1),
                        ("GitHub Search", 2),
                    ] : [
                        ("Git URL", 0),
                        ("GitHub Search", 2),
                    ], selection: $model.addProjectMode)
                    .labelsHidden()

                    if model.addProjectMode == 0 {
                        Section("Clone Git URL") {
                            TextField("https://github.com/org/repo.git", text: $model.gitUrlDraft)
                                .font(Font.hqSystem(.body, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            TextField("Display name (optional)", text: $model.projectNameDraft)
                        }
                    } else if model.addProjectMode == 1 {
                        Section("Register Existing Local Repo") {
                            TextField("/Users/me/Projects/repo", text: $model.localPathDraft)
                                .font(Font.hqSystem(.body, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            TextField("Display name (optional)", text: $model.projectNameDraft)
                        }
                    } else {
                        Section("Search Remote Repositories") {
                            HStack {
                                TextField("Query (e.g. hermes)", text: $model.remoteSearchQuery)
                                    .autocorrectionDisabled()
                                    .textInputAutocapitalization(.never)
                                Button("Search") { Task { await model.searchRemoteProjects() } }
                                    .disabled(model.busy)
                            }
                            ForEach(model.remoteSearchResults) { repo in
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(repo.name).font(Font.hq(.subheadline).weight(.medium))
                                        if let desc = repo.description {
                                            Text(desc).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    Button("Add") { Task { await model.addProjectByGitUrl(repo.gitUrl, name: repo.name) } }
                                        .buttonStyle(.borderedProminent).font(Font.hq(.caption))
                                }
                            }
                        }
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Add Project")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingAddProject = false } }
                    if model.addProjectMode != 2 {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(model.addProjectMode == 0 ? "Add" : "Register") {
                                if model.addProjectMode == 0 {
                                    Task { await model.addProjectByGitUrl() }
                                } else {
                                    Task { await model.registerLocalProject() }
                                }
                            }
                            .disabled(model.busy)
                        }
                    }
                }
            }
        }
        .confirmationDialog(
            "Destroy cloud worker \"\(model.confirmDestroyWorker?.label ?? "")\"?",
            isPresented: Binding(get: { model.confirmDestroyWorker != nil }, set: { if !$0 { model.confirmDestroyWorker = nil } }),
            titleVisibility: .visible
        ) {
            if let env = model.confirmDestroyWorker {
                Button("Destroy Worker", role: .destructive) { Task { await model.destroyWorker(env) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Delete Crabbox warm image?",
            isPresented: Binding(get: { model.confirmDeleteImage != nil }, set: { if !$0 { model.confirmDeleteImage = nil } }),
            titleVisibility: .visible
        ) {
            if let img = model.confirmDeleteImage {
                Button("Delete Image", role: .destructive) { Task { await model.deleteCrabboxImage(img) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove worktree \"\(model.confirmRemoveWorktree?.name ?? "")\"?",
            isPresented: Binding(get: { model.confirmRemoveWorktree != nil }, set: { if !$0 { model.confirmRemoveWorktree = nil } }),
            titleVisibility: .visible
        ) {
            if let wt = model.confirmRemoveWorktree {
                Button("Remove Worktree", role: .destructive) { Task { await model.removeWorktree(wt, force: false) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert(
            "Snapshot Failed — Uncommitted Changes Will Be Lost",
            isPresented: Binding(get: { model.forceRemovePrompt != nil }, set: { if !$0 { model.forceRemovePrompt = nil } })
        ) {
            if let prompt = model.forceRemovePrompt {
                Button("Force Remove (Discard Changes)", role: .destructive) {
                    Task { await model.removeWorktree(prompt.worktree, force: true) }
                }
            }
            Button("Keep Worktree", role: .cancel) {}
        } message: {
            Text("Removing \"\(model.forceRemovePrompt?.worktree.name ?? "")\" stopped because snapshot backup failed: \(model.forceRemovePrompt?.snapshotError ?? "unknown error"). Force-removing permanently discards uncommitted changes.")
        }
        .confirmationDialog(
            "Remove project \"\(model.confirmRemoveProject?.displayName ?? "")\"?",
            isPresented: Binding(get: { model.confirmRemoveProject != nil }, set: { if !$0 { model.confirmRemoveProject = nil } }),
            titleVisibility: .visible
        ) {
            if let p = model.confirmRemoveProject {
                Button("Remove from Registry Only", role: .destructive) {
                    model.deleteProjectCheckout = false
                    Task { await model.removeProject(p) }
                }
                Button("Remove & Delete Local Checkout", role: .destructive) {
                    model.deleteProjectCheckout = true
                    Task { await model.removeProject(p) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Close portal \"\(model.confirmClosePortal?.title ?? "")\"?",
            isPresented: Binding(get: { model.confirmClosePortal != nil }, set: { if !$0 { model.confirmClosePortal = nil } }),
            titleVisibility: .visible
        ) {
            if let p = model.confirmClosePortal {
                Button("Close Portal", role: .destructive) { Task { await model.closePortal(p) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Systems Tab

    @ViewBuilder
    private var systemsTab: some View {
        Section {
            if !model.machineName.isEmpty { LabeledContent("Host", value: model.machineName) }
            if !model.osLabel.isEmpty { LabeledContent("OS", value: model.arch.isEmpty ? model.osLabel : "\(model.osLabel) (\(model.arch))") }
            if model.cpuCount > 0 { LabeledContent("CPUs", value: "\(model.cpuCount)") }
            if !model.loadAvgText.isEmpty { LabeledContent("Load Avg (1/5/15m)", value: model.loadAvgText) }
            if !model.memUsedText.isEmpty { LabeledContent("Memory", value: model.memUsedText) }
            if !model.uptimeText.isEmpty { LabeledContent("Uptime", value: model.uptimeText) }
            if let lan = model.lanAddress { LabeledContent("LAN Address", value: lan) }
            if !model.nodeVersion.isEmpty { LabeledContent("Runtime", value: model.nodeVersion) }
            if model.desktopSetupAvailable {
                LabeledContent("Host Desktop", value: model.desktopSetupEnabled ? "Enabled" : "Disabled")
                if !model.desktopSetupEnabled && model.isAdmin {
                    Button("Enable Host Desktop") { Task { await model.enableHostDesktop() } }.disabled(model.busy)
                }
            }
        } header: { HQSectionLabel { Text("Gateway Host") } }

        if !model.disks.isEmpty {
            Section {
                ForEach(model.disks) { d in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(d.mount).font(Font.hqSystem(.footnote, design: .monospaced))
                            Spacer()
                            Text(String(format: "%.0f%% used", d.usedPercent)).font(Font.hq(.caption)).foregroundStyle(d.usedPercent > 90 ? Color.hqRed : Color.hqLabel2)
                        }
                        ProgressView(value: min(100, max(0, d.usedPercent)), total: 100)
                            .tint(d.usedPercent > 90 ? Color.hqRed : Color.hqTint)
                        Text(d.summary).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                    }
                }
            } header: { HQSectionLabel { Text("Disks") } }
        }

        if !model.companionNodes.isEmpty {
            Section {
                ForEach(model.companionNodes) { n in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(n.name).font(Font.hq(.body).weight(.medium))
                            Spacer()
                            Text(n.connected ? "Online" : "Offline")
                                .font(Font.hq(.caption))
                                .foregroundStyle(n.connected ? Color.hqGreen : Color.hqLabel3)
                        }
                        Text(n.statsText ?? n.platform).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
            } header: { HQSectionLabel { Text("Companion Nodes") } }
        }

        Section {
            if model.backups.isEmpty {
                Text("No backup targets configured.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.backups) { bk in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(bk.target).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            if bk.pushFailed {
                                Text("Push Failed").font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqOrange)
                            } else {
                                Text(bk.status.capitalized)
                                    .font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(bk.status == "ok" ? Color.hqGreen : Color.hqRed)
                            }
                        }
                        Text("\(bk.kind)\(bk.namespace.map { " · \($0)" } ?? "")")
                            .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        if let ms = bk.createdAtMs {
                            let d = Date(timeIntervalSince1970: Double(ms) / 1000.0)
                            let sizeNote = bk.storedBytes.map { " · \(ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file))" } ?? ""
                            Text("Latest: \(d.formatted(.relative(presentation: .named)))\(sizeNote)")
                                .font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                        }
                        if let err = bk.error {
                            Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: { HQSectionLabel { Text("Backups") } }

        if !model.backupSchedules.isEmpty {
            Section {
                ForEach(model.backupSchedules) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(s.target) (\(s.mode))").font(Font.hq(.subheadline))
                            if let next = s.nextRunAtMs {
                                let d = Date(timeIntervalSince1970: Double(next) / 1000.0)
                                Text("Next run \(d.formatted(.relative(presentation: .named)))").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                            }
                        }
                        Spacer()
                        Text(s.enabled ? "Enabled" : "Paused")
                            .font(Font.hq(.caption))
                            .foregroundStyle(s.enabled ? Color.hqGreen : Color.hqLabel3)
                    }
                }
            } header: { HQSectionLabel { Text("Backup Schedules") } }
        }

        if !model.storageLocations.isEmpty {
            Section {
                ForEach(model.storageLocations) { loc in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(loc.name).font(Font.hq(.body).weight(.medium))
                                Text("\(loc.provider)\(loc.encrypted ? " · encrypted" : "")\(loc.displayTarget.map { " · \($0)" } ?? "")")
                                    .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                            Spacer()
                            Button("Probe") { Task { await model.probeStorageLocation(loc.name) } }
                                .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                        }
                        if let res = model.probeResults[loc.name] {
                            Text(res).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqTint)
                        }
                    }
                }
            } header: { HQSectionLabel { Text("Storage Locations") } }
        }
    }

    // MARK: Workers & Crabbox Tab

    @ViewBuilder
    private var workersTab: some View {
        if let pool = model.preparedPoolSummary {
            Section { LabeledContent("Prepared Pool", value: pool) }
        }

        if !model.workerProfiles.isEmpty {
            Section {
                ForEach(model.workerProfiles) { prof in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(prof.label).font(Font.hq(.body).weight(.medium))
                            Text("\(prof.id) · \(prof.readyWorkers) ready").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        Spacer()
                        if model.isAdmin {
                            Button("Launch") { Task { await model.createWorker(profileId: prof.id) } }
                                .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
                if model.isAdmin {
                    Button("Prepare Warm Snapshot…") {
                        if model.prepareProfileId.isEmpty { model.prepareProfileId = model.workerProfiles.first?.id ?? "" }
                        model.showingPrepareSheet = true
                    }
                }
            } header: { HQSectionLabel { Text("Worker Profiles") } }
        }

        Section {
            if model.environments.isEmpty {
                Text("No worker environments reported.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.environments) { env in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(env.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Text("\(env.type) · \(env.status) · \(env.attachedCount) session(s)")
                                .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        Spacer()
                        // Strictly gate Destroy on `type == "worker"` AND `isAdmin` (NEVER on `node` or `local`!).
                        if model.isAdmin && OpenClawSystemsSupport.canDestroyEnvironment(type: env.type) {
                            Button("Destroy", role: .destructive) { model.confirmDestroyWorker = env }
                                .font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
            }
        } header: { HQSectionLabel { Text("Environments (\(model.environments.count))") } }

        if model.isAdmin && model.supports("crabbox.images.list") {
            Section {
                if model.crabboxImages.isEmpty {
                    Text("No warm Crabbox images cached.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.crabboxImages) { img in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(img.selector).font(Font.hq(.subheadline).weight(.semibold))
                                Spacer()
                                Text(img.pinned ? "Pinned" : (img.held ? "Held" : img.state))
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(img.pinned ? Color.hqTint : Color.hqLabel2)
                            }
                            Text("\(img.checkpointId.prefix(16)) · \(img.allocationCount) allocation(s)")
                                .font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                            if !img.checkpointId.isEmpty {
                                HStack(spacing: 8) {
                                    Button(img.pinned ? "Unpin" : "Pin") { Task { await model.pinCrabboxImage(img, pinned: !img.pinned) } }
                                        .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                                    Button("Rollback") { Task { await model.rollbackCrabboxImage(img) } }
                                        .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                                    Button("Delete", role: .destructive) { model.confirmDeleteImage = img }
                                        .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                ForEach(model.crabboxLegacyLeases, id: \.self) { sel in
                    HStack {
                        Text("Stuck capture: \(sel)").font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                        Spacer()
                        Button("Recover") { Task { await model.recoverCrabboxCapture(selector: sel) } }
                            .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                    }
                }
            } header: { HQSectionLabel { Text("Crabbox Warm Images") } }
        }
    }

    // MARK: Worktrees & Projects Tab

    @ViewBuilder
    private var worktreesTab: some View {
        Section {
            if model.activeWorktrees.isEmpty {
                Text("No active git worktrees.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.activeWorktrees) { wt in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(wt.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Text("\(wt.branch)\(wt.baseRef.map { " ← \($0)" } ?? "") · \(wt.ownerKind)")
                                .font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                            if let prot = wt.gcProtection {
                                Text("GC protection: \(prot)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                            }
                        }
                        Spacer()
                        if model.isAdmin {
                            Button("Remove", role: .destructive) { model.confirmRemoveWorktree = wt }
                                .font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
            }
            if model.canWrite {
                Button("New Git Worktree…") { model.showingCreateWorktree = true }
            }
            if model.isAdmin {
                Button("Run Worktree Garbage Collection") { Task { await model.gcWorktrees() } }.disabled(model.busy)
            }
        } header: { HQSectionLabel { Text("Active Worktrees (\(model.activeWorktrees.count))") } }

        if !model.removedWorktrees.isEmpty {
            Section {
                ForEach(model.removedWorktrees) { wt in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(wt.name).font(Font.hq(.body)).foregroundStyle(Color.hqLabel2)
                            Text("Removed · \(wt.branch)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                        }
                        Spacer()
                        if model.isAdmin {
                            Button("Restore") { Task { await model.restoreWorktree(wt) } }
                                .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
            } header: { HQSectionLabel { Text("Removed & Restorable (\(model.removedWorktrees.count))") } }
        }

        Section {
            if model.projects.isEmpty {
                Text("No registered repositories.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.projects) { p in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.displayName).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                            Text(p.repoRoot ?? p.source).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                        }
                        Spacer()
                        if model.isAdmin {
                            Button("Remove", role: .destructive) { model.confirmRemoveProject = p }
                                .font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                }
            }
            if !model.observedProjects.isEmpty && model.isAdmin {
                ForEach(model.observedProjects) { obs in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(obs.displayName).font(Font.hq(.subheadline))
                            Text("Observed: \(obs.repoRoot ?? "")").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3).lineLimit(1)
                        }
                        Spacer()
                        Button("Register") { Task { await model.registerLocalProject(path: obs.repoRoot, name: obs.displayName) } }
                            .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                    }
                }
            }
            Button("Add or Register Project…") { model.showingAddProject = true }
        } header: { HQSectionLabel { Text("Projects (\(model.projects.count))") } }
    }

    // MARK: Portals Tab

    @ViewBuilder
    private var portalsTab: some View {
        Section {
            if model.canWrite {
                Button {
                    model.showingOpenPortal = true
                } label: {
                    Label("Open New Port Portal…", systemImage: "plus.circle")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqTint)
                }
            } else {
                Text("Viewing authenticated portals and opening ports requires operator.write scope.")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        }

        Section {
            if model.portals.isEmpty {
                Text("No live agent web app portals running right now.")
                    .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.portals) { portal in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(portal.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                // Display ONLY the stripped safe URL (NEVER expose `openclaw_portal` token in labels or copyable links!).
                                Text(portal.displayUrl.isEmpty ? "Port \(portal.port)" : portal.displayUrl)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(":\(portal.port)").font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                        }
                        if !portal.hasWriteAccess {
                            Text("Read-only token: operator.write required for authenticated preview.")
                                .font(Font.hq(.caption2)).foregroundStyle(Color.hqOrange)
                        }
                        HStack(spacing: 10) {
                            if portal.authenticatedUrl != nil {
                                Button("Preview") { model.previewingPortal = portal }
                                    .buttonStyle(.borderedProminent).font(Font.hq(.caption))
                            }
                            if model.canWrite {
                                Button("Close", role: .destructive) { model.confirmClosePortal = portal }
                                    .buttonStyle(.bordered).font(Font.hq(.caption)).disabled(model.busy)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: { HQSectionLabel { Text("Active Portals (\(model.portals.count))") } }
    }
}
