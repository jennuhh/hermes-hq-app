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
        let title = initialAgentId != nil ? "Agent Files" : "Files"
        let page = MorePageController(title: title, identifier: "openclaw.files.page", OpenClawAgentFilesView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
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
        let choices = bots.map { AgentChoice(id: $0.id, label: $0.name) }
        self.agentChoices = choices.isEmpty ? [AgentChoice(id: "main", label: "main")] : choices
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

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            let defId = agentsRes["defaultId"]?.string
            let list: [AgentChoice] = (agentsRes["agents"]?.array ?? []).compactMap { a in
                guard let id = a["id"]?.string, !id.isEmpty else { return nil }
                let name = RosterText.trimmed(a["identity"]?["name"]) ?? RosterText.trimmed(a["name"]) ?? id
                let suffix = a["kind"]?.string == "system" ? " (System)" : ""
                return AgentChoice(id: id, label: name + suffix)
            }
            if !list.isEmpty {
                agentChoices = list
                if !list.contains(where: { $0.id == selectedAgentId }) {
                    selectedAgentId = defId ?? list[0].id
                }
            }
        }

        do {
            let filesRes = try await client.openClawNativeRequest("agents.files.list", params: .object([
                "agentId": .string(selectedAgentId),
            ]), timeout: .seconds(15))
            workspaceRoot = filesRes["workspace"]?.string ?? workspaceRoot
            identityFiles = (filesRes["files"]?.array ?? []).compactMap { f in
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
            errorMessage = OpenClawErrors.message(for: error)
        }

        await loadWorkspaceDir(currentPath, append: false)
    }

    func loadWorkspaceDir(_ dir: String, append: Bool = false) async {
        if append { loadingMoreWorkspace = true } else { workspaceError = nil }
        defer { loadingMoreWorkspace = false }

        let offset = append ? workspaceEntries.count : 0
        var params: [String: JSONValue] = [
            "agentId": .string(selectedAgentId),
            "offset": .number(Double(offset)),
            "limit": .number(200),
        ]
        if !dir.isEmpty { params["path"] = .string(dir) }

        do {
            let res = try await client.openClawNativeRequest("agents.workspace.list", params: .object(params), timeout: .seconds(20))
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
            if !append {
                workspaceEntries = []
                workspaceTotalEntries = 0
            }
            workspaceError = Self.friendlyWorkspaceError(error)
        }
    }

    // MARK: Opening Files

    func openCoreFile(named name: String) async {
        errorMessage = nil
        conflictMessage = nil
        previewMarkdown = false
        do {
            let res = try await client.openClawNativeRequest("agents.files.get", params: .object([
                "agentId": .string(selectedAgentId),
                "name": .string(name),
            ]), timeout: .seconds(20))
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
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openWorkspaceFile(_ entry: WorkspaceEntry) async {
        // Root bootstrap files MUST ALWAYS open via `agents.files.get` (2 MB limit + authoritative SHA-256 hash).
        if currentPath.isEmpty && Self.bootstrapFilenames.contains(entry.name) {
            await openCoreFile(named: entry.name)
            return
        }

        errorMessage = nil
        conflictMessage = nil
        previewMarkdown = false
        do {
            let res = try await client.openClawNativeRequest("agents.workspace.get", params: .object([
                "agentId": .string(selectedAgentId),
                "path": .string(entry.path),
            ]), timeout: .seconds(25))
            let obj = res["file"] ?? res
            let enc = (obj["encoding"]?.string ?? "utf8").lowercased()
            let mime = (obj["mimeType"]?.string ?? "text/plain").lowercased()
            let rawContent = obj["content"]?.string ?? ""

            if enc == "base64" && mime.hasPrefix("image/") {
                if let img = await Self.decodeBase64Image(rawContent) {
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

struct OpenClawAgentFilesView: View {
    @Bindable var model: OpenClawAgentFilesModel

    var body: some View {
        List {
            if model.agentChoices.count > 1 {
                Section {
                    Picker("Agent", selection: $model.selectedAgentId) {
                        ForEach(model.agentChoices) { choice in
                            Text(choice.label).tag(choice.id)
                        }
                    }
                    .font(Font.hq(.body))
                    .onChange(of: model.selectedAgentId) { _, _ in
                        model.currentPath = ""
                        model.parentPath = nil
                        model.workspaceEntries = []
                        model.workspaceTotalEntries = 0
                        Task { await model.load() }
                    }
                }
            }

            if !model.isAdmin {
                Section {
                    Label("Read-only: editing core agent files requires `operator.admin` scope.", systemImage: "lock")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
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

            Section {
                if model.loading && model.identityFiles.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading agent files…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else if model.primaryIdentityFiles.isEmpty && model.optionalCreatableFiles.isEmpty {
                    Text("No identity or memory files reported for this agent.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.primaryIdentityFiles) { file in
                        Button {
                            Task { await model.openCoreFile(named: file.name) }
                        } label: {
                            HStack {
                                Image(systemName: file.missing ? "doc.badge.plus" : "doc.text")
                                    .foregroundStyle(file.missing ? Color.hqOrange : Color.hqTint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(Font.hq(.body))
                                        .foregroundStyle(Color.hqLabel)
                                    let subtitle: String = {
                                        if file.missing { return "Missing or linked — tap to inspect" }
                                        let sizeStr = file.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                                        let updatedStr = OpenClawAgentFilesModel.formatRelativeMs(file.updatedAtMs)
                                        let parts = [sizeStr, updatedStr].compactMap { $0 }
                                        return parts.isEmpty ? "Markdown" : parts.joined(separator: " · ")
                                    }()
                                    Text(subtitle)
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                        }
                    }

                    if !model.optionalCreatableFiles.isEmpty && model.isAdmin {
                        Menu {
                            ForEach(model.optionalCreatableFiles) { opt in
                                Button("Create \(opt.name)") {
                                    Task { await model.openCoreFile(named: opt.name) }
                                }
                            }
                        } label: {
                            Label("Add Core File…", systemImage: "plus.circle")
                                .font(Font.hq(.subheadline))
                                .foregroundStyle(Color.hqTint)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Core Agent Files (Brain)") }
            }

            Section {
                if let parent = model.parentPath {
                    Button {
                        Task { await model.loadWorkspaceDir(parent, append: false) }
                    } label: {
                        Label("Up to \(parent.isEmpty ? "Workspace Root" : parent)", systemImage: "arrow.up.left")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqTint)
                    }
                }

                if let wsErr = model.workspaceError {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(wsErr, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                        Button("Retry") {
                            Task { await model.loadWorkspaceDir(model.currentPath, append: false) }
                        }
                        .font(Font.hq(.caption))
                    }
                } else if model.workspaceEntries.isEmpty {
                    Text("Workspace folder is empty.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.workspaceEntries) { entry in
                        Button {
                            if entry.isDirectory {
                                Task { await model.loadWorkspaceDir(entry.path, append: false) }
                            } else {
                                Task { await model.openWorkspaceFile(entry) }
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                    .foregroundStyle(entry.isDirectory ? Color.hqTint : Color.hqLabel2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(Font.hq(.body))
                                        .foregroundStyle(Color.hqLabel)
                                    if let updated = OpenClawAgentFilesModel.formatRelativeMs(entry.updatedAtMs) {
                                        Text(updated)
                                            .font(Font.hq(.caption2))
                                            .foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                Spacer()
                                if let size = entry.size, !entry.isDirectory {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                                Image(systemName: "chevron.right")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                        }
                    }

                    if model.hasMoreWorkspaceEntries {
                        Button {
                            Task { await model.loadWorkspaceDir(model.currentPath, append: true) }
                        } label: {
                            HStack {
                                if model.loadingMoreWorkspace { ProgressView().controlSize(.small) }
                                Text(model.loadingMoreWorkspace
                                    ? "Loading more…"
                                    : "Load More (\(model.workspaceEntries.count) of \(model.workspaceTotalEntries))")
                            }
                        }
                        .disabled(model.loadingMoreWorkspace)
                    }
                }
            } header: {
                HQSectionLabel { Text(model.currentPath.isEmpty ? "Workspace Files (Read-Only)" : model.currentPath) }
            } footer: {
                if !model.workspaceRoot.isEmpty {
                    Text(model.workspaceRoot)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(item: $model.editing) { file in
            OpenClawAgentFileEditorSheet(model: model, initialFile: file)
        }
        .sheet(item: $model.imagePreview) { img in
            OpenClawWorkspaceImageSheet(preview: img)
        }
    }
}

// MARK: - Core/Workspace File Editor & Markdown Preview Sheet

private struct OpenClawAgentFileEditorSheet: View {
    @Bindable var model: OpenClawAgentFilesModel
    let initialFile: OpenClawAgentFilesModel.EditingFile

    private var file: OpenClawAgentFilesModel.EditingFile {
        model.editing ?? initialFile
    }

    private var statsText: String {
        let text = file.content
        let words = text.split(whereSeparator: \.isWhitespace).count
        let lines = text.isEmpty ? 0 : text.components(separatedBy: .newlines).count
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file)
        let mins = max(1, (words + 199) / 200)
        let status = file.missing ? "Will create on save" : (file.isDirty ? "Unsaved draft" : "Saved")
        return "\(status) · \(words) words · \(lines) lines · \(bytes) · ~\(mins)m read"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let conflict = model.conflictMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(conflict, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                        HStack(spacing: 12) {
                            Button("Reload from Gateway") {
                                Task { await model.reloadConflictedFile() }
                            }
                            .buttonStyle(.bordered)
                            Button("Overwrite Gateway File", role: .destructive) {
                                Task { await model.overwriteConflictedFile() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .disabled(model.saving)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.hqRed.opacity(0.08))
                }

                if let err = model.errorMessage {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack {
                    Text(statsText)
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                    Spacer()
                    if !file.readOnly {
                        Button(model.previewMarkdown ? "Edit" : "Preview") {
                            model.previewMarkdown.toggle()
                        }
                        .font(Font.hq(.caption).weight(.semibold))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color.hqGroupedCard)

                if file.readOnly || model.previewMarkdown {
                    ScrollView {
                        if let attr = try? AttributedString(markdown: file.content, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
                           file.name.lowercased().hasSuffix(".md") {
                            Text(attr)
                                .font(Font.hq(.subheadline))
                                .foregroundStyle(Color.hqLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .textSelection(.enabled)
                        } else {
                            Text(file.content)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .foregroundStyle(Color.hqLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .textSelection(.enabled)
                        }
                    }
                } else {
                    TextEditor(text: Binding(
                        get: { model.editing?.content ?? "" },
                        set: { model.editing?.content = $0 }
                    ))
                    .font(Font.hqSystem(.footnote, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .padding(8)
                }
            }
            .background(Color.hqGroupedPage)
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
                VStack(spacing: 12) {
                    Image(uiImage: preview.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 680)
                    let sizeStr = preview.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                    Text([preview.mimeType, sizeStr].compactMap { $0 }.joined(separator: " · "))
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
                .padding(16)
            }
            .background(Color.hqGroupedPage)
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
