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
            // The bar names the page (sessions-2); the session's own title heads the page under it.
            title: "Session Tools",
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
    /// The repository the pull request goes to, when the gateway names it.
    var prRepository: String?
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
        prRepository = RosterText.trimmed(res["repository"]?["fullName"] ?? res["repository"] ?? res["repo"]?["fullName"] ?? res["repo"])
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
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    /// A phone opens a patch in a sheet; a wide pane shows it beside the file list.
    private var diffSheet: Binding<OpenClawSessionWorkspaceModel.DiffFile?> {
        Binding(get: { wide ? nil : model.selectedDiff }, set: { if $0 == nil { model.selectedDiff = nil } })
    }

    /// A phone opens a file in a sheet; a wide pane shows it beside the file list.
    private var fileSheet: Binding<OpenClawSessionWorkspaceModel.OpenFileEditor?> {
        Binding(get: { wide ? nil : model.openFile }, set: { if $0 == nil { model.openFile = nil } })
    }

    var body: some View {
        OCPage {
            sessionHead
            OCTabs(OpenClawSessionWorkspaceModel.Tab.allCases, selection: $model.tab, identifier: "openclaw.session-tools.tabs") { $0.rawValue }
            if let notice = model.noticeMessage {
                OCNotice(notice, tone: .ok)
            }
            if let err = model.errorMessage {
                OCNotice(err, tone: .bad)
            }
            switch model.tab {
            case .diff:
                OpenClawSessionDiffTab(model: model, wide: wide)
            case .files:
                OpenClawSessionFilesTab(model: model, wide: wide)
            case .companion:
                OpenClawSessionCompanionTab(model: model)
            case .branches:
                OpenClawSessionBranchesTab(model: model)
            case .storage:
                OpenClawSessionStorageTab(model: model)
            }
        }
        .refreshable { await model.loadAll() }
        .sheet(item: diffSheet) { file in
            NavigationStack {
                OCPage {
                    OpenClawSessionPatchCard(patch: file.patch)
                }
                .navigationTitle(file.path)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.selectedDiff = nil } } }
            }
        }
        .sheet(item: fileSheet) { editor in
            NavigationStack {
                OpenClawSessionFileEditorBody(model: model, binary: editor.binary)
                    .padding(dp(12))
                    .background(OCColor.page.ignoresSafeArea())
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
                OCPage {
                    OCSection("Confirm GitHub push / PR", hint: "Nothing is pushed until you confirm.") {
                        OCRows {
                            OCRow("Repository", value: conf.repository, monoValue: true)
                            OCRow("Branch", value: "\(conf.branch) → \(conf.baseBranch)", monoValue: true)
                        }
                    }
                    Button(model.busy ? "Confirming…" : "Confirm & Publish") {
                        Task { await model.confirmGitHubPublish(conf) }
                    }
                    .ocButton(.primary, fullWidth: true)
                    .disabled(model.busy)
                }
                .navigationTitle("Confirm Pull Request")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.pendingGitHubConfirmation = nil } }
                }
            }
        }
    }

    /// The agent a session key names ("agent:<id>:…"), when it names one.
    private var agentName: String? {
        let parts = model.sessionKey.split(separator: ":")
        guard parts.count >= 2, parts[0] == "agent" else { return nil }
        return String(parts[1])
    }

    private var sessionHead: some View {
        HStack(alignment: .center, spacing: dp(10)) {
            // The kind tile (a chat), in the chat kind's colour as the Sessions list draws it, not the accent.
            Image(systemName: "bubble.left.fill")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqGreen)
                .frame(width: dp(32), height: dp(32))
                .ocCardBack(.small, fill: Color.hqGreen.opacity(0.12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(model.companion.sessionTitle)
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: dp(6)) {
                    if let agentName {
                        HeadImage(raw: nil, profile: agentName, size: dp(16))
                            .clipShape(Circle())
                            .accessibilityHidden(true)
                        Text(agentName).font(Font.hq(.footnote))
                        if !model.branchName.isEmpty { Text("·").font(Font.hq(.footnote)) }
                    }
                    if !model.branchName.isEmpty {
                        Text(model.branchName).font(OCLook.mono).lineLimit(1).truncationMode(.tail)
                    }
                }
                .foregroundStyle(Color.hqLabel2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide {
                if model.tab == .files {
                    Button {
                        Task { await model.revealWorkspaceOnHost() }
                    } label: { Label("Reveal Workspace on Host", systemImage: "desktopcomputer") }
                    .ocButton()
                    .disabled(model.busy)
                }
                Button {
                    Task { await model.loadAll() }
                } label: { Image(systemName: "arrow.clockwise") }
                .ocButton(iconOnly: true)
                .accessibilityLabel("Refresh")
            }
        }
    }
}

// MARK: - Diff & PR

/// A patch in the code face, its added lines green and its removed lines red.
private struct OpenClawSessionPatchCard: View {
    var patch: String?
    /// The most lines shown (the phone's card under Changes; the sheet shows them all).
    var maxLines: Int?

    private var tinted: AttributedString {
        var out = AttributedString()
        let lines = (patch ?? "").components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            var piece = AttributedString(index == lines.count - 1 ? line : line + "\n")
            if line.hasPrefix("@@") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                piece.foregroundColor = Color.hqLabel2
            } else if line.hasPrefix("+++") || line.hasPrefix("---") {
                piece.foregroundColor = Color.hqLabel2
            } else if line.hasPrefix("+") {
                piece.foregroundColor = Color.hqGreen
            } else if line.hasPrefix("-") {
                piece.foregroundColor = Color.hqRed
            } else {
                piece.foregroundColor = Color.hqLabel
            }
            out.append(piece)
        }
        return out
    }

    var body: some View {
        if let patch, !patch.isEmpty {
            Text(tinted)
                .font(Font.hqSystem(.caption, design: .monospaced))
                .lineLimit(maxLines)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(10))
                .ocCardBack(.control, fill: OCColor.inset)
        } else {
            OCCard { OCEmpty("No patch preview available.") }
        }
    }
}

private struct OpenClawSessionDiffTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    var wide: Bool

    private var scopes: [(title: String, value: String)] {
        var all: [(title: String, value: String)] = [("Uncommitted", "uncommitted"), ("All Branch", "all")]
        if !model.diffCommits.isEmpty || model.diffScope == "commit" { all.append(("Commit", "commit")) }
        return all
    }

    private var branchLine: String? {
        guard !model.branchName.isEmpty else { return nil }
        let extra = model.baseRef.isEmpty ? "" : " (base \(model.baseRef)\(model.aheadCount > 0 ? ", +\(model.aheadCount)" : ""))"
        return "Branch \(model.branchName)\(extra)"
    }

    /// The file whose patch shows beside the list in a wide pane: the picked one, or the first.
    private var shownFile: OpenClawSessionWorkspaceModel.DiffFile? {
        if let picked = model.selectedDiff, model.diffFiles.contains(where: { $0.id == picked.id }) { return picked }
        return model.diffFiles.first
    }

    var body: some View {
        scopeBar
        if model.diffUnavailableReason != nil || model.diffFiles.isEmpty {
            OCCard { OCEmpty(model.diffUnavailableCopy, systemImage: "arrow.triangle.branch") }
        } else if wide {
            HStack(alignment: .top, spacing: dp(14)) {
                OCSection("Changes", count: model.diffFiles.count) { fileList }
                    .frame(width: dp(280))
                OCSection("Session diff · \(shownFile?.path ?? "")") {
                    OpenClawSessionPatchCard(patch: shownFile?.patch)
                }
            }
        } else {
            OCSection("Changes", count: model.diffFiles.count) { fileList }
            // The patch of the first (or picked) file under the list, as sessions-2 shows it; a tap on a file still
            // opens its whole patch in a sheet.
            if let file = shownFile {
                OCSection("Session diff · \((file.path as NSString).lastPathComponent)") {
                    OpenClawSessionPatchCard(patch: file.patch, maxLines: 24)
                }
            }
        }
        pullRequest
    }

    /// The scope, as a named section like the ones under it (one leading edge for every heading): the choice fills the
    /// card's width, the branch and the counts under it.
    private var scopeBar: some View {
        OCSection("Scope") {
            OCCard(spacing: 10) { scopeCard }
        }
        .onChange(of: model.diffScope) { _, _ in Task { await model.loadDiff() } }
        .onChange(of: model.selectedCommitSha) { _, _ in Task { await model.loadDiff() } }
    }

    @ViewBuilder private var scopeCard: some View {
        OCSeg("Scope", options: scopes, selection: $model.diffScope, fills: true)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("openclaw.session-tools.scope")
        if model.diffScope == "commit", !model.diffCommits.isEmpty {
            Menu {
                Picker("Commit", selection: $model.selectedCommitSha) {
                    ForEach(model.diffCommits) { c in
                        Text("\(c.shortSha) \(c.subject)").tag(c.sha)
                    }
                }
            } label: {
                OCMenuLabel(text: commitLabel)
            }
            .accessibilityLabel("Commit")
        }
        // The branch on its own line (it wraps, never cut mid-word), the counts after it.
        if let branchLine {
            Text(branchLine)
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        if model.diffUnavailableReason == nil {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                Text("+\(model.totalAdditions)").foregroundStyle(Color.hqGreen)
                Text("/").foregroundStyle(Color.hqLabel2)
                Text("-\(model.totalDeletions)").foregroundStyle(Color.hqRed)
                if model.diffTruncated { Text("(truncated)").foregroundStyle(Color.hqOrange) }
            }
            .font(OCLook.mono)
            .accessibilityElement(children: .combine)
        }
    }

    private var commitLabel: String {
        guard let c = model.diffCommits.first(where: { $0.sha == model.selectedCommitSha }) else { return "Commit" }
        return "\(c.shortSha) \(c.subject)"
    }

    private var fileList: some View {
        OCRows {
            ForEach(model.diffFiles) { file in
                Button {
                    model.selectedDiff = file
                } label: {
                    HStack(spacing: dp(10)) {
                        Image(systemName: "doc")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(wide && shownFile?.id == file.id ? OCColor.accentText : Color.hqLabel2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: dp(2)) {
                            Text(file.path)
                                .font(OCLook.mono)
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(file.status).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text("+\(file.additions)").font(OCLook.mono).foregroundStyle(Color.hqGreen)
                        Text("-\(file.deletions)").font(OCLook.mono).foregroundStyle(Color.hqRed)
                    }
                    .padding(.horizontal, dp(14))
                    .padding(.vertical, dp(10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(wide && shownFile?.id == file.id ? OCColor.pressed : Color.clear)
                    .contentShape(Rectangle())
                }
                .ocPress()
                .accessibilityLabel("\(file.path), \(file.status), \(file.additions) added, \(file.deletions) removed")
            }
        }
    }

    private var pullRequest: some View {
        OCSection("GitHub pull request") {
            OCCard(spacing: 12) {
                if let repo = model.prRepository {
                    OCFieldGroup("Repository") {
                        Text(repo).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .ocField(mono: true)
                    }
                }
                if !model.branchName.isEmpty || model.prPublisherSummary != nil {
                    // Branch and Publisher side by side on every width (sessions-2); each wraps to two lines rather
                    // than cutting its value.
                    HStack(alignment: .top, spacing: dp(10)) {
                        if !model.branchName.isEmpty {
                            OCFieldGroup("Branch") {
                                Text(model.branchName).lineLimit(2).truncationMode(.tail)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, dp(6))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .ocField(mono: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let pub = model.prPublisherSummary {
                            OCFieldGroup("Publisher") {
                                Text(pub).lineLimit(2).truncationMode(.tail)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, dp(6))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .ocField()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                let drafts = AnyLayout(wide ? AnyLayout(HStackLayout(alignment: .top, spacing: dp(12))) : AnyLayout(VStackLayout(alignment: .leading, spacing: dp(12))))
                drafts {
                    OCFieldGroup("PR title (optional)") {
                        TextField("Title", text: $model.prTitleDraft)
                            .ocField()
                            .accessibilityIdentifier("openclaw.session-tools.pr-title")
                    }
                    OCFieldGroup("PR description (optional)") {
                        TextField("What changed and why", text: $model.prBodyDraft, axis: .vertical)
                            .lineLimit(1...4)
                            .ocField()
                            .accessibilityIdentifier("openclaw.session-tools.pr-body")
                    }
                }
                let foot = AnyLayout(wide ? AnyLayout(HStackLayout(spacing: dp(12))) : AnyLayout(VStackLayout(alignment: .leading, spacing: dp(10))))
                foot {
                    OCHint("Publishing asks you to confirm the repository and branch first.")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        Task { await model.publishPR() }
                    } label: {
                        Label(model.busy ? "Publishing…" : "Publish GitHub Pull Request", systemImage: "arrow.triangle.pull")
                    }
                    .ocButton(.primary)
                    .fixedSize()
                    .frame(maxWidth: wide ? nil : .infinity, alignment: .trailing)
                    .disabled(model.busy)
                    .accessibilityIdentifier("openclaw.session-tools.publish")
                }
                if let pr = model.prUrl, let url = URL(string: pr) {
                    Link("Open Pull Request", destination: url)
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(OCColor.accentText)
                }
            }
        }
    }
}

// MARK: - Files

/// The open file: its text to edit, or the note that a binary file cannot be edited.
private struct OpenClawSessionFileEditorBody: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    var binary: Bool

    var body: some View {
        if binary {
            OCCard { OCEmpty("Binary File", message: "Binary files cannot be edited inline.", systemImage: "doc.fill") }
        } else {
            TextEditor(text: Binding(
                get: { model.openFile?.content ?? "" },
                set: { model.openFile?.content = $0 }
            ))
            .font(Font.hqSystem(.footnote, design: .monospaced))
            .foregroundStyle(Color.hqLabel)
            .scrollContentBackground(.hidden)
            .padding(dp(8))
            .ocCardBack(.control, fill: OCColor.inset)
            .accessibilityLabel("File text")
        }
    }
}

private struct OpenClawSessionFilesTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    var wide: Bool

    private var touchedCount: Int { model.sessionFiles.filter(\.touched).count }

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(14)) {
                listColumn.frame(width: dp(270))
                editorColumn
            }
        } else {
            listColumn
        }
    }

    private var listColumn: some View {
        OCSection("Session workspace", count: model.sessionFiles.isEmpty ? nil : model.sessionFiles.count) {
            HStack(spacing: dp(8)) {
                OCSearchField("Filter files…", text: $model.fileSearch)
                    .onSubmit { Task { await model.loadFiles() } }
                    .accessibilityIdentifier("openclaw.session-tools.file-search")
                Button("Search") { Task { await model.loadFiles() } }
                    .ocButton()
            }
            if !wide {
                Button {
                    Task { await model.revealWorkspaceOnHost() }
                } label: { Label("Reveal Workspace on Host", systemImage: "desktopcomputer") }
                .ocButton(fullWidth: true)
                .disabled(model.busy)
            }
            if model.sessionFiles.isEmpty {
                OCCard { OCEmpty("No workspace files listed for this session.", systemImage: "folder") }
            } else {
                OCRows {
                    ForEach(model.sessionFiles) { file in
                        fileRow(file)
                    }
                }
                if touchedCount > 0 {
                    HStack(spacing: dp(8)) {
                        OCChip("Touched in session", tone: .accent)
                        Text(touchedCount == 1 ? "1 file" : "\(touchedCount) files")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }
        }
    }

    private func fileRow(_ file: OpenClawSessionWorkspaceModel.SessionFileEntry) -> some View {
        let open = wide && model.openFile?.path == file.path
        return Button {
            Task { await model.openSessionFile(file) }
        } label: {
            HStack(spacing: dp(10)) {
                Image(systemName: file.isDirectory ? "folder" : "doc")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(file.touched ? OCColor.accentText : Color.hqLabel2)
                    .frame(width: dp(20))
                    .accessibilityHidden(true)
                Text(file.path)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if file.isDirectory {
                    Text("folder").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
            }
            .padding(.horizontal, dp(14))
            .padding(.vertical, dp(10))
            .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 32 : 42), alignment: .leading)
            .background(open ? OCColor.pressed : Color.clear)
            .contentShape(Rectangle())
        }
        .ocPress()
        .disabled(file.isDirectory)
        .accessibilityLabel(file.touched ? "\(file.path), touched in session" : file.path)
    }

    @ViewBuilder private var editorColumn: some View {
        if let editor = model.openFile {
            OCCard(spacing: 10) {
                HStack(spacing: dp(8)) {
                    Text(editor.path)
                        .font(OCLook.mono)
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Close") { model.openFile = nil }
                        .ocButton()
                    if !editor.binary {
                        Button(model.busy ? "Saving…" : "Save") { Task { await model.saveOpenFile() } }
                            .ocButton(.primary)
                            .disabled(model.busy)
                    }
                }
                OpenClawSessionFileEditorBody(model: model, binary: editor.binary)
                    .frame(minHeight: dp(360))
                OCHint("Saving sends the file hash; if it is missing HQ asks you to re-open the file.")
            }
        } else {
            OCCard {
                OCEmpty("No file open", message: "Pick a file to read or edit it here.", systemImage: "doc.text")
            }
        }
    }
}

// MARK: - Companion

private struct OpenClawSessionCompanionTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel

    var body: some View {
        let companion = model.companion
        OCCard(spacing: 12) {
            HStack(spacing: dp(8)) {
                Text("Session Companion")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !companion.turns.isEmpty {
                    Button("Reset Companion", role: .destructive) { Task { await companion.clear() } }
                        .ocButton(.danger)
                }
            }
            if companion.turns.isEmpty {
                OCHint("Ask the Session Companion questions about this conversation without adding turns to the main chat.")
            } else {
                ForEach(companion.turns) { turn in
                    OpenClawCompanionTurnView(turn: turn) { Task { await companion.retry(turnId: turn.id) } }
                }
            }
            HStack(spacing: dp(8)) {
                TextField("Ask companion (max 400 chars)…", text: Bindable(companion).draft)
                    .ocField()
                    .onSubmit { if companion.canSendDraft { Task { await companion.ask() } } }
                    .accessibilityIdentifier("openclaw.session-tools.companion-draft")
                Button("Ask") { Task { await companion.ask() } }
                    .ocButton()
                    .disabled(!companion.canSendDraft)
            }
            if companion.trimmedDraftUTF16Count > 280 {
                Text("\(companion.trimmedDraftUTF16Count)/\(OpenClawSideChatModel.maxQuestionUTF16)")
                    .font(Font.hq(.caption2).monospacedDigit())
                    .foregroundStyle(companion.isDraftOverLimit ? Color.hqRed : Color.hqLabel2)
            }
        }
    }
}

/// One question and its answer, as Side Chat draws them: the question at the right, the answer at the left.
private struct OpenClawCompanionTurnView: View {
    var turn: OpenClawSideChatTurn
    var retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack {
                Spacer(minLength: dp(36))
                Text(turn.question)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .padding(.horizontal, dp(12))
                    .padding(.vertical, dp(8))
                    .ocCardBack(.control, fill: OCColor.accent.opacity(0.12))
                    .textSelection(.enabled)
            }
            HStack {
                VStack(alignment: .leading, spacing: dp(6)) {
                    if turn.isPending {
                        Text("Thinking…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else if let answer = turn.answer {
                        Text(answer)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(turn.isError ? Color.hqRed : Color.hqLabel)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        if turn.isError {
                            Button("Retry", action: retry).ocButton()
                        }
                    }
                }
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(8))
                .ocCardBack(.control, fill: OCColor.inset)
                Spacer(minLength: dp(36))
            }
        }
    }
}

// MARK: - Branches

private struct OpenClawSessionBranchesTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel

    var body: some View {
        OCSection("Transcript branches") {
            if model.branches.isEmpty {
                OCCard { OCEmpty("No conversation branches found for this session.", systemImage: "arrow.triangle.branch") }
            } else {
                OCRows {
                    ForEach(model.branches) { branch in
                        OCRow(branch.headline, subtitle: branch.messageCount == 1 ? "1 message" : "\(branch.messageCount) messages") {
                            OCRowIcon(systemName: "arrow.triangle.branch", tone: branch.active ? .accent : .neutral)
                        } trailing: {
                            if branch.active {
                                OCChip("Active", tone: .ok)
                            } else {
                                Button("Switch to Branch") { Task { await model.switchBranch(branch) } }
                                    .ocButton()
                                    .disabled(model.busy)
                            }
                        }
                    }
                }
            }
        }

        OCSection("Fork or rewind at user message") {
            if model.userTurns.isEmpty {
                OCCard { OCEmpty("No persisted user messages with entry IDs available on the active path.") }
            } else {
                OCRows {
                    ForEach(Array(model.userTurns.prefix(30))) { turn in
                        turnRow(turn)
                    }
                }
            }
        }

        if let restored = model.restoredEditorText, !restored.isEmpty {
            OCCard(spacing: 10) {
                Text("Restored draft from fork / rewind")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                OCCode(restored)
                if model.restoredAttachmentCount > 0 {
                    OCHint("\(model.restoredAttachmentCount) attachment(s) returned with draft.")
                }
                Button {
                    UIPasteboard.general.string = restored
                    Haptics.play(.success)
                } label: {
                    Label("Copy Restored Draft", systemImage: "doc.on.doc")
                }
                .ocButton()
            }
        }
    }

    private func turnRow(_ turn: OpenClawSessionWorkspaceModel.UserTurnEntry) -> some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text(turn.timestamp.map { "You · \($0.formatted(.relative(presentation: .named)))" } ?? "You")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
            Text(turn.preview)
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            // Side by side when both fit; stacked on a narrow phone so neither label is cut off.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(8)) { turnButtons(turn, fullWidth: false) }
                VStack(alignment: .leading, spacing: dp(8)) { turnButtons(turn, fullWidth: true) }
            }
            .disabled(model.busy)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func turnButtons(_ turn: OpenClawSessionWorkspaceModel.UserTurnEntry, fullWidth: Bool) -> some View {
        Button {
            Task { await model.forkAtUserTurn(turn) }
        } label: { Label("Fork Before Message", systemImage: "arrow.triangle.branch") }
        .ocButton(fullWidth: fullWidth)
        Button(role: .destructive) {
            Task { await model.rewindToUserTurn(turn) }
        } label: { Label("Rewind Here", systemImage: "arrow.uturn.backward") }
        .ocButton(.danger, fullWidth: fullWidth)
    }
}

// MARK: - Storage

private struct OpenClawSessionStorageTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel

    var body: some View {
        OCCard(spacing: 10) {
            Text("Transcript Storage")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            line("Hot Transcripts", "\(model.hotTranscripts)")
            line("Archived Transcripts", "\(model.coldTranscripts)")
            if !model.dbSizeText.isEmpty { line("Total Storage", model.dbSizeText) }
            if !model.walSizeText.isEmpty { line("WAL Size", model.walSizeText) }
            if !model.archiveSizeText.isEmpty { line("Archive + Embedded", model.archiveSizeText) }
            OCDivider()
            HStack(spacing: dp(6)) {
                Text("Maintenance").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                Spacer(minLength: dp(8))
                OCDot(model.maintenanceRunning ? .ok : .neutral)
                Text(model.maintenanceRunning ? "Running" : "Idle").font(OCLook.mono).foregroundStyle(Color.hqLabel)
            }
            .accessibilityElement(children: .combine)
            if let last = model.maintenanceLastCompleted {
                line("Last Completed", last.formatted(date: .abbreviated, time: .shortened))
            }
            if model.maintenanceArchivedCount > 0 {
                line("Archived by Maintenance", "\(model.maintenanceArchivedCount)")
            }
            if let err = model.maintenanceLastError, !err.isEmpty {
                Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed).fixedSize(horizontal: false, vertical: true)
            }
            Button {
                Task { await model.runStorageMaintenance() }
            } label: {
                Label(model.busy ? "Running…" : "Run Storage Maintenance", systemImage: "externaldrive")
            }
            .ocButton(fullWidth: true)
            .disabled(model.busy)
            .accessibilityIdentifier("openclaw.session-tools.storage-run")
        }
    }

    private func line(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            Text(name).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            Spacer(minLength: dp(8))
            Text(value).font(OCLook.mono).foregroundStyle(Color.hqLabel).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}
