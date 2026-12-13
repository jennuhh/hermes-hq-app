// OpenClaw-native Agent Identity & Workspace Files browser/editor:
// - Core bootstrap files (`agents.files.{list,get,set}` — 2 MB cap, optimistic concurrency `expectedHash`/`expectedMissing`,
//   `agent_file_conflict` Reload/Overwrite recovery, rendered Markdown preview, unsaved-changes guard)
// - Read-only Workspace browser (`agents.workspace.{list,get}` — pagination, explicit errors, off-main-thread image decode).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawAgentFilesScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot], initialAgentId: String? = nil) -> UIViewController {
        let model = OpenClawAgentFilesModel(client: client, account: account, bots: bots, initialAgentId: initialAgentId)
        let page = MorePageController(title: OpenClawPageTitle.files, identifier: "openclaw.files.page", OpenClawAgentFilesView(model: model))
        page.retained = [model]
        model.host = page
        page.keyRefresh = { [weak model] in Task { await model?.refresh() } }
        page.onAppear = { [weak model] in Task { await model?.refresh() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawAgentFilesModel {
    static let bootstrapFilenames: Set<String> = [
        "AGENTS.md", "SOUL.md", "IDENTITY.md", "USER.md", "BOOTSTRAP.md", "MEMORY.md",
    ]

    struct AgentChoice: Identifiable, Hashable {
        var id: String
        var label: String
        /// The name alone (`label` adds "(System)" for a system agent).
        var name: String = ""
        var emoji: String?
        var model: String?
        var isDefault = false
        var isSystem = false
    }

    /// The web Agents page's seven tabs, in its order. Files is this page's own tab.
    enum Tab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case files = "Files"
        case tools = "Tools"
        case skills = "Skills"
        case channels = "Channels"
        case automations = "Automations"
        case memory = "Memory"
        var id: String { rawValue }
    }

    struct ToolRow: Identifiable, Hashable {
        var id: String
        var title: String
        var note: String?
    }

    struct ToolGroup: Identifiable, Hashable {
        var id: String
        var title: String
        var tools: [ToolRow]
    }

    struct AutomationRow: Identifiable, Hashable {
        var id: String
        var title: String
        var enabled: Bool
    }

    struct AgentFile: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var path: String
        var missing: Bool
        var expectedAbsent: Bool
        var size: Int?
        var updatedAtMs: Double?
    }

    struct WorkspaceEntry: Identifiable, Hashable {
        var id: String { path }
        var name: String
        var path: String
        var isDirectory: Bool
        var size: Int?
        var updatedAtMs: Double?
    }

    struct EditingFile: Identifiable {
        var id: String // "\(agentId):\(name)"
        var agentId: String
        var name: String
        var content: String
        var originalContent: String
        var hash: String?
        var missing: Bool
        var updatedAtMs: Double?
        var readOnly: Bool

        var isDirty: Bool { content != originalContent }
    }

    struct ImagePreview: Identifiable {
        var id: String
        var name: String
        var mimeType: String
        var size: Int?
        var image: UIImage
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let bots: [Bot]
    /// The page this model draws in: Agent defaults, Skills, Channels and Memory push from it.
    @ObservationIgnored weak var host: UIViewController?

    var tab: Tab = .files
    var identityName = ""
    var identityEmoji = ""
    var savingIdentity = false
    var toolGroups: [ToolGroup] = []
    var toolsLoading = false
    var toolsError: String?
    var automations: [AutomationRow] = []
    var automationsLoading = false
    var automationsError: String?

    var agentChoices: [AgentChoice]
    var selectedAgentId: String
    var workspaceRoot = ""
    var identityFiles: [AgentFile] = []

    var currentPath = ""
    var parentPath: String?
    var workspaceEntries: [WorkspaceEntry] = []
    var workspaceTotalEntries = 0
    var workspaceError: String?
    var loadingMoreWorkspace = false
    private(set) var loadingDirectory = false
    private(set) var openingFile: String?
    @ObservationIgnored private var directoryRequest = 0
    @ObservationIgnored private var fileRequest = 0
    @ObservationIgnored private var agentRequest = 0
    @ObservationIgnored private var toolsRequest = 0
    @ObservationIgnored private var automationsRequest = 0

    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    var editing: EditingFile?
    var conflictMessage: String?
    var previewMarkdown = false
    var confirmingDiscard = false
    var imagePreview: ImagePreview?

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot], initialAgentId: String? = nil) {
        self.client = client
        self.account = account
        self.bots = bots
        let choices = bots.map { AgentChoice(id: $0.id, label: $0.name, name: $0.name) }
        self.agentChoices = choices.isEmpty ? [AgentChoice(id: "main", label: "main", name: "main")] : choices
        self.selectedAgentId = initialAgentId
            ?? bots.first(where: { $0.id == "main" || $0.id == "default" })?.id
            ?? bots.first?.id
            ?? "main"
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "agents.files.set")
    }

    var primaryIdentityFiles: [AgentFile] {
        identityFiles.filter { !$0.missing || !$0.expectedAbsent }
    }

    var optionalCreatableFiles: [AgentFile] {
        identityFiles.filter { $0.missing && $0.expectedAbsent }
    }

    var hasMoreWorkspaceEntries: Bool {
        workspaceEntries.count < workspaceTotalEntries
    }

    // MARK: Loading

    func refresh() async {
        await load()
        if !Task.isCancelled { await loadTabData() }
    }

    func load() async {
        agentRequest += 1
        let request = agentRequest
        loading = true
        errorMessage = nil
        defer { if request == agentRequest { loading = false } }

        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            guard request == agentRequest else { return }
            let defId = RosterText.trimmed(agentsRes["defaultId"])
                ?? OpenClawTranslation.agentId(fromSessionKey: client.openClawDefaultSessionKey)
            let list: [AgentChoice] = (agentsRes["agents"]?.array ?? []).compactMap { a in
                guard let id = a["id"]?.string, !id.isEmpty else { return nil }
                let name = RosterText.trimmed(a["identity"]?["name"]) ?? RosterText.trimmed(a["name"]) ?? id
                let suffix = a["kind"]?.string == "system" ? " (System)" : ""
                return AgentChoice(
                    id: id,
                    label: name + suffix,
                    name: name,
                    emoji: RosterText.trimmed(a["identity"]?["emoji"]),
                    model: RosterText.trimmed(a["model"]?["primary"]) ?? RosterText.trimmed(a["model"]),
                    isDefault: id == defId,
                    isSystem: a["kind"]?.string == "system"
                )
            }
            if !list.isEmpty {
                let keepDraft = identityDirty && !identityName.isEmpty
                if !list.contains(where: { $0.id == selectedAgentId }) {
                    if editing?.isDirty == true || keepDraft {
                        errorMessage = "This agent is no longer listed. Save a copy of your edits before switching agents."
                        return
                    }
                    agentChoices = list
                    selectAgent(list.first(where: \.isDefault)?.id ?? list[0].id)
                } else {
                    agentChoices = list
                    if !keepDraft { resetIdentityDraft() }
                }
            }
        }

        guard request == agentRequest else { return }
        let agent = selectedAgentId
        do {
            let filesRes = try await client.openClawNativeRequest("agents.files.list", params: .object([
                "agentId": .string(agent),
            ]), timeout: .seconds(15))
            guard request == agentRequest, agent == selectedAgentId else { return }
            guard let files = filesRes["files"]?.array else { throw MenusError("Couldn’t read the agent’s file list.") }
            workspaceRoot = filesRes["workspace"]?.string ?? ""
            identityFiles = files.compactMap { f in
                guard let name = f["name"]?.string, !name.isEmpty else { return nil }
                return AgentFile(
                    name: name,
                    path: f["path"]?.string ?? name,
                    missing: f["missing"]?.bool ?? false,
                    expectedAbsent: f["expectedAbsent"]?.bool ?? false,
                    size: f["size"]?.int,
                    updatedAtMs: f["updatedAtMs"]?.double
                )
            }
        } catch {
            guard request == agentRequest, agent == selectedAgentId else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }

        if !loadingDirectory { await loadWorkspaceDir(currentPath, append: false) }
    }

    func loadWorkspaceDir(_ dir: String, append: Bool = false) async {
        directoryRequest += 1
        let request = directoryRequest
        loadingDirectory = true
        loadingMoreWorkspace = append
        workspaceError = nil
        defer {
            if request == directoryRequest {
                loadingDirectory = false
                loadingMoreWorkspace = false
            }
        }

        let offset = append ? workspaceEntries.count : 0
        var params: [String: JSONValue] = [
            "agentId": .string(selectedAgentId),
            "offset": .number(Double(offset)),
            "limit": .number(200),
        ]
        if !dir.isEmpty { params["path"] = .string(dir) }

        do {
            let res = try await client.openClawNativeRequest("agents.workspace.list", params: .object(params), timeout: .seconds(20))
            guard request == directoryRequest else { return }
            currentPath = res["path"]?.string ?? dir
            parentPath = res["parentPath"]?.string
            let mapped: [WorkspaceEntry] = (res["entries"]?.array ?? []).compactMap { e in
                guard let name = e["name"]?.string, let path = e["path"]?.string else { return nil }
                return WorkspaceEntry(
                    name: name,
                    path: path,
                    isDirectory: (e["kind"]?.string ?? "").lowercased() == "directory",
                    size: e["size"]?.int,
                    updatedAtMs: e["updatedAtMs"]?.double
                )
            }
            if append {
                let existing = Set(workspaceEntries.map(\.path))
                workspaceEntries.append(contentsOf: mapped.filter { !existing.contains($0.path) })
            } else {
                workspaceEntries = mapped
            }
            workspaceTotalEntries = res["totalEntries"]?.int ?? workspaceEntries.count
            workspaceError = nil
        } catch {
            guard request == directoryRequest else { return }
            failedDirectory = (dir, append)
            workspaceError = Self.friendlyWorkspaceError(error)
        }
    }

    @ObservationIgnored private var failedDirectory: (path: String, append: Bool)?

    func retryDirectory() async {
        guard let failedDirectory else { return }
        await loadWorkspaceDir(failedDirectory.path, append: failedDirectory.append)
    }

    // MARK: Opening Files

    func openCoreFile(named name: String) async {
        fileRequest += 1
        let request = fileRequest
        openingFile = name
        defer { if request == fileRequest { openingFile = nil } }
        errorMessage = nil
        conflictMessage = nil
        previewMarkdown = false
        do {
            let res = try await client.openClawNativeRequest("agents.files.get", params: .object([
                "agentId": .string(selectedAgentId),
                "name": .string(name),
            ]), timeout: .seconds(20))
            guard request == fileRequest else { return }
            let obj = res["file"] ?? res
            let text = obj["content"]?.string ?? ""
            let hash = RosterText.trimmed(obj["hash"])
            // Trust `agents.files.get` (never blindly set `missing: true` if a valid hash was returned).
            let isMissing = (hash == nil) && (obj["missing"]?.bool ?? false)
            editing = EditingFile(
                id: "\(selectedAgentId):\(name)",
                agentId: selectedAgentId,
                name: name,
                content: text,
                originalContent: text,
                hash: hash,
                missing: isMissing,
                updatedAtMs: obj["updatedAtMs"]?.double,
                readOnly: !isAdmin
            )
        } catch {
            guard request == fileRequest else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openWorkspaceFile(_ entry: WorkspaceEntry) async {
        // Root bootstrap files MUST ALWAYS open via `agents.files.get` (2 MB limit + authoritative SHA-256 hash).
        if currentPath.isEmpty && (Self.bootstrapFilenames.contains(entry.name) || identityFiles.contains { $0.name == entry.name }) {
            await openCoreFile(named: entry.name)
            return
        }

        fileRequest += 1
        let request = fileRequest
        openingFile = entry.path
        defer { if request == fileRequest { openingFile = nil } }
        errorMessage = nil
        conflictMessage = nil
        previewMarkdown = false
        do {
            let res = try await client.openClawNativeRequest("agents.workspace.get", params: .object([
                "agentId": .string(selectedAgentId),
                "path": .string(entry.path),
            ]), timeout: .seconds(25))
            guard request == fileRequest else { return }
            let obj = res["file"] ?? res
            let enc = (obj["encoding"]?.string ?? "utf8").lowercased()
            let mime = (obj["mimeType"]?.string ?? "text/plain").lowercased()
            let rawContent = obj["content"]?.string ?? ""

            if enc == "base64" && mime.hasPrefix("image/") {
                let image = await Self.decodeBase64Image(rawContent)
                guard request == fileRequest else { return }
                if let img = image {
                    imagePreview = ImagePreview(
                        id: "\(selectedAgentId):\(entry.path)",
                        name: entry.name,
                        mimeType: mime,
                        size: obj["size"]?.int ?? entry.size,
                        image: img
                    )
                    return
                }
                errorMessage = "Could not decode image \(entry.name) (\(mime))."
                return
            }

            let text = (enc == "utf8" || enc == "utf-8")
                ? rawContent
                : "[Unsupported binary file (\(mime))]"
            editing = EditingFile(
                id: "\(selectedAgentId):ws:\(entry.path)",
                agentId: selectedAgentId,
                name: entry.name,
                content: text,
                originalContent: text,
                hash: nil,
                missing: false,
                updatedAtMs: obj["updatedAtMs"]?.double ?? entry.updatedAtMs,
                readOnly: true
            )
        } catch {
            guard request == fileRequest else { return }
            errorMessage = Self.friendlyWorkspaceError(error)
        }
    }

    /// Decodes base64 image payloads (up to 5 MB) strictly off the main actor.
    @concurrent
    private static func decodeBase64Image(_ base64: String) async -> UIImage? {
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }

    // MARK: Saving & Conflict Recovery (`agent_file_conflict`)

    func saveEditing() async {
        guard let ed = editing, !ed.readOnly else { return }
        saving = true
        errorMessage = nil
        conflictMessage = nil
        noticeMessage = nil
        defer { saving = false }

        var params: [String: JSONValue] = [
            "agentId": .string(ed.agentId),
            "name": .string(ed.name),
            "content": .string(ed.content),
        ]
        // `AgentsFilesSetParamsSchema` enforces mutual exclusion between `expectedHash` and `expectedMissing`.
        if let h = ed.hash, h.count >= 64 {
            params["expectedHash"] = .string(h)
        } else if ed.missing {
            params["expectedMissing"] = .bool(true)
        }

        do {
            _ = try await client.openClawNativeRequest("agents.files.set", params: .object(params), timeout: .seconds(25))
            noticeMessage = "Saved \(ed.name)."
            editing = nil
            await load()
        } catch {
            if OpenClawErrors.detailType(for: error) == "agent_file_conflict" {
                conflictMessage = "\(ed.name) changed on the gateway since you opened it. Reload to discard your edits, or Overwrite to keep your version."
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func reloadConflictedFile() async {
        guard let ed = editing else { return }
        conflictMessage = nil
        await openCoreFile(named: ed.name)
    }

    /// Re-fetches the authoritative latest hash via `agents.files.get` and re-submits the local draft with that fresh `expectedHash`.
    func overwriteConflictedFile() async {
        guard var ed = editing, !ed.readOnly else { return }
        saving = true
        conflictMessage = nil
        errorMessage = nil
        defer { saving = false }

        do {
            let latest = try await client.openClawNativeRequest("agents.files.get", params: .object([
                "agentId": .string(ed.agentId),
                "name": .string(ed.name),
            ]), timeout: .seconds(20))
            let f = latest["file"] ?? latest
            let freshHash = RosterText.trimmed(f["hash"])
            let freshMissing = (freshHash == nil) && (f["missing"]?.bool ?? false)

            var params: [String: JSONValue] = [
                "agentId": .string(ed.agentId),
                "name": .string(ed.name),
                "content": .string(ed.content),
            ]
            if let freshHash, freshHash.count >= 64 {
                params["expectedHash"] = .string(freshHash)
            } else if freshMissing {
                params["expectedMissing"] = .bool(true)
            }
            _ = try await client.openClawNativeRequest("agents.files.set", params: .object(params), timeout: .seconds(25))
            ed.hash = freshHash
            noticeMessage = "Overwrote \(ed.name)."
            editing = nil
            await load()
        } catch {
            if OpenClawErrors.detailType(for: error) == "agent_file_conflict" {
                conflictMessage = "\(ed.name) changed again while overwriting. Try Reload or Overwrite again."
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    // MARK: Formatting & Structured Workspace Errors

    static func formatRelativeMs(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        let secs = ms > 10_000_000_000 ? ms / 1000.0 : ms
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: Date(timeIntervalSince1970: secs), relativeTo: Date())
    }

    static func friendlyWorkspaceError(_ error: Error) -> String {
        guard let rpc = error as? RPCError, let data = rpc.data else {
            return OpenClawErrors.message(for: error)
        }
        switch data["type"]?.string {
        case "workspace_file_too_large":
            let size = data["size"]?.int.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            let maxBytes = data["maxBytes"]?.int.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            if let size, let maxBytes {
                return "File is too large for workspace preview (\(size) exceeds \(maxBytes) limit)."
            }
            return "File exceeds the gateway workspace preview size limit."
        case "workspace_file_unsupported":
            return "This file format is not supported for workspace preview."
        case "workspace_file_not_found":
            return "Workspace file was not found on the gateway."
        case "workspace_path_not_found":
            return "Workspace directory was not found on the gateway."
        case "workspace_path_invalid":
            return "Invalid workspace path requested."
        default:
            return OpenClawErrors.message(for: error)
        }
    }
}

// MARK: - Agent tabs: identity, tools, automations, hand-offs

extension OpenClawAgentFilesModel {
    var selectedAgent: AgentChoice? { agentChoices.first { $0.id == selectedAgentId } }

    func bot(for agentId: String) -> Bot? { bots.first { $0.id == agentId } }

    var canUpdateAgent: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "agents.update")
    }

    var identityDirty: Bool {
        guard let agent = selectedAgent else { return false }
        return identityName.trimmingCharacters(in: .whitespacesAndNewlines) != agent.name
            || identityEmoji.trimmingCharacters(in: .whitespacesAndNewlines) != (agent.emoji ?? "")
    }

    /// Fills the Identity fields from the agent on show.
    func resetIdentityDraft() {
        identityName = selectedAgent?.name ?? ""
        identityEmoji = selectedAgent?.emoji ?? ""
    }

    /// Clears what belonged to the last agent and loads the picked one.
    func switchAgent(to id: String) {
        guard id != selectedAgentId else { return }
        agentRequest += 1
        selectAgent(id)
        Task { await refresh() }
    }

    private func selectAgent(_ id: String) {
        fileRequest += 1
        directoryRequest += 1
        toolsRequest += 1
        automationsRequest += 1
        toolsLoading = false
        automationsLoading = false
        noticeMessage = nil
        errorMessage = nil
        failedDirectory = nil
        imagePreview = nil
        openingFile = nil
        loadingDirectory = false
        loadingMoreWorkspace = false
        workspaceError = nil
        workspaceRoot = ""
        identityFiles = []
        selectedAgentId = id
        currentPath = ""
        parentPath = nil
        workspaceEntries = []
        workspaceTotalEntries = 0
        editing = nil
        conflictMessage = nil
        toolGroups = []
        toolsError = nil
        automations = []
        automationsError = nil
        resetIdentityDraft()
    }

    /// `agents.update` with the name and emoji that changed (the web sends only the fields that have a value).
    func saveIdentity() async {
        guard let agent = selectedAgent, canUpdateAgent else { return }
        let name = identityName.trimmingCharacters(in: .whitespacesAndNewlines)
        let emoji = identityEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [String: JSONValue] = ["agentId": .string(agent.id)]
        if !name.isEmpty, name != agent.name { params["name"] = .string(name) }
        if !emoji.isEmpty, emoji != (agent.emoji ?? "") { params["emoji"] = .string(emoji) }
        guard params.count > 1 else { return }
        savingIdentity = true
        errorMessage = nil
        noticeMessage = nil
        defer { savingIdentity = false }
        do {
            _ = try await client.openClawNativeRequest("agents.update", params: .object(params), timeout: .seconds(20))
            noticeMessage = "Saved identity for \(name.isEmpty ? agent.name : name)."
            await load()
            resetIdentityDraft()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// Loads what the tab on show lists (Tools and Automations read the gateway; the others hand off).
    func loadTabData() async {
        switch tab {
        case .tools: await loadTools()
        case .automations: await loadAutomations()
        default: break
        }
    }

    func loadTools() async {
        toolsRequest += 1
        let request = toolsRequest
        let agent = selectedAgentId
        toolsLoading = true
        toolsError = nil
        defer { if request == toolsRequest { toolsLoading = false } }
        do {
            let res = try await client.openClawNativeRequest("tools.catalog", params: .object([
                "agentId": .string(agent),
                "includePlugins": .bool(true),
            ]), timeout: .seconds(20))
            guard request == toolsRequest, selectedAgentId == agent, !Task.isCancelled else { return }
            guard let groups = res["groups"]?.array else { throw MenusError("Couldn’t read the tool catalog.") }
            toolGroups = groups.enumerated().compactMap { index, group in
                let tools: [ToolRow] = (group["tools"]?.array ?? []).compactMap { tool in
                    guard let id = RosterText.trimmed(tool["id"]) ?? RosterText.trimmed(tool["name"]) else { return nil }
                    return ToolRow(id: id, title: RosterText.trimmed(tool["label"]) ?? id, note: RosterText.trimmed(tool["description"]))
                }
                guard !tools.isEmpty else { return nil }
                let title = RosterText.trimmed(group["label"]) ?? RosterText.trimmed(group["id"]) ?? "Tools"
                return ToolGroup(id: "\(index):\(title)", title: title, tools: tools)
            }
            toolsError = nil
        } catch {
            guard request == toolsRequest, selectedAgentId == agent, !Task.isCancelled else { return }
            toolGroups = []
            toolsError = OpenClawErrors.message(for: error)
        }
    }

    func loadAutomations() async {
        automationsRequest += 1
        let request = automationsRequest
        let agentId = selectedAgentId
        automationsLoading = true
        automationsError = nil
        defer { if request == automationsRequest { automationsLoading = false } }
        do {
            let jobs = try await client.openClawCronJobs(timeout: .seconds(20))
            guard request == automationsRequest, selectedAgentId == agentId, !Task.isCancelled else { return }
            let fallback = agentChoices.first(where: \.isDefault)?.id
                ?? OpenClawTranslation.agentId(fromSessionKey: client.openClawDefaultSessionKey)
            automations = jobs.compactMap { job in
                guard let id = RosterText.trimmed(job["id"]) ?? RosterText.trimmed(job["jobId"]),
                      OpenClawTranslation.cronAgentID(for: job, defaultAgentId: fallback) == agentId else { return nil }
                return AutomationRow(
                    id: id,
                    title: RosterText.trimmed(job["displayName"]) ?? RosterText.trimmed(job["name"]) ?? id,
                    enabled: job["enabled"]?.bool ?? true
                )
            }
            automationsError = nil
        } catch {
            guard request == automationsRequest, selectedAgentId == agentId, !Task.isCancelled else { return }
            automations = []
            automationsError = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Hand-offs to pages HQ already has

    private func push(_ page: UIViewController) {
        host?.navigationController?.pushViewController(page, animated: true)
    }

    func openChat(_ agentId: String) {
        guard let root = MainTabController.current else { return }
        KeyCommands.openBotChat(agentId, root: root)
    }

    func openNewAgent() {
        guard let host, let root = MainTabController.current else { return }
        NewBotFlow.present(from: host, services: root.services)
    }

    func openBotInfo(_ start: BotInfoStart) {
        guard let host, let root = MainTabController.current, let bot = bot(for: selectedAgentId) else { return }
        BotInfoSheet.present(bot: bot, from: host, services: root.services, start: start)
    }

    func openConfig() { push(OpenClawConfigScreen.make(client: client, account: account)) }
    func openSkills() { push(OpenClawSkillsScreen.make(client: client, account: account, agentId: selectedAgentId)) }
    func openChannels() { push(OpenClawChannelsScreen.make(client: client, account: account)) }
    func openMemory() {
        push(OpenClawMemoryWikiScreen.make(client: client, account: account, bots: bots, initialAgentId: selectedAgentId))
    }

    /// A narrow pane keeps the page's round Refresh and "…" in the navigation bar (agent-files.html); a wide one draws
    /// them in the page's head, so the bar stays empty there.
    func showBarActions(_ show: Bool) {
        guard let host else { return }
        guard show else {
            host.navigationItem.rightBarButtonItems = nil
            return
        }
        let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak self] _ in
            Task { await self?.refresh() }
        })
        refresh.accessibilityLabel = "Refresh"
        refresh.accessibilityIdentifier = "openclaw.files.refresh"
        // Built each time it opens, so Default greys out for the agent that already is the default.
        let menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            MainActor.assumeIsolated { done(self?.barMenuItems() ?? []) }
        }])
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: menu)
        more.accessibilityLabel = "More"
        more.accessibilityIdentifier = "openclaw.files.more"
        host.navigationItem.rightBarButtonItems = [more, refresh]
    }

    private func barMenuItems() -> [UIMenuElement] {
        let makeDefault = UIAction(title: "Default", image: UIImage(systemName: "star")) { [weak self] _ in self?.openConfig() }
        if selectedAgent?.isDefault == true { makeDefault.attributes = .disabled }
        return [
            UIAction(title: "New agent", image: UIImage(systemName: "plus")) { [weak self] _ in self?.openNewAgent() },
            UIAction(title: "Copy ID", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copyAgentId() },
            makeDefault,
        ]
    }

    func copyAgentId() {
        UIPasteboard.general.string = selectedAgentId
        Haptics.play(.success)
        noticeMessage = "Copied \(selectedAgentId)."
    }

    /// "Active 12 min. ago", "Working now", or nothing when HQ has not seen this agent in a chat.
    func activityLine(for agentId: String) -> String? {
        guard let bot = bot(for: agentId) else { return nil }
        if bot.isWorking { return "Working now" }
        guard let last = bot.lastActive else { return nil }
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        let words = fmt.localizedString(for: last, relativeTo: Date())
        return Date().timeIntervalSince(last) > 2 * 86_400 ? "Idle \(words)" : "Active \(words)"
    }
}

// MARK: - Page

struct OpenClawAgentFilesView: View {
    @Bindable var model: OpenClawAgentFilesModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// A wide pane: the file a tap asked for while the open one has unsaved edits.
    @State private var pendingOpen: PendingOpen?

    private enum PendingOpen: Identifiable {
        case core(String)
        case workspace(OpenClawAgentFilesModel.WorkspaceEntry)
        /// Another agent picked from the team (it clears the open file).
        case agent(String)
        case close
        var id: String {
            switch self {
            case .core(let name): "core:\(name)"
            case .workspace(let entry): "ws:\(entry.path)"
            case .agent(let id): "agent:\(id)"
            case .close: "close"
            }
        }
    }

    private var wide: Bool { sizeClass == .regular }

    /// A phone edits in a sheet; a wide pane edits beside the workspace list.
    private var editorSheet: Binding<OpenClawAgentFilesModel.EditingFile?> {
        Binding(get: { wide ? nil : model.editing }, set: { if $0 == nil { model.editing = nil } })
    }

    var body: some View {
        // The phone's navigation bar already holds the title, so it shows once there (agent-files.html).
        OCPage(subtitle: "Workspaces, tools, and identities.") {
            headActions
        } content: {
            if let notice = model.noticeMessage {
                OCNotice(notice, tone: .ok)
            }
            if let err = model.errorMessage {
                OCNotice(err, tone: .bad)
            }
            team
            defaultsCard
            OCTabs(OpenClawAgentFilesModel.Tab.allCases, selection: $model.tab, identifier: "openclaw.files.tabs") { $0.rawValue }
            tabBody
        }
        .refreshable { await model.refresh() }
        .onChange(of: model.tab) { _, _ in Task { await model.loadTabData() } }
        .onAppear {
            if model.identityName.isEmpty { model.resetIdentityDraft() }
            model.showBarActions(!wide)
        }
        .onChange(of: wide) { _, now in model.showBarActions(!now) }
        .sheet(item: editorSheet) { file in
            OpenClawAgentFileEditorSheet(model: model, initialFile: file)
        }
        .sheet(item: $model.imagePreview) { img in
            OpenClawWorkspaceImageSheet(preview: img)
        }
        .alert("Discard Unsaved Changes?", isPresented: Binding(get: { pendingOpen != nil }, set: { if !$0 { pendingOpen = nil } })) {
            Button("Keep Editing", role: .cancel) { pendingOpen = nil }
            Button("Discard", role: .destructive) {
                let next = pendingOpen
                pendingOpen = nil
                model.conflictMessage = nil
                model.editing = nil
                if let next { run(next) }
            }
        } message: {
            if case .agent = pendingOpen, model.identityDirty {
                Text("Switching agents discards unsaved changes to this agent’s identity and open file.")
            } else {
                Text("Your edits to \(model.editing?.name ?? "this file") have not been saved to the gateway.")
            }
        }
    }

    // MARK: Header actions

    @ViewBuilder private var headActions: some View {
        if wide {
            Button { model.openNewAgent() } label: { Label("New agent", systemImage: "plus") }
                .ocButton(.ghost)
            Button { model.copyAgentId() } label: { Label("Copy ID", systemImage: "doc.on.doc") }
                .ocButton(.ghost)
            Button { model.openConfig() } label: { Label("Default", systemImage: "star") }
                .ocButton(.ghost)
                .disabled(model.selectedAgent?.isDefault == true)
                .accessibilityHint("Opens Gateway Config, where the default agent is set")
            Button {
                Task { await model.refresh() }
            } label: { Image(systemName: "arrow.clockwise") }
            .ocButton(iconOnly: true)
            .accessibilityLabel("Refresh")
        }
        // A narrow pane: Refresh and "…" sit in the navigation bar (`showBarActions`).
    }

    // MARK: Team

    @ViewBuilder private var team: some View {
        if wide {
            OCSection("Who is on your team and what they are doing") {
                OCGrid(minimum: 216, spacing: 10) {
                    ForEach(model.agentChoices) { agent in
                        OpenClawAgentTeamCard(model: model, agent: agent, selected: agent.id == model.selectedAgentId, compact: false) {
                            open(.agent(agent.id))
                        }
                    }
                }
            }
        } else {
            if model.agentChoices.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: dp(8)) {
                        ForEach(model.agentChoices) { agent in
                            agentPill(agent)
                        }
                    }
                    .padding(.vertical, dp(1))
                    .padding(.trailing, dp(24))
                }
                // The row runs on past the edge: it fades there rather than cutting a name in half.
                .mask {
                    HStack(spacing: 0) {
                        Rectangle()
                        LinearGradient(colors: [Color.hqLabel, Color.hqLabel.opacity(0)], startPoint: .leading, endPoint: .trailing)
                            .frame(width: dp(24))
                    }
                }
                .accessibilityIdentifier("openclaw.files.agents")
            }
            if let agent = model.selectedAgent {
                OpenClawAgentTeamCard(model: model, agent: agent, selected: false, compact: true) {}
            }
        }
    }

    private func agentPill(_ agent: OpenClawAgentFilesModel.AgentChoice) -> some View {
        let on = agent.id == model.selectedAgentId
        return Button {
            Haptics.play(.selection)
            open(.agent(agent.id))
        } label: {
            HStack(spacing: dp(6)) {
                OpenClawAgentFace(model: model, agent: agent, size: 20)
                Text(agent.label)
                    .font(Font.hq(.footnote, weight: on ? .semibold : .regular))
                    .foregroundStyle(on ? OCColor.accentText : Color.hqLabel)
                    .lineLimit(1)
                // The default agent (the phone's summary card has no room for the "default" chip).
                if agent.isDefault {
                    Image(systemName: "star.fill")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel3)
                        .accessibilityHidden(true)
                }
            }
            .padding(.leading, dp(6))
            .padding(.trailing, dp(12))
            .frame(minHeight: dp(32))
            // The look: hairline capsules on the card colour. Native: filled capsules with no edge.
            .background(on ? OCColor.accent.opacity(OCLook.on ? 0.12 : 0.16) : (OCLook.on ? OCColor.card : OCColor.inset), in: Capsule())
            .overlay {
                if OCLook.on {
                    Capsule().strokeBorder(on ? OCColor.accent.opacity(0.56) : OCColor.edge, lineWidth: HQShape.hairline)
                }
            }
            .frame(minHeight: DeviceWord.isMac ? nil : dp(44))
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityLabel(agent.isDefault ? "\(agent.label), default" : agent.label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var defaultsCard: some View {
        Button { model.openConfig() } label: {
            HStack(spacing: dp(10)) {
                OCRowIcon(systemName: "slider.horizontal.3", tone: .neutral)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text("Agent defaults").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    Text(wide ? "Defaults every agent inherits unless overridden." : "inherited unless overridden")
                        .font(OCLook.rowNote)
                        .foregroundStyle(Color.hqLabel2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3).accessibilityHidden(true)
            }
            .padding(.horizontal, dp(14))
            .padding(.vertical, dp(12))
            .ocCardBack()
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityIdentifier("openclaw.files.defaults")
    }

    // MARK: Tabs

    @ViewBuilder private var tabBody: some View {
        switch model.tab {
        case .overview:
            OpenClawAgentOverviewTab(model: model, wide: wide)
        case .files:
            filesTab
        case .tools:
            OpenClawAgentToolsTab(model: model)
        case .skills:
            handOff("Skills", "Skills this agent can use, with their allowlist and setup.", "puzzlepiece.extension", "Open Skills") { model.openSkills() }
        case .channels:
            handOff("Channels", "Where this agent can be reached, and each channel's health.", "antenna.radiowaves.left.and.right", "Open Channels") { model.openChannels() }
        case .automations:
            OpenClawAgentAutomationsTab(model: model)
        case .memory:
            handOff("Memory", "What this agent remembers: memory files, the wiki, and search.", "brain", "Open Memory") { model.openMemory() }
        }
    }

    private func handOff(_ title: String, _ message: String, _ symbol: String, _ button: String, action: @escaping () -> Void) -> some View {
        OCCard {
            OCEmpty(title, message: message, systemImage: symbol) {
                Button(button, action: action).ocButton(.primary)
            }
        }
    }

    // MARK: Files tab

    @ViewBuilder private var filesTab: some View {
        if !model.isAdmin {
            OCNotice("Read-only: editing core agent files requires operator.admin scope.", tone: .warn, systemImage: "lock")
                .accessibilityIdentifier("openclaw.files.read-only")
        }
        if wide {
            HStack(alignment: .top, spacing: dp(14)) {
                VStack(alignment: .leading, spacing: dp(14)) {
                    coreFilesWide
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                workspaceSection.frame(width: dp(300))
            }
        } else {
            coreFilesCompact
            workspaceSection
        }
    }

    private var coreHint: String { "Bootstrap persona, identity, and tool guidance." }

    private var addFileMenu: some View {
        Menu {
            ForEach(model.optionalCreatableFiles) { opt in
                Button("Create \(opt.name)") { open(.core(opt.name)) }
            }
        } label: {
            OCMenuLabel(text: "Add file…", systemImage: "plus")
        }
        .disabled(!model.isAdmin)
        .accessibilityIdentifier("openclaw.files.add")
    }

    @ViewBuilder private var coreState: some View {
        if model.loading && model.identityFiles.isEmpty {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Loading agent files…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else {
            OCCard { OCEmpty("No identity or memory files reported for this agent.", systemImage: "doc.text") }
        }
    }

    private var coreEmpty: Bool {
        (model.loading && model.identityFiles.isEmpty) || (model.primaryIdentityFiles.isEmpty && model.optionalCreatableFiles.isEmpty)
    }

    private var coreFilesCompact: some View {
        OCSection {
            // The name and its one line sit together above the card, as on the web page.
            VStack(alignment: .leading, spacing: dp(2)) {
                OCLabel("Core files")
                OCHint(coreHint)
            }
            .padding(.horizontal, dp(OCLook.on ? 2 : 16))
            if coreEmpty {
                coreState
            } else {
                if !model.primaryIdentityFiles.isEmpty {
                    OCRows {
                        ForEach(model.primaryIdentityFiles) { file in
                            Button { open(.core(file.name)) } label: {
                                OCRow(file.name, subtitle: subtitle(file), chevron: true) {
                                    OCRowIcon(systemName: file.missing ? "doc.badge.plus" : "doc.text", tone: file.missing ? .warn : .accent)
                                } trailing: {
                                    if model.openingFile == file.name { ProgressView().controlSize(.small) }
                                    else if file.missing { OCChip("missing", tone: .warn) }
                                }
                            }
                            .ocPress()
                        }
                    }
                }
                if !model.optionalCreatableFiles.isEmpty { addFileMenu }
            }
        }
    }

    private func subtitle(_ file: OpenClawAgentFilesModel.AgentFile) -> String {
        if file.missing { return "Missing or linked — tap to inspect" }
        let sizeStr = file.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let parts = [sizeStr, OpenClawAgentFilesModel.formatRelativeMs(file.updatedAtMs)].compactMap { $0 }
        return parts.isEmpty ? "Markdown" : parts.joined(separator: " · ")
    }

    private var coreFilesWide: some View {
        OCSection("Core files", hint: model.workspaceRoot.isEmpty ? coreHint : "\(coreHint) Workspace: \(model.workspaceRoot)") {
            if coreEmpty {
                coreState
            } else {
                OCChipFlow {
                    ForEach(model.primaryIdentityFiles) { file in
                        fileTab(file)
                    }
                    if !model.optionalCreatableFiles.isEmpty { addFileMenu }
                }
                if let file = model.editing {
                    OpenClawAgentFileInlineEditor(model: model, file: file) { open(.close) }
                } else {
                    OCCard { OCEmpty("No file open", message: "Pick a file to read or edit it here.", systemImage: "doc.text") }
                }
            }
        }
    }

    private func fileTab(_ file: OpenClawAgentFilesModel.AgentFile) -> some View {
        let on = model.editing?.id == "\(model.selectedAgentId):\(file.name)"
        let short = file.name.hasSuffix(".md") ? String(file.name.dropLast(3)) : file.name
        return Button { open(.core(file.name)) } label: {
            HStack(spacing: dp(6)) {
                Text(short)
                    .font(Font.hqSystem(.footnote, design: .monospaced).weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? OCColor.accentText : Color.hqLabel)
                if model.openingFile == file.name {
                    ProgressView().controlSize(.small)
                } else if file.missing {
                    Text("missing").font(Font.hq(.caption2)).foregroundStyle(Color.hqOrange)
                }
            }
            .padding(.horizontal, dp(12))
            .frame(minHeight: dp(30))
            .background(on ? OCColor.accent.opacity(0.12) : OCColor.card, in: RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
                    .strokeBorder(on ? OCColor.accent.opacity(0.56) : OCColor.edge, lineWidth: HQShape.hairline)
            )
            .frame(minHeight: DeviceWord.isMac ? nil : dp(44))
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityLabel(file.missing ? "\(file.name), missing" : file.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var workspaceSection: some View {
        OCSection(model.currentPath.isEmpty ? "Workspace" : model.currentPath) {
            OCChip("Read-only", systemImage: "lock")
        } content: {
            if let wsErr = model.workspaceError {
                OCNotice(wsErr, tone: .bad) {
                    Button("Retry") { Task { await model.retryDirectory() } }
                        .ocButton()
                }
            }
            if model.loadingDirectory && !model.loadingMoreWorkspace || (model.loading && model.workspaceEntries.isEmpty) {
                OCCard { ProgressView("Loading workspace…").frame(maxWidth: .infinity) }
            } else if model.workspaceEntries.isEmpty && model.parentPath == nil {
                if model.workspaceError == nil { OCCard { OCEmpty("Workspace folder is empty.", systemImage: "folder") } }
            } else {
                OCRows {
                    if let parent = model.parentPath { upRow(parent) }
                    if model.workspaceEntries.isEmpty {
                        Text("Workspace folder is empty.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                            .padding(.horizontal, dp(16))
                            .padding(.vertical, dp(12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(model.workspaceEntries) { entry in
                        Button {
                            if entry.isDirectory {
                                Task { await model.loadWorkspaceDir(entry.path, append: false) }
                            } else {
                                open(.workspace(entry))
                            }
                        } label: {
                            OCRow(entry.name, subtitle: subtitle(entry), chevron: true, leading: {
                                OCRowIcon(systemName: entry.isDirectory ? "folder.fill" : "doc", tone: entry.isDirectory ? .accent : .neutral)
                            }, trailing: {
                                if model.openingFile == entry.path { ProgressView().controlSize(.small) }
                            })
                        }
                        .ocPress()
                    }
                }
                if model.hasMoreWorkspaceEntries {
                    Button {
                        Task { await model.loadWorkspaceDir(model.currentPath, append: true) }
                    } label: {
                        HStack(spacing: dp(8)) {
                            if model.loadingMoreWorkspace { ProgressView().controlSize(.small) }
                            Text(model.loadingMoreWorkspace
                                ? "Loading more…"
                                : "Load More (\(model.workspaceEntries.count) of \(model.workspaceTotalEntries))")
                        }
                    }
                    .ocButton(fullWidth: true)
                    .disabled(model.loadingMoreWorkspace)
                }
            }
            if !model.workspaceRoot.isEmpty {
                Text(model.currentPath.isEmpty ? model.workspaceRoot : "\(model.workspaceRoot)/\(model.currentPath)")
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel3)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }

    private func upRow(_ parent: String) -> some View {
        Button {
            Task { await model.loadWorkspaceDir(parent, append: false) }
        } label: {
            OCRow("Up to \(parent.isEmpty ? "Workspace Root" : parent)", titleTone: .accent, leading: {
                OCRowIcon(systemName: "arrow.up.left", tone: .accent)
            })
        }
        .ocPress()
    }

    private func subtitle(_ entry: OpenClawAgentFilesModel.WorkspaceEntry) -> String? {
        let first: String? = entry.isDirectory
            ? "Folder"
            : entry.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
        let parts = [first, OpenClawAgentFilesModel.formatRelativeMs(entry.updatedAtMs)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Opening, with the unsaved-draft guard of a wide pane

    private func open(_ what: PendingOpen) {
        guard !model.saving && !model.savingIdentity else { return }
        if case .agent(let id) = what {
            guard id != model.selectedAgentId else { return }
            if model.identityDirty { pendingOpen = what; return }
        }
        if wide, let editing = model.editing, !editing.readOnly, editing.isDirty {
            pendingOpen = what
        } else {
            run(what)
        }
    }

    private func run(_ what: PendingOpen) {
        switch what {
        case .core(let name): Task { await model.openCoreFile(named: name) }
        case .workspace(let entry): Task { await model.openWorkspaceFile(entry) }
        case .agent(let id): model.switchAgent(to: id)
        case .close:
            model.conflictMessage = nil
            model.editing = nil
        }
    }
}

// MARK: - Team pieces

/// The agent's face: its HQ head when HQ knows the bot, else its emoji or first letter on a tile.
private struct OpenClawAgentFace: View {
    var model: OpenClawAgentFilesModel
    var agent: OpenClawAgentFilesModel.AgentChoice
    var size: CGFloat

    var body: some View {
        if let bot = model.bot(for: agent.id) {
            HeadImage(raw: bot.head, profile: bot.id, size: dp(size), working: bot.isWorking)
        } else {
            Text(agent.emoji ?? String(agent.name.prefix(1)).uppercased())
                .font(Font.hq(.caption, weight: .semibold))
                .foregroundStyle(OCColor.accentText)
                .frame(width: dp(size), height: dp(size))
                .background(OCColor.accent.opacity(0.18), in: Circle())
                .accessibilityHidden(true)
        }
    }
}

private struct OpenClawAgentTeamCard: View {
    var model: OpenClawAgentFilesModel
    var agent: OpenClawAgentFilesModel.AgentChoice
    var selected: Bool
    /// The phone's one summary card (the pills above it pick the agent).
    var compact: Bool
    /// Picks this agent (a wide pane's card; it asks first when the open file has unsaved edits).
    var select: () -> Void

    var body: some View {
        Group {
            if compact { compactBody } else { fullBody }
        }
        .padding(dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(fill: selected ? OCColor.accent.opacity(0.08) : nil)
        .overlay(
            RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
                .strokeBorder(selected ? OCColor.accent.opacity(0.56) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard !compact, !selected else { return }
            Haptics.play(.selection)
            select()
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Select") { if !compact { select() } }
    }

    /// The phone's summary under the agent pills (which already name the agent): the model and when it was last
    /// active, its last line under them, and a small Open chat at the right (agent-files.html).
    private var compactBody: some View {
        let bot = model.bot(for: agent.id)
        return VStack(alignment: .leading, spacing: dp(6)) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(10)) {
                    if let name = agent.model { OCChip(name, mono: true) }
                    if let line = model.activityLine(for: agent.id) { Text(line).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2) }
                    Spacer(minLength: 0)
                    chatButton
                }
                VStack(alignment: .leading, spacing: dp(8)) {
                    if let name = agent.model {
                        Text(name).font(OCLook.mono).foregroundStyle(Color.hqLabel).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: dp(8)) {
                        if let line = model.activityLine(for: agent.id) {
                            Text(line).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                                .layoutPriority(1)
                        }
                        Spacer(minLength: 0)
                        chatButton
                    }
                }
            }
            if let preview = bot?.preview, !preview.isEmpty {
                Text(preview).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
            }
        }
    }

    private var chatButton: some View {
        Button("Open chat") { model.openChat(agent.id) }
            .ocButton(.primary)
            .fixedSize()
            .accessibilityLabel("Open chat with \(agent.label)")
    }

    private var fullBody: some View {
        let bot = model.bot(for: agent.id)
        return VStack(alignment: .leading, spacing: dp(8)) {
            HStack(spacing: dp(8)) {
                OpenClawAgentFace(model: model, agent: agent, size: 28)
                VStack(alignment: .leading, spacing: dp(1)) {
                    Text(agent.label).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel).lineLimit(1)
                    if let line = model.activityLine(for: agent.id) {
                        Text(line).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if agent.isDefault { OCChip("default", tone: .accent) }
            }
            if let modelName = agent.model {
                OCChip(modelName, mono: true)
            }
            if let preview = bot?.preview, !preview.isEmpty {
                Text(preview).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(1)
            }
            Button("Open chat") { model.openChat(agent.id) }
                .ocButton(.primary)
                .accessibilityLabel("Open chat with \(agent.label)")
        }
    }
}

// MARK: - Overview tab

private struct OpenClawAgentOverviewTab: View {
    @Bindable var model: OpenClawAgentFilesModel
    var wide: Bool

    var body: some View {
        if let agent = model.selectedAgent {
            let layout = wide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: dp(14)))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: dp(14)))
            layout {
                identity(agent)
                facts(agent)
            }
            OCSection("Model selection") {
                OCRows {
                    Button { model.openBotInfo(.editBot) } label: {
                        OCRow("Primary model", value: agent.model ?? "Gateway default", monoValue: true, chevron: true)
                    }
                    .ocPress()
                    .disabled(model.bot(for: agent.id) == nil)
                }
                OCHint("Model, decision model and fallbacks are chosen in Bot Info.")
            }
        } else {
            OCCard { OCEmpty("No agent selected", systemImage: "person.crop.circle") }
        }
    }

    private func identity(_ agent: OpenClawAgentFilesModel.AgentChoice) -> some View {
        OCSection("Identity", hint: "Name, emoji, and avatar shown in chats and the sidebar.") {
            OCCard(spacing: 12) {
                HStack(alignment: .top, spacing: dp(12)) {
                    OpenClawAgentFace(model: model, agent: agent, size: 44)
                    VStack(alignment: .leading, spacing: dp(10)) {
                        OCFieldGroup("Display name") {
                            TextField(agent.id, text: $model.identityName)
                                .ocField()
                                .accessibilityIdentifier("openclaw.files.identity-name")
                        }
                        OCFieldGroup("Emoji") {
                            TextField("None", text: $model.identityEmoji)
                                .ocField()
                                .accessibilityIdentifier("openclaw.files.identity-emoji")
                        }
                    }
                    .disabled(!model.canUpdateAgent)
                }
                HStack(spacing: dp(8)) {
                    Button("Replace image…") { model.openBotInfo(.face) }
                        .ocButton()
                        .disabled(model.bot(for: agent.id) == nil)
                    Spacer(minLength: 0)
                    Button(model.savingIdentity ? "Saving…" : "Save") { Task { await model.saveIdentity() } }
                        .ocButton(.primary)
                        .disabled(!model.canUpdateAgent || !model.identityDirty || model.savingIdentity
                            || model.identityName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("openclaw.files.identity-save")
                }
                OCHint("Saving mirrors identity fields to IDENTITY.md; configured values take precedence.")
            }
        }
    }

    private func facts(_ agent: OpenClawAgentFilesModel.AgentChoice) -> some View {
        OCSection("Overview", hint: "Workspace paths and identity metadata.") {
            OCRows {
                Button {
                    model.tab = .files
                } label: {
                    let hasRoot = !model.workspaceRoot.isEmpty
                    OCRow("Workspace", value: hasRoot ? model.workspaceRoot : "Open Files tab",
                          monoValue: hasRoot, chevron: true, titleTone: .accent)
                }
                .ocPress()
                .accessibilityHint("Open Files tab")
                .help(model.workspaceRoot.isEmpty ? "Open Files tab" : model.workspaceRoot)
                OCRow("Primary Model", value: agent.model ?? "Gateway default", monoValue: true)
                OCRow("Agent ID", value: agent.id, monoValue: true)
                OCRow("Default agent", value: agent.isDefault ? "Yes" : "No")
                if agent.isSystem { OCRow("Kind", value: "System") }
            }
        }
    }
}

// MARK: - Tools and Automations tabs (read-only)

private struct OpenClawAgentToolsTab: View {
    var model: OpenClawAgentFilesModel

    var body: some View {
        if let err = model.toolsError {
            OCNotice(err, tone: .bad) {
                Button("Retry") { Task { await model.loadTools() } }.ocButton()
            }
        } else if model.toolGroups.isEmpty {
            OCCard {
                if model.toolsLoading {
                    HStack(spacing: dp(10)) {
                        ProgressView()
                        Text("Loading tools…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else {
                    OCEmpty("No tools reported for this agent.", systemImage: "wrench.and.screwdriver")
                }
            }
        } else {
            ForEach(model.toolGroups) { group in
                OCSection(group.title, count: group.tools.count) {
                    OCRows {
                        ForEach(group.tools) { tool in
                            OCRow(tool.title, subtitle: tool.note)
                        }
                    }
                }
            }
            OCHint("The catalog includes tools that may be restricted. Check Skills → Tools for a session’s available tools.")
        }
    }
}

private struct OpenClawAgentAutomationsTab: View {
    var model: OpenClawAgentFilesModel

    var body: some View {
        if let err = model.automationsError {
            OCNotice(err, tone: .bad) {
                Button("Retry") { Task { await model.loadAutomations() } }.ocButton()
            }
        } else if model.automations.isEmpty {
            OCCard {
                if model.automationsLoading {
                    HStack(spacing: dp(10)) {
                        ProgressView()
                        Text("Loading automations…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else {
                    OCEmpty("No automations for this agent.", message: "Jobs are made and edited on the Jobs tab.", systemImage: "calendar.badge.clock")
                }
            }
        } else {
            OCSection("Automations", count: model.automations.count, hint: "Jobs are made and edited on the Jobs tab.") {
                OCRows {
                    ForEach(model.automations) { job in
                        OCRow(job.title, leading: {
                            OCRowIcon(systemName: "calendar.badge.clock", tone: job.enabled ? .accent : .neutral)
                        }, trailing: {
                            OCChip(job.enabled ? "Enabled" : "Paused", tone: job.enabled ? .ok : .neutral)
                        })
                    }
                }
            }
        }
    }
}

// MARK: - Core/Workspace File Editor & Markdown Preview

/// What the sheet and the wide pane's card share: conflict card, error, the draft line, Edit | Preview and the text.
private struct OpenClawAgentFileEditorBody: View {
    @Bindable var model: OpenClawAgentFilesModel
    var file: OpenClawAgentFilesModel.EditingFile

    private var statsText: String {
        let text = file.content
        let words = text.split(whereSeparator: \.isWhitespace).count
        let lines = text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        let mins = max(1, (words + 199) / 200)
        let status = file.readOnly ? "Read-only" : (file.missing ? "Will create on save" : (file.isDirty ? "Unsaved draft" : "Saved"))
        return "\(status) · \(words) words · \(lines) lines · \(bytes) · ~\(mins)m read"
    }

    private var previewChip: String {
        file.missing ? "Will Create on Save" : (file.isDirty ? "Live Draft Preview" : "Saved Preview")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            if let conflict = model.conflictMessage {
                VStack(alignment: .leading, spacing: dp(10)) {
                    Label(conflict, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: dp(8)) {
                        Button("Reload from Gateway") { Task { await model.reloadConflictedFile() } }
                            .ocButton(fullWidth: true)
                        Button("Overwrite Gateway File", role: .destructive) { Task { await model.overwriteConflictedFile() } }
                            .ocButton(.danger, fullWidth: true)
                    }
                    .disabled(model.saving)
                }
                .padding(dp(12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .ocCardBack(.control, fill: OCTone.warn.color.opacity(0.12))
            }
            if let err = model.errorMessage {
                OCNotice(err, tone: .bad)
            }
            Text(statsText)
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: dp(8)) {
                if file.readOnly {
                    OCChip("Read-only", systemImage: "lock")
                } else {
                    OCSeg("View", options: [(title: "Edit", value: false), (title: "Preview", value: true)], selection: $model.previewMarkdown)
                        .accessibilityIdentifier("openclaw.files.editor-mode")
                    if model.previewMarkdown { OCChip(previewChip, tone: file.isDirty ? .accent : .neutral) }
                }
                Spacer(minLength: 0)
            }
            content
        }
    }

    @ViewBuilder private var content: some View {
        if file.readOnly || model.previewMarkdown {
            ScrollView {
                if file.name.lowercased().hasSuffix(".md"),
                   let attr = try? AttributedString(markdown: file.content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                    Text(attr)
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(dp(14))
                        .textSelection(.enabled)
                } else {
                    Text(file.content)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(dp(14))
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ocCardBack(.control, fill: OCColor.inset)
        } else {
            TextEditor(text: Binding(
                get: { model.editing?.content ?? "" },
                set: { model.editing?.content = $0 }
            ))
            .disabled(model.saving || model.openingFile != nil)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .font(Font.hqSystem(.footnote, design: .monospaced))
            .foregroundStyle(Color.hqLabel)
            .scrollContentBackground(.hidden)
            .padding(dp(8))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ocCardBack(.control, fill: OCColor.inset)
            .accessibilityLabel("Content")
            .accessibilityIdentifier("openclaw.files.editor-text")
        }
    }
}

/// The wide pane's editor card: the path, Reset / Save / Close, then the shared editor.
private struct OpenClawAgentFileInlineEditor: View {
    @Bindable var model: OpenClawAgentFilesModel
    var file: OpenClawAgentFilesModel.EditingFile
    var close: () -> Void

    var body: some View {
        OCCard(spacing: 10) {
            HStack(spacing: dp(8)) {
                Text(file.id.components(separatedBy: ":ws:").dropFirst().first ?? "workspace/\(file.name)")
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !file.readOnly {
                    Button("Reset") {
                        model.editing?.content = file.originalContent
                        model.conflictMessage = nil
                    }
                    .ocButton()
                    .disabled(model.saving || !file.isDirty)
                    Button(model.saving ? "Saving…" : "Save") { Task { await model.saveEditing() } }
                        .ocButton(.primary)
                        .disabled(model.saving || (!file.isDirty && !file.missing))
                }
                Button { close() } label: { Image(systemName: "xmark") }
                    .ocButton(.ghost, iconOnly: true)
                    .accessibilityLabel("Close file")
            }
            OCLabel("Content")
            OpenClawAgentFileEditorBody(model: model, file: file)
                .frame(height: dp(460))
        }
    }
}

private struct OpenClawAgentFileEditorSheet: View {
    @Bindable var model: OpenClawAgentFilesModel
    let initialFile: OpenClawAgentFilesModel.EditingFile

    private var file: OpenClawAgentFilesModel.EditingFile {
        model.editing ?? initialFile
    }

    var body: some View {
        NavigationStack {
            OpenClawAgentFileEditorBody(model: model, file: file)
                .padding(.horizontal, dp(14))
                .padding(.vertical, dp(10))
                .background(OCColor.page.ignoresSafeArea())
                .tint(OCColor.accentText)
                .navigationTitle(file.name)
                .navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled(!file.readOnly && file.isDirty)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(file.readOnly ? "Done" : "Cancel") {
                            if !file.readOnly && file.isDirty {
                                model.confirmingDiscard = true
                            } else {
                                model.conflictMessage = nil
                                model.editing = nil
                            }
                        }
                    }
                    if !file.readOnly {
                        ToolbarItemGroup(placement: .confirmationAction) {
                            if file.isDirty {
                                Button("Reset") {
                                    model.editing?.content = file.originalContent
                                    model.conflictMessage = nil
                                }
                                .disabled(model.saving)
                            }
                            Button(model.saving ? "Saving…" : "Save") {
                                Task { await model.saveEditing() }
                            }
                            .disabled(model.saving || (!file.isDirty && !file.missing))
                        }
                    }
                }
                .alert("Discard Unsaved Changes?", isPresented: $model.confirmingDiscard) {
                    Button("Keep Editing", role: .cancel) {}
                    Button("Discard", role: .destructive) {
                        model.conflictMessage = nil
                        model.editing = nil
                    }
                } message: {
                    Text("Your edits to \(file.name) have not been saved to the gateway.")
                }
        }
    }
}

// MARK: - Native Workspace Image Preview Sheet

private struct OpenClawWorkspaceImageSheet: View {
    let preview: OpenClawAgentFilesModel.ImagePreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView([.horizontal, .vertical]) {
                VStack(spacing: dp(12)) {
                    Image(uiImage: preview.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: dp(680))
                        .accessibilityLabel(preview.name)
                    let sizeStr = preview.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                    Text([preview.mimeType, sizeStr].compactMap { $0 }.joined(separator: " · "))
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
                .padding(dp(16))
            }
            .background(OCColor.page.ignoresSafeArea())
            .navigationTitle(preview.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
