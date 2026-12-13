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
        page.keyRefresh = { [weak model] in Task { await model?.loadCurrentTab() } }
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

    struct GitHubPublisher: Identifiable, Equatable {
        var id: String
        var label: String
        var selection: JSONValue
    }

    struct GitHubConfirmation: Identifiable, Equatable {
        var id: String { requestId }
        var requestId: String
        var generation: JSONValue
        var account: JSONValue
        var requestDigest: String
        var repository: String
        var pushRepository: String
        var branch: String
        var baseBranch: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let sessionKey: String
    let companion: OpenClawSideChatModel

    var tab: Tab = .diff {
        didSet {
            if oldValue != tab {
                errorMessage = nil
                noticeMessage = nil
                selectedDiff = nil
            }
        }
    }
    private(set) var loading = false
    private(set) var readError: String?
    @ObservationIgnored private(set) var currentRead = UUID()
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
    var publishers: [GitHubPublisher] = []
    var publisherID = ""
    var publisher: GitHubPublisher? { publishers.first { $0.id == publisherID } }
    var publisherError: String?
    var loadingPublishers = false
    var pendingPublicationID: String?
    var publicationProgress: String?
    @ObservationIgnored private var lastPublication: (params: [String: JSONValue], key: String)?
    /// The repository the pull request goes to, when the gateway names it.
    var prRepository: String?
    var pendingGitHubConfirmation: GitHubConfirmation?

    // Session Files
    var fileSearch = ""
    var folderPath = ""
    var fileScope: FileScope = .workspace
    var sessionFiles: [SessionFileEntry] = []
    var browserFiles: [SessionFileEntry]?
    var fileListTruncated = false
    var openFile: OpenFileEditor?
    var showFileSheet = false
    var fileError: String?
    var saving = false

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
        self.tab = availableTabs.first ?? .diff
    }

    var availableTabs: [Tab] {
        Tab.allCases.filter { tab in
            switch tab {
            case .diff: supports("sessions.diff", scope: "operator.read")
            case .files: supports("sessions.files.list", scope: "operator.read")
            case .companion: supports("sessions.companion.ask", scope: "operator.read")
            case .branches: supports("sessions.branches.list", scope: "operator.read") || canFork || canRewind
            case .storage: supports("sessions.storage.status", scope: "operator.admin")
            }
        }
    }

    func supports(_ method: String, scope: String? = nil) -> Bool {
        guard let info = client.openClawHandshakeInfo else { return true }
        return info.supportsMethod(method) && (scope.map { info.hasScope($0, method: method) } ?? true)
    }

    /// Only visible data drives the request. The server searches the entire workspace, while
    /// filtering the list of files touched by this session needs no further calls.
    struct ReadKey: Equatable {
        var tab: Tab
        var scope = ""
        var commit = ""
        var folder = ""
        var search = ""
    }

    var readKey: ReadKey {
        switch tab {
        case .diff: ReadKey(tab: tab, scope: diffScope, commit: diffScope == "commit" ? selectedCommitSha : "")
        case .files: ReadKey(tab: tab, folder: folderPath, search: fileScope == .workspace ? searchQuery : "")
        default: ReadKey(tab: tab)
        }
    }

    func loadCurrentTab(debounce: Bool = false) async {
        guard availableTabs.contains(tab) else {
            readError = "This gateway hasn’t made session tools available for your account."
            return
        }
        let key = readKey
        let token = UUID()
        currentRead = token
        readError = nil
        loading = true
        defer { if currentRead == token { loading = false } }
        do {
            switch key.tab {
            case .diff:
                try await loadDiff()
                guard !Task.isCancelled, key == readKey, token == currentRead else { return }
                loading = false
                if diffUnavailableReason == nil && supports("sessions.github.options") {
                    await loadGitHubOptions()
                }
            case .files:
                if debounce && !key.search.isEmpty { try await Task.sleep(for: .milliseconds(250)) }
                guard !Task.isCancelled, token == currentRead else { return }
                try await loadFiles()
            case .companion: await companion.loadHistory()
            case .branches: try await loadBranchesAndUserTurns()
            case .storage: try await loadStorage()
            }
        } catch {
            guard !Task.isCancelled, key == readKey, token == currentRead else { return }
            readError = OpenClawErrors.isUnknownMethod(error)
                ? "This gateway doesn’t support \(tab.rawValue)."
                : OpenClawErrors.message(for: error)
        }
    }

    private func loadDiff() async throws {
        let token = currentRead
        var params: [String: JSONValue] = [
            "sessionKey": .string(sessionKey),
            "scope": .string(diffScope),
        ]
        if diffScope == "commit", !selectedCommitSha.isEmpty {
            params["commit"] = .string(selectedCommitSha)
        }
        let diff = try await client.openClawNativeRequest("sessions.diff", params: .object(params), timeout: .seconds(20))
        guard !Task.isCancelled, currentRead == token else { return }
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
        if !diffCommits.contains(where: { $0.sha == selectedCommitSha }), let first = diffCommits.first {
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
        if let selectedDiff {
            self.selectedDiff = diffFiles.first { $0.id == selectedDiff.id }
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
        let token = currentRead
        loadingPublishers = true
        publisherError = nil
        defer { if token == currentRead { loadingPublishers = false } }
        do {
            let res = try await client.openClawNativeRequest("sessions.github.options", params: .object([
                "sessionKey": .string(sessionKey)
            ]), timeout: .seconds(15))
            guard !Task.isCancelled, currentRead == token else { return }
            var choices: [GitHubPublisher] = []
            if let shared = res["shared"], let login = RosterText.trimmed(shared["login"]),
               let source = RosterText.trimmed(shared["source"]), let id = shared["accountId"]?.int {
                let expected: JSONValue = .object(["source": .string(source), "accountId": .number(Double(id)), "login": .string(login)])
                choices.append(GitHubPublisher(id: "shared", label: "Shared @\(login)", selection: .object([
                    "source": .string("shared"), "expected": expected
                ])))
            }
            if supports("sessions.github.confirm", scope: "operator.write"),
               let personal = res["personal"], personal["state"]?.string == "connected",
               let generation = RosterText.trimmed(personal["generation"]),
               let account = personal["account"], let login = RosterText.trimmed(account["login"]),
               let id = account["accountId"]?.int {
                choices.append(GitHubPublisher(id: "personal", label: "Personal @\(login)", selection: .object([
                    "source": .string("personal"), "generation": .string(generation),
                    "account": .object(["accountId": .number(Double(id)), "login": .string(login)])
                ])))
            }
            publishers = choices
            if publisher == nil { publisherID = choices.first?.id ?? "" }
            prRepository = RosterText.trimmed(res["repository"]?["fullName"] ?? res["repository"] ?? res["repo"]?["fullName"] ?? res["repo"])
            if pendingPublicationID == nil, !busy {
                for status in [res["pendingPersonal"], res["latestShared"]] {
                    guard let result = status?["result"], let state = result["status"]?.string,
                          ["requested", "publishing", "needs_confirmation", "published"].contains(state) else { continue }
                    applyPublication(result, restoring: true)
                    break
                }
            }
        } catch {
            guard !Task.isCancelled, currentRead == token else { return }
            publishers = []
            publisherError = OpenClawErrors.message(for: error)
        }
    }

    var publicationValidation: String? {
        let title = prTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.contains(where: \.isNewline) || title.utf16.count > 256 {
            return "Use a single line of up to 256 characters for the title."
        }
        if prBodyDraft.trimmingCharacters(in: .whitespacesAndNewlines).utf16.count > 8192 {
            return "Use up to 8,192 characters for the description."
        }
        return nil
    }

    func publishPR() async {
        guard !busy, !loadingPublishers, !loading, pendingPublicationID == nil, publicationValidation == nil,
              let publisher, supports("sessions.github.publish", scope: "operator.sessions.write") else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        prUrl = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(sessionKey),
            "selection": publisher.selection
        ]
        let title = prTitleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { params["title"] = .string(title) }
        let body = prBodyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { params["body"] = .string(body) }
        // A transport failure can happen after publication. A retry of the same request
        // must use the original key until the gateway gives us a definitive result.
        if lastPublication?.params != params { lastPublication = (params, UUID().uuidString) }
        guard let key = lastPublication?.key else { return }
        params["idempotencyKey"] = .string(key)
        do {
            let res = try await client.openClawNativeRequest("sessions.github.publish", params: .object(params), timeout: .seconds(45))
            applyPublication(res)
            if let requestID = pendingPublicationID {
                try await checkGitHubStatus(requestID)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// A dispatched push can include a URL even when opening the PR failed. Treat only
    /// the final publication result as success, and keep pending requests resumable.
    private func applyPublication(_ result: JSONValue, restoring: Bool = false) {
        let status = result["status"]?.string
        publicationProgress = nil
        pendingPublicationID = nil
        switch status {
        case "failed":
            lastPublication = nil
            let message = RosterText.trimmed(result["message"]) ?? "GitHub couldn’t publish this pull request."
            let next = RosterText.trimmed(result["nextAction"])
            errorMessage = [message, next].compactMap { $0 }.joined(separator: " ")
        case "published":
            lastPublication = nil
            if let repo = RosterText.trimmed(result["repository"]) { prRepository = repo }
            if let address = RosterText.trimmed(result["url"] ?? result["effect"]?["url"]),
               let url = URL(string: address), url.scheme?.lowercased() == "https", url.host != nil,
               url.user == nil, url.password == nil {
                prUrl = address
            }
            if !restoring { noticeMessage = "Pull request published." }
        case "requested", "publishing", "needs_confirmation":
            pendingPublicationID = RosterText.trimmed(result["requestId"])
            publicationProgress = RosterText.trimmed(result["message"]) ?? "Waiting for GitHub."
        default:
            errorMessage = "The gateway didn’t confirm publication. Check GitHub before trying again."
        }
    }

    func refreshPublication() async {
        guard !busy, let requestID = pendingPublicationID else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do { try await checkGitHubStatus(requestID) }
        catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    private func checkGitHubStatus(_ requestID: String) async throws {
        let status = try await client.openClawNativeRequest("sessions.github.status", params: .object([
            "sessionKey": .string(sessionKey), "requestId": .string(requestID)
        ]), timeout: .seconds(20))
        guard let result = status["result"], result["requestId"]?.string == requestID else {
            errorMessage = "The gateway couldn’t verify this publication request."
            return
        }
        applyPublication(result)
        if result["status"]?.string == "needs_confirmation", let conf = status["confirmation"],
           let digest = RosterText.trimmed(conf["requestDigest"]), let generation = conf["generation"],
           let account = conf["account"], let repository = RosterText.trimmed(conf["repository"]),
           let branch = RosterText.trimmed(conf["branch"]), let base = RosterText.trimmed(conf["baseBranch"]) {
            pendingGitHubConfirmation = GitHubConfirmation(
                requestId: requestID, generation: generation, account: account, requestDigest: digest,
                repository: repository, pushRepository: RosterText.trimmed(conf["pushRepository"]) ?? repository,
                branch: branch, baseBranch: base
            )
        }
    }

    func confirmGitHubPublish(_ conf: GitHubConfirmation) async {
        guard !busy, pendingGitHubConfirmation == conf, pendingPublicationID == conf.requestId,
              supports("sessions.github.confirm", scope: "operator.write") else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.github.confirm", params: .object([
                "sessionKey": .string(sessionKey),
                "requestId": .string(conf.requestId),
                "generation": conf.generation,
                "account": conf.account,
                "requestDigest": .string(conf.requestDigest)
            ]), timeout: .seconds(45))
            pendingGitHubConfirmation = nil
            applyPublication(res["result"] ?? res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Branches & Persisted User Turns (Fork / Rewind)

    private func loadBranchesAndUserTurns() async throws {
        let token = currentRead
        if supports("sessions.branches.list") {
            let br = try await client.openClawNativeRequest("sessions.branches.list", params: .object(["sessionKey": .string(sessionKey)]), timeout: .seconds(15))
            guard !Task.isCancelled, currentRead == token else { return }
            branches = (br["branches"]?.array ?? []).compactMap { b in
                guard let leaf = b["leafEntryId"]?.string else { return nil }
                return BranchRow(
                    id: leaf,
                    headline: RosterText.trimmed(b["headline"]) ?? "Untitled branch",
                    messageCount: b["messageCount"]?.int ?? 0,
                    active: b["active"]?.bool ?? false
                )
            }
        }
        // Load persisted user message `entryId`s for valid `sessions.fork` / `sessions.rewind` targets.
        if canFork || canRewind {
            let hist = try await client.openClawNativeRequest("chat.history", params: .object([
                "sessionKey": .string(sessionKey),
                "limit": .number(100),
            ]), timeout: .seconds(15))
            guard !Task.isCancelled, currentRead == token else { return }
            let rawMsgs = hist["messages"]?.array ?? []
            userTurns = rawMsgs.compactMap { m in
                let role = (m["role"]?.string ?? "").lowercased()
                guard role == "user" || role == "human" else { return nil }
                guard m["display"]?.bool != false,
                      let entryId = RosterText.trimmed(m["__openclaw"]?["id"] ?? m["entryId"] ?? m["id"]),
                      !entryId.hasPrefix("pending:") else { return nil }
                let text = OpenClawTranslation.extractText(m["content"] ?? m["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
                let preview = text.isEmpty ? "(Attachment)" : String(text.prefix(140))
                let ts = OpenClawTranslation.unixSeconds(m["timestamp"] ?? m["ts"] ?? m["createdAt"]).map { Date(timeIntervalSince1970: $0) }
                return UserTurnEntry(id: entryId, preview: preview, timestamp: ts)
            }
            .reversed()
        }
    }

    var canFork: Bool { supports("sessions.fork", scope: "operator.write") }
    var canRewind: Bool { supports("sessions.rewind", scope: "operator.admin") }

    func switchBranch(_ branch: BranchRow) async {
        guard !busy, !branch.active, supports("sessions.branches.switch", scope: "operator.admin") else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("sessions.branches.switch", params: .object([
                "sessionKey": .string(sessionKey),
                "leafEntryId": .string(branch.id),
            ]), timeout: .seconds(15))
            noticeMessage = "Switched active conversation branch."
            if tab == .branches { await loadCurrentTab() }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func forkAtUserTurn(_ turn: UserTurnEntry) async {
        guard !busy, canFork else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.fork", params: .object([
                "sessionKey": .string(sessionKey),
                "entryId": .string(turn.id),
            ]), timeout: .seconds(20))
            let newKey = RosterText.trimmed(res["sessionKey"] ?? res["key"]) ?? "new session"
            restoredEditorText = res["editorText"]?.string
            restoredAttachmentCount = res["editorAttachments"]?.array?.count ?? 0
            noticeMessage = "Forked into \(newKey)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func rewindToUserTurn(_ turn: UserTurnEntry) async {
        guard !busy, canRewind else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("sessions.rewind", params: .object([
                "sessionKey": .string(sessionKey),
                "entryId": .string(turn.id),
            ]), timeout: .seconds(20))
            restoredEditorText = res["editorText"]?.string
            restoredAttachmentCount = res["editorAttachments"]?.array?.count ?? 0
            noticeMessage = "Rewound session before selected user message."
            if tab == .branches { await loadCurrentTab() }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Storage (`sessions.storage.{status,run}`)

    private func loadStorage() async throws {
        let token = currentRead
        let st = try await client.openClawNativeRequest("sessions.storage.status", params: .object([:]), timeout: .seconds(15))
        guard !Task.isCancelled, currentRead == token else { return }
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
        guard !busy, !maintenanceRunning, supports("sessions.storage.run", scope: "operator.admin") else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("sessions.storage.run", params: .object([:]), timeout: .seconds(30))
            noticeMessage = "Session storage maintenance started."
            if tab == .storage { await loadCurrentTab() }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawSessionWorkspaceView: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    @Environment(\.dynamicTypeSize) private var typeSize
    private var wide: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

    /// A phone opens a patch in a sheet; a wide pane shows it beside the file list.
    private var diffSheet: Binding<OpenClawSessionWorkspaceModel.DiffFile?> {
        Binding(get: { wide ? nil : model.selectedDiff }, set: { if $0 == nil { model.selectedDiff = nil } })
    }

    var body: some View {
        OCPage {
            sessionHead
            if !model.availableTabs.isEmpty {
                OCTabs(model.availableTabs, selection: $model.tab, identifier: "openclaw.session-tools.tabs") { $0.rawValue }
                    .disabled(model.busy || model.saving)
            }
            if let notice = model.noticeMessage {
                OCNotice(notice, tone: .ok)
            }
            if let err = model.errorMessage {
                OCNotice(err, tone: .bad)
            }
            if let error = model.readError {
                OCNotice(error, tone: .bad) {
                    Button("Try Again") { Task { await model.loadCurrentTab() } }.ocButton(.outline)
                        .disabled(model.loading)
                }
            }
            if model.loading && model.tab != .companion {
                ProgressView("Loading \(model.tab.rawValue)…").controlSize(.small).frame(maxWidth: .infinity)
            }
            if !model.availableTabs.isEmpty && (model.readError == nil || model.tab == .files || model.tab == .diff) {
                tabContent
            }
        }
        .task(id: model.readKey) { await model.loadCurrentTab(debounce: true) }
        .refreshable { await model.loadCurrentTab() }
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
        .sheet(isPresented: $model.showFileSheet, onDismiss: { if !wide { model.openFile = nil } }) {
            OpenClawSessionFileSheet(model: model)
        }
        .sheet(item: $model.pendingGitHubConfirmation) { conf in
            githubSheet(conf)
        }
    }

    @ViewBuilder private var tabContent: some View {
        switch model.tab {
        case .diff: OpenClawSessionDiffTab(model: model, wide: wide)
        case .files: OpenClawSessionFilesTab(model: model, wide: wide)
        case .companion: OpenClawSessionCompanionTab(model: model)
        case .branches:
            if !model.loading { OpenClawSessionBranchesTab(model: model) }
        case .storage:
            if !model.loading { OpenClawSessionStorageTab(model: model) }
        }
    }

    private func githubSheet(_ conf: OpenClawSessionWorkspaceModel.GitHubConfirmation) -> some View {
        NavigationStack {
            OCPage {
                OCSection("Confirm GitHub push / PR", hint: "Nothing is pushed until you confirm.") {
                    OCRows {
                        if let login = conf.account["login"]?.string { OCRow("Publisher", value: "@\(login)") }
                        if conf.pushRepository != conf.repository { OCRow("Push to", value: conf.pushRepository, monoValue: true) }
                        OCRow("Repository", value: conf.repository, monoValue: true)
                        OCRow("Branch", value: "\(conf.branch) → \(conf.baseBranch)", monoValue: true)
                    }
                }
                if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                Button(model.busy ? "Confirming…" : "Confirm & Publish") {
                    Task { await model.confirmGitHubPublish(conf) }
                }
                .ocButton(.primary, fullWidth: true)
                .disabled(model.busy)
            }
            .navigationTitle("Confirm Pull Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.pendingGitHubConfirmation = nil }.disabled(model.busy) }
            }
        }
        .interactiveDismissDisabled(model.busy)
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
                        Text(model.branchName).font(OCLook.mono)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .foregroundStyle(Color.hqLabel2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide {
                if model.tab == .files && model.canRevealWorkspace {
                    Button {
                        Task { await model.revealWorkspaceOnHost() }
                    } label: { Label("Reveal Workspace on Host", systemImage: "desktopcomputer") }
                    .ocButton()
                    .disabled(model.busy)
                }
                Button {
                    Task { await model.loadCurrentTab() }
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

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var reviewPublisher: OpenClawSessionWorkspaceModel.GitHubPublisher?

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
        if model.loading || model.readError != nil {
            EmptyView()
        } else if model.diffUnavailableReason != nil || model.diffFiles.isEmpty {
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
        if model.supports("sessions.github.publish", scope: "operator.sessions.write"), model.supports("sessions.github.options"),
           model.diffUnavailableReason == nil, model.readError == nil {
            pullRequest
        }
    }

    /// The scope, as a named section like the ones under it (one leading edge for every heading): the choice fills the
    /// card's width, the branch and the counts under it.
    private var scopeBar: some View {
        OCSection("Scope") {
            OCCard(spacing: 10) { scopeCard }
        }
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
                .fixedSize(horizontal: false, vertical: true)
        }
        if !model.loading && model.readError == nil && model.diffUnavailableReason == nil {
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
                        let layout = typeSize.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(6)))
                            : AnyLayout(HStackLayout(spacing: dp(10)))
                        layout {
                            VStack(alignment: .leading, spacing: dp(2)) {
                                Text(file.path)
                                    .font(OCLook.mono)
                                    .foregroundStyle(Color.hqLabel)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(file.status).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            HStack(spacing: dp(8)) {
                                Text("+\(file.additions)").foregroundStyle(Color.hqGreen)
                                Text("−\(file.deletions)").foregroundStyle(Color.hqRed)
                            }.font(OCLook.mono)
                        }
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
                        Text(repo).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .ocField(mono: true)
                    }
                }
                if !model.branchName.isEmpty || model.publisher != nil {
                    let fields = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(10)))
                        : AnyLayout(HStackLayout(alignment: .top, spacing: dp(10)))
                    fields {
                        if !model.branchName.isEmpty {
                            OCFieldGroup("Branch") {
                                Text(model.branchName).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.vertical, dp(6))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .ocField(mono: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if let pub = model.publisher {
                            OCFieldGroup("Publisher") {
                                if model.publishers.count > 1 {
                                    Menu {
                                        Picker("Publisher", selection: $model.publisherID) {
                                            ForEach(model.publishers) { option in Text(option.label).tag(option.id) }
                                        }
                                    } label: { OCMenuLabel(text: pub.label) }
                                    .disabled(model.busy || model.pendingPublicationID != nil)
                                    .accessibilityLabel("GitHub publisher")
                                } else {
                                    Text(pub.label).lineLimit(2).truncationMode(.tail)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.vertical, dp(6))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .ocField()
                                }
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
                .disabled(model.busy || model.pendingPublicationID != nil)
                if let progress = model.publicationProgress {
                    OCNotice(progress)
                    Button("Check Publication Status") { Task { await model.refreshPublication() } }
                        .ocButton()
                        .disabled(model.busy)
                } else if let issue = model.publisherError {
                    OCNotice(issue, tone: .warn)
                } else if model.loadingPublishers {
                    ProgressView("Checking GitHub…").controlSize(.small)
                } else if model.publisher == nil {
                    OCHint("Connect a GitHub account or configure a shared publisher on the gateway.")
                } else {
                    if let issue = model.publicationValidation { OCNotice(issue, tone: .warn) }
                    Button {
                        reviewPublisher = model.publisher
                    } label: {
                        Label(model.busy ? "Publishing…" : "Publish Pull Request", systemImage: "arrow.triangle.pull")
                    }
                    .ocButton(.primary, fullWidth: !wide)
                    .disabled(model.busy || model.loading || model.publicationValidation != nil)
                    .accessibilityIdentifier("openclaw.session-tools.publish")
                    .alert("Publish pull request?", isPresented: Binding(
                        get: { reviewPublisher != nil }, set: { if !$0 { reviewPublisher = nil } }
                    ), presenting: reviewPublisher) { publisher in
                        Button("Publish") {
                            guard model.publisher == publisher else { return }
                            Task { await model.publishPR() }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: { publisher in
                        Text("Use \(publisher.label) to push \(model.branchName.isEmpty ? "this branch" : model.branchName) and open a pull request on GitHub.")
                    }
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
                OpenClawCompanionClearButton(model: companion)
            }
            OpenClawCompanionStatus(model: companion)
            if companion.turns.isEmpty && !companion.loadingHistory && companion.unavailableReason == nil {
                OCHint("Ask about this conversation without interrupting your agent. Answers also appear in Side Chat.")
            }
            ForEach(companion.turns) { turn in
                OpenClawCompanionTurnView(model: companion, turn: turn)
            }
            OpenClawCompanionComposer(model: companion, inSheet: false)
        }
    }
}

// MARK: - Branches

private struct OpenClawSessionBranchesTab: View {
    @Bindable var model: OpenClawSessionWorkspaceModel
    @State private var rewindTarget: OpenClawSessionWorkspaceModel.UserTurnEntry?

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
                            } else if model.supports("sessions.branches.switch", scope: "operator.admin") {
                                Button("Switch to Branch") { Task { await model.switchBranch(branch) } }
                                    .ocButton()
                                    .disabled(model.busy)
                            }
                        }
                    }
                }
            }
        }

        if model.canRewind || model.canFork {
            OCSection("Your messages") {
                if model.userTurns.isEmpty {
                    OCCard { OCEmpty("No saved messages on this branch yet.") }
                } else {
                    OCRows {
                        ForEach(model.userTurns) { turn in
                            turnRow(turn)
                        }
                    }
                }
            }
            .alert("Rewind this session?", isPresented: Binding(
                get: { rewindTarget != nil }, set: { if !$0 { rewindTarget = nil } }
            ), presenting: rewindTarget) { turn in
                Button("Rewind", role: .destructive) { Task { await model.rewindToUserTurn(turn) } }
                Button("Cancel", role: .cancel) {}
            } message: { turn in
                Text("This message and everything after it will leave the active conversation.\n\n\(turn.preview)")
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
        if model.canFork {
            Button {
                Task { await model.forkAtUserTurn(turn) }
            } label: { Label("Fork Before Message", systemImage: "arrow.triangle.branch") }
            .ocButton(fullWidth: fullWidth)
        }
        if model.canRewind {
            Button(role: .destructive) {
                rewindTarget = turn
            } label: { Label("Rewind Here", systemImage: "arrow.uturn.backward") }
            .ocButton(.danger, fullWidth: fullWidth)
        }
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
            .disabled(model.busy || model.maintenanceRunning || !model.supports("sessions.storage.run", scope: "operator.admin"))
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
