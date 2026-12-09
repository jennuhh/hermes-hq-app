// Session Workspace Tools for OpenClaw 2026.10.2:
// - Diff & GitHub PR (`sessions.diff` scopes/commits/`unavailableReason`, `sessions.github.{options,publish,status,confirm}`)
// - Files (`sessions.files.{list,get,set}` with `expectedHash`, `sessions.files.reveal` using `key`)
// - Companion (unified with `OpenClawSideChatModel` -> `sessions.companion.{state,ask,reset}`)
// - Branches, Fork & Rewind (`sessions.branches.{list,switch}`, persisted user-message `sessions.fork` & `sessions.rewind` surfacing `editorText`/`editorAttachments`)
// - Storage (`sessions.storage.{status,run}` with `walBytes`, `embeddedArchiveBytes`, and `maintenance` telemetry)

import SwiftUI
import UIKit

@MainActor
enum OpenClawSessionWorkspaceScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, sessionKey: String, title: String) -> UIViewController {
        let model = OpenClawSessionWorkspaceModel(client: client, account: account, sessionKey: sessionKey, sessionTitle: title)
        let page = MorePageController(
            title: title.isEmpty ? "Session Tools" : title,
            identifier: "openclaw.session-tools.page",
            OpenClawSessionWorkspaceView(model: model)
        )
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSessionWorkspaceModel {
    enum Tab: String, CaseIterable, Identifiable {
        case diff = "Diff & PR"
        case files = "Files"
        case companion = "Companion"
        case branches = "Branches"
        case storage = "Storage"
        var id: String { rawValue }
    }

    struct DiffFile: Identifiable, Hashable {
        var id: String { path }
        var path: String
        var status: String
        var additions: Int
        var deletions: Int
        var patch: String?
    }

    struct DiffCommit: Identifiable, Hashable {
        var id: String { sha }
        var sha: String
        var shortSha: String
        var subject: String
    }

    struct SessionFileEntry: Identifiable, Hashable {
        var id: String { path }
        var path: String
        var name: String
        var isDirectory: Bool
        var touched: Bool
    }

    struct OpenFileEditor: Identifiable, Equatable {
        var id: String { path }
        var path: String
        var content: String
        var hash: String?
        var binary: Bool
    }

    struct BranchRow: Identifiable, Hashable {
        var id: String // leafEntryId
        var headline: String
        var messageCount: Int
        var active: Bool
    }

    struct UserTurnEntry: Identifiable, Hashable {
        var id: String // persisted user entryId
        var preview: String
        var timestamp: Date?
    }

    struct GitHubConfirmation: Identifiable, Equatable {
        var id: String { requestId }
        var requestId: String
        var generation: JSONValue
        var account: JSONValue
        var requestDigest: String
        var repository: String
        var branch: String
        var baseBranch: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let sessionKey: String
    let companion: OpenClawSideChatModel

    var tab: Tab = .diff
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Diff & GitHub PR
    var diffScope: String = "uncommitted" // all | uncommitted | commit
    var selectedCommitSha: String = ""
    var diffCommits: [DiffCommit] = []
    var branchName = ""
    var baseRef = ""
    var aheadCount = 0
    var diffTruncated = false
    var diffUnavailableReason: String?
    var totalAdditions = 0
    var totalDeletions = 0
    var diffFiles: [DiffFile] = []
    var selectedDiff: DiffFile?

    var prTitleDraft = ""
    var prBodyDraft = ""
    var prUrl: String?
    var prPublisherSummary: String?
    var pendingGitHubConfirmation: GitHubConfirmation?

    // Session Files
    var fileSearch = ""
    var sessionFiles: [SessionFileEntry] = []
    var openFile: OpenFileEditor?

    // Branches & persisted user turns (for Fork / Rewind)
    var branches: [BranchRow] = []
    var userTurns: [UserTurnEntry] = []
    var restoredEditorText: String?
    var restoredAttachmentCount: Int = 0

    // Storage
    var hotTranscripts = 0
    var coldTranscripts = 0
    var dbSizeText = ""
    var walSizeText = ""
    var archiveSizeText = ""
    var maintenanceRunning = false
    var maintenanceLastCompleted: Date?
    var maintenanceLastError: String?
    var maintenanceArchivedCount = 0

    init(client: any GatewayClient, account: GatewayAccount, sessionKey: String, sessionTitle: String = "") {
        self.client = client
        self.account = account
        self.sessionKey = sessionKey
        self.companion = OpenClawSideChatModel(
            client: client,
            sessionKey: sessionKey,
            sessionTitle: sessionTitle.isEmpty ? OpenClawWorkspaceParser.fallbackDisplayName(forKey: sessionKey) : sessionTitle
        )
    }

    func loadAll() async {
        errorMessage = nil
        await loadDiff()
        await loadGitHubOptions()
        await loadFiles()
        await companion.loadHistory()
        await loadBranchesAndUserTurns()
        await loadStorage()
    }

    func loadDiff() async {
        var params: [String: JSONValue] = [
            "sessionKey": .string(sessionKey),
            "scope": .string(diffScope),
        ]
        if diffScope == "commit", !selectedCommitSha.isEmpty {
            params["commit"] = .string(selectedCommitSha)
        }
        do {
            let diff = try await client.openClawNativeRequest("sessions.diff", params: .object(params), timeout: .seconds(20))
            branchName = diff["branch"]?.string ?? ""
            baseRef = diff["baseRef"]?.string ?? ""
            aheadCount = diff["aheadCount"]?.int ?? 0
            diffTruncated = diff["truncated"]?.bool ?? false
            diffUnavailableReason = RosterText.trimmed(diff["unavailableReason"])
            totalAdditions = diff["additions"]?.int ?? 0
            totalDeletions = diff["deletions"]?.int ?? 0
            diffCommits = (diff["commits"]?.array ?? []).compactMap { c in
                guard let sha = RosterText.trimmed(c["sha"] ?? c["hash"] ?? c["id"]), !sha.isEmpty else { return nil }
                return DiffCommit(
                    sha: sha,
                    shortSha: String(sha.prefix(7)),
                    subject: RosterText.trimmed(c["subject"] ?? c["message"]) ?? sha
                )
            }
            if selectedCommitSha.isEmpty, let first = diffCommits.first {
                selectedCommitSha = first.sha
            }
            diffFiles = (diff["files"]?.array ?? []).compactMap { f in
                guard let path = f["path"]?.string else { return nil }
                return DiffFile(
                    path: path,
                    status: f["status"]?.string ?? "modified",
                    additions: f["additions"]?.int ?? 0,
                    deletions: f["deletions"]?.int ?? 0,
                    patch: f["patch"]?.string
                )
            }
        } catch {
            if !OpenClawErrors.isUnknownMethod(error) {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    var diffUnavailableCopy: String {
        switch diffUnavailableReason {
        case "unknown_session": "This session is not registered on the gateway."
        case "not_git": "This session’s workspace is not a git repository."
        case "unknown_commit": "The selected commit could not be found in this repository."
        case "workspace_stopped": "The cloud workspace is stopped. Wake or resume the session to inspect its diff."
        case let other?: "Diff unavailable (\(other))."
        case nil: "No git changes in this scope."
        }
    }

    func loadGitHubOptions() async {
        guard let res = try? await client.openClawNativeRequest("sessions.github.options", params: .object([
            "sessionKey": .string(sessionKey),
        ]), timeout: .seconds(15)) else { return }
        var parts: [String] = []
        if let login = RosterText.trimmed(res["personal"]?["account"]?["login"] ?? res["personal"]?["login"]) {
            parts.append("Personal: @\(login)")
        }
        if let shared = res["shared"], !shared.isNull {
            let label = RosterText.trimmed(shared["label"] ?? shared["login"]) ?? "Shared"
            parts.append("Shared: \(label)")
        }
        prPublisherSummary = parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func publishPR() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = [
            "idempotencyKey": .string(UUID().uuidString),
            "sessionKey": .string(sessionKey),
        ]
        let t = prTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { params["title"] = .string(t) }
        let b = prBodyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !b.isEmpty { params["body"] = .string(b) }
        do {
            let res = try await client.openClawNativeRequest("sessions.github.publish", params: .object(params), timeout: .seconds(45))
            if let url = RosterText.trimmed(res["effect"]?["url"] ?? res["url"]) {
                prUrl = url
                noticeMessage = "Published PR: \(url)"
                return
            }
            if let reqId = RosterText.trimmed(res["requestId"]) {
                await checkGitHubStatus(requestId: reqId)
            } else {
                noticeMessage = RosterText.trimmed(res["message"]) ?? "PR publication status: \(res["status"]?.string ?? "ok")"
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func checkGitHubStatus(requestId: String) async {
        do {
            let st = try await client.openClawNativeRequest("sessions.github.status", params: .object([
                "sessionKey": .string(sessionKey),
                "requestId": .string(requestId),
            ]), timeout: .seconds(20))
            if let url = RosterText.trimmed(st["result"]?["effect"]?["url"] ?? st["result"]?["url"]) {
                prUrl = url
                noticeMessage = "Published PR: \(url)"
            }
            if let conf = st["confirmation"]?.object,
               let digest = conf["requestDigest"]?.string,
               let gen = conf["generation"],
               let acct = conf["account"] {
                pendingGitHubConfirmation = GitHubConfirmation(
                    requestId: requestId,
                    generation: gen,
                    account: acct,
                    requestDigest: digest,
                    repository: conf["repository"]?.string ?? conf["pushRepository"]?.string ?? "",
                    branch: conf["branch"]?.string ?? "",
                    baseBranch: conf["baseBranch"]?.string ?? ""
                )
            } else if let msg = RosterText.trimmed(st["result"]?["message"]) {
                noticeMessage = msg
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func confirmGitHubPublish(_ conf: GitHubConfirmation) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.github.confirm", params: .object([
                "sessionKey": .string(sessionKey),
                "requestId": .string(conf.requestId),
                "generation": conf.generation,
                "account": conf.account,
                "requestDigest": .string(conf.requestDigest),
            ]), timeout: .seconds(45))
            pendingGitHubConfirmation = nil
            if let url = RosterText.trimmed(res["result"]?["effect"]?["url"] ?? res["effect"]?["url"] ?? res["url"]) {
                prUrl = url
                noticeMessage = "Confirmed & published PR: \(url)"
            } else {
                noticeMessage = RosterText.trimmed(res["message"]) ?? "GitHub PR confirmed."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Session Files (`sessions.files.{list,get,set,reveal}`)

    func loadFiles() async {
        var params: [String: JSONValue] = ["sessionKey": .string(sessionKey)]
        let q = fileSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["search"] = .string(q) }
        guard let res = try? await client.openClawNativeRequest("sessions.files.list", params: .object(params), timeout: .seconds(15)) else { return }
        let raw = res["files"]?.array ?? res["entries"]?.array ?? []
        sessionFiles = raw.compactMap { item in
            guard let path = RosterText.trimmed(item["path"]), !path.isEmpty else { return nil }
            let name = RosterText.trimmed(item["name"]) ?? (path as NSString).lastPathComponent
            let isDir = (item["kind"]?.string?.lowercased() == "directory") || (item["isDirectory"]?.bool == true)
            let touched = item["touched"]?.bool ?? (item["source"]?.string == "touched")
            return SessionFileEntry(path: path, name: name, isDirectory: isDir, touched: touched)
        }
    }

    func openSessionFile(_ entry: SessionFileEntry) async {
        guard !entry.isDirectory else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.files.get", params: .object([
                "sessionKey": .string(sessionKey),
                "path": .string(entry.path),
            ]), timeout: .seconds(15))
            let file = res["file"] ?? res
            let encoding = (file["encoding"]?.string ?? "utf8").lowercased()
            let binary = encoding != "utf8" && encoding != "utf-8"
            openFile = OpenFileEditor(
                path: entry.path,
                content: binary ? "" : (file["content"]?.string ?? ""),
                hash: RosterText.trimmed(file["hash"] ?? res["hash"]),
                binary: binary
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveOpenFile() async {
        guard let editor = openFile, let hash = editor.hash, !hash.isEmpty else {
            errorMessage = "File hash unavailable; re-open file before saving."
            return
        }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.files.set", params: .object([
                "sessionKey": .string(sessionKey),
                "path": .string(editor.path),
                "content": .string(editor.content),
                "expectedHash": .string(hash),
            ]), timeout: .seconds(20))
            if let newHash = RosterText.trimmed(res["hash"] ?? res["file"]?["hash"]) {
                openFile?.hash = newHash
            }
            noticeMessage = "Saved \(editor.path)."
            await loadDiff()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func revealWorkspaceOnHost() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            // Note: `SessionsFilesRevealParamsSchema` requires `key` (not `sessionKey`)!
            _ = try await client.openClawNativeRequest("sessions.files.reveal", params: .object([
                "key": .string(sessionKey),
            ]), timeout: .seconds(15))
            noticeMessage = "Revealed session workspace on gateway host."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Branches & Persisted User Turns (Fork / Rewind)

    func loadBranchesAndUserTurns() async {
        if let br = try? await client.openClawNativeRequest("sessions.branches.list", params: .object(["sessionKey": .string(sessionKey)]), timeout: .seconds(15)) {
            branches = (br["branches"]?.array ?? []).compactMap { b in
                guard let leaf = b["leafEntryId"]?.string else { return nil }
                return BranchRow(
                    id: leaf,
                    headline: b["headline"]?.string ?? leaf,
                    messageCount: b["messageCount"]?.int ?? 0,
                    active: b["active"]?.bool ?? false
                )
            }
        }
        // Load persisted user message `entryId`s for valid `sessions.fork` / `sessions.rewind` targets.
        if let hist = try? await client.openClawNativeRequest("chat.history", params: .object([
            "sessionKey": .string(sessionKey),
            "limit": .number(100),
        ]), timeout: .seconds(15)) {
            let rawMsgs = hist["messages"]?.array ?? []
            userTurns = rawMsgs.compactMap { m in
                let role = (m["role"]?.string ?? "").lowercased()
                guard role == "user" || role == "human" else { return nil }
                guard let entryId = RosterText.trimmed(m["entryId"] ?? m["id"]), !entryId.isEmpty else { return nil }
                let text = OpenClawTranslation.extractText(m["content"] ?? m["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
                let preview = text.isEmpty ? "(Attachment)" : String(text.prefix(140))
                let ts = OpenClawTranslation.unixSeconds(m["timestamp"] ?? m["ts"] ?? m["createdAt"]).map { Date(timeIntervalSince1970: $0) }
                return UserTurnEntry(id: entryId, preview: preview, timestamp: ts)
            }
            .reversed()
        }
    }

    func switchBranch(_ branch: BranchRow) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("sessions.branches.switch", params: .object([
                "sessionKey": .string(sessionKey),
                "leafEntryId": .string(branch.id),
            ]), timeout: .seconds(15))
            noticeMessage = "Switched active conversation branch."
            await loadBranchesAndUserTurns()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func forkAtUserTurn(_ turn: UserTurnEntry) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.fork", params: .object([
                "sessionKey": .string(sessionKey),
                "entryId": .string(turn.id),
            ]), timeout: .seconds(20))
            let newKey = RosterText.trimmed(res["sessionKey"] ?? res["key"]) ?? "new session"
            restoredEditorText = RosterText.trimmed(res["editorText"])
            restoredAttachmentCount = res["editorAttachments"]?.array?.count ?? 0
            noticeMessage = "Forked into \(newKey)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func rewindToUserTurn(_ turn: UserTurnEntry) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.rewind", params: .object([
                "sessionKey": .string(sessionKey),
                "entryId": .string(turn.id),
            ]), timeout: .seconds(20))
            restoredEditorText = RosterText.trimmed(res["editorText"])
            restoredAttachmentCount = res["editorAttachments"]?.array?.count ?? 0
            noticeMessage = "Rewound session before selected user message."
            await loadBranchesAndUserTurns()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Storage (`sessions.storage.{status,run}`)

    func loadStorage() async {
        guard let st = try? await client.openClawNativeRequest("sessions.storage.status", params: .object([:]), timeout: .seconds(15)) else { return }
        let agents = st["agents"]?.array ?? []
        hotTranscripts = agents.reduce(0) { $0 + ($1["hotTranscripts"]?.int ?? 0) }
        coldTranscripts = agents.reduce(0) { $0 + ($1["coldTranscripts"]?.int ?? 0) }
        let dbBytes = agents.reduce(Int64(0)) { $0 + Int64($1["databaseBytes"]?.int ?? 0) }
        let walBytes = agents.reduce(Int64(0)) { $0 + Int64($1["walBytes"]?.int ?? 0) }
        let archBytes = agents.reduce(Int64(0)) { $0 + Int64($1["archiveBytes"]?.int ?? 0) + Int64($1["embeddedArchiveBytes"]?.int ?? 0) }
        dbSizeText = ByteCountFormatter.string(fromByteCount: dbBytes + walBytes + archBytes, countStyle: .file)
        walSizeText = ByteCountFormatter.string(fromByteCount: walBytes, countStyle: .file)
        archiveSizeText = ByteCountFormatter.string(fromByteCount: archBytes, countStyle: .file)
        if let m = st["maintenance"]?.object {
            maintenanceRunning = m["running"]?.bool ?? false
            maintenanceLastCompleted = OpenClawTranslation.unixSeconds(m["lastCompletedAt"]).map { Date(timeIntervalSince1970: $0) }
            maintenanceLastError = RosterText.trimmed(m["lastError"])
            maintenanceArchivedCount = m["archivedTranscripts"]?.int ?? 0
        }
    }

    func runStorageMaintenance() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("sessions.storage.run", params: .object([:]), timeout: .seconds(30))
            noticeMessage = "Session storage maintenance started."
            await loadStorage()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawSessionWorkspaceView: View {
    @Bindable var model: OpenClawSessionWorkspaceModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawSessionWorkspaceModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }
            if let notice = model.noticeMessage {
                Section { Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen) }
            }
            if let err = model.errorMessage {
                Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
            }

            switch model.tab {
            case .diff:
                diffAndPRSections
            case .files:
                filesSections
            case .companion:
                companionSections
            case .branches:
                branchesSections
            case .storage:
                storageSections
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .sheet(item: $model.selectedDiff) { file in
            NavigationStack {
                ScrollView {
                    Text(file.patch ?? "No patch preview available.")
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(file.path)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.selectedDiff = nil } } }
            }
        }
        .sheet(item: $model.openFile) { editor in
            NavigationStack {
                Group {
                    if editor.binary {
                        HQEmptyStateView(symbol: "doc.fill", title: "Binary File", text: "Binary files cannot be edited inline.", placement: .inline)
                    } else {
                        TextEditor(text: Binding(
                            get: { model.openFile?.content ?? "" },
                            set: { model.openFile?.content = $0 }
                        ))
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .padding(8)
                    }
                }
                .navigationTitle((editor.path as NSString).lastPathComponent)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { model.openFile = nil } }
                    if !editor.binary {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(model.busy ? "Saving…" : "Save") { Task { await model.saveOpenFile() } }
                                .disabled(model.busy)
                        }
                    }
                }
            }
        }
        .sheet(item: $model.pendingGitHubConfirmation) { conf in
            NavigationStack {
                Form {
                    Section {
                        LabeledContent("Repository", value: conf.repository)
                        LabeledContent("Branch", value: "\(conf.branch) → \(conf.baseBranch)")
                    } header: { HQSectionLabel { Text("Confirm GitHub Push / PR") } }
                    Section {
                        Button(model.busy ? "Confirming…" : "Confirm & Publish") {
                            Task { await model.confirmGitHubPublish(conf) }
                        }
                        .disabled(model.busy)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Confirm Pull Request")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.pendingGitHubConfirmation = nil } }
                }
            }
        }
    }

    @ViewBuilder private var diffAndPRSections: some View {
        Section {
            Picker("Scope", selection: $model.diffScope) {
                Text("Uncommitted").tag("uncommitted")
                Text("All Branch").tag("all")
                if !model.diffCommits.isEmpty { Text("Commit").tag("commit") }
            }
            .onChange(of: model.diffScope) { _, _ in Task { await model.loadDiff() } }

            if model.diffScope == "commit", !model.diffCommits.isEmpty {
                Picker("Commit", selection: $model.selectedCommitSha) {
                    ForEach(model.diffCommits) { c in
                        Text("\(c.shortSha) \(c.subject)").tag(c.sha)
                    }
                }
                .onChange(of: model.selectedCommitSha) { _, _ in Task { await model.loadDiff() } }
            }

            if !model.branchName.isEmpty {
                let extra = model.baseRef.isEmpty ? "" : " (base \(model.baseRef)\(model.aheadCount > 0 ? ", +\(model.aheadCount)" : ""))"
                LabeledContent("Branch", value: model.branchName + extra)
            }
            if model.diffUnavailableReason != nil {
                Text(model.diffUnavailableCopy).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                LabeledContent("Changes", value: "+\(model.totalAdditions) / -\(model.totalDeletions)\(model.diffTruncated ? " (truncated)" : "")")
                if model.diffFiles.isEmpty {
                    Text(model.diffUnavailableCopy).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.diffFiles) { file in
                        Button { model.selectedDiff = file } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(file.path).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel)
                                    Text(file.status).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                Text("+\(file.additions) -\(file.deletions)").font(Font.hq(.caption)).foregroundStyle(Color.hqTint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        } header: { HQSectionLabel { Text("Session Diff") } }

        Section {
            if let pub = model.prPublisherSummary {
                LabeledContent("Publisher", value: pub)
            }
            TextField("PR title (optional)", text: $model.prTitleDraft).font(Font.hq(.body))
            TextField("PR description (optional)", text: $model.prBodyDraft, axis: .vertical).lineLimit(2...4).font(Font.hq(.footnote))
            Button(model.busy ? "Publishing…" : "Publish GitHub Pull Request") {
                Task { await model.publishPR() }
            }
            .disabled(model.busy)
            if let pr = model.prUrl, let url = URL(string: pr) {
                Link("Open Pull Request", destination: url).font(Font.hq(.footnote))
            }
        } header: { HQSectionLabel { Text("GitHub Pull Request") } }
    }

    @ViewBuilder private var filesSections: some View {
        Section {
            HStack {
                TextField("Filter files…", text: $model.fileSearch)
                    .font(Font.hq(.body))
                    .onSubmit { Task { await model.loadFiles() } }
                Button("Search") { Task { await model.loadFiles() } }
                    .font(Font.hq(.footnote))
            }
            Button {
                Task { await model.revealWorkspaceOnHost() }
            } label: {
                Label("Reveal Workspace on Host", systemImage: "folder")
            }
            .disabled(model.busy)
        } header: { HQSectionLabel { Text("Session Workspace") } }

        Section {
            if model.sessionFiles.isEmpty {
                Text("No workspace files listed for this session.")
                    .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.sessionFiles) { f in
                    Button {
                        Task { await model.openSessionFile(f) }
                    } label: {
                        HStack {
                            Image(systemName: f.isDirectory ? "folder.fill" : "doc.text")
                                .foregroundStyle(f.touched ? Color.hqTint : Color.hqLabel2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f.path).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel)
                                if f.touched { Text("Touched in session").font(Font.hq(.caption2)).foregroundStyle(Color.hqTint) }
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        } header: { HQSectionLabel { Text("Files (\(model.sessionFiles.count))") } }
    }

    @ViewBuilder private var companionSections: some View {
        Section {
            if model.companion.turns.isEmpty {
                Text("Ask the Session Companion sidecar questions about this conversation without adding turns to the main chat.")
                    .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.companion.turns) { turn in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(turn.question).font(Font.hq(.subheadline).weight(.semibold)).foregroundStyle(Color.hqTint)
                        if turn.isPending {
                            ProgressView().controlSize(.small)
                        } else if let ans = turn.answer {
                            Text(ans)
                                .font(Font.hq(.footnote))
                                .foregroundStyle(turn.isError ? Color.hqRed : Color.hqLabel)
                                .textSelection(.enabled)
                            if turn.isError {
                                Button("Retry") { Task { await model.companion.retry(turnId: turn.id) } }
                                    .font(Font.hq(.caption))
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            HStack {
                TextField("Ask companion (max 400 chars)…", text: Bindable(model.companion).draft).font(Font.hq(.body))
                Button("Ask") { Task { await model.companion.ask() } }
                    .disabled(!model.companion.canSendDraft)
            }
            if model.companion.trimmedDraftUTF16Count > 280 {
                Text("\(model.companion.trimmedDraftUTF16Count)/\(OpenClawSideChatModel.maxQuestionUTF16)")
                    .font(Font.hq(.caption2).monospacedDigit())
                    .foregroundStyle(model.companion.isDraftOverLimit ? Color.hqRed : Color.hqLabel2)
            }
            if !model.companion.turns.isEmpty {
                Button("Reset Companion", role: .destructive) { Task { await model.companion.clear() } }
                    .font(Font.hq(.footnote))
            }
        } header: { HQSectionLabel { Text("Session Companion") } }
    }

    @ViewBuilder private var branchesSections: some View {
        if let restored = model.restoredEditorText, !restored.isEmpty {
            Section {
                Text(restored)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .textSelection(.enabled)
                if model.restoredAttachmentCount > 0 {
                    Text("\(model.restoredAttachmentCount) attachment(s) returned with draft.")
                        .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
                Button {
                    UIPasteboard.general.string = restored
                } label: {
                    Label("Copy Restored Draft", systemImage: "doc.on.doc")
                }
            } header: { HQSectionLabel { Text("Restored Draft from Fork / Rewind") } }
        }

        Section {
            if model.branches.isEmpty {
                Text("No conversation branches found for this session.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.branches) { br in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(br.headline).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            if br.active {
                                Text("Active").font(Font.hq(.caption).weight(.medium)).foregroundStyle(Color.hqGreen)
                            }
                        }
                        Text("\(br.messageCount) message(s)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        if !br.active {
                            Button("Switch to Branch") { Task { await model.switchBranch(br) } }
                                .font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: { HQSectionLabel { Text("Transcript Branches") } }

        Section {
            if model.userTurns.isEmpty {
                Text("No persisted user messages with entry IDs available on the active path.")
                    .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.userTurns.prefix(30)) { turn in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(turn.preview)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(3)
                        HStack(spacing: 14) {
                            Button("Fork Before Message") { Task { await model.forkAtUserTurn(turn) } }
                                .font(Font.hq(.caption)).disabled(model.busy)
                            Button("Rewind Here", role: .destructive) { Task { await model.rewindToUserTurn(turn) } }
                                .font(Font.hq(.caption)).disabled(model.busy)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: { HQSectionLabel { Text("Fork or Rewind at User Message") } }
    }

    @ViewBuilder private var storageSections: some View {
        Section {
            LabeledContent("Hot Transcripts", value: "\(model.hotTranscripts)")
            LabeledContent("Archived Transcripts", value: "\(model.coldTranscripts)")
            if !model.dbSizeText.isEmpty { LabeledContent("Total Storage", value: model.dbSizeText) }
            if !model.walSizeText.isEmpty { LabeledContent("WAL Size", value: model.walSizeText) }
            if !model.archiveSizeText.isEmpty { LabeledContent("Archive + Embedded", value: model.archiveSizeText) }
            LabeledContent("Maintenance", value: model.maintenanceRunning ? "Running" : "Idle")
            if let last = model.maintenanceLastCompleted {
                LabeledContent("Last Completed", value: last.formatted(date: .abbreviated, time: .shortened))
            }
            if model.maintenanceArchivedCount > 0 {
                LabeledContent("Archived by Maintenance", value: "\(model.maintenanceArchivedCount)")
            }
            if let err = model.maintenanceLastError, !err.isEmpty {
                Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
            }
            Button(model.busy ? "Running…" : "Run Storage Maintenance") {
                Task { await model.runStorageMaintenance() }
            }
            .disabled(model.busy)
        } header: { HQSectionLabel { Text("Transcript Storage") } }
    }
}
