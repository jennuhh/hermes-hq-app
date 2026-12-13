// OpenClaw-native User Profile, Personal Instructions (multi-user decoupled), Personal & System/Agent GitHub
// OAuth Device Flow (`users.github.*` & `tools.github.*`), Avatar Upload (`users.setAvatar`), Git Co-Author
// Preference (`users.prefs.*`), Model Accounts (`users.listModelAccounts`), Scoped Artifacts (`artifacts.*`),
// and Admin Users & Channel Identities (`users.list`, `users.setRole`, `users.linkEmail`, `users.merge`,
// `users.*ChannelIdentity`).
//
// [openclaw-look] The page follows the web Profile page: the avatar card, Your access, Identity, Connected accounts,
// GitHub connections, Personal instructions and the Usage statistics link, then HQ's own Session artifacts and the
// row that opens the admin sheet for users.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawProfileActivityScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawProfileActivityModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: OpenClawPageTitle.profile, identifier: "openclaw.profile.page", OpenClawProfileActivityView(model: model))
        page.retained = [model]
        model.host = page
        if !DeviceWord.isMac {
            // The round refresh button: in the bar on a phone or an iPad, in the page's head on the Mac.
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.load() }
            })
            refresh.accessibilityLabel = "Refresh"
            page.navigationItem.rightBarButtonItem = refresh
        }
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawProfileActivityModel {
    struct ModelAccountRow: Identifiable, Hashable {
        var id: String { authProfileId }
        var authProfileId: String
        var provider: String
        var label: String
        var authType: String
        var selected: Bool
    }

    struct UserSummaryRow: Identifiable, Hashable {
        var id: String
        var displayName: String
        var role: String
        var emails: [String]
        var githubLogin: String?
    }

    struct ChannelIdentityRow: Identifiable, Hashable {
        var id: String { "\(channelId)|\(accountId)|\(senderId)" }
        var channelId: String
        var accountId: String
        var senderId: String
    }

    struct DeviceAuthFlow: Equatable {
        var scope: String // "personal" | "system" | "agent"
        var requestId: String
        var userCode: String
        var verificationUri: String
        var pollAfterMs: Int
    }

    typealias ArtifactRow = OpenClawActivitySupport.ArtifactSummaryRow

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    /// The page's controller: the photo picker goes up from it, pushed pages go on its stack.
    @ObservationIgnored weak var host: UIViewController?
    @ObservationIgnored private var selfProfileJSON: JSONValue?

    let agentIds: [String]
    var selectedAgentId: String

    // Self Identity (`users.self`, `users.setDisplayName`, `users.setAvatar`)
    var profileId = ""
    var displayName = ""
    var emails: [String] = []
    var effectiveRole = ""
    var hasAvatar = false
    /// The name the gateway holds: Save is live only once the field differs from it.
    var savedDisplayName = ""
    /// The GitHub login the sign-in gave this person (`users.self` `githubIdentity`), nil when there is none.
    var signInGitHubLogin: String?
    var reconnecting = false
    var avatarImage: UIImage?
    var profileUnavailableReason: String?

    // Preferences (`users.prefs.*`)
    var gitCoAuthorEnabled = true
    var prefsSupported = true

    // Personal Instructions (`users.personalFile.*` — decoupled from Display Name!)
    var personalFileAvailable = false
    private(set) var loadingPersonalFile = false
    @ObservationIgnored private var personalFileRequest = 0
    var personalFileUnavailableNote: String?
    var personalFileText = ""
    var personalFileHash: String?
    var personalFileConflict = false
    /// The text the gateway holds: "Unsaved changes" shows while the box differs from it.
    var personalFileSavedText = ""

    // Personal GitHub (`users.github.*` — NEVER falls back to `system`!)
    var personalGitHub = OpenClawProfileSupport.PersonalGitHubState(
        state: "unavailable", login: nil, profileUrl: nil, refreshState: "not_applicable", accessExpiresAtMs: nil, pending: nil
    )
    // System / Agent GitHub (`tools.github.*` — admin-gated)
    var systemGitHub: OpenClawProfileSupport.SystemGitHubState?
    var toolsGitHubEffectiveLabel: String?
    var toolsGitHubScope = "system" // "system" | "agent"
    var toolsGitHubPATSecret = ""
    var toolsGitHubAuthorName = ""
    var toolsGitHubAuthorEmail = ""
    var activeDeviceFlow: DeviceAuthFlow?
    /// What `tools.github.status` says for the selected agent ("@login · source · state").
    var agentGitHubLabel: String?
    var verifyingGitHub = false
    var showSystemGitHubSheet = false

    // Model Accounts (`users.listModelAccounts`)
    var modelAccounts: [ModelAccountRow] = []
    /// An existing gateway credential's id, typed by an admin (`users.linkAuthProfile`).
    var linkDraft = ""

    // Scoped Artifacts (`artifacts.list` + `artifacts.download` — REQUIRES sessionKey or runId!)
    var sessionChoices: [(key: String, label: String, agentId: String)] = []
    var selectedArtifactSessionKey = ""
    var artifactRunId = ""
    var artifacts: [ArtifactRow] = []
    var previewArtifactImage: UIImage?
    var previewArtifactTitle = ""
    var showArtifactPreview = false

    // Admin Users & Channel Identities
    var showAdminUsersSheet = false
    var adminUsers: [UserSummaryRow] = []
    var selectedAdminUser: UserSummaryRow?
    var adminChannelLinks: [ChannelIdentityRow] = []

    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        let ids = bots.map(\.id).filter { !$0.isEmpty }
        self.agentIds = ids.isEmpty ? ["main"] : ids
        self.selectedAgentId = ids.first(where: { $0 == "main" || $0 == "default" }) ?? self.agentIds[0]
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "users.setRole")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "users.setDisplayName")
    }

    var personalFileDirty: Bool { personalFileAvailable && personalFileText != personalFileSavedText }

    /// The file is not there yet: saving makes it.
    var personalFileMissing: Bool { personalFileAvailable && personalFileHash == nil && personalFileSavedText.isEmpty }

    var displayNameEdited: Bool {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines) != savedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Ways out of the page

    /// Asks the connection to dial again (a role change shows after a new handshake), then reads the page again.
    func reconnect() async {
        guard !reconnecting else { return }
        reconnecting = true
        defer { reconnecting = false }
        client.reconnectNow()
        try? await Task.sleep(for: .milliseconds(900))
        await load()
    }

    /// Usage statistics: the Usage tool.
    func openUsage() {
        guard let root = MainTabController.current else { return }
        QuickActionsRouter.openPage("usage", root: root)
    }

    /// Add account: the Model Providers page, where sign-in to a provider lives.
    func openModels() {
        host?.navigationController?.pushViewController(OpenClawModelsScreen.make(client: client, account: account), animated: true)
    }

    /// Choose image: the photo picker, then Move and Scale; the framed picture is sent as the avatar.
    func chooseAvatar() {
        guard let host, canWrite, !profileId.isEmpty else { return }
        BotPhotoPicker.pickAndFrame(from: host, source: .library) { [weak self] photo in
            guard let self, let photo, let data = photo.image.pngData() else { return }
            Task { await self.uploadAvatar(imageData: data) }
        }
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    // MARK: Load

    func load() async {
        errorMessage = nil
        profileUnavailableReason = nil

        // 1. Self profile (`users.self`)
        do {
            let me = try await client.openClawNativeRequest("users.self", params: .object([:]), timeout: .seconds(15))
            let p = me["profile"] ?? me
            selfProfileJSON = p
            profileId = p["id"]?.string ?? ""
            // A name being typed stays; the field takes the gateway's only while it holds no unsaved edit.
            let name = p["displayName"]?.string ?? ""
            if !displayNameEdited || displayName.isEmpty { displayName = name }
            savedDisplayName = name
            signInGitHubLogin = RosterText.trimmed(p["githubIdentity"]?["login"])
            emails = (p["emails"]?.array ?? []).compactMap(\.string)
            effectiveRole = RosterText.trimmed(p["effectiveRole"]) ?? RosterText.trimmed(p["role"]) ?? ""
            hasAvatar = p["hasAvatar"]?.bool ?? false
        } catch {
            profileUnavailableReason = OpenClawErrors.message(for: error)
        }

        // 2. Git Co-Author preference (`users.prefs.get`)
        if let prefs = try? await client.openClawNativeRequest("users.prefs.get", params: .object([
            "keys": .array([.string("git.coauthor.enabled")]),
        ]), timeout: .seconds(10)) {
            if prefs["status"]?.string == "no_durable_identity" {
                prefsSupported = false
            } else {
                prefsSupported = true
                // Absent key defaults ON; non-boolean value treats as opted out (`profile-page.preferences.test.ts`).
                if let entry = prefs["entries"]?["git.coauthor.enabled"] {
                    gitCoAuthorEnabled = entry.bool ?? false
                } else {
                    gitCoAuthorEnabled = true
                }
            }
        }

        // 3. Personal Instructions (`users.personalFile.get` — gracefully handles single-user FORBIDDEN!)
        // Unsaved instructions stay in the box (Reload reads the file again).
        if !personalFileDirty { await loadPersonalFile() }

        // 4. Personal & System GitHub (`users.github.status` — strict separation!)
        await loadGitHubStatus()
        await loadAgentGitHubStatus()

        // 5. Model Accounts (`users.listModelAccounts`)
        await loadModelAccounts()

        // 6. Sessions for Scoped Artifacts picker
        await loadSessionChoices()
    }

    func loadGitHubStatus() async {
        if let gh = try? await client.openClawNativeRequest("users.github.status", params: .object([:]), timeout: .seconds(15)) {
            let parsed = OpenClawProfileSupport.parseGitHubStatus(gh, selfProfile: selfProfileJSON)
            personalGitHub = parsed.personal
            systemGitHub = parsed.system
            if activeDeviceFlow == nil, let pend = parsed.personal.pending {
                let resumed = DeviceAuthFlow(
                    scope: "personal",
                    requestId: pend.requestId,
                    userCode: pend.userCode,
                    verificationUri: pend.verificationUri,
                    pollAfterMs: pend.pollAfterMs
                )
                activeDeviceFlow = resumed
                beginDevicePolling(resumed)
            }
        } else {
            personalGitHub = OpenClawProfileSupport.PersonalGitHubState(
                state: "unavailable",
                login: nil,
                profileUrl: RosterText.trimmed(selfProfileJSON?["githubIdentity"]?["profileUrl"]),
                refreshState: "not_applicable",
                accessExpiresAtMs: nil,
                pending: nil
            )
        }
    }

    /// The selected agent's GitHub account, for the "GitHub for …" row (admins).
    func loadAgentGitHubStatus() async {
        guard isAdmin else { return }
        let agent = selectedAgentId
        if let res = try? await client.openClawNativeRequest("tools.github.status", params: .object([
            "agentId": .string(agent),
            "selectedScope": .string("agent"),
        ]), timeout: .seconds(12)) {
            guard agent == selectedAgentId else { return }
            let eff = res["effective"]
            let source = eff?["source"]?.string ?? ""
            if let login = RosterText.trimmed(eff?["account"]?["login"]) {
                agentGitHubLabel = ["@\(login)", source].filter { !$0.isEmpty }.joined(separator: " · ")
            } else {
                agentGitHubLabel = nil
            }
        }
    }

    /// Verify: the three GitHub reads again.
    func verifyGitHub() async {
        guard !verifyingGitHub else { return }
        verifyingGitHub = true
        defer { verifyingGitHub = false }
        await loadGitHubStatus()
        await loadToolsGitHubStatus()
        await loadAgentGitHubStatus()
    }

    func loadModelAccounts() async {
        if let ma = try? await client.openClawNativeRequest("users.listModelAccounts", params: .object([:]), timeout: .seconds(12)) {
            modelAccounts = (ma["accounts"]?.array ?? []).compactMap { a in
                guard let id = RosterText.trimmed(a["authProfileId"]) else { return nil }
                return ModelAccountRow(
                    authProfileId: id,
                    provider: a["provider"]?.string ?? "",
                    label: a["label"]?.string ?? id,
                    authType: a["authType"]?.string ?? "token",
                    selected: a["selected"]?.bool ?? false
                )
            }
        }
    }

    func loadSessionChoices() async {
        if let sl = try? await client.openClawNativeRequest("sessions.list", params: .object([
            "rowMode": .string("compact"),
            "limit": .number(40),
        ]), timeout: .seconds(12)) {
            sessionChoices = (sl["sessions"]?.array ?? []).compactMap { s in
                guard let key = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]) else { return nil }
                let label = RosterText.trimmed(s["label"]) ?? RosterText.trimmed(s["derivedTitle"]) ?? key
                let aid = RosterText.trimmed(s["agentId"]) ?? "main"
                return (key: key, label: label, agentId: aid)
            }
            if selectedArtifactSessionKey.isEmpty, let first = sessionChoices.first {
                selectedArtifactSessionKey = first.key
            }
            await loadArtifacts()
        }
    }

    // MARK: Decoupled Display Name & Avatar

    func saveDisplayName() async {
        guard !profileId.isEmpty else {
            errorMessage = "Profile ID unavailable; refresh before saving."
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await client.openClawNativeRequest("users.setDisplayName", params: .object([
                "profileId": .string(profileId),
                "displayName": trimmed.isEmpty ? .null : .string(trimmed),
            ]), timeout: .seconds(15))
            savedDisplayName = trimmed
            displayName = trimmed
            noticeMessage = "Saved display name."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func uploadAvatar(imageData: Data) async {
        guard !profileId.isEmpty else { return }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        guard let rawImg = UIImage(data: imageData) else {
            errorMessage = "Selected photo could not be decoded."
            return
        }
        // Resize to max 512px and JPEG compress so base64 stays safely under 700,000 chars (`UsersSetAvatarParamsSchema`).
        let maxSide: CGFloat = 512
        let scale = min(1.0, maxSide / max(rawImg.size.width, rawImg.size.height))
        let targetSize = CGSize(width: max(1, rawImg.size.width * scale), height: max(1, rawImg.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in rawImg.draw(in: CGRect(origin: .zero, size: targetSize)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.78) else {
            errorMessage = "Could not encode avatar image."
            return
        }
        let b64 = jpeg.base64EncodedString()
        guard b64.count <= OpenClawProfileSupport.avatarMaxBase64Chars else {
            errorMessage = "Encoded avatar exceeds 700 KB limit."
            return
        }
        do {
            _ = try await client.openClawNativeRequest("users.setAvatar", params: .object([
                "profileId": .string(profileId),
                "mime": .string("image/jpeg"),
                "avatarBase64": .string(b64),
            ]), timeout: .seconds(25))
            avatarImage = resized
            hasAvatar = true
            noticeMessage = "Updated profile avatar."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func setGitCoAuthor(_ enabled: Bool) async {
        let previous = gitCoAuthorEnabled
        gitCoAuthorEnabled = enabled
        do {
            let res = try await client.openClawNativeRequest("users.prefs.set", params: .object([
                "entries": .object(["git.coauthor.enabled": .bool(enabled)]),
            ]), timeout: .seconds(15))
            if res["status"]?.string != "ok" {
                gitCoAuthorEnabled = previous
                errorMessage = "Could not update preference (\(res["status"]?.string ?? "error"))."
            }
        } catch {
            gitCoAuthorEnabled = previous
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Decoupled Personal Instructions (`users.personalFile.*`)

    func selectAgent(_ agent: String) {
        guard agent != selectedAgentId, !busy else { return }
        selectedAgentId = agent
        agentGitHubLabel = nil
        personalFileAvailable = false
        personalFileUnavailableNote = nil
        personalFileText = ""
        personalFileSavedText = ""
        personalFileHash = nil
        Task {
            await loadPersonalFile()
            await loadAgentGitHubStatus()
        }
    }

    func loadPersonalFile() async {
        let agent = selectedAgentId
        personalFileRequest += 1
        let request = personalFileRequest
        loadingPersonalFile = true
        defer { if request == personalFileRequest { loadingPersonalFile = false } }
        do {
            let pf = try await client.openClawNativeRequest("users.personalFile.get", params: .object([
                "agentId": .string(agent),
            ]), timeout: .seconds(15))
            guard agent == selectedAgentId, request == personalFileRequest else { return }
            personalFileConflict = false
            personalFileAvailable = true
            personalFileUnavailableNote = nil
            personalFileText = pf["content"]?.string ?? ""
            personalFileSavedText = personalFileText
            personalFileHash = RosterText.trimmed(pf["hash"])
        } catch {
            guard agent == selectedAgentId, request == personalFileRequest else { return }
            if personalFileDirty {
                errorMessage = OpenClawErrors.message(for: error)
                return
            }
            if OpenClawErrors.isMissingScope(error) {
                personalFileAvailable = false
                personalFileUnavailableNote = "Personal instructions are available on multi-user Gateways. On single-user Gateways, edit USER.md in Agent Files."
            } else {
                personalFileAvailable = false
                personalFileUnavailableNote = OpenClawErrors.message(for: error)
            }
        }
    }

    func savePersonalFile(forceOverwrite: Bool = false) async {
        guard personalFileAvailable, !loadingPersonalFile, !busy else { return }
        let draft = personalFileText
        guard personalFileText.count <= OpenClawProfileSupport.personalFileMaxLength else {
            errorMessage = "Personal instructions exceed the \(OpenClawProfileSupport.personalFileMaxLength)-character limit."
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        personalFileConflict = false
        defer { busy = false }
        do {
            var expected = personalFileHash
            if forceOverwrite {
                let latest = try await client.openClawNativeRequest("users.personalFile.get", params: .object([
                    "agentId": .string(selectedAgentId),
                ]), timeout: .seconds(12))
                expected = RosterText.trimmed(latest["hash"])
            }
            let res = try await client.openClawNativeRequest("users.personalFile.set", params: .object([
                "agentId": .string(selectedAgentId),
                "content": .string(draft),
                "expectedHash": expected.map(JSONValue.string) ?? .null,
            ]), timeout: .seconds(15))
            personalFileHash = RosterText.trimmed(res["hash"])
            personalFileSavedText = draft
            noticeMessage = "Saved personal instructions for \(selectedAgentId)."
        } catch {
            if OpenClawProfileSupport.isPersonalFileConflict(error) {
                personalFileConflict = true
                errorMessage = "Personal instructions changed on another device. Reload latest or overwrite."
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    // MARK: Personal & System GitHub OAuth Device Flow

    func startPersonalGitHubAuth() async {
        cancelDeviceFlow()
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("users.github.authorize.start", params: .object([:]), timeout: .seconds(15))
            guard let reqId = RosterText.trimmed(res["requestId"]),
                  let code = RosterText.trimmed(res["userCode"]) else {
                errorMessage = "Invalid GitHub device authorization response."
                return
            }
            let uri = RosterText.trimmed(res["verificationUri"]) ?? "https://github.com/login/device"
            let pollMs = res["pollAfterMs"]?.int ?? 5000
            let flow = DeviceAuthFlow(scope: "personal", requestId: reqId, userCode: code, verificationUri: uri, pollAfterMs: pollMs)
            activeDeviceFlow = flow
            beginDevicePolling(flow)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func disconnectPersonalGitHub() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("users.github.disconnect", params: .object([:]), timeout: .seconds(15))
            noticeMessage = "Disconnected personal GitHub account."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadToolsGitHubStatus() async {
        guard isAdmin else { return }
        if let res = try? await client.openClawNativeRequest("tools.github.status", params: .object([
            "agentId": .string(selectedAgentId),
            "selectedScope": .string(toolsGitHubScope),
        ]), timeout: .seconds(12)) {
            let eff = res["effective"]
            let login = RosterText.trimmed(eff?["account"]?["login"]).map { "@\($0)" } ?? "Unconfigured"
            let source = eff?["source"]?.string ?? ""
            let state = eff?["credentialState"]?.string ?? ""
            toolsGitHubEffectiveLabel = [login, source, state].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    func startToolsGitHubAuth() async {
        guard isAdmin else { return }
        cancelDeviceFlow()
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("tools.github.authorize.start", params: .object([
                "scope": .string(toolsGitHubScope),
                "agentId": .string(selectedAgentId),
            ]), timeout: .seconds(15))
            guard let reqId = RosterText.trimmed(res["requestId"]),
                  let code = RosterText.trimmed(res["userCode"]) else { return }
            let uri = RosterText.trimmed(res["verificationUri"]) ?? "https://github.com/login/device"
            let pollMs = res["pollAfterMs"]?.int ?? 5000
            let flow = DeviceAuthFlow(scope: toolsGitHubScope, requestId: reqId, userCode: code, verificationUri: uri, pollAfterMs: pollMs)
            activeDeviceFlow = flow
            beginDevicePolling(flow)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func configureToolsGitHub(mode: String) async {
        guard isAdmin else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "scope": .string(toolsGitHubScope),
            "agentId": .string(selectedAgentId),
            "mode": .string(mode),
        ]
        if mode == "managed" {
            let secret = toolsGitHubPATSecret.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secret.isEmpty else {
                errorMessage = "Enter a stored secret name for managed GitHub PAT mode."
                return
            }
            params["secretName"] = .string(secret)
            var author: [String: JSONValue] = [:]
            let n = toolsGitHubAuthorName.trimmingCharacters(in: .whitespacesAndNewlines)
            let e = toolsGitHubAuthorEmail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !n.isEmpty { author["name"] = .string(n) }
            if !e.isEmpty { author["email"] = .string(e) }
            if !author.isEmpty { params["gitAuthor"] = .object(author) }
        }
        do {
            _ = try await client.openClawNativeRequest("tools.github.configure", params: .object(params), timeout: .seconds(20))
            noticeMessage = "Updated \(toolsGitHubScope) GitHub configuration."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func cancelDeviceFlow() {
        pollTask?.cancel()
        pollTask = nil
        guard let flow = activeDeviceFlow else { return }
        activeDeviceFlow = nil
        let method = flow.scope == "personal" ? "users.github.authorize.cancel" : "tools.github.authorize.cancel"
        Task {
            _ = try? await client.openClawNativeRequest(method, params: .object(["requestId": .string(flow.requestId)]), timeout: .seconds(10))
        }
    }

    private func beginDevicePolling(_ flow: DeviceAuthFlow) {
        pollTask?.cancel()
        let pollMethod = flow.scope == "personal" ? "users.github.authorize.poll" : "tools.github.authorize.poll"
        pollTask = Task { [weak self] in
            var delayMs = max(2000, flow.pollAfterMs)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(delayMs))
                guard let self, !Task.isCancelled, self.activeDeviceFlow?.requestId == flow.requestId else { return }
                do {
                    let res = try await self.client.openClawNativeRequest(pollMethod, params: .object([
                        "requestId": .string(flow.requestId),
                    ]), timeout: .seconds(15))
                    let st = res["status"]?.string ?? "failed"
                    switch st {
                    case "pending", "slow_down":
                        delayMs = max(2000, res["retryAfterMs"]?.int ?? (delayMs + 2000))
                    case "success":
                        self.activeDeviceFlow = nil
                        self.noticeMessage = "GitHub account connected!"
                        await self.load()
                        return
                    default:
                        self.activeDeviceFlow = nil
                        self.errorMessage = "GitHub authorization ended: \(st)."
                        return
                    }
                } catch {
                    self.activeDeviceFlow = nil
                    self.errorMessage = OpenClawErrors.message(for: error)
                    return
                }
            }
        }
    }

    // MARK: Model Accounts

    func selectModelAccount(_ row: ModelAccountRow) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = ["authProfileId": .string(row.authProfileId)]
        if !profileId.isEmpty { params["profileId"] = .string(profileId) }
        do {
            _ = try await client.openClawNativeRequest("users.selectModelAccount", params: .object(params), timeout: .seconds(15))
            noticeMessage = "Selected \(row.label) for \(row.provider)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func unlinkModelAccount(provider: String) async {
        guard !profileId.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("users.unlinkAuthProfile", params: .object([
                "profileId": .string(profileId),
                "provider": .string(provider),
            ]), timeout: .seconds(15))
            noticeMessage = "Reset \(provider) to automatic account selection."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// Admin only: an existing gateway credential becomes this person's pick for new chats.
    func linkAuthProfile() async {
        let id = linkDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !id.isEmpty, !profileId.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("users.linkAuthProfile", params: .object([
                "profileId": .string(profileId),
                "authProfileId": .string(id),
            ]), timeout: .seconds(15))
            linkDraft = ""
            noticeMessage = "Default updated for new chats. Existing chats are unchanged."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Scoped Artifacts

    func loadArtifacts() async {
        guard let params = OpenClawActivitySupport.buildArtifactsListParams(
            sessionKey: selectedArtifactSessionKey,
            runId: artifactRunId
        ) else {
            artifacts = []
            return
        }
        do {
            let res = try await client.openClawNativeRequest("artifacts.list", params: params, timeout: .seconds(15))
            artifacts = (res["artifacts"]?.array ?? []).compactMap {
                OpenClawActivitySupport.parseArtifact(
                    $0,
                    fallbackSessionKey: selectedArtifactSessionKey.isEmpty ? nil : selectedArtifactSessionKey,
                    fallbackRunId: artifactRunId.isEmpty ? nil : artifactRunId
                )
            }
        } catch {
            artifacts = []
            if !OpenClawErrors.isUnknownMethod(error) {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func downloadArtifact(_ art: ArtifactRow) async {
        var params: [String: JSONValue] = ["artifactId": .string(art.id)]
        if let sk = art.sessionKey, !sk.isEmpty { params["sessionKey"] = .string(sk) }
        else if !selectedArtifactSessionKey.isEmpty { params["sessionKey"] = .string(selectedArtifactSessionKey) }
        if let rid = art.runId, !rid.isEmpty { params["runId"] = .string(rid) }
        else if !artifactRunId.isEmpty { params["runId"] = .string(artifactRunId) }

        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("artifacts.download", params: .object(params), timeout: .seconds(30))
            let filename = art.filename ?? art.title
            if let b64 = res["data"]?.string, !b64.isEmpty {
                if (art.mimeType ?? "").hasPrefix("image/") || art.type == "image",
                   let img = await OpenClawShareHelper.decodeImage(fromBase64: b64) {
                    previewArtifactImage = img
                    previewArtifactTitle = art.title
                    showArtifactPreview = true
                } else if let data = await OpenClawShareHelper.decodeBase64(b64) {
                    OpenClawShareHelper.share(data: data, filename: filename)
                }
            } else if let rawUrl = RosterText.trimmed(res["url"]),
                      let resolved = URL(string: rawUrl, relativeTo: account.baseURL)?.absoluteURL,
                      let scheme = resolved.scheme?.lowercased(), scheme == "https" || scheme == "http" {
                var req = URLRequest(url: resolved)
                req.timeoutInterval = 25
                let isSameOrigin = OpenClawDashboardsSupport.sameOrigin(resolved, account.baseURL)
                if isSameOrigin {
                    for (k, v) in client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
                }
                let (data, resp) = try await OpenClawWebSurfacePolicy.noRedirectSession.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    errorMessage = "Artifact download failed (HTTP \(http.statusCode))."
                    return
                }
                if (art.mimeType ?? "").hasPrefix("image/") || art.type == "image",
                   let img = UIImage(data: data) {
                    previewArtifactImage = img
                    previewArtifactTitle = art.title
                    showArtifactPreview = true
                } else {
                    OpenClawShareHelper.share(data: data, filename: filename)
                }
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Admin Users & Channel Identities

    func loadAdminUsers() async {
        guard isAdmin else { return }
        do {
            let res = try await client.openClawNativeRequest("users.list", params: .object([:]), timeout: .seconds(15))
            adminUsers = (res["profiles"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return UserSummaryRow(
                    id: id,
                    displayName: RosterText.trimmed(p["displayName"]) ?? id,
                    role: RosterText.trimmed(p["effectiveRole"]) ?? RosterText.trimmed(p["role"]) ?? "member",
                    emails: (p["emails"]?.array ?? []).compactMap(\.string),
                    githubLogin: RosterText.trimmed(p["githubIdentity"]?["login"])
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadChannelIdentities(for userId: String) async {
        guard isAdmin else { return }
        if let res = try? await client.openClawNativeRequest("users.listChannelIdentities", params: .object(["profileId": .string(userId)]), timeout: .seconds(12)) {
            adminChannelLinks = (res["links"]?.array ?? []).compactMap { lk in
                let ident = lk["identity"]
                guard let ch = ident?["channelId"]?.string, let acc = ident?["accountId"]?.string, let snd = ident?["senderId"]?.string else { return nil }
                return ChannelIdentityRow(channelId: ch, accountId: acc, senderId: snd)
            }
        }
    }

    func setUserRole(_ userId: String, role: String?) async {
        guard isAdmin else { return }
        do {
            _ = try await client.openClawNativeRequest("users.setRole", params: .object([
                "profileId": .string(userId),
                "role": role.map(JSONValue.string) ?? .null,
            ]), timeout: .seconds(15))
            noticeMessage = "Updated user role."
            await loadAdminUsers()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func linkUserEmail(targetProfileId: String, email: String) async {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isAdmin, !trimmed.isEmpty else { return }
        do {
            _ = try await client.openClawNativeRequest("users.linkEmail", params: .object([
                "email": .string(trimmed),
                "targetProfileId": .string(targetProfileId),
            ]), timeout: .seconds(15))
            noticeMessage = "Linked email \(trimmed)."
            await loadAdminUsers()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func mergeUsers(sourceProfileId: String, targetProfileId: String) async {
        guard isAdmin, !sourceProfileId.isEmpty, !targetProfileId.isEmpty, sourceProfileId != targetProfileId else { return }
        do {
            _ = try await client.openClawNativeRequest("users.merge", params: .object([
                "sourceProfileId": .string(sourceProfileId),
                "targetProfileId": .string(targetProfileId),
            ]), timeout: .seconds(20))
            noticeMessage = "Merged user profile into target."
            if selectedAdminUser?.id == sourceProfileId { selectedAdminUser = nil }
            await loadAdminUsers()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func linkChannelIdentity(profileId: String, channelId: String, accountId: String, senderId: String) async {
        guard isAdmin else { return }
        do {
            _ = try await client.openClawNativeRequest("users.linkChannelIdentity", params: .object([
                "profileId": .string(profileId),
                "identity": .object([
                    "channelId": .string(channelId.trimmingCharacters(in: .whitespacesAndNewlines)),
                    "accountId": .string(accountId.trimmingCharacters(in: .whitespacesAndNewlines)),
                    "senderId": .string(senderId.trimmingCharacters(in: .whitespacesAndNewlines)),
                ]),
            ]), timeout: .seconds(15))
            await loadChannelIdentities(for: profileId)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func unlinkChannelIdentity(profileId: String, row: ChannelIdentityRow) async {
        guard isAdmin else { return }
        do {
            _ = try await client.openClawNativeRequest("users.unlinkChannelIdentity", params: .object([
                "profileId": .string(profileId),
                "identity": .object([
                    "channelId": .string(row.channelId),
                    "accountId": .string(row.accountId),
                    "senderId": .string(row.senderId),
                ]),
            ]), timeout: .seconds(15))
            await loadChannelIdentities(for: profileId)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawProfileActivityView: View {
    @Bindable var model: OpenClawProfileActivityModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var confirmDisconnectGH = false
    @State private var accessDetailsOpen = false
    @State private var githubUsesOpen = false
    @State private var confirmReload = false
    @State private var pendingAgent: String?

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage {
            OCPageHead(
                subtitle: "Your display name, avatar, and identity on this gateway.",
                learnMore: URL(string: "https://docs.openclaw.ai/web/control-ui"),
                helpIdentifier: "openclaw.profile.learnmore"
            ) {
                if DeviceWord.isMac {
                    Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                        .ocButton(.secondary, iconOnly: true)
                        .accessibilityLabel("Refresh")
                }
            }
            strips
            heroCard
            identitySection
            accessSection
            accountsSection
            gitHubSection
            instructionsSection
            usageCard
            artifactsSection
            if model.isAdmin { adminSection }
        }
        .refreshable { await model.load() }
        .onDisappear { model.cancelDeviceFlow() }
        .onOpenClawEvents(client: model.client, matching: ["users.prefs.changed"]) { _ in
            await model.load()
        }
        .confirmationDialog("Disconnect Personal GitHub?", isPresented: $confirmDisconnectGH, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await model.disconnectPersonalGitHub() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Discard your unsaved instructions and load the saved file?", isPresented: $confirmReload,
                            titleVisibility: .visible) {
            Button("Reload", role: .destructive) { Task { await model.loadPersonalFile() } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Discard unsaved instructions?", isPresented: Binding(
            get: { pendingAgent != nil }, set: { if !$0 { pendingAgent = nil } }
        ), presenting: pendingAgent) { agent in
            Button("Keep Editing", role: .cancel) {}
            Button("Discard and Switch", role: .destructive) { model.selectAgent(agent) }
        } message: { agent in
            Text("Switching to \(agent) will discard the changes you made for \(model.selectedAgentId).")
        }
        .sheet(isPresented: $model.showAdminUsersSheet) {
            OpenClawAdminUsersSheet(model: model)
        }
        .sheet(isPresented: $model.showSystemGitHubSheet) {
            ProfileSystemGitHubSheet(model: model)
        }
        .sheet(isPresented: $model.showArtifactPreview) {
            ProfileArtifactPreview(model: model)
        }
    }

    @ViewBuilder private var strips: some View {
        if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
        if let err = model.errorMessage { OCNotice(err, tone: .bad) }
    }

    private var shownName: String {
        let name = model.savedDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        return model.profileId.isEmpty ? "You" : model.profileId
    }

    // MARK: Avatar card

    private var heroCard: some View {
        OCCard(spacing: 8) {
            VStack(spacing: dp(8)) {
                ProfileAvatar(image: model.avatarImage, name: shownName, side: 64, ring: true)
                Text(shownName)
                    .font(Font.hq(.title3, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .multilineTextAlignment(.center)
                roleBadge
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, dp(6))
            .accessibilityElement(children: .combine)
        }
    }

    /// The role under the name: a small-caps accent badge in the look, the kit's soft chip with it off.
    @ViewBuilder private var roleBadge: some View {
        let role = model.effectiveRole.isEmpty ? "OpenClaw" : model.effectiveRole
        if OCLook.on {
            Text(role.uppercased())
                .font(Font.hq(.caption2, weight: .semibold))
                .tracking(0.9)
                .lineLimit(1)
                .foregroundStyle(OCColor.accentText)
                .padding(.horizontal, dp(8))
                .padding(.vertical, dp(4))
                .background(OCColor.accentText.opacity(0.08), in: Capsule())
                .overlay { Capsule().strokeBorder(OCColor.accentText.opacity(0.32), lineWidth: HQShape.hairline) }
                .accessibilityLabel(role)
        } else {
            OCChip(role, tone: .accent)
        }
    }

    // MARK: Your access

    private var accessSentence: String {
        guard let handshake = model.handshake, handshake.isPopulated, !handshake.grantedScopes.isEmpty else {
            return "Your permissions could not be confirmed."
        }
        let scopes = handshake.grantedScopes
        if scopes.contains("operator.admin") { return "You have permission to manage this server." }
        if scopes.contains("operator.write") { return "You have permission to send messages and make changes." }
        if scopes.contains("operator.read") { return "You have permission to view server information." }
        if scopes.contains("operator.sessions.write") { return "You have permission to work in your own sessions." }
        if scopes.contains("operator.sessions.read") { return "You have permission to view your own sessions." }
        return "This connection has a limited set of permissions."
    }

    private var accessNote: String {
        let limits = "Sessions, browsers, and tools may have additional restrictions."
        return model.effectiveRole.isEmpty ? limits : "\(limits) Role: \(model.effectiveRole)"
    }

    private var accessSection: some View {
        OCSection("Your access") {
            OCRows {
                OCRow(accessSentence, subtitle: accessNote)
                OCProfilePageRow(title: "Refresh permissions",
                           subtitle: "Reconnect after a role or permission change.",
                           stacked: !wide) {
                    Button(model.reconnecting ? "Connecting…" : "Reconnect") { Task { await model.reconnect() } }
                        .ocButton()
                        .disabled(model.reconnecting)
                }
                ProfileFoldHead(title: "Technical details", isOpen: $accessDetailsOpen)
                if accessDetailsOpen { accessDetails }
            }
        }
    }

    private var accessDetails: some View {
        let scopes = (model.handshake?.grantedScopes ?? []).sorted()
        return VStack(alignment: .leading, spacing: dp(8)) {
            OCHint("These permissions were granted when you connected. A role can limit them, but does not grant extra permissions.")
            OCLabel("Granted scopes", count: scopes.count)
            if scopes.isEmpty {
                OCHint("This connection has no permissions.")
            } else {
                OCChipFlow {
                    ForEach(scopes, id: \.self) { scope in OCChip(scope, mono: true) }
                }
            }
        }
        .profileRowRoom()
    }

    // MARK: Identity

    private var identitySection: some View {
        OCSection("Identity", hint: "Your profile on this gateway.") {
            OCRows {
                if let unavailable = model.profileUnavailableReason {
                    ProfileCardLine(text: unavailable, tone: .neutral)
                } else {
                    avatarRow
                    displayNameRow
                    gitHubIdentityRow
                    coAuthorRow
                }
            }
        }
    }

    private var avatarRow: some View {
        OCProfilePageRow(title: "Avatar", subtitle: "PNG, JPEG, or WebP. Images are resized to 256 × 256 or smaller.", stacked: !wide) {
            HStack(spacing: dp(10)) {
                ProfileAvatar(image: model.avatarImage, name: shownName, side: 32, ring: false)
                Button("Choose image") { model.chooseAvatar() }
                    .ocButton()
                    .disabled(model.busy || !model.canWrite || model.profileId.isEmpty)
            }
        }
    }

    private var displayNameRow: some View {
        let emails = model.emails.isEmpty ? "" : "\nEmails: \(model.emails.joined(separator: ", "))"
        return OCProfilePageRow(title: "Display name", subtitle: "Shown to other people using this gateway.\(emails)", stacked: !wide) {
            HStack(spacing: dp(8)) {
                TextField("Display name", text: $model.displayName)
                    .ocField()
                    .frame(minWidth: wide ? dp(240) : nil, maxWidth: wide ? dp(240) : .infinity)
                    .onSubmit { if model.displayNameEdited { Task { await model.saveDisplayName() } } }
                    .accessibilityLabel("Display name")
                Button(model.busy && model.displayNameEdited ? "Saving…" : "Save") { Task { await model.saveDisplayName() } }
                    .ocButton()
                    .disabled(model.busy || !model.displayNameEdited || model.profileId.isEmpty)
            }
            .disabled(!model.canWrite)
        }
    }

    private var gitHubIdentityRow: some View {
        OCRow("GitHub account",
              subtitle: "GitHub-backed sign-in through Cloudflare Access or Tailscale Serve provides this identity.",
              trailing: {
                  ProfileStatus(text: model.signInGitHubLogin.map { "@\($0)" } ?? "Unavailable",
                                tone: model.signInGitHubLogin == nil ? .neutral : .ok)
              })
    }

    private var coAuthorRow: some View {
        OCToggleRow("Git co-author credit",
                    subtitle: model.prefsSupported ? nil : "Requires GitHub-backed sign-in through Cloudflare Access or Tailscale Serve.",
                    isOn: Binding(get: { model.prefsSupported && model.gitCoAuthorEnabled },
                                  set: { next in Task { await model.setGitCoAuthor(next) } }))
            .disabled(!model.canWrite || !model.prefsSupported)
    }

    // MARK: Connected accounts

    private static let accountsNote = "Choose the account new chats prefer. Existing chats keep their account choice. Gateway fallback rules still apply; this preference is not a billing guarantee."

    private var addAccountButton: some View {
        Button("Add account") { model.openModels() }
            .ocButton(.primary)
    }

    private var accountsSection: some View {
        OCSection("Connected accounts", hint: Self.accountsNote) {
            if wide { addAccountButton }
        } content: {
            if !wide { addAccountButton }
            OCRows {
                OCRow("Gateway", value: model.account.baseURL.absoluteString, monoValue: true)
                OCRow("Person", value: model.profileId.isEmpty ? "Not identified" : "Current person")
                let scopeHelp = "Sign-in saves an account for this person on this Gateway. System and agent credentials are unchanged."
                OCRow("Scope", value: "Personal")
                    .accessibilityHint(scopeHelp)
                    .help(scopeHelp)
                ForEach(model.modelAccounts) { account in accountRow(account) }
                if !model.modelAccounts.contains(where: \.selected) {
                    ProfileCardLine(text: "No personal default selected. New chats use the gateway's default account.", tone: .neutral)
                }
                if model.isAdmin { credentialRow }
            }
        }
    }

    private func accountRow(_ account: OpenClawProfileActivityModel.ModelAccountRow) -> some View {
        let facts = "\(account.provider) · \(account.authType)" + (account.selected && !wide ? " · preferred" : "")
        return OCRow(account.label, subtitle: facts) {
            ProfileBadge(text: ProfileAvatar.initials(account.label))
        } trailing: {
            HStack(spacing: dp(10)) {
                if account.selected && wide { ProfileStatus(text: "Preferred for new chats", tone: .ok) }
                if account.selected {
                    Button("Auto") { Task { await model.unlinkModelAccount(provider: account.provider) } }
                        .ocButton()
                        .accessibilityLabel("Use the gateway's default for \(account.provider)")
                } else {
                    Button("Use") { Task { await model.selectModelAccount(account) } }
                        .ocButton()
                        .accessibilityLabel("Use \(account.label) for new chats")
                }
            }
            .disabled(model.busy)
        }
    }

    private var credentialRow: some View {
        OCProfilePageRow(title: "Use an existing gateway credential",
                   subtitle: "Admin only: choose an existing Gateway credential for this person's new chats. This does not sign in or change the stored credential.",
                   stacked: !wide) {
            HStack(spacing: dp(8)) {
                TextField("Credential id", text: $model.linkDraft)
                    .ocField(mono: true)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .frame(minWidth: wide ? dp(160) : nil, maxWidth: wide ? dp(160) : .infinity)
                    .accessibilityLabel("Gateway credential id")
                Button("Use for new chats") { Task { await model.linkAuthProfile() } }
                    .ocButton()
                    .disabled(model.busy || model.profileId.isEmpty
                        || model.linkDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: GitHub connections

    private static let gitHubNote = "Check the accounts used for agent commands, dashboard data, and publishing. These connections are separate from your GitHub sign-in and co-author credit."
    private static let gitHubUses = "My GitHub is used only when you explicitly select it for Gateway-brokered Publish PR on an idle, reconciled local workspace. Publication still needs write access to the session. Agent git/gh, model actions, previews, and workers keep the shared account. Connecting My GitHub changes no defaults."

    private var gitHubButtons: some View {
        HStack(spacing: dp(8)) {
            if model.isAdmin {
                Button("Manage connections") { openSystemGitHub(scope: model.toolsGitHubScope) }
                    .ocButton()
            }
            Button(model.verifyingGitHub ? "Verifying…" : "Verify") { Task { await model.verifyGitHub() } }
                .ocButton()
                .disabled(model.verifyingGitHub)
        }
    }

    private func openSystemGitHub(scope: String) {
        model.toolsGitHubScope = scope
        model.showSystemGitHubSheet = true
        Task { await model.loadToolsGitHubStatus() }
    }

    private var gitHubSection: some View {
        OCSection("GitHub connections", hint: Self.gitHubNote) {
            if wide { gitHubButtons }
        } content: {
            if !wide { gitHubButtons }
            OCRows {
                myGitHubRow
                if model.systemGitHub != nil || model.isAdmin { systemGitHubRow }
                if model.isAdmin { agentGitHubRow }
                ProfileFoldHead(title: "Where these accounts are used", isOpen: $githubUsesOpen)
                if githubUsesOpen { gitHubDetails }
            }
            // A system or agent sign-in started from the sheet stays in sight (and can be cancelled) once it closes.
            if let flow = model.activeDeviceFlow, flow.scope == "personal" || !model.showSystemGitHubSheet {
                ProfileDeviceCodeCard(model: model, flow: flow)
            }
        }
    }

    private var myGitHubRow: some View {
        let state = model.personalGitHub
        let unavailable = !state.connected && state.state == "unavailable"
        let note = "Your account for explicitly selected Publish PR actions."
            + (unavailable ? "\nPersonal GitHub connections are unavailable on this gateway." : "")
        return OCProfilePageRow(title: "My GitHub", subtitle: note, stacked: !wide) {
            HStack(spacing: dp(10)) {
                if model.verifyingGitHub {
                    ProfileStatus(text: "Checking connection…", tone: .neutral)
                } else if state.connected {
                    ProfileStatus(text: state.login.map { "Connected · @\($0)" } ?? "Connected", tone: .ok)
                } else {
                    ProfileStatus(text: unavailable ? "Unavailable" : "Not connected", tone: .neutral)
                }
                if state.connected {
                    Button("Disconnect") { confirmDisconnectGH = true }
                        .ocButton(.danger)
                        .disabled(model.busy)
                } else if !unavailable {
                    Button("Connect") { Task { await model.startPersonalGitHubAuth() } }
                        .ocButton()
                        .disabled(model.busy || model.activeDeviceFlow != nil)
                }
            }
        }
    }

    private var systemGitHubRow: some View {
        let system = model.systemGitHub
        let word = system?.login.map { "Connected · @\($0)" } ?? (system == nil ? "Unavailable" : "Not configured")
        return OCProfilePageRow(title: "System GitHub",
                          subtitle: "Default account for agent commands, authenticated dashboards, and publishing.",
                          stacked: !wide) {
            HStack(spacing: dp(10)) {
                ProfileStatus(text: model.verifyingGitHub ? "Checking connection…" : word,
                              tone: system?.login != nil && !model.verifyingGitHub ? .ok : .neutral)
                if model.isAdmin {
                    Button("Change System GitHub") { openSystemGitHub(scope: "system") }
                        .ocButton()
                }
            }
        }
    }

    private var agentGitHubRow: some View {
        OCProfilePageRow(title: "GitHub for \(model.selectedAgentId)",
                   subtitle: "Used for this agent's commands and authenticated dashboard data. Verified confirms the account; repository access is checked when data is requested.",
                   stacked: !wide) {
            HStack(spacing: dp(10)) {
                ProfileStatus(text: model.verifyingGitHub ? "Checking connection…" : (model.agentGitHubLabel ?? "Inherits system"),
                              tone: model.agentGitHubLabel != nil && !model.verifyingGitHub ? .ok : .neutral)
                Button("View agent account") { openSystemGitHub(scope: "agent") }
                    .ocButton()
            }
        }
    }

    @ViewBuilder private var gitHubDetails: some View {
        OCHint(Self.gitHubUses).profileRowRoom()
        if model.personalGitHub.connected {
            OCRow("My GitHub refresh state", value: model.personalGitHub.refreshState)
            if let url = model.personalGitHub.profileUrl {
                Button { model.openExternalURL(url) } label: { OCRow("View GitHub profile", chevron: true) }
                    .ocPress()
            }
        }
        if let system = model.systemGitHub {
            OCRow("System source", value: "\(system.source) (\(system.credentialKind))")
            OCRow("System state", value: "\(system.credentialState) · \(system.refreshState)")
        }
    }

    // MARK: Personal instructions

    private var agentMenu: some View {
        Menu {
            Picker("Agent", selection: Binding(get: { model.selectedAgentId }, set: { agent in
                guard agent != model.selectedAgentId else { return }
                if model.personalFileDirty { pendingAgent = agent }
                else { model.selectAgent(agent) }
            })) {
                ForEach(model.agentIds, id: \.self) { id in Text(id).tag(id) }
            }
        } label: {
            OCMenuLabel(text: "Agent: \(model.selectedAgentId)")
        }
        .accessibilityLabel("Agent")
        .accessibilityValue(model.selectedAgentId)
        .disabled(model.busy)
    }

    private var showsAgentMenu: Bool { model.agentIds.count > 1 }

    private var instructionsSection: some View {
        OCSection("Personal instructions",
                  hint: wide ? "Preferences, context and working style your agents read (USER.md)."
                      : "Preferences, context and working style your agents read.") {
            if wide && showsAgentMenu { agentMenu }
        } content: {
            if !wide && showsAgentMenu { agentMenu }
            OCCard {
                if model.personalFileAvailable {
                    instructionsEditor
                } else if let note = model.personalFileUnavailableNote, !model.loadingPersonalFile {
                    OCHint(note)
                    Button("Retry") { Task { await model.loadPersonalFile() } }.ocButton()
                } else {
                    ProgressView("Loading instructions…").frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var instructionsTooLong: Bool { model.personalFileText.count > OpenClawProfileSupport.personalFileMaxLength }

    private var instructionsCounter: String {
        let most = OpenClawProfileSupport.personalFileMaxLength.formatted()
        return "\(model.personalFileText.count.formatted()) / \(most) characters. Keep it brief: preferences, context, and working style."
    }

    @ViewBuilder private var instructionsEditor: some View {
        if model.personalFileConflict {
            HStack(spacing: dp(8)) {
                Button("Reload Latest") { confirmReload = true }
                    .ocButton()
                Button("Overwrite") { Task { await model.savePersonalFile(forceOverwrite: true) } }
                    .ocButton(.danger)
            }
            .disabled(model.busy || model.loadingPersonalFile)
        }
        TextEditor(text: $model.personalFileText)
            .disabled(model.loadingPersonalFile)
            .font(Font.hq(.footnote))
            .foregroundStyle(Color.hqLabel)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(4))
            .frame(height: dp(130))
            .ocFieldBack()
            .accessibilityLabel("Personal instructions")
            .accessibilityIdentifier("openclaw.profile.instructions")
        if wide {
            HStack(alignment: .center, spacing: dp(10)) {
                instructionsNotes.frame(maxWidth: .infinity, alignment: .leading)
                instructionsActions
            }
        } else {
            instructionsNotes
            HStack(spacing: dp(10)) {
                Spacer(minLength: 0)
                instructionsActions
            }
        }
    }

    private var instructionsNotes: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCHint(instructionsCounter)
            if instructionsTooLong {
                ProfileRedLine(text: "Shorten your instructions to \(OpenClawProfileSupport.personalFileMaxLength.formatted()) characters before saving.")
            } else if model.personalFileMissing {
                OCHint("Your personal file will be created when you save.")
            }
        }
    }

    private var instructionsActions: some View {
        HStack(spacing: dp(8)) {
            if model.personalFileDirty { ProfileStatus(text: "Unsaved changes", tone: .warn) }
            Button(model.loadingPersonalFile ? "Reloading…" : "Reload") {
                if model.personalFileDirty { confirmReload = true } else { Task { await model.loadPersonalFile() } }
            }
            .ocButton()
            .disabled(model.busy || model.loadingPersonalFile)
            Button(model.busy && model.personalFileDirty ? "Saving…" : "Save") { Task { await model.savePersonalFile() } }
                .ocButton(.primary)
                .disabled(model.busy || model.loadingPersonalFile || instructionsTooLong || !(model.personalFileDirty || model.personalFileMissing))
        }
    }

    // MARK: Usage statistics

    private var usageCard: some View {
        OCRows {
            Button { model.openUsage() } label: {
                OCRow("Usage statistics", subtitle: "View activity, costs, and usage trends.", chevron: true)
            }
            .ocPress()
        }
    }

    // MARK: Session artifacts

    private var sessionLabel: String {
        guard let pick = model.sessionChoices.first(where: { $0.key == model.selectedArtifactSessionKey }) else { return "Select a session…" }
        return "\(pick.label) (\(pick.agentId))"
    }

    private var sessionMenu: some View {
        Menu {
            Picker("Session", selection: $model.selectedArtifactSessionKey) {
                Text("Select a session…").tag("")
                ForEach(model.sessionChoices, id: \.key) { item in
                    Text("\(item.label) (\(item.agentId))").tag(item.key)
                }
            }
        } label: {
            OCMenuLabel(text: sessionLabel)
        }
        .accessibilityLabel("Session")
        .onChange(of: model.selectedArtifactSessionKey) { _, _ in
            Task { await model.loadArtifacts() }
        }
    }

    private var artifactsSection: some View {
        OCSection("Session artifacts", count: model.artifacts.count) {
            OCRows {
                if !model.sessionChoices.isEmpty {
                    OCRow("Session", trailing: { sessionMenu.frame(maxWidth: dp(wide ? 320 : 210), alignment: .trailing) })
                }
                OCRow("Run ID", trailing: {
                    TextField("Optional", text: $model.artifactRunId)
                        .ocField(mono: true)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .frame(width: dp(wide ? 200 : 150))
                        .onSubmit { Task { await model.loadArtifacts() } }
                        .accessibilityLabel("Run ID")
                })
                if model.selectedArtifactSessionKey.isEmpty && model.artifactRunId.isEmpty {
                    ProfileCardLine(text: "Select a session or enter a Run ID to view artifacts.", tone: .neutral)
                } else if model.artifacts.isEmpty {
                    ProfileCardLine(text: "No generated artifacts recorded for this session.", tone: .neutral)
                } else {
                    ForEach(model.artifacts) { artifact in artifactRow(artifact) }
                }
            }
        }
    }

    private func artifactFacts(_ artifact: OpenClawProfileActivityModel.ArtifactRow) -> String {
        var facts = [artifact.mimeType ?? artifact.type]
        if let bytes = artifact.sizeBytes, bytes > 0 {
            facts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        return facts.joined(separator: " · ")
    }

    /// One file: the row opens it (a picture in the preview sheet, anything else in the share sheet), as Download does.
    private func artifactRow(_ artifact: OpenClawProfileActivityModel.ArtifactRow) -> some View {
        Button { Task { await model.downloadArtifact(artifact) } } label: {
            OCRow(artifact.title, subtitle: artifactFacts(artifact), trailing: {
                Label("Download", systemImage: "arrow.down.to.line")
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(OCColor.accentText)
                    .labelStyle(.titleAndIcon)
            })
        }
        .ocPress()
        .disabled(model.busy)
        .accessibilityLabel("Download \(artifact.title)")
    }

    // MARK: Gateway administration

    private var adminSection: some View {
        OCSection("Gateway administration") {
            OCRows {
                Button {
                    model.showAdminUsersSheet = true
                    Task { await model.loadAdminUsers() }
                } label: {
                    OCRow("Manage users & channel identities", subtitle: "Roles, linked emails, merges and chat identities.", chevron: true)
                }
                .ocPress()
            }
        }
    }
}

// MARK: - Sheets

/// A downloaded picture, whole.
private struct ProfileArtifactPreview: View {
    @Bindable var model: OpenClawProfileActivityModel

    var body: some View {
        NavigationStack {
            Group {
                if let img = model.previewArtifactImage {
                    ScrollView([.horizontal, .vertical]) {
                        Image(uiImage: img).resizable().scaledToFit().padding(dp(16))
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(OCColor.page)
            .navigationTitle(model.previewArtifactTitle)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.showArtifactPreview = false }
                }
            }
        }
    }
}

/// Change System GitHub: the admin's choices for the gateway's own account, or for the selected agent's.
private struct ProfileSystemGitHubSheet: View {
    @Bindable var model: OpenClawProfileActivityModel
    @Environment(\.dismiss) private var dismiss

    private var scopeOptions: [(title: String, value: String)] {
        [(title: "System default", value: "system"), (title: "Agent (\(model.selectedAgentId))", value: "agent")]
    }

    var body: some View {
        NavigationStack {
            OCPage {
                if let err = model.errorMessage { OCNotice(err, tone: .bad) }
                if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
                accountSection
                signInSection
                secretSection
            }
            .navigationTitle(model.toolsGitHubScope == "agent" ? "GitHub for \(model.selectedAgentId)" : "System GitHub")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: model.toolsGitHubScope) { _, _ in
                Task { await model.loadToolsGitHubStatus() }
            }
        }
        .presentationSizing(.form)
    }

    private var scopePicker: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text("Configure for").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
            ViewThatFits(in: .horizontal) {
                OCSeg("Configure for", options: scopeOptions, selection: $model.toolsGitHubScope)
                Menu {
                    Picker("Configure for", selection: $model.toolsGitHubScope) {
                        ForEach(scopeOptions, id: \.value) { option in Text(option.title).tag(option.value) }
                    }
                } label: {
                    OCMenuLabel(text: scopeOptions.first { $0.value == model.toolsGitHubScope }?.title ?? model.toolsGitHubScope)
                }
            }
        }
        .profileRowRoom()
    }

    private var accountSection: some View {
        OCSection("Account") {
            OCRows {
                scopePicker
                if let system = model.systemGitHub {
                    OCRow("System account", value: system.login.map { "@\($0)" } ?? "Not configured")
                    OCRow("Source", value: "\(system.source) (\(system.credentialKind))")
                    OCRow("State", value: "\(system.credentialState) · \(system.refreshState)")
                }
                if let effective = model.toolsGitHubEffectiveLabel {
                    OCRow("Effective (\(model.toolsGitHubScope))", value: effective)
                }
            }
        }
    }

    private var signInSection: some View {
        OCSection("Sign in") {
            OCRows {
                OCRow("Authorize via GitHub device code", subtitle: "GitHub shows a page where you enter a short code.", trailing: {
                    Button("Authorize") { Task { await model.startToolsGitHubAuth() } }
                        .ocButton(.primary)
                        .disabled(model.busy)
                })
            }
            if let flow = model.activeDeviceFlow, flow.scope != "personal" {
                ProfileDeviceCodeCard(model: model, flow: flow)
            }
        }
    }

    private var patSecretEmpty: Bool { model.toolsGitHubPATSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var secretSection: some View {
        OCSection("Managed secret") {
            OCCard {
                OCFieldGroup("Managed PAT secret name") {
                    TextField("Secret name", text: $model.toolsGitHubPATSecret)
                        .ocField(mono: true)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .accessibilityLabel("Managed PAT secret name")
                }
                HStack(spacing: dp(8)) {
                    Button("Use Managed Secret") { Task { await model.configureToolsGitHub(mode: "managed") } }
                        .ocButton()
                        .disabled(model.busy || patSecretEmpty)
                    Spacer(minLength: 0)
                    Button("Inherit Default") { Task { await model.configureToolsGitHub(mode: "inherit") } }
                        .ocButton(.ghost)
                        .disabled(model.busy)
                }
            }
        }
    }
}

/// The GitHub code step: the code, Copy, Open GitHub, and Cancel while HQ waits.
private struct ProfileDeviceCodeCard: View {
    @Bindable var model: OpenClawProfileActivityModel
    var flow: OpenClawProfileActivityModel.DeviceAuthFlow

    var body: some View {
        OCSection("GitHub sign-in in progress") {
            OCCard {
                OCHint("Enter code on GitHub:")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: dp(10)) {
                        code
                        Spacer(minLength: 0)
                        buttons
                    }
                    VStack(alignment: .leading, spacing: dp(8)) {
                        code
                        buttons
                    }
                }
                HStack(spacing: dp(8)) {
                    ProgressView().controlSize(.small)
                    OCHint("Waiting for GitHub authorization…")
                    Spacer(minLength: 0)
                    Button("Cancel") { model.cancelDeviceFlow() }
                        .ocButton(.danger)
                }
            }
        }
    }

    private var code: some View {
        Text(flow.userCode)
            .font(Font.hqSystem(.title3, design: .monospaced).weight(.bold))
            .foregroundStyle(Color.hqLabel)
            .textSelection(.enabled)
            .accessibilityLabel("Code \(flow.userCode)")
    }

    private var buttons: some View {
        HStack(spacing: dp(8)) {
            Button("Copy") { UIPasteboard.general.string = flow.userCode }
                .ocButton()
            Button("Open GitHub") { model.openExternalURL(flow.verificationUri) }
                .ocButton(.primary)
        }
    }
}

/// Users & Identities: every user, the picked one's role, emails and merge, and its chat identities (admins).
private struct OpenClawAdminUsersSheet: View {
    @Bindable var model: OpenClawProfileActivityModel
    @Environment(\.dismiss) private var dismiss

    @State private var roleDraft = ""
    @State private var emailDraft = ""
    @State private var mergeTargetId = ""
    @State private var confirmMerge = false
    @State private var channelIdDraft = ""
    @State private var accountIdDraft = "default"
    @State private var senderIdDraft = ""

    var body: some View {
        NavigationStack {
            OCPage {
                if let err = model.errorMessage { OCNotice(err, tone: .bad) }
                usersSection
                if let selected = model.selectedAdminUser {
                    selectedSection(selected)
                    identitiesSection(selected)
                }
            }
            .navigationTitle("Users & Identities")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationSizing(.form)
    }

    private var usersSection: some View {
        OCSection("Users", count: model.adminUsers.count) {
            if model.adminUsers.isEmpty {
                OCCard { OCEmpty("No user profiles returned.") }
            } else {
                OCRows {
                    ForEach(model.adminUsers) { user in userRow(user) }
                }
            }
        }
    }

    private func userRow(_ user: OpenClawProfileActivityModel.UserSummaryRow) -> some View {
        let picked = model.selectedAdminUser?.id == user.id
        return Button {
            model.selectedAdminUser = user
            roleDraft = user.role
            mergeTargetId = ""
            Task { await model.loadChannelIdentities(for: user.id) }
        } label: {
            OCRow(user.displayName, subtitle: "\(user.id) · \(user.role)") {
                ProfileAvatar(image: nil, name: user.displayName, side: 30, ring: false)
            } trailing: {
                if picked {
                    Image(systemName: "checkmark")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(OCColor.accentText)
                        .accessibilityHidden(true)
                }
            }
            .background(picked ? OCColor.accent.opacity(0.12) : Color.clear)
        }
        .ocPress()
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private func mergeLabel(_ targets: [OpenClawProfileActivityModel.UserSummaryRow]) -> String {
        guard let target = targets.first(where: { $0.id == mergeTargetId }) else { return "Merge into: Select target…" }
        return "Merge into: \(target.displayName)"
    }

    private func selectedSection(_ selected: OpenClawProfileActivityModel.UserSummaryRow) -> some View {
        let mergeTargets = model.adminUsers.filter { $0.id != selected.id }
        return OCSection("Selected user: \(selected.displayName)") {
            OCRows {
                roleRow(selected)
                emailRow(selected)
                if !mergeTargets.isEmpty { mergeRow(mergeTargets) }
            }
        }
        .confirmationDialog("Merge \"\(selected.displayName)\"?", isPresented: $confirmMerge, titleVisibility: .visible) {
            Button("Merge & Disconnect", role: .destructive) {
                let target = mergeTargetId
                mergeTargetId = ""
                Task { await model.mergeUsers(sourceProfileId: selected.id, targetProfileId: target) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func roleRow(_ selected: OpenClawProfileActivityModel.UserSummaryRow) -> some View {
        let typed = roleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: dp(8)) {
            TextField("Configured role", text: $roleDraft)
                .ocField()
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityLabel("Role")
            Button("Set") { Task { await model.setUserRole(selected.id, role: typed.isEmpty ? nil : typed) } }
                .ocButton()
                .disabled(typed.isEmpty)
            Button("Clear") {
                roleDraft = ""
                Task { await model.setUserRole(selected.id, role: nil) }
            }
            .ocButton(.ghost)
        }
        .profileRowRoom()
    }

    private func emailRow(_ selected: OpenClawProfileActivityModel.UserSummaryRow) -> some View {
        HStack(spacing: dp(8)) {
            TextField("Link email…", text: $emailDraft)
                .ocField()
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .keyboardType(.emailAddress)
                .accessibilityLabel("Email to link")
            Button("Link") {
                let email = emailDraft
                emailDraft = ""
                Task { await model.linkUserEmail(targetProfileId: selected.id, email: email) }
            }
            .ocButton()
            .disabled(emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .profileRowRoom()
    }

    private func mergeRow(_ targets: [OpenClawProfileActivityModel.UserSummaryRow]) -> some View {
        HStack(spacing: dp(8)) {
            Menu {
                Picker("Merge into user", selection: $mergeTargetId) {
                    Text("Select target…").tag("")
                    ForEach(targets) { other in
                        Text("\(other.displayName) (\(other.id))").tag(other.id)
                    }
                }
            } label: {
                OCMenuLabel(text: mergeLabel(targets))
            }
            .accessibilityLabel("Merge into user")
            Spacer(minLength: 0)
            Button("Merge") { confirmMerge = true }
                .ocButton(.danger)
                .disabled(mergeTargetId.isEmpty)
        }
        .profileRowRoom()
    }

    private func identitiesSection(_ selected: OpenClawProfileActivityModel.UserSummaryRow) -> some View {
        OCSection("Channel identities", count: model.adminChannelLinks.count) {
            OCRows {
                ForEach(model.adminChannelLinks) { link in
                    HStack(spacing: dp(8)) {
                        Text("\(link.channelId) / \(link.accountId) / \(link.senderId)")
                            .font(OCLook.mono)
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            Task { await model.unlinkChannelIdentity(profileId: selected.id, row: link) }
                        } label: {
                            Image(systemName: "trash").foregroundStyle(Color.hqRed)
                        }
                        .ocButton(.ghost, iconOnly: true)
                        .accessibilityLabel("Remove \(link.channelId) identity")
                    }
                    .profileRowRoom()
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            Task { await model.unlinkChannelIdentity(profileId: selected.id, row: link) }
                        }
                    }
                }
                HStack(spacing: dp(6)) {
                    identityField("Channel", text: $channelIdDraft)
                    identityField("Account", text: $accountIdDraft)
                    identityField("Sender", text: $senderIdDraft)
                    Button("Link") {
                        let channel = channelIdDraft
                        let account = accountIdDraft
                        let sender = senderIdDraft
                        channelIdDraft = ""
                        senderIdDraft = ""
                        Task { await model.linkChannelIdentity(profileId: selected.id, channelId: channel, accountId: account, senderId: sender) }
                    }
                    .ocButton()
                    .disabled(channelIdDraft.isEmpty || accountIdDraft.isEmpty || senderIdDraft.isEmpty)
                }
                .profileRowRoom()
            }
        }
    }

    private func identityField(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .ocField(mono: true)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .accessibilityLabel(prompt)
    }
}

// MARK: - Pieces of this page

/// A round picture, or the name's first letter on the accent when there is none.
private struct ProfileAvatar: View {
    var image: UIImage?
    var name: String
    var side: CGFloat
    var ring: Bool

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2)
        let letters = words.compactMap { $0.first.map(String.init) }.joined().uppercased()
        return letters.isEmpty ? "?" : letters
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(String(Self.initials(name).prefix(1)))
                    .font(Font.hq(side > 48 ? .title2 : .footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(OCColor.accent.opacity(0.12))
            }
        }
        .frame(width: dp(side), height: dp(side))
        .clipShape(Circle())
        .overlay { if ring { Circle().strokeBorder(OCColor.accent, lineWidth: dp(2)) } }
        .accessibilityHidden(true)
    }
}

/// An account's two letters in a small square.
private struct ProfileBadge: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Font.hqSystem(.caption2, design: .monospaced).weight(.semibold))
            .foregroundStyle(Color.hqLabel2)
            .frame(width: dp(30), height: dp(30))
            .ocCardBack(.small, fill: OCColor.inset)
            .accessibilityHidden(true)
    }
}

/// A state beside a row: a dot and a few grey words.
private struct ProfileStatus: View {
    var text: String
    var tone: OCTone

    var body: some View {
        HStack(spacing: dp(6)) {
            OCDot(tone)
            Text(text).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2).lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A grey note or a red error as a card's row.
private struct ProfileCardLine: View {
    var text: String
    var tone: OCTone

    var body: some View {
        Text(text)
            .font(Font.hq(.footnote))
            .foregroundStyle(tone.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .profileRowRoom()
    }
}

private struct ProfileRedLine: View {
    var text: String

    var body: some View {
        Text(text)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqRed)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A row that opens the rows under it, inside a card.
private struct ProfileFoldHead: View {
    var title: String
    @Binding var isOpen: Bool

    var body: some View {
        Button {
            if HQMotion.reduced { isOpen.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { isOpen.toggle() } }
        } label: {
            HStack(spacing: dp(8)) {
                Image(systemName: "chevron.right")
                    .font(Font.hq(.caption, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
                Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                Spacer(minLength: 0)
            }
            .profileRowRoom()
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityValue(isOpen ? "Open" : "Closed")
    }
}

/// A setting: its name and help line, the control at the right, or under them when `stacked` (a phone).
private struct OCProfilePageRow<Control: View>: View {
    var title: String
    var subtitle: String?
    var stacked: Bool
    @ViewBuilder var control: Control

    var body: some View {
        if stacked {
            VStack(alignment: .leading, spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                control
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .profileRowRoom()
        } else {
            OCRow(title, subtitle: subtitle, trailing: { control })
        }
    }
}

private extension View {
    /// A card row's room, for a row that is not an `OCRow`.
    func profileRowRoom() -> some View {
        padding(.horizontal, dp(16)).padding(.vertical, dp(10))
    }
}
