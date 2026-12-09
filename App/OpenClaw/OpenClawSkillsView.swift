// OpenClaw-native Skills & Tools hub: Installed skills (`skills.status`, `skills.update`, `skills.install`,
// `skills.securityVerdicts`, `skills.skillCard`, read-only `skills.curator.status`), ClawHub discovery
// (`skills.search`, `skills.detail`, `skills.install {source:"clawhub"}`), Skill Library (`skills.library.*`),
// embedded Workshop proposals, and Tools catalog (`tools.catalog`, `tools.effective`).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSkillsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, agentId: String? = nil) -> UIViewController {
        let model = OpenClawSkillsModel(client: client, account: account, agentId: agentId)
        let page = MorePageController(title: "Skills & Tools", identifier: "openclaw.skills.page", OpenClawSkillsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSkillsModel {
    enum Tab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case discover = "ClawHub"
        case library = "Library"
        case workshop = "Workshop"
        case tools = "Tools"
        var id: String { rawValue }
    }

    enum InstalledFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case ready = "Ready"
        case needsSetup = "Needs Setup"
        case disabled = "Disabled"
        var id: String { rawValue }
    }

    typealias InstallOption = OpenClawSkillsSupport.InstallOption
    typealias HubItem = OpenClawSkillsSupport.HubItem

    struct ProposalRow: Identifiable, Hashable {
        var id: String
        var title: String
        var skillName: String
        var kind: String
        var status: String
        var scanState: String
        var revisionHash: String?
        var degradedState: String?
    }

    struct LibraryRow: Identifiable, Hashable {
        var id: String
        var slug: String
        var ownerLabel: String
        var description: String
        var revision: String
        var shared: Bool
        var enabled: Bool
        var canEdit: Bool
    }

    struct SecurityVerdict: Equatable {
        var decision: String
        var securityStatus: String?
        var securityPassed: Bool?
        var reasons: [String]
        var auditUrl: String?
    }

    struct SkillItem: Identifiable, Hashable {
        var id: String
        var skillKey: String
        var name: String
        var description: String
        var emoji: String?
        var source: String
        var filePath: String?
        var homepage: String?
        var enabled: Bool
        var eligible: Bool
        var always: Bool
        var blockedByAllowlist: Bool
        var blockedByAgentFilter: Bool
        var platformIncompatible: Bool
        var primaryEnv: String?
        var missing: OpenClawSkillsSupport.MissingRequirements
        var allInstallOptions: [InstallOption]
        var clawhubSlug: String?
        var clawhubVersion: String?
        var clawhubStatus: String?
        var hasSkillCard: Bool

        var matchingInstallOptions: [InstallOption] {
            OpenClawSkillsSupport.matchingInstallOptions(allInstallOptions, missing: missing)
        }
    }

    struct ClawHubDetail: Identifiable {
        var id: String { installRef }
        var installRef: String
        var slug: String
        var displayName: String
        var summary: String
        var ownerHandle: String?
        var latestVersion: String?
        var changelog: String?
        var securitySummary: String?
        var warnings: [String]
    }

    struct LibraryFileDraft: Identifiable, Hashable {
        var id: String { path }
        var path: String
        var content: String
        var executable: Bool
        var isExistingUnchanged: Bool
    }

    struct LibraryDetail: Identifiable {
        var id: String { skillId }
        var skillId: String
        var slug: String
        var revision: String
        var shared: Bool
        var enabled: Bool
        var canEdit: Bool
        var content: String
        var files: [LibraryFileDraft]
        var revisions: [String]
    }

    struct ToolParam: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var type: String?
        var required: Bool
        var description: String?
    }

    struct ToolGroup: Identifiable, Hashable {
        var id: String
        var label: String
        var source: String
        var pluginId: String?
        var tools: [ToolItem]
    }

    struct ToolItem: Identifiable, Hashable {
        var id: String
        var label: String
        var description: String
        var fullDescription: String?
        var risk: String?
        var optional: Bool
        var tags: [String]
        var deniedBySession: Bool
        var parameters: [ToolParam]
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored let authBrowser = OpenClawAuthBrowser()

    var selectedAgentId: String
    var availableAgentIds: [String] = []

    var tab: Tab = .installed
    var installedFilter: InstalledFilter = .all
    var installedSearch = ""

    var skills: [SkillItem] = []
    var securityVerdictsBySlug: [String: SecurityVerdict] = [:]
    var curatorCountsSummary: String?
    var hubResults: [HubItem] = []
    var proposals: [ProposalRow] = []

    // Library
    var libraryScope = "all" // all | mine | team
    var libraryEntries: [LibraryRow] = []
    var libraryDefaultNotice: String?
    var librarySessionKey = ""
    var pinnedLibraryIds: Set<String> = []

    // Tools (`tools.catalog` & `tools.effective`)
    var toolProfiles: [String] = []
    var toolGroups: [ToolGroup] = []
    var effectiveSessionChoices: [(key: String, label: String)] = []
    var selectedEffectiveSessionKey = ""
    var effectiveToolNotices: [String] = []

    var searchQuery = ""
    var loading = false
    var searchingHub = false
    var busyKey: String?
    var errorMessage: String?
    var noticeMessage: String?

    // Sheets
    var detailSkill: SkillItem?
    var detailSkillCardMarkdown: String?
    var detailClawHub: ClawHubDetail?
    var editingLibraryDetail: LibraryDetail?
    var showCreateLibrarySheet = false
    var newLibrarySlug = ""
    var newLibraryContent = "# My Skill\n\nDescribe when and how the agent should use this skill.\n"

    init(client: any GatewayClient, account: GatewayAccount, agentId: String? = nil) {
        self.client = client
        self.account = account
        self.selectedAgentId = agentId ?? ""
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "skills.update")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "skills.library.save")
    }

    var filteredSkills: [SkillItem] {
        let q = installedSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return skills.filter { s in
            switch installedFilter {
            case .all: break
            case .ready: if !s.enabled || !s.eligible { return false }
            case .needsSetup: if !s.enabled || s.eligible { return false }
            case .disabled: if s.enabled { return false }
            }
            if !q.isEmpty {
                let hay = "\(s.name) \(s.skillKey) \(s.description) \(s.source)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    // MARK: Load All

    func loadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        if availableAgentIds.isEmpty,
           let agents = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            availableAgentIds = (agents["agents"]?.array ?? []).compactMap { RosterText.trimmed($0["id"]) }
        }

        var params: [String: JSONValue] = [:]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }

        do {
            let status = try await client.openClawNativeRequest("skills.status", params: .object(params), timeout: .seconds(20))
            parseSkills(status)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        // Security verdicts (`skills.securityVerdicts`)
        if let verdicts = try? await client.openClawNativeRequest("skills.securityVerdicts", params: .object(params), timeout: .seconds(15)) {
            var map: [String: SecurityVerdict] = [:]
            for item in verdicts["items"]?.array ?? [] {
                guard let slug = RosterText.trimmed(item["slug"]) ?? RosterText.trimmed(item["requestedSlug"]) else { continue }
                map[slug] = SecurityVerdict(
                    decision: item["decision"]?.string ?? "unknown",
                    securityStatus: RosterText.trimmed(item["securityStatus"]),
                    securityPassed: item["securityPassed"]?.bool,
                    reasons: (item["reasons"]?.array ?? []).compactMap(\.string),
                    auditUrl: RosterText.trimmed(item["securityAuditUrl"]) ?? RosterText.trimmed(item["skillUrl"])
                )
            }
            securityVerdictsBySlug = map
        }

        // Read-only Curator telemetry (NO retired pin/unpin/restore!)
        if let cur = try? await client.openClawNativeRequest("skills.curator.status", params: .object([:]), timeout: .seconds(10)),
           let counts = cur["counts"]?.object {
            let active = counts["active"]?.int ?? 0
            let stale = counts["stale"]?.int ?? 0
            let archived = counts["archived"]?.int ?? 0
            let overlaps = cur["overlaps"]?.array?.count ?? 0
            curatorCountsSummary = "Curator: \(active) active · \(stale) stale · \(archived) archived" + (overlaps > 0 ? " · \(overlaps) overlap(s)" : "")
        }

        await loadLibrary()
        await loadProposals()
        await loadTools()
    }

    func loadLibrary() async {
        var params: [String: JSONValue] = ["scope": .string(libraryScope)]
        if !librarySessionKey.isEmpty { params["sessionKey"] = .string(librarySessionKey) }
        do {
            let lib = try await client.openClawNativeRequest("skills.library.list", params: .object(params), timeout: .seconds(15))
            libraryDefaultNotice = RosterText.trimmed(lib["defaultSelectionNotice"])
            pinnedLibraryIds = Set((lib["session"]?["selections"]?.array ?? []).compactMap { $0["skillId"]?.string })
            libraryEntries = (lib["entries"]?.array ?? []).compactMap { e in
                guard let id = RosterText.trimmed(e["skillId"]) else { return nil }
                if e["removed"]?.bool == true { return nil }
                // Display `slug` (NOT internal command ID `name` `s_<slug>_<20hex>`!)
                let slug = RosterText.trimmed(e["slug"]) ?? id
                return LibraryRow(
                    id: id,
                    slug: slug,
                    ownerLabel: RosterText.trimmed(e["ownerLabel"]) ?? "",
                    description: e["description"]?.string ?? "",
                    revision: e["revision"]?.string ?? "",
                    shared: e["shared"]?.bool ?? false,
                    enabled: e["enabled"]?.bool ?? true,
                    canEdit: e["canEdit"]?.bool ?? false
                )
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            errorMessage = OpenClawErrors.message(for: err)
        } catch {}
    }

    func loadProposals() async {
        var params: [String: JSONValue] = [:]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            let prop = try await client.openClawNativeRequest("skills.proposals.list", params: .object(params), timeout: .seconds(15))
            proposals = (prop["proposals"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return ProposalRow(
                    id: id,
                    title: RosterText.trimmed(p["title"]) ?? RosterText.trimmed(p["skillName"]) ?? id,
                    skillName: p["skillName"]?.string ?? "",
                    kind: p["kind"]?.string ?? "update",
                    status: p["status"]?.string ?? "pending",
                    scanState: p["scanState"]?.string ?? "pending",
                    revisionHash: RosterText.trimmed(p["revisionHash"]),
                    degradedState: RosterText.trimmed(p["degradedState"])
                )
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            errorMessage = OpenClawErrors.message(for: err)
        } catch {}
    }

    func loadTools() async {
        if effectiveSessionChoices.isEmpty,
           let sl = try? await client.openClawNativeRequest("sessions.list", params: .object(["rowMode": .string("compact"), "limit": .number(30)]), timeout: .seconds(10)) {
            effectiveSessionChoices = (sl["sessions"]?.array ?? []).compactMap { s in
                guard let k = RosterText.trimmed(s["key"]) ?? RosterText.trimmed(s["sessionKey"]) else { return nil }
                return (key: k, label: RosterText.trimmed(s["label"]) ?? RosterText.trimmed(s["derivedTitle"]) ?? k)
            }
        }

        effectiveToolNotices = []
        if !selectedEffectiveSessionKey.isEmpty {
            var p: [String: JSONValue] = ["sessionKey": .string(selectedEffectiveSessionKey)]
            if !selectedAgentId.isEmpty { p["agentId"] = .string(selectedAgentId) }
            do {
                let eff = try await client.openClawNativeRequest("tools.effective", params: .object(p), timeout: .seconds(20))
                effectiveToolNotices = (eff["notices"]?.array ?? []).compactMap { $0.string ?? RosterText.trimmed($0["message"]) }
                parseTools(eff)
                return
            } catch {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }

        var params: [String: JSONValue] = ["includePlugins": .bool(true)]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            let tools = try await client.openClawNativeRequest("tools.catalog", params: .object(params), timeout: .seconds(20))
            toolProfiles = (tools["profiles"]?.array ?? []).compactMap { RosterText.trimmed($0["label"]) ?? RosterText.trimmed($0["id"]) }
            parseTools(tools)
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            errorMessage = OpenClawErrors.message(for: err)
        } catch {}
    }

    // MARK: Skill Mutations & Detail

    func openSkillDetail(_ skill: SkillItem) {
        detailSkill = skill
        detailSkillCardMarkdown = nil
        if skill.hasSkillCard {
            Task { await loadSkillCard(for: skill) }
        }
    }

    func loadSkillCard(for skill: SkillItem) async {
        var params: [String: JSONValue] = ["skillKey": .string(skill.skillKey)]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        if let res = try? await client.openClawNativeRequest("skills.skillCard", params: .object(params), timeout: .seconds(15)) {
            detailSkillCardMarkdown = res["content"]?.string
        }
    }

    func toggle(_ skill: SkillItem, enabled: Bool) async {
        busyKey = skill.skillKey
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        let params = OpenClawSkillsSupport.buildConfigUpdateParams(skillKey: skill.skillKey, enabled: enabled)
        do {
            _ = try await client.openClawNativeRequest("skills.update", params: params, timeout: .seconds(20))
            if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
                skills[idx].enabled = enabled
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveSkillConfig(for skill: SkillItem, apiKey: String?, env: [String: String]?) async {
        busyKey = skill.skillKey
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        let params = OpenClawSkillsSupport.buildConfigUpdateParams(skillKey: skill.skillKey, apiKey: apiKey, env: env)
        do {
            _ = try await client.openClawNativeRequest("skills.update", params: params, timeout: .seconds(20))
            if apiKey == "" {
                noticeMessage = "Removed stored API key for \(skill.name)."
            } else {
                noticeMessage = "Updated configuration for \(skill.name)."
            }
            await loadAll()
            if let refreshed = skills.first(where: { $0.id == skill.id }) { detailSkill = refreshed }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runLocalInstall(skill: SkillItem, option: InstallOption) async {
        busyKey = skill.skillKey
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = [
            "name": .string(skill.name),
            "installId": .string(option.id),
            "timeoutMs": .number(90_000),
        ]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            let res = try await client.openClawNativeRequest("skills.install", params: .object(params), timeout: .seconds(95))
            noticeMessage = res["message"]?.string ?? "Installed \(skill.name)."
            await loadAll()
        } catch let err as RPCError where err.isTimeout {
            noticeMessage = "Install for \(skill.name) is still running on the gateway. Pull to refresh shortly."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func updateClawHubSkills(slug: String? = nil, all: Bool = false) async {
        busyKey = slug ?? "__update_all__"
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        guard let params = OpenClawSkillsSupport.buildClawHubUpdateParams(
            agentId: selectedAgentId.isEmpty ? nil : selectedAgentId,
            slug: slug,
            all: all
        ) else {
            errorMessage = "Specify a skill slug or choose Update All."
            return
        }
        do {
            _ = try await client.openClawNativeRequest("skills.update", params: params, timeout: .seconds(90))
            noticeMessage = all ? "Updated ClawHub skills." : "Updated \(slug ?? "skill")."
            await loadAll()
        } catch let err as RPCError where err.isTimeout {
            noticeMessage = "ClawHub update is still running on the gateway. Pull to refresh shortly."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: ClawHub Discovery & Detail

    func searchHub() async {
        searchingHub = true
        errorMessage = nil
        defer { searchingHub = false }
        var params: [String: JSONValue] = ["limit": .number(30)]
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(q) }
        do {
            let res = try await client.openClawNativeRequest("skills.search", params: .object(params), timeout: .seconds(20))
            hubResults = OpenClawSkillsSupport.parseHubResults(res["results"]?.array ?? [])
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func inspectClawHubItem(_ item: HubItem) async {
        guard item.canFetchDetail else {
            noticeMessage = "External or install-only skills do not provide a ClawHub detail card; use Install directly."
            return
        }
        busyKey = item.installRef
        errorMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = ["slug": .string(item.installRef)]
        if let v = item.version, !v.isEmpty { params["version"] = .string(v) }
        do {
            let res = try await client.openClawNativeRequest("skills.detail", params: .object(params), timeout: .seconds(20))
            let skillObj = res["skill"]
            let secStatus = RosterText.trimmed(res["security"]?["status"]) ?? RosterText.trimmed(res["moderation"]?["status"])
            detailClawHub = ClawHubDetail(
                installRef: RosterText.trimmed(res["installRef"]) ?? item.installRef,
                slug: item.slug,
                displayName: RosterText.trimmed(skillObj?["displayName"]) ?? item.displayName,
                summary: RosterText.trimmed(skillObj?["summary"]) ?? item.summary,
                ownerHandle: RosterText.trimmed(res["owner"]?["handle"]) ?? item.ownerHandle,
                latestVersion: RosterText.trimmed(res["latestVersion"]?["version"]) ?? item.version,
                changelog: RosterText.trimmed(res["latestVersion"]?["changelog"]) ?? RosterText.trimmed(res["selectedRelease"]?["changelog"]),
                securitySummary: secStatus,
                warnings: (res["warnings"]?.array ?? []).compactMap(\.string)
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func installFromClawHub(_ item: HubItem) async {
        busyKey = item.installRef
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        let params = OpenClawSkillsSupport.buildClawHubInstallParams(
            installRef: item.installRef,
            version: item.version,
            agentId: selectedAgentId.isEmpty ? nil : selectedAgentId,
            timeoutMs: 90_000
        )
        do {
            let res = try await client.openClawNativeRequest("skills.install", params: params, timeout: .seconds(95))
            noticeMessage = res["message"]?.string ?? "Installed \(item.displayName)."
            detailClawHub = nil
            await loadAll()
        } catch let err as RPCError where err.isTimeout {
            noticeMessage = "Installing \(item.displayName) is still running on the gateway. Pull to refresh shortly."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func importClawHubToLibrary(installRef: String, slug: String, version: String?) async {
        let cleanSlug = slug.lowercased().replacingOccurrences(of: "[^a-z0-9-]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard OpenClawSkillsSupport.isValidLibrarySlug(cleanSlug) else {
            errorMessage = "Invalid Skill Library slug \"\(cleanSlug)\"."
            return
        }
        busyKey = installRef
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        var src: [String: JSONValue] = ["kind": .string("clawhub"), "slug": .string(installRef)]
        if let version, !version.isEmpty { src["version"] = .string(version) }
        do {
            _ = try await client.openClawNativeRequest("skills.library.import", params: .object([
                "slug": .string(cleanSlug),
                "source": .object(src),
            ]), timeout: .seconds(45))
            noticeMessage = "Imported \"\(cleanSlug)\" into Skill Library."
            detailClawHub = nil
            await loadLibrary()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Skill Library CRUD & Activation

    func openLibraryEntry(_ row: LibraryRow) async {
        busyKey = row.id
        errorMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = ["skillId": .string(row.id)]
        if !librarySessionKey.isEmpty { params["sessionKey"] = .string(librarySessionKey) }
        do {
            let res = try await client.openClawNativeRequest("skills.library.read", params: .object(params), timeout: .seconds(15))
            let entry = res["entry"]
            let files: [LibraryFileDraft] = (res["files"]?.array ?? []).compactMap { f in
                guard let path = RosterText.trimmed(f["path"]) else { return nil }
                return LibraryFileDraft(
                    path: path,
                    content: f["content"]?.string ?? "",
                    executable: f["executable"]?.bool ?? false,
                    isExistingUnchanged: true
                )
            }
            let revs = (res["revisions"]?.array ?? []).compactMap { RosterText.trimmed($0["revision"]) }
            editingLibraryDetail = LibraryDetail(
                skillId: row.id,
                slug: RosterText.trimmed(entry?["slug"]) ?? row.slug,
                revision: RosterText.trimmed(entry?["revision"]) ?? row.revision,
                shared: entry?["shared"]?.bool ?? row.shared,
                enabled: entry?["enabled"]?.bool ?? row.enabled,
                canEdit: entry?["canEdit"]?.bool ?? row.canEdit,
                content: res["content"]?.string ?? "",
                files: files,
                revisions: revs
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func createLibrarySkill() async {
        let slug = newLibrarySlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let content = newLibraryContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OpenClawSkillsSupport.isValidLibrarySlug(slug), !content.isEmpty else {
            errorMessage = "Slug must match [a-z0-9][a-z0-9-]{0,62} and content must not be empty."
            return
        }
        busyKey = "__lib_create__"
        errorMessage = nil
        defer { busyKey = nil }
        do {
            _ = try await client.openClawNativeRequest("skills.library.save", params: .object([
                "expectedRevision": .null,
                "slug": .string(slug),
                "content": .string(content),
            ]), timeout: .seconds(25))
            showCreateLibrarySheet = false
            newLibrarySlug = ""
            noticeMessage = "Created library skill \"\(slug)\"."
            await loadLibrary()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveLibrarySkill(_ detail: LibraryDetail) async {
        busyKey = detail.skillId
        errorMessage = nil
        defer { busyKey = nil }
        let retained = detail.files.filter(\.isExistingUnchanged).map(\.path)
        let changedFiles: [JSONValue] = detail.files.filter { !$0.isExistingUnchanged }.map { f in
            .object([
                "path": .string(f.path),
                "content": .string(f.content),
                "encoding": .string("utf8"),
                "executable": .bool(f.executable),
            ])
        }
        var params: [String: JSONValue] = [
            "skillId": .string(detail.skillId),
            "expectedRevision": .string(detail.revision),
            "slug": .string(detail.slug),
            "content": .string(detail.content),
        ]
        if !retained.isEmpty { params["retainFiles"] = .array(retained.map(JSONValue.string)) }
        if !changedFiles.isEmpty { params["files"] = .array(changedFiles) }
        do {
            _ = try await client.openClawNativeRequest("skills.library.save", params: .object(params), timeout: .seconds(25))
            editingLibraryDetail = nil
            noticeMessage = "Saved library skill \"\(detail.slug)\"."
            await loadLibrary()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func mutateLibrarySkill(skillId: String, expectedRevision: String, action: String, targetRevision: String? = nil) async {
        busyKey = skillId
        errorMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = [
            "skillId": .string(skillId),
            "expectedRevision": .string(expectedRevision),
            "action": .string(action),
        ]
        if let targetRevision, !targetRevision.isEmpty {
            params["revision"] = .string(targetRevision)
        }
        do {
            _ = try await client.openClawNativeRequest("skills.library.mutate", params: .object(params), timeout: .seconds(20))
            editingLibraryDetail = nil
            noticeMessage = "Completed library action: \(action)."
            await loadLibrary()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func toggleSessionPin(row: LibraryRow) async {
        guard !librarySessionKey.isEmpty else { return }
        busyKey = row.id
        errorMessage = nil
        defer { busyKey = nil }
        let isPinned = pinnedLibraryIds.contains(row.id)
        var params: [String: JSONValue] = [
            "sessionKey": .string(librarySessionKey),
            "action": .string(isPinned ? "detach" : "attach"),
            "skillId": .string(row.id),
        ]
        if !isPinned && !row.revision.isEmpty { params["revision"] = .string(row.revision) }
        do {
            _ = try await client.openClawNativeRequest("skills.library.activate", params: .object(params), timeout: .seconds(15))
            noticeMessage = isPinned ? "Detached \(row.slug) from session." : "Attached \(row.slug) to session (next turn)."
            await loadLibrary()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Embedded Workshop Actions (Strictly Guards Required `expectedRevisionHash`)

    func proposalAction(_ prop: ProposalRow, method: String, label: String) async {
        guard prop.degradedState == nil else {
            errorMessage = "Proposal draft file is missing; inspect in Skill Workshop."
            return
        }
        guard let hash = prop.revisionHash, !hash.isEmpty else {
            errorMessage = "Proposal revision hash is unavailable; pull to refresh."
            return
        }
        busyKey = prop.id
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = [
            "proposalId": .string(prop.id),
            "expectedRevisionHash": .string(hash),
        ]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            _ = try await client.openClawNativeRequest(method, params: .object(params), timeout: .seconds(30))
            noticeMessage = "\(label) \"\(prop.title)\"."
            await loadAll()
        } catch {
            if OpenClawWorkshopSupport.isRevisionChanged(error) {
                errorMessage = "Proposal changed remotely. Reloading latest proposals…"
                await loadProposals()
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    // MARK: Parsers

    private func parseSkills(_ payload: JSONValue) {
        skills = (payload["skills"]?.array ?? []).compactMap { s in
            guard let name = RosterText.trimmed(s["name"]) ?? RosterText.trimmed(s["skillKey"]) else { return nil }
            let key = RosterText.trimmed(s["skillKey"]) ?? name
            let missing = OpenClawSkillsSupport.parseMissingRequirements(s["missing"])
            let installs: [InstallOption] = (s["install"]?.array ?? []).compactMap { opt in
                guard let id = opt["id"]?.string else { return nil }
                return InstallOption(
                    id: id,
                    kind: opt["kind"]?.string ?? "brew",
                    label: opt["label"]?.string ?? id,
                    bins: (opt["bins"]?.array ?? []).compactMap(\.string)
                )
            }
            let ch = s["clawhub"]
            return SkillItem(
                id: key,
                skillKey: key,
                name: name,
                description: s["description"]?.string ?? "",
                emoji: RosterText.trimmed(s["emoji"]),
                source: s["source"]?.string ?? "openclaw",
                filePath: RosterText.trimmed(s["filePath"]),
                homepage: RosterText.trimmed(s["homepage"]),
                enabled: !(s["disabled"]?.bool ?? false),
                eligible: s["eligible"]?.bool ?? true,
                always: s["always"]?.bool ?? false,
                blockedByAllowlist: s["blockedByAllowlist"]?.bool ?? false,
                blockedByAgentFilter: s["blockedByAgentFilter"]?.bool ?? false,
                platformIncompatible: s["platformIncompatible"]?.bool ?? false,
                primaryEnv: RosterText.trimmed(s["primaryEnv"]),
                missing: missing,
                allInstallOptions: installs,
                clawhubSlug: RosterText.trimmed(ch?["slug"]),
                clawhubVersion: RosterText.trimmed(ch?["installedVersion"]),
                clawhubStatus: RosterText.trimmed(ch?["status"]),
                hasSkillCard: s["skillCard"]?["present"]?.bool ?? false
            )
        }
    }

    private func parseTools(_ payload: JSONValue) {
        toolGroups = (payload["groups"]?.array ?? []).compactMap { g in
            guard let id = g["id"]?.string else { return nil }
            let tools: [ToolItem] = (g["tools"]?.array ?? []).compactMap { t in
                guard let tid = t["id"]?.string else { return nil }
                let params: [ToolParam] = (t["parameters"]?.array ?? []).compactMap { p in
                    guard let pname = p["name"]?.string else { return nil }
                    return ToolParam(
                        name: pname,
                        type: RosterText.trimmed(p["type"]),
                        required: p["required"]?.bool ?? false,
                        description: RosterText.trimmed(p["description"])
                    )
                }
                return ToolItem(
                    id: tid,
                    label: t["label"]?.string ?? tid,
                    description: t["description"]?.string ?? "",
                    fullDescription: RosterText.trimmed(t["fullDescription"]),
                    risk: RosterText.trimmed(t["risk"]),
                    optional: t["optional"]?.bool ?? false,
                    tags: (t["tags"]?.array ?? []).compactMap(\.string),
                    deniedBySession: t["deniedBySession"]?.bool ?? false,
                    parameters: params
                )
            }
            return ToolGroup(
                id: id,
                label: g["label"]?.string ?? id.capitalized,
                source: g["source"]?.string ?? "core",
                pluginId: RosterText.trimmed(g["pluginId"]),
                tools: tools
            )
        }
    }
}

struct OpenClawSkillsView: View {
    @Bindable var model: OpenClawSkillsModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("Section", options: OpenClawSkillsModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
                    .onChange(of: model.tab) { _, newValue in
                        if newValue == .discover && model.hubResults.isEmpty {
                            Task { await model.searchHub() }
                        }
                    }

                if model.availableAgentIds.count > 1 {
                    Picker("Agent", selection: $model.selectedAgentId) {
                        Text("Default Agent").tag("")
                        ForEach(model.availableAgentIds, id: \.self) { id in
                            Text(id).tag(id)
                        }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in
                        Task { await model.loadAll() }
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

            switch model.tab {
            case .installed: installedSection
            case .discover: discoverSection
            case .library: librarySection
            case .workshop: workshopSection
            case .tools: toolsSection
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .onOpenClawEvents(client: model.client, matching: ["skills.changed"]) { _ in
            await model.loadAll()
        }
        .sheet(item: $model.detailSkill) { skill in
            OpenClawSkillDetailSheet(model: model, skill: skill)
        }
        .sheet(item: $model.detailClawHub) { hub in
            OpenClawClawHubDetailSheet(model: model, detail: hub)
        }
        .sheet(item: $model.editingLibraryDetail) { detail in
            OpenClawLibraryEditorSheet(model: model, detail: detail)
        }
        .sheet(isPresented: $model.showCreateLibrarySheet) {
            NavigationStack {
                Form {
                    Section("New Library Skill") {
                        TextField("Slug (e.g. code-review)", text: $model.newLibrarySlug)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextEditor(text: $model.newLibraryContent)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .frame(minHeight: 200)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("New Library Skill")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showCreateLibrarySheet = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await model.createLibrarySkill() } }
                            .disabled(model.busyKey != nil || !OpenClawSkillsSupport.isValidLibrarySlug(model.newLibrarySlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()))
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var installedSection: some View {
        Section {
            TextField("Filter installed skills…", text: $model.installedSearch)
            Picker("Filter", selection: $model.installedFilter) {
                ForEach(OpenClawSkillsModel.InstalledFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)

            if let cur = model.curatorCountsSummary {
                Text(cur).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }

            if model.isAdmin && model.skills.contains(where: { $0.clawhubSlug != nil }) {
                Button(model.busyKey == "__update_all__" ? "Updating ClawHub Skills…" : "Update All ClawHub Skills") {
                    Task { await model.updateClawHubSkills(all: true) }
                }
                .font(Font.hq(.footnote))
                .disabled(model.busyKey != nil)
            }
        }

        Section {
            if model.loading && model.skills.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading OpenClaw skills…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            } else if model.filteredSkills.isEmpty {
                Text("No skills match this filter.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.filteredSkills) { skill in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Button {
                                model.openSkillDetail(skill)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    if let emoji = skill.emoji, !emoji.isEmpty {
                                        Text(emoji).font(Font.hq(.title3))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(skill.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        if !skill.description.isEmpty {
                                            Text(skill.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { skill.enabled },
                                set: { newValue in Task { await model.toggle(skill, enabled: newValue) } }
                            ))
                            .labelsHidden()
                            .disabled(model.busyKey != nil || !model.isAdmin)
                        }

                        if let missing = skill.missing.summary {
                            Text("Missing \(missing)").font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                        }

                        HStack(spacing: 10) {
                            Text(skill.eligible ? "Ready" : "Needs Setup")
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(skill.eligible ? Color.hqGreen : Color.hqOrange)
                            Text(skill.source).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                            if let chSlug = skill.clawhubSlug, let verdict = model.securityVerdictsBySlug[chSlug] {
                                Text("Audit: \(verdict.decision)")
                                    .font(Font.hq(.caption2).weight(.semibold))
                                    .foregroundStyle(verdict.securityPassed == false ? Color.hqRed : Color.hqGreen)
                            }
                            Spacer()
                            Button("Details") { model.openSkillDetail(skill) }
                                .font(Font.hq(.caption))
                        }

                        if model.isAdmin, !skill.matchingInstallOptions.isEmpty {
                            HStack(spacing: 8) {
                                ForEach(skill.matchingInstallOptions) { opt in
                                    Button(opt.label) { Task { await model.runLocalInstall(skill: skill, option: opt) } }
                                        .font(Font.hq(.caption))
                                        .buttonStyle(.bordered)
                                        .disabled(model.busyKey != nil)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("Installed Skills (\(model.filteredSkills.count))") }
        }
    }

    @ViewBuilder
    private var discoverSection: some View {
        Section {
            HStack {
                TextField("Search ClawHub skills…", text: $model.searchQuery)
                    .font(Font.hq(.body))
                    .submitLabel(.search)
                    .onSubmit { Task { await model.searchHub() } }
                Button("Search") { Task { await model.searchHub() } }
                    .font(Font.hq(.subheadline))
                    .disabled(model.searchingHub)
            }
        }

        Section {
            if model.searchingHub {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Searching ClawHub…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            } else if model.hubResults.isEmpty {
                Text("Search ClawHub to discover and install skills onto your OpenClaw gateway.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.hubResults) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button {
                                if item.canFetchDetail {
                                    Task { await model.inspectClawHubItem(item) }
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.displayName).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    let meta = [item.ownerHandle.map { "@\($0)" }, item.version.map { "v\($0)" }, item.installRef].compactMap { $0 }.joined(separator: " · ")
                                    Text(meta).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if model.isAdmin {
                                Button(model.busyKey == item.installRef ? "Installing…" : "Install") {
                                    Task { await model.installFromClawHub(item) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(model.busyKey != nil)
                            }
                        }
                        if item.trustState == "not-scanned-by-clawhub" {
                            Label("Not scanned by ClawHub — review carefully before installing.", systemImage: "exclamationmark.shield")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqOrange)
                        }
                        if !item.summary.isEmpty {
                            Text(item.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                        HStack(spacing: 12) {
                            if item.canFetchDetail {
                                Button("Inspect") { Task { await model.inspectClawHubItem(item) } }
                                    .font(Font.hq(.caption))
                                    .disabled(model.busyKey != nil)
                            }
                            if model.canWrite {
                                Button("Import to Library") {
                                    Task { await model.importClawHubToLibrary(installRef: item.installRef, slug: item.slug, version: item.version) }
                                }
                                .font(Font.hq(.caption))
                                .disabled(model.busyKey != nil)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("ClawHub Registry") }
        }
    }

    @ViewBuilder
    private var librarySection: some View {
        Section {
            Picker("Scope", selection: $model.libraryScope) {
                Text("All").tag("all")
                Text("Mine").tag("mine")
                Text("Team").tag("team")
            }
            .pickerStyle(.segmented)
            .onChange(of: model.libraryScope) { _, _ in Task { await model.loadLibrary() } }

            if !model.effectiveSessionChoices.isEmpty {
                Picker("Pin for Session", selection: $model.librarySessionKey) {
                    Text("None").tag("")
                    ForEach(model.effectiveSessionChoices, id: \.key) { s in
                        Text(s.label).tag(s.key)
                    }
                }
                .onChange(of: model.librarySessionKey) { _, _ in Task { await model.loadLibrary() } }
            }

            if let note = model.libraryDefaultNotice {
                Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }

            if model.canWrite {
                Button {
                    model.showCreateLibrarySheet = true
                } label: {
                    Label("New Library Skill", systemImage: "plus.circle")
                }
                .disabled(model.busyKey != nil)
            }
        }

        Section {
            if model.libraryEntries.isEmpty {
                Text("No personal or team skills saved in the Skill Library yet.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.libraryEntries) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Button {
                                Task { await model.openLibraryEntry(entry) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.slug).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    let sub = [entry.shared ? "Team" : "Personal", entry.ownerLabel.isEmpty ? nil : entry.ownerLabel, entry.enabled ? nil : "Disabled"].compactMap { $0 }.joined(separator: " · ")
                                    Text(sub).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if !model.librarySessionKey.isEmpty, model.canWrite {
                                let pinned = model.pinnedLibraryIds.contains(entry.id)
                                Button(pinned ? "Pinned" : "Pin") {
                                    Task { await model.toggleSessionPin(row: entry) }
                                }
                                .font(Font.hq(.caption))
                                .buttonStyle(.bordered)
                                .disabled(model.busyKey != nil)
                            }
                            Button("Edit") { Task { await model.openLibraryEntry(entry) } }
                                .font(Font.hq(.caption))
                                .disabled(model.busyKey != nil)
                        }
                        if !entry.description.isEmpty {
                            Text(entry.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        } header: {
            HQSectionLabel { Text("Skill Library (\(model.libraryEntries.count))") }
        }
    }

    @ViewBuilder
    private var workshopSection: some View {
        Section {
            if model.proposals.isEmpty {
                Text("No skill workshop proposals pending.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.proposals) { prop in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(prop.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            Text(prop.status.capitalized)
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(prop.status == "applied" ? Color.hqGreen : Color.hqOrange)
                        }
                        Text("\(prop.skillName) · \(prop.kind) · scan: \(prop.scanState)")
                            .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        if let deg = prop.degradedState {
                            Text("Degraded: \(deg)").font(Font.hq(.caption2)).foregroundStyle(Color.hqRed)
                        }
                        let canMutate = model.isAdmin && prop.status == "pending" && prop.degradedState == nil && (prop.revisionHash?.isEmpty == false)
                        if canMutate {
                            HStack(spacing: 12) {
                                Button("Evaluate") { Task { await model.proposalAction(prop, method: "skills.proposals.evaluate", label: "Evaluated") } }
                                    .font(Font.hq(.caption)).disabled(model.busyKey != nil)
                                Button("Apply") { Task { await model.proposalAction(prop, method: "skills.proposals.apply", label: "Applied") } }
                                    .font(Font.hq(.caption)).disabled(model.busyKey != nil)
                                Button("Reject", role: .destructive) { Task { await model.proposalAction(prop, method: "skills.proposals.reject", label: "Rejected") } }
                                    .font(Font.hq(.caption)).disabled(model.busyKey != nil)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("Skill Workshop Proposals (\(model.proposals.count))") }
        }
    }

    @ViewBuilder
    private var toolsSection: some View {
        Section {
            if !model.toolProfiles.isEmpty {
                LabeledContent("Profiles", value: model.toolProfiles.joined(separator: ", "))
                    .font(Font.hq(.caption))
            }
            if !model.effectiveSessionChoices.isEmpty {
                Picker("Effective Session", selection: $model.selectedEffectiveSessionKey) {
                    Text("All Catalog Tools").tag("")
                    ForEach(model.effectiveSessionChoices, id: \.key) { s in
                        Text(s.label).tag(s.key)
                    }
                }
                .onChange(of: model.selectedEffectiveSessionKey) { _, _ in
                    Task { await model.loadTools() }
                }
            }
            ForEach(model.effectiveToolNotices, id: \.self) { note in
                Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
            }
        }

        if model.toolGroups.isEmpty {
            Section {
                Text("No tool catalog reported by this OpenClaw gateway.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            ForEach(model.toolGroups) { group in
                Section {
                    ForEach(group.tools) { tool in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                if let full = tool.fullDescription, full != tool.description {
                                    Text(full).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if !tool.tags.isEmpty {
                                    Text("Tags: \(tool.tags.joined(separator: ", "))")
                                        .font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                }
                                ForEach(tool.parameters) { p in
                                    Text("• \(p.name)\(p.required ? "*" : "")\(p.type.map { " (\($0))" } ?? "")\(p.description.map { ": \($0)" } ?? "")")
                                        .font(Font.hqSystem(.caption2, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                            }
                            .padding(.vertical, 4)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(tool.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    if tool.deniedBySession {
                                        Text("DENIED").font(Font.hq(.caption2).weight(.bold)).foregroundStyle(Color.hqRed)
                                    }
                                    if let risk = tool.risk {
                                        Text(risk.uppercased())
                                            .font(Font.hq(.caption2).weight(.semibold))
                                            .foregroundStyle(risk == "high" ? Color.hqRed : (risk == "medium" ? Color.hqOrange : Color.hqLabel3))
                                    }
                                    if tool.optional {
                                        Text("opt").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                if !tool.description.isEmpty {
                                    Text(tool.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                }
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("\(group.label) (\(group.tools.count))") }
                }
            }
        }
    }
}
