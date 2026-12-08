// OpenClaw-native Agent Identity & Workspace Files browser/editor:
// reads & edits identity/memory files (`agents.files.list`, `agents.files.get`, `agents.files.set`) and browses
// workspace directories/files (`agents.workspace.list`, `agents.workspace.get`).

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
    struct AgentFile: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var path: String
        var missing: Bool
        var size: Int?
        var hash: String?
    }

    struct WorkspaceEntry: Identifiable, Hashable {
        var id: String { path }
        var name: String
        var path: String
        var isDirectory: Bool
        var size: Int?
    }

    struct EditingFile: Identifiable {
        var id: String { name }
        var name: String
        var content: String
        var originalContent: String
        var hash: String?
        var missing: Bool
        var readOnly: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let bots: [Bot]

    var selectedAgentId: String
    var workspaceRoot = ""
    var identityFiles: [AgentFile] = []
    var currentPath = ""
    var parentPath: String?
    var workspaceEntries: [WorkspaceEntry] = []
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?
    var editing: EditingFile?

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot], initialAgentId: String? = nil) {
        self.client = client
        self.account = account
        self.bots = bots
        self.selectedAgentId = initialAgentId ?? bots.first(where: { $0.id == "main" || $0.id == "default" })?.id ?? bots.first?.id ?? "main"
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let filesRes = try await client.call("agents.files.list", .object([
                "agentId": .string(selectedAgentId),
            ]), timeout: .seconds(15))
            workspaceRoot = filesRes["workspace"]?.string ?? workspaceRoot
            identityFiles = (filesRes["files"]?.array ?? []).compactMap { f in
                guard let name = f["name"]?.string, !name.isEmpty else { return nil }
                return AgentFile(
                    name: name,
                    path: f["path"]?.string ?? name,
                    missing: f["missing"]?.bool ?? false,
                    size: f["size"]?.int,
                    hash: f["hash"]?.string
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        await loadWorkspaceDir(currentPath)
    }

    func loadWorkspaceDir(_ dir: String) async {
        var params: [String: JSONValue] = [
            "agentId": .string(selectedAgentId),
            "limit": .number(200),
        ]
        if !dir.isEmpty { params["path"] = .string(dir) }
        if let res = try? await client.call("agents.workspace.list", .object(params), timeout: .seconds(15)) {
            currentPath = res["path"]?.string ?? dir
            parentPath = res["parentPath"]?.string
            workspaceEntries = (res["entries"]?.array ?? []).compactMap { e in
                guard let name = e["name"]?.string, let path = e["path"]?.string else { return nil }
                return WorkspaceEntry(
                    name: name,
                    path: path,
                    isDirectory: (e["kind"]?.string ?? "").lowercased() == "directory",
                    size: e["size"]?.int
                )
            }
        }
    }

    func openIdentityFile(_ file: AgentFile) async {
        errorMessage = nil
        do {
            let res = try await client.call("agents.files.get", .object([
                "agentId": .string(selectedAgentId),
                "name": .string(file.name),
            ]), timeout: .seconds(15))
            let obj = res["file"] ?? res
            let text = obj["content"]?.string ?? ""
            editing = EditingFile(
                name: file.name,
                content: text,
                originalContent: text,
                hash: obj["hash"]?.string ?? file.hash,
                missing: obj["missing"]?.bool ?? file.missing,
                readOnly: false
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openWorkspaceFile(_ entry: WorkspaceEntry) async {
        errorMessage = nil
        do {
            let res = try await client.call("agents.workspace.get", .object([
                "agentId": .string(selectedAgentId),
                "path": .string(entry.path),
            ]), timeout: .seconds(15))
            let obj = res["file"] ?? res
            let enc = (obj["encoding"]?.string ?? "utf8").lowercased()
            let text = enc == "utf8" || enc == "utf-8" ? (obj["content"]?.string ?? "") : "[Binary file (\(obj["mimeType"]?.string ?? "application/octet-stream"))]"
            let isIdentity = identityFiles.contains(where: { $0.name == entry.name && currentPath.isEmpty })
            editing = EditingFile(
                name: entry.name,
                content: text,
                originalContent: text,
                hash: identityFiles.first(where: { $0.name == entry.name })?.hash,
                missing: false,
                readOnly: !isIdentity
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveEditing() async {
        guard let ed = editing, !ed.readOnly else { return }
        saving = true; errorMessage = nil; noticeMessage = nil; defer { saving = false }
        var params: [String: JSONValue] = [
            "agentId": .string(selectedAgentId),
            "name": .string(ed.name),
            "content": .string(ed.content),
        ]
        if ed.missing {
            params["expectedMissing"] = .bool(true)
        } else if let h = ed.hash, h.count >= 64 {
            params["expectedHash"] = .string(h)
        }
        do {
            _ = try await client.call("agents.files.set", .object(params), timeout: .seconds(20))
            noticeMessage = "Saved \(ed.name)."
            editing = nil
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawAgentFilesView: View {
    @Bindable var model: OpenClawAgentFilesModel

    var body: some View {
        List {
            if model.bots.count > 1 {
                Section {
                    Picker("Agent", selection: $model.selectedAgentId) {
                        ForEach(model.bots) { bot in
                            Text(bot.name).tag(bot.id)
                        }
                    }
                    .font(Font.hq(.body))
                    .onChange(of: model.selectedAgentId) { _, _ in
                        model.currentPath = ""
                        model.parentPath = nil
                        Task { await model.load() }
                    }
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
                } else if model.identityFiles.isEmpty {
                    Text("No identity or memory files reported for this agent.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.identityFiles) { file in
                        Button {
                            Task { await model.openIdentityFile(file) }
                        } label: {
                            HStack {
                                Image(systemName: file.missing ? "doc.badge.plus" : "doc.text")
                                    .foregroundStyle(file.missing ? Color.hqLabel3 : Color.hqTint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.name)
                                        .font(Font.hq(.body))
                                        .foregroundStyle(Color.hqLabel)
                                    Text(file.missing ? "Not created yet — tap to create" : (file.size.map { "\($0) bytes" } ?? "Markdown"))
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
                }
            } header: {
                HQSectionLabel { Text("Identity & Memory (Brain)") }
            }

            Section {
                if let parent = model.parentPath {
                    Button {
                        Task { await model.loadWorkspaceDir(parent) }
                    } label: {
                        Label("Up to \(parent.isEmpty ? "Workspace Root" : parent)", systemImage: "arrow.up.left")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqTint)
                    }
                }
                if model.workspaceEntries.isEmpty {
                    Text("Workspace folder is empty.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.workspaceEntries) { entry in
                        Button {
                            if entry.isDirectory {
                                Task { await model.loadWorkspaceDir(entry.path) }
                            } else {
                                Task { await model.openWorkspaceFile(entry) }
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.isDirectory ? "folder.fill" : "doc")
                                    .foregroundStyle(entry.isDirectory ? Color.hqTint : Color.hqLabel2)
                                Text(entry.name)
                                    .font(Font.hq(.body))
                                    .foregroundStyle(Color.hqLabel)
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
                }
            } header: {
                HQSectionLabel { Text(model.currentPath.isEmpty ? "Workspace Files" : model.currentPath) }
            } footer: {
                if !model.workspaceRoot.isEmpty {
                    Text(model.workspaceRoot).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(item: $model.editing) { file in
            NavigationStack {
                VStack(spacing: 0) {
                    if file.readOnly {
                        ScrollView {
                            Text(file.content)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .foregroundStyle(Color.hqLabel)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .textSelection(.enabled)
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
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(file.readOnly ? "Done" : "Cancel") { model.editing = nil }
                    }
                    if !file.readOnly {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(model.saving ? "Saving…" : "Save") {
                                Task { await model.saveEditing() }
                            }
                            .disabled(model.saving)
                        }
                    }
                }
            }
        }
    }
}
