// OpenClaw-native User Profile, Personal Instructions (multi-user decoupled), Personal & System/Agent GitHub
// OAuth Device Flow (`users.github.*` & `tools.github.*`), Avatar Upload (`users.setAvatar`), Git Co-Author
// Preference (`users.prefs.*`), Model Accounts (`users.listModelAccounts`), Scoped Artifacts (`artifacts.*`),
// and Admin Users & Channel Identities (`users.list`, `users.setRole`, `users.linkEmail`, `users.merge`,
// `users.*ChannelIdentity`).

import Observation
import PhotosUI
import SwiftUI
import UIKit

@MainActor
enum OpenClawProfileActivityScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawProfileActivityModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Profile & Artifacts", identifier: "openclaw.profile.page", OpenClawProfileActivityView(model: model))
        page.retained = [model]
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

    let agentIds: [String]
    var selectedAgentId: String

    // Self Identity (`users.self`, `users.setDisplayName`, `users.setAvatar`)
    var profileId = ""
    var displayName = ""
    var emails: [String] = []
    var effectiveRole = ""
    var hasAvatar = false
    var avatarImage: UIImage?
    var profileUnavailableReason: String?

    // Preferences (`users.prefs.*`)
    var gitCoAuthorEnabled = true
    var prefsSupported = true

    // Personal Instructions (`users.personalFile.*` — decoupled from Display Name!)
    var personalFileAvailable = true
    var personalFileUnavailableNote: String?
    var personalFileText = ""
    var personalFileHash: String?
    var personalFileConflict = false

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

    // Model Accounts (`users.listModelAccounts`)
    var modelAccounts: [ModelAccountRow] = []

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
        var selfProfileJSON: JSONValue?
        do {
            let me = try await client.openClawNativeRequest("users.self", params: .object([:]), timeout: .seconds(15))
            let p = me["profile"] ?? me
            selfProfileJSON = p
            profileId = p["id"]?.string ?? ""
            displayName = p["displayName"]?.string ?? ""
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
        await loadPersonalFile()

        // 4. Personal & System GitHub (`users.github.status` — strict separation!)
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

        // 5. Model Accounts (`users.listModelAccounts`)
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

        // 6. Sessions for Scoped Artifacts picker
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

    func loadPersonalFile() async {
        personalFileConflict = false
        do {
            let pf = try await client.openClawNativeRequest("users.personalFile.get", params: .object([
                "agentId": .string(selectedAgentId),
            ]), timeout: .seconds(15))
            personalFileAvailable = true
            personalFileUnavailableNote = nil
            personalFileText = pf["content"]?.string ?? ""
            personalFileHash = RosterText.trimmed(pf["hash"])
        } catch {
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
        guard personalFileAvailable else { return }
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
                "content": .string(personalFileText),
                "expectedHash": expected.map(JSONValue.string) ?? .null,
            ]), timeout: .seconds(15))
            personalFileHash = RosterText.trimmed(res["hash"])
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
                      let resolved = URL(string: rawUrl, relativeTo: account.baseURL)?.absoluteURL {
                var req = URLRequest(url: resolved)
                req.timeoutInterval = 25
                if OpenClawDashboardsSupport.sameOrigin(resolved, account.baseURL) {
                    for (k, v) in client.openClawHTTPHeaders { req.setValue(v, forHTTPHeaderField: k) }
                }
                let (data, resp) = try await URLSession.shared.data(for: req)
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
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var confirmDisconnectGH = false

    var body: some View {
        List {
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

            identitySection
            personalInstructionsSection
            personalGitHubSection
            if model.isAdmin {
                systemGitHubSection
            }
            if !model.modelAccounts.isEmpty {
                modelAccountsSection
            }
            artifactsSection
            if model.isAdmin {
                Section {
                    Button {
                        model.showAdminUsersSheet = true
                        Task { await model.loadAdminUsers() }
                    } label: {
                        Label("Manage Users & Channel Identities", systemImage: "person.2.badge.gearshape")
                    }
                } header: { HQSectionLabel { Text("Gateway Administration") } }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onDisappear { model.cancelDeviceFlow() }
        .onOpenClawEvents(client: model.client, matching: ["users.prefs.changed"]) { _ in
            await model.load()
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    await model.uploadAvatar(imageData: data)
                }
            }
        }
        .confirmationDialog("Disconnect Personal GitHub?", isPresented: $confirmDisconnectGH, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { Task { await model.disconnectPersonalGitHub() } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $model.showAdminUsersSheet) {
            OpenClawAdminUsersSheet(model: model)
        }
        .sheet(isPresented: $model.showArtifactPreview) {
            NavigationStack {
                Group {
                    if let img = model.previewArtifactImage {
                        ScrollView([.horizontal, .vertical]) {
                            Image(uiImage: img).resizable().scaledToFit().padding(16)
                        }
                    }
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(model.previewArtifactTitle)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.showArtifactPreview = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var identitySection: some View {
        Section {
            if let unavail = model.profileUnavailableReason {
                Text(unavail).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            } else {
                HStack(spacing: 12) {
                    if let img = model.avatarImage {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .font(Font.hq(.largeTitle))
                            .foregroundStyle(Color.hqTint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.displayName.isEmpty ? model.profileId : model.displayName)
                            .font(Font.hq(.body).weight(.semibold))
                        if !model.effectiveRole.isEmpty {
                            Text("Role: \(model.effectiveRole)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    Spacer()
                    if model.canWrite && !model.profileId.isEmpty {
                        PhotosPicker(selection: $selectedPhoto, matching: .images) {
                            Text("Avatar").font(Font.hq(.caption))
                        }
                        .buttonStyle(.bordered)
                    }
                }

                TextField("Display Name", text: $model.displayName).font(Font.hq(.body))
                Button(model.busy ? "Saving…" : "Save Display Name") {
                    Task { await model.saveDisplayName() }
                }
                .disabled(model.busy || !model.canWrite || model.profileId.isEmpty)

                if !model.emails.isEmpty {
                    LabeledContent("Emails", value: model.emails.joined(separator: ", "))
                }
                if model.prefsSupported {
                    Toggle("Git Co-Author Credit", isOn: Binding(
                        get: { model.gitCoAuthorEnabled },
                        set: { next in Task { await model.setGitCoAuthor(next) } }
                    ))
                    .disabled(!model.canWrite)
                }
                if let scopes = model.handshake?.grantedScopes, !scopes.isEmpty {
                    LabeledContent("Granted Scopes", value: scopes.sorted().joined(separator: ", "))
                        .font(Font.hq(.caption))
                }
            }
        } header: { HQSectionLabel { Text("Your OpenClaw Profile") } }
    }

    @ViewBuilder
    private var personalInstructionsSection: some View {
        Section {
            if !model.personalFileAvailable {
                Text(model.personalFileUnavailableNote ?? "Personal instructions are unavailable on this gateway.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                if model.agentIds.count > 1 {
                    Picker("Agent", selection: $model.selectedAgentId) {
                        ForEach(model.agentIds, id: \.self) { id in Text(id).tag(id) }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in
                        Task { await model.loadPersonalFile() }
                    }
                }
                if model.personalFileConflict {
                    HStack(spacing: 12) {
                        Button("Reload Latest") { Task { await model.loadPersonalFile() } }
                            .buttonStyle(.bordered)
                        Button("Overwrite", role: .destructive) { Task { await model.savePersonalFile(forceOverwrite: true) } }
                            .buttonStyle(.borderedProminent)
                    }
                }
                TextEditor(text: $model.personalFileText)
                    .font(Font.hq(.footnote))
                    .frame(minHeight: 130)
                HStack {
                    Text("\(model.personalFileText.count) / \(OpenClawProfileSupport.personalFileMaxLength)")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(model.personalFileText.count > OpenClawProfileSupport.personalFileMaxLength ? Color.hqRed : Color.hqLabel3)
                    Spacer()
                    Button(model.busy ? "Saving…" : "Save Instructions") {
                        Task { await model.savePersonalFile() }
                    }
                    .disabled(model.busy || model.personalFileText.count > OpenClawProfileSupport.personalFileMaxLength)
                }
            }
        } header: { HQSectionLabel { Text("Personal Instructions") } }
    }

    @ViewBuilder
    private var personalGitHubSection: some View {
        Section {
            if model.personalGitHub.connected {
                if let login = model.personalGitHub.login, !login.isEmpty {
                    LabeledContent("Personal Account", value: "@\(login)")
                } else {
                    LabeledContent("Personal Account", value: "Connected")
                }
                LabeledContent("Refresh State", value: model.personalGitHub.refreshState)
                if let url = model.personalGitHub.profileUrl {
                    Button("View GitHub Profile") { model.openExternalURL(url) }
                        .font(Font.hq(.caption))
                }
                Button("Disconnect Personal GitHub", role: .destructive) {
                    confirmDisconnectGH = true
                }
                .disabled(model.busy)
            } else if model.personalGitHub.state == "unavailable" {
                Text("Personal GitHub connections are unavailable on this gateway.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                Text("No personal GitHub account connected.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                Button("Connect Personal GitHub (Device Code)") {
                    Task { await model.startPersonalGitHubAuth() }
                }
                .disabled(model.busy)
            }

            if let flow = model.activeDeviceFlow, flow.scope == "personal" {
                deviceFlowCard(flow)
            }
        } header: { HQSectionLabel { Text("Your Personal GitHub") } }
    }

    @ViewBuilder
    private var systemGitHubSection: some View {
        Section {
            if let sys = model.systemGitHub {
                LabeledContent("System Account", value: sys.login.map { "@\($0)" } ?? "Not configured")
                LabeledContent("Source", value: "\(sys.source) (\(sys.credentialKind))")
                LabeledContent("State", value: "\(sys.credentialState) · \(sys.refreshState)")
            }
            Picker("Configure Scope", selection: $model.toolsGitHubScope) {
                Text("System Default").tag("system")
                Text("Agent (\(model.selectedAgentId))").tag("agent")
            }
            .onChange(of: model.toolsGitHubScope) { _, _ in
                Task { await model.loadToolsGitHubStatus() }
            }
            if let eff = model.toolsGitHubEffectiveLabel {
                LabeledContent("Effective (\(model.toolsGitHubScope))", value: eff)
            }
            Button("Authorize via GitHub Device Code") {
                Task { await model.startToolsGitHubAuth() }
            }
            .disabled(model.busy)
            if let flow = model.activeDeviceFlow, flow.scope != "personal" {
                deviceFlowCard(flow)
            }
            TextField("Managed PAT Secret Name", text: $model.toolsGitHubPATSecret)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            HStack(spacing: 12) {
                Button("Use Managed Secret") { Task { await model.configureToolsGitHub(mode: "managed") } }
                    .disabled(model.busy || model.toolsGitHubPATSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Button("Inherit Default") { Task { await model.configureToolsGitHub(mode: "inherit") } }
                    .disabled(model.busy)
            }
            .font(Font.hq(.caption))
        } header: { HQSectionLabel { Text("Gateway & Agent GitHub (Admin)") } }
    }

    private func deviceFlowCard(_ flow: OpenClawProfileActivityModel.DeviceAuthFlow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Enter code on GitHub:").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            HStack {
                Text(flow.userCode).font(Font.hqSystem(.title3, design: .monospaced).weight(.bold))
                Spacer()
                Button("Copy") { UIPasteboard.general.string = flow.userCode }.buttonStyle(.bordered)
                Button("Open GitHub") { model.openExternalURL(flow.verificationUri) }.buttonStyle(.borderedProminent)
            }
            HStack {
                ProgressView().scaleEffect(0.8)
                Text("Waiting for GitHub authorization…").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                Spacer()
                Button("Cancel", role: .destructive) { model.cancelDeviceFlow() }.font(Font.hq(.caption))
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var modelAccountsSection: some View {
        Section {
            ForEach(model.modelAccounts) { acct in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(acct.label).font(Font.hq(.body).weight(acct.selected ? .semibold : .regular))
                        Text("\(acct.provider) · \(acct.authType)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                    Spacer()
                    if acct.selected {
                        Button("Auto") { Task { await model.unlinkModelAccount(provider: acct.provider) } }
                            .font(Font.hq(.caption)).buttonStyle(.bordered)
                    } else {
                        Button("Use") { Task { await model.selectModelAccount(acct) } }
                            .font(Font.hq(.caption)).buttonStyle(.borderedProminent)
                    }
                }
            }
        } header: { HQSectionLabel { Text("Model Accounts") } }
    }

    @ViewBuilder
    private var artifactsSection: some View {
        Section {
            if !model.sessionChoices.isEmpty {
                Picker("Session", selection: $model.selectedArtifactSessionKey) {
                    Text("Select a session…").tag("")
                    ForEach(model.sessionChoices, id: \.key) { item in
                        Text("\(item.label) (\(item.agentId))").tag(item.key)
                    }
                }
                .onChange(of: model.selectedArtifactSessionKey) { _, _ in
                    Task { await model.loadArtifacts() }
                }
            }
            TextField("Run ID (optional)", text: $model.artifactRunId)
                .font(Font.hqSystem(.footnote, design: .monospaced))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { Task { await model.loadArtifacts() } }

            if model.selectedArtifactSessionKey.isEmpty && model.artifactRunId.isEmpty {
                Text("Select a session or enter a Run ID to view artifacts.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else if model.artifacts.isEmpty {
                Text("No generated artifacts recorded for this session.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.artifacts) { art in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(art.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                            Text(art.mimeType ?? art.type).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        Spacer()
                        Button("Download") { Task { await model.downloadArtifact(art) } }
                            .font(Font.hq(.caption))
                            .buttonStyle(.bordered)
                            .disabled(model.busy)
                    }
                }
            }
        } header: { HQSectionLabel { Text("Session Artifacts (\(model.artifacts.count))") } }
    }
}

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
            List {
                Section("Users (\(model.adminUsers.count))") {
                    if model.adminUsers.isEmpty {
                        Text("No user profiles returned.").foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.adminUsers) { u in
                            Button {
                                model.selectedAdminUser = u
                                roleDraft = u.role
                                mergeTargetId = ""
                                Task { await model.loadChannelIdentities(for: u.id) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(u.displayName).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        Text("\(u.id) · \(u.role)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                    Spacer()
                                    if model.selectedAdminUser?.id == u.id {
                                        Image(systemName: "checkmark").foregroundStyle(Color.hqTint)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if let selected = model.selectedAdminUser {
                    Section("Selected User: \(selected.displayName)") {
                        HStack {
                            TextField("Configured role (gateway.roles.definitions)", text: $roleDraft)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Set") {
                                let r = roleDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                Task { await model.setUserRole(selected.id, role: r.isEmpty ? nil : r) }
                            }
                            .disabled(roleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            Button("Clear") {
                                roleDraft = ""
                                Task { await model.setUserRole(selected.id, role: nil) }
                            }
                            .font(Font.hq(.caption))
                        }
                        HStack {
                            TextField("Link email…", text: $emailDraft)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button("Link") {
                                let e = emailDraft
                                emailDraft = ""
                                Task { await model.linkUserEmail(targetProfileId: selected.id, email: e) }
                            }
                            .disabled(emailDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        let mergeTargets = model.adminUsers.filter { $0.id != selected.id }
                        if !mergeTargets.isEmpty {
                            Picker("Merge Into User", selection: $mergeTargetId) {
                                Text("Select target…").tag("")
                                ForEach(mergeTargets) { other in
                                    Text("\(other.displayName) (\(other.id))").tag(other.id)
                                }
                            }
                            Button("Merge Profile Into Target", role: .destructive) {
                                confirmMerge = true
                            }
                            .disabled(mergeTargetId.isEmpty)
                            .confirmationDialog("Merge \"\(selected.displayName)\"?", isPresented: $confirmMerge, titleVisibility: .visible) {
                                Button("Merge & Disconnect", role: .destructive) {
                                    let target = mergeTargetId
                                    mergeTargetId = ""
                                    Task { await model.mergeUsers(sourceProfileId: selected.id, targetProfileId: target) }
                                }
                                Button("Cancel", role: .cancel) {}
                            }
                        }
                    }

                    Section("Channel Identities (\(model.adminChannelLinks.count))") {
                        ForEach(model.adminChannelLinks) { link in
                            HStack {
                                Text("\(link.channelId) / \(link.accountId) / \(link.senderId)")
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                Spacer()
                                Button(role: .destructive) {
                                    Task { await model.unlinkChannelIdentity(profileId: selected.id, row: link) }
                                } label: {
                                    Image(systemName: "trash").foregroundStyle(Color.hqRed)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        TextField("Channel ID (e.g. telegram)", text: $channelIdDraft).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField("Account ID", text: $accountIdDraft).autocorrectionDisabled().textInputAutocapitalization(.never)
                        TextField("Sender ID", text: $senderIdDraft).autocorrectionDisabled().textInputAutocapitalization(.never)
                        Button("Link Channel Identity") {
                            let c = channelIdDraft; let a = accountIdDraft; let s = senderIdDraft
                            channelIdDraft = ""; senderIdDraft = ""
                            Task { await model.linkChannelIdentity(profileId: selected.id, channelId: c, accountId: a, senderId: s) }
                        }
                        .disabled(channelIdDraft.isEmpty || accountIdDraft.isEmpty || senderIdDraft.isEmpty)
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Users & Identities")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
