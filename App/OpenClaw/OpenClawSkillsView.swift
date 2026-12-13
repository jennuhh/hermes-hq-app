// OpenClaw-native Skills & Tools hub: Installed skills (`skills.status`, `skills.update`, `skills.install`,
// `skills.securityVerdicts`, `skills.skillCard`, read-only `skills.curator.status`), ClawHub discovery
// (`skills.search`, `skills.detail`, `skills.install {source:"clawhub"}`), Skill Library (`skills.library.*`),
// and Tools catalog (`tools.catalog`, `tools.effective`).
// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift): head, the hub tabs
// (Plugins · Skills · Skill workshop), the section pills, then cards. The Workshop section left for the hub tab.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSkillsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, agentId: String? = nil) -> UIViewController {
        let model = OpenClawSkillsModel(client: client, account: account, agentId: agentId)
        let page = MorePageController(title: OpenClawPageTitle.skills, identifier: "openclaw.skills.page", OpenClawSkillsView(model: model))
        page.retained = [model]
        model.openHub = { [weak page, weak model] tab in
            guard let model else { return }
            OCSkillsHub.open(tab, from: page, client: model.client, account: model.account,
                             agentId: model.selectedAgentId.isEmpty ? nil : model.selectedAgentId)
        }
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
        var defaultProfiles: [String]

        var hasDetails: Bool {
            !parameters.isEmpty || (fullDescription != nil && fullDescription != description)
        }

        var summary: String {
            var parts: [String] = []
            if !parameters.isEmpty { parts.append(parameters.count == 1 ? "1 parameter" : "\(parameters.count) parameters") }
            if !defaultProfiles.isEmpty { parts.append(defaultProfiles.joined(separator: ", ")) }
            if !tags.isEmpty { parts.append(tags.joined(separator: ", ")) }
            return parts.joined(separator: " · ")
        }
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored let authBrowser = OpenClawAuthBrowser()
    /// A tap on another hub tab (Plugins, Skill workshop): the page's host swaps this page for that one.
    @ObservationIgnored var openHub: ((OCSkillsHubTab) -> Void)?

    var selectedAgentId: String {
        didSet {
            guard oldValue != selectedAgentId else { return }
            skills = []
            securityVerdictsBySlug = [:]
            proposals = []
            effectiveSessionChoices = []
            selectedEffectiveSessionKey = ""
            librarySessionKey = ""
            libraryDefaultNotice = nil
            pinnedLibraryIds = []
            toolGroups = []
            toolProfiles = []
            effectiveToolNotices = []
            toolsError = nil
            toolsLoading = false
            sessionListError = nil
            toolsRequest += 1
            libraryRequest += 1
            inventoryRequest += 1
            loading = false
        }
    }
    @ObservationIgnored private var inventoryRequest = 0
    @ObservationIgnored private var libraryRequest = 0
    @ObservationIgnored private var toolsRequest = 0
    private var defaultAgentID: String?
    var toolsLoading = false
    var toolsError: String?
    var sessionListError: String?
    var availableAgentIds: [String] = []

    var tab: Tab = .installed
    var installedFilter: InstalledFilter = .all
    var installedSearch = ""
    var librarySearch = ""
    var toolSearch = ""

    var skills: [SkillItem] = []
    var securityVerdictsBySlug: [String: SecurityVerdict] = [:]
    var curatorCountsSummary: String?
    var hubResults: [HubItem] = []
    var proposals: [ProposalRow] = []

    // Library
    var libraryScope = "all" // all | mine | team
    var libraryEntries: [LibraryRow] = []
    var libraryDefaultNotice: String?
    var librarySessionKey = "" {
        didSet {
            if oldValue != librarySessionKey {
                pinnedLibraryIds = []
                libraryDefaultNotice = nil
            }
        }
    }
    var pinnedLibraryIds: Set<String> = []

    // Tools (`tools.catalog` & `tools.effective`)
    var toolProfiles: [String] = []
    var toolGroups: [ToolGroup] = []
    var effectiveSessionChoices: [(key: String, label: String)] = []
    var selectedEffectiveSessionKey = ""
    var effectiveToolNotices: [String] = []

    var searchQuery = ""
    var hubQuery: String { searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private(set) var displayedHubQuery: String?
    private(set) var hubError: String?
    @ObservationIgnored private var hubRequest = 0
    var loading = false
    var searchingHub = false
    var busyKey: String?
    var errorMessage: String?
    var noticeMessage: String?

    // Sheets
    var detailSkill: SkillItem?
    var detailSkillCardMarkdown: String?
    var detailSkillCardError: String?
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
                let hay = "\(s.name) \(s.skillKey) \(s.description) \(s.source) \(s.sourceTitle)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// How many installed skills a filter chip stands for.
    func count(_ filter: InstalledFilter) -> Int {
        switch filter {
        case .all: skills.count
        case .ready: skills.count(where: { $0.enabled && $0.eligible })
        case .needsSetup: skills.count(where: { $0.enabled && !$0.eligible })
        case .disabled: skills.count(where: { !$0.enabled })
        }
    }

    /// The library entries the page's search field leaves.
    var visibleLibraryEntries: [LibraryRow] {
        let q = librarySearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return libraryEntries }
        return libraryEntries.filter { "\($0.slug) \($0.description) \($0.ownerLabel)".lowercased().contains(q) }
    }

    /// The tool groups the page's search field leaves (a group stays while one of its tools matches).
    var visibleToolGroups: [ToolGroup] {
        let q = toolSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return toolGroups }
        return toolGroups.compactMap { group in
            if [group.id, group.label, group.source, group.pluginId ?? ""].contains(where: { $0.localizedCaseInsensitiveContains(q) }) {
                return group
            }
            var kept = group
            kept.tools = group.tools.filter { "\($0.label) \($0.id) \($0.description) \($0.tags.joined(separator: " "))".lowercased().contains(q) }
            return kept.tools.isEmpty ? nil : kept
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
        inventoryRequest += 1
        let request = inventoryRequest
        loading = true
        errorMessage = nil
        defer { if request == inventoryRequest { loading = false } }

        if let agents = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            guard request == inventoryRequest else { return }
            defaultAgentID = RosterText.trimmed(agents["defaultId"])
            availableAgentIds = (agents["agents"]?.array ?? []).compactMap { RosterText.trimmed($0["id"]) }
        }

        guard request == inventoryRequest, !Task.isCancelled else { return }
        var params: [String: JSONValue] = [:]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }

        do {
            let status = try await client.openClawNativeRequest("skills.status", params: .object(params), timeout: .seconds(20))
            guard request == inventoryRequest, !Task.isCancelled else { return }
            parseSkills(status)
        } catch {
            guard request == inventoryRequest, !Task.isCancelled else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }

        // Security verdicts (`skills.securityVerdicts`)
        if let verdicts = try? await client.openClawNativeRequest("skills.securityVerdicts", params: .object(params), timeout: .seconds(15)) {
            guard request == inventoryRequest, !Task.isCancelled else { return }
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
            guard request == inventoryRequest else { return }
            let active = counts["active"]?.int ?? 0
            let stale = counts["stale"]?.int ?? 0
            let archived = counts["archived"]?.int ?? 0
            let overlaps = cur["overlaps"]?.array?.count ?? 0
            // Nothing to say when every figure is zero.
            curatorCountsSummary = active + stale + archived + overlaps == 0 ? nil
                : "Curator: \(active) active · \(stale) stale · \(archived) archived"
                    + (overlaps > 0 ? " · \(overlaps) \(overlaps == 1 ? "overlap" : "overlaps")" : "")
        }

        guard request == inventoryRequest, !Task.isCancelled else { return }
        await loadLibrary()
        guard request == inventoryRequest, !Task.isCancelled else { return }
        await loadTools(refreshSessions: true)
    }

    func loadLibrary() async {
        libraryRequest += 1
        let request = libraryRequest
        let scope = libraryScope
        let session = librarySessionKey
        var params: [String: JSONValue] = ["scope": .string(libraryScope)]
        if !librarySessionKey.isEmpty { params["sessionKey"] = .string(librarySessionKey) }
        do {
            let lib = try await client.openClawNativeRequest("skills.library.list", params: .object(params), timeout: .seconds(15))
            guard request == libraryRequest, scope == libraryScope, session == librarySessionKey, !Task.isCancelled else { return }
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
        } catch {
            guard request == libraryRequest, scope == libraryScope, session == librarySessionKey, !Task.isCancelled else { return }
            pinnedLibraryIds = []
            libraryEntries = []
            libraryDefaultNotice = nil
            if !OpenClawErrors.isUnknownMethod(error) { errorMessage = OpenClawErrors.message(for: error) }
        }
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

    private func loadSessionChoices(agent: String, request: Int) async {
        do {
            let reply = try await client.openClawNativeRequest("sessions.list", params: [
                "rowMode": "compact", "limit": 30, "includeDerivedTitles": true, "agentId": .string(agent),
            ], timeout: .seconds(10))
            guard toolsRequest == request, !Task.isCancelled else { return }
            guard let rows = reply["sessions"]?.array else { throw MenusError("Couldn’t read the session list.") }
            var seen = Set<String>()
            var choices: [(key: String, label: String)] = rows.compactMap { row in
                guard let key = RosterText.trimmed(row["key"]) ?? RosterText.trimmed(row["sessionKey"]),
                      OpenClawTranslation.agentId(fromSessionKey: key, fallback: agent) == agent,
                      (RosterText.trimmed(row["agentId"]) ?? agent) == agent, seen.insert(key).inserted else { return nil }
                let label = RosterText.trimmed(row["customName"]) ?? RosterText.trimmed(row["label"])
                    ?? RosterText.trimmed(row["displayName"]) ?? RosterText.trimmed(row["derivedTitle"]) ?? key
                return (key, label)
            }
            // A selected session can fall outside the gateway’s most recent page.
            for choice in effectiveSessionChoices where choice.key == selectedEffectiveSessionKey || choice.key == librarySessionKey {
                if seen.insert(choice.key).inserted { choices.append(choice) }
            }
            effectiveSessionChoices = choices
            sessionListError = nil
        } catch {
            guard toolsRequest == request, !Task.isCancelled else { return }
            sessionListError = "Sessions couldn’t load. " + OpenClawErrors.message(for: error)
        }
    }

    func loadTools(refreshSessions: Bool = false) async {
        toolsRequest += 1
        let request = toolsRequest
        let agent = selectedAgentId.isEmpty
            ? defaultAgentID ?? OpenClawTranslation.agentId(fromSessionKey: client.openClawDefaultSessionKey)
            : selectedAgentId
        let session = selectedEffectiveSessionKey
        toolsLoading = true
        toolsError = nil
        effectiveToolNotices = []
        toolProfiles = []
        toolGroups = []
        defer { if request == toolsRequest { toolsLoading = false } }
        if refreshSessions || effectiveSessionChoices.isEmpty {
            await loadSessionChoices(agent: agent, request: request)
        }
        guard request == toolsRequest, session == selectedEffectiveSessionKey, !Task.isCancelled else { return }
        let catalog = session.isEmpty
        var params: [String: JSONValue] = catalog ? ["includePlugins": true] : ["sessionKey": .string(session)]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(agent) }
        do {
            let tools = try await client.openClawNativeRequest(catalog ? "tools.catalog" : "tools.effective",
                                                              params: .object(params), timeout: .seconds(20))
            guard request == toolsRequest, session == selectedEffectiveSessionKey, !Task.isCancelled else { return }
            guard tools["groups"]?.array != nil, (RosterText.trimmed(tools["agentId"]) ?? agent) == agent else {
                throw MenusError("The gateway didn’t return tools for this agent.")
            }
            if catalog {
                toolProfiles = (tools["profiles"]?.array ?? []).compactMap { RosterText.trimmed($0["label"]) ?? RosterText.trimmed($0["id"]) }
            } else {
                toolProfiles = [RosterText.trimmed(tools["profile"])].compactMap { $0 }
                effectiveToolNotices = (tools["notices"]?.array ?? []).compactMap { RosterText.trimmed($0) ?? RosterText.trimmed($0["message"]) }
            }
            parseTools(tools)
        } catch {
            guard request == toolsRequest, session == selectedEffectiveSessionKey, !Task.isCancelled else { return }
            let reason = catalog ? "The tool catalog couldn’t load. " : "Session tools couldn’t load. "
            toolsError = reason + OpenClawErrors.message(for: error)
        }
    }

    // MARK: Skill Mutations & Detail

    func openSkillDetail(_ skill: SkillItem) {
        detailSkill = skill
        detailSkillCardMarkdown = nil
        detailSkillCardError = nil
        if skill.hasSkillCard {
            Task { await loadSkillCard(for: skill) }
        }
    }

    func loadSkillCard(for skill: SkillItem) async {
        detailSkillCardError = nil
        var params: [String: JSONValue] = ["skillKey": .string(skill.skillKey)]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            let res = try await client.openClawNativeRequest("skills.skillCard", params: .object(params), timeout: .seconds(15))
            guard detailSkill?.skillKey == skill.skillKey else { return }
            if let content = res["content"]?.string, !content.isEmpty {
                detailSkillCardMarkdown = content
            } else {
                detailSkillCardError = "The gateway returned an empty skill card."
            }
        } catch {
            guard detailSkill?.skillKey == skill.skillKey else { return }
            detailSkillCardError = OpenClawErrors.message(for: error)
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
        hubRequest += 1
        let request = hubRequest
        let q = hubQuery
        searchingHub = true
        hubError = nil
        defer { if request == hubRequest { searchingHub = false } }
        var params: [String: JSONValue] = ["limit": .number(30)]
        if !q.isEmpty { params["query"] = .string(q) }
        do {
            let res = try await client.openClawNativeRequest("skills.search", params: .object(params), timeout: .seconds(20))
            guard request == hubRequest, q == hubQuery, !Task.isCancelled else { return }
            displayedHubQuery = q
            hubResults = OpenClawSkillsSupport.parseHubResults(res["results"]?.array ?? [])
        } catch {
            guard request == hubRequest, q == hubQuery, !Task.isCancelled else { return }
            displayedHubQuery = q
            hubResults = []
            hubError = OpenClawErrors.message(for: error)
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
        let profiles = (payload["profiles"]?.array ?? []).reduce(into: [String: String]()) { labels, profile in
            if let id = RosterText.trimmed(profile["id"]) { labels[id] = RosterText.trimmed(profile["label"]) ?? id }
        }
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
                    fullDescription: RosterText.trimmed(t["fullDescription"]) ?? RosterText.trimmed(t["rawDescription"]),
                    risk: RosterText.trimmed(t["risk"]),
                    optional: t["optional"]?.bool ?? false,
                    tags: (t["tags"]?.array ?? []).compactMap(\.string),
                    deniedBySession: t["deniedBySession"]?.bool ?? false,
                    parameters: params,
                    defaultProfiles: (t["defaultProfiles"]?.array ?? []).compactMap { value in
                        RosterText.trimmed(value).map { profiles[$0] ?? $0 }
                    }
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


// MARK: - Hub tabs (Plugins · Skills · Skill workshop)

/// The three pages the web groups under one hub. A tap swaps the page shown for that tab's page.
enum OCSkillsHubTab: String, CaseIterable, Hashable {
    case plugins = "openclaw-plugins"
    case skills = "openclaw-skills"
    case workshop = "openclaw-skill-workshop"

    var title: String {
        switch self {
        case .plugins: OpenClawPageTitle.plugins
        case .skills: OpenClawPageTitle.skills
        case .workshop: OpenClawPageTitle.skillWorkshop
        }
    }
}

@MainActor
enum OCSkillsHub {
    static let skillsDocs = "https://docs.openclaw.ai/tools/skills"
    static let workshopDocs = "https://docs.openclaw.ai/tools/skill-workshop"

    /// Puts the tab's page where `page` is in its navigation stack (so Back still leaves the hub in one step).
    static func open(_ tab: OCSkillsHubTab, from page: UIViewController?, client: any GatewayClient, account: GatewayAccount,
                     agentId: String? = nil) {
        guard let page, let nav = page.navigationController else { return }
        // A pinned hub destination must remain the root of its own tab. Returning to it
        // restores the original filters, scroll position, and tab title.
        let root = nav.viewControllers.first
        let pinnedTab = OCSkillsHubTab.allCases.first { nav.tabBarItem.tag == TabChoice.page($0.rawValue).tag }
        if pinnedTab == tab {
            nav.popToRootViewController(animated: false)
            return
        }
        let next: UIViewController = switch tab {
        case .plugins: OpenClawPluginsScreen.make(client: client, account: account, hubAgentId: agentId)
        case .skills: OpenClawSkillsScreen.make(client: client, account: account, agentId: agentId)
        case .workshop: OpenClawSkillWorkshopScreen.make(client: client, account: account, bots: M2Wiring.model?.bots ?? [], agentId: agentId)
        }
        next.navigationItem.largeTitleDisplayMode = .never
        var stack = nav.viewControllers
        if pinnedTab != nil && page === root {
            nav.pushViewController(next, animated: false)
        } else if let index = stack.firstIndex(where: { $0 === page }) {
            stack.removeSubrange(index...)
            stack.append(next)
            nav.setViewControllers(stack, animated: false)
        } else {
            nav.pushViewController(next, animated: true)
        }
    }
}

struct OCSkillsHubTabs: View {
    var current: OCSkillsHubTab
    var open: (OCSkillsHubTab) -> Void

    var body: some View {
        OCTabs(OCSkillsHubTab.allCases,
               selection: Binding(get: { current }, set: { tab in if tab != current { open(tab) } }),
               identifier: "openclaw.hub.tabs") { $0.title }
    }
}

// MARK: - Small pieces the Skills pages share

/// The square icon tile of a skill card.
struct OCSkillsTile: View {
    var emoji: String?
    var systemName = "doc.text"
    var side: CGFloat = 36

    var body: some View {
        ZStack {
            if let emoji, !emoji.isEmpty {
                Text(emoji).font(Font.hq(side > 40 ? .title3 : .body))
            } else {
                Image(systemName: systemName)
                    .font(Font.hq(side > 40 ? .body : .subheadline))
                    .foregroundStyle(Color.hqLabel)
            }
        }
        .frame(width: dp(side), height: dp(side))
        .ocCardBack(.small, fill: OCColor.inset)
        .accessibilityHidden(true)
    }
}

/// A small mark in a card's corner (DENIED, HIGH, opt).
struct OCSkillsMark: View {
    var text: String
    var tone: OCTone = .neutral

    var body: some View {
        Text(text)
            .font(Font.hqSystem(.caption2, design: .monospaced))
            .foregroundStyle(tone == .neutral ? Color.hqLabel2 : tone.color)
            .padding(.horizontal, dp(6))
            .padding(.vertical, dp(1))
            .background(tone == .neutral ? OCColor.inset : tone.color.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: dp(4), style: .continuous))
    }
}

/// A line that is waiting on the gateway.
struct OCSkillsLoading: View {
    var text: String

    var body: some View {
        HStack(spacing: dp(10)) {
            ProgressView()
            Text(text).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, dp(24))
    }
}

/// An amber or red line inside a card of rows.
struct OCSkillsWarnLine: View {
    var text: String
    var systemImage = "exclamationmark.triangle"
    var tone: OCTone = .warn

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            Image(systemName: systemImage).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(Font.hq(.footnote))
        .foregroundStyle(tone.color)
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The page's saved and error lines (also at the top of its sheets, where the page behind is hidden).
struct OCSkillsNotices: View {
    var model: OpenClawSkillsModel

    var body: some View {
        if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
    }
}

/// A text editor in a field's box, in the code face.
struct OCSkillsEditor: View {
    @Binding var text: String
    var minHeight: CGFloat = 180
    var label: String

    var body: some View {
        TextEditor(text: $text)
            .font(OCLook.mono)
            .foregroundStyle(Color.hqLabel)
            .scrollContentBackground(.hidden)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .padding(.horizontal, dp(8))
            .padding(.vertical, dp(4))
            .frame(minHeight: dp(minHeight))
            .ocFieldBack()
            .accessibilityLabel(label)
    }
}

/// A filter chip of the hub pages (Skills: All, Ready…; Plugins: All, Featured…): one chosen style per look, so the
/// chip row reads the same from one hub tab to the next. Chosen: a lighter box with the accent's edge in the look,
/// a soft accent capsule with it off. Not chosen: an outline in the look, a grey capsule with it off.
struct OCHubFilterChip: View {
    var title: String
    var systemImage: String?
    var count: Int?
    var chosen: Bool
    var action: () -> Void

    var body: some View {
        let look = OCLook.on
        let shape = look ? AnyShape(RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous)) : AnyShape(Capsule())
        Button {
            Haptics.play(.selection)
            action()
        } label: {
            HStack(spacing: dp(4)) {
                if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
                Text(title).lineLimit(1)
                if let count {
                    Text(count.formatted()).monospacedDigit().foregroundStyle(countInk(look))
                }
            }
            .font(Font.hq(.caption, weight: chosen ? .semibold : .regular))
            .foregroundStyle(ink(look))
            .padding(.horizontal, dp(10))
            .frame(minHeight: dp(DeviceWord.isMac ? 24 : 30))
            .background(fill(look), in: shape)
            .overlay { if look { shape.stroke(chosen ? OCColor.accent : OCColor.edge, lineWidth: HQShape.hairline) } }
            // The chip keeps its drawn height; a finger gets the full 44 points.
            .frame(minHeight: DeviceWord.isMac ? nil : dp(44))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func ink(_ look: Bool) -> Color {
        if look { return chosen ? Color.hqLabel : Color.hqLabel2 }
        return chosen ? OCColor.accentText : Color.hqLabel
    }

    private func countInk(_ look: Bool) -> Color {
        let quieter = HQAlpha.secondary
        if chosen { return look ? Color.hqLabel2 : OCColor.accentText.opacity(quieter) }
        return look ? Color.hqLabel3 : Color.hqLabel2
    }

    private func fill(_ look: Bool) -> Color {
        if look { return chosen ? OCColor.inset : Color.clear }
        return chosen ? OCColor.accent.opacity(0.18) : OCColor.inset
    }
}

// MARK: - Page

struct OpenClawSkillsView: View {
    @Bindable var model: OpenClawSkillsModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }
    private var hasClawHubSkills: Bool { model.skills.contains(where: { $0.clawhubSlug != nil }) }
    private var canUpdateAll: Bool { model.isAdmin && hasClawHubSkills }

    var body: some View {
        OCPage {
            OCPageHead(subtitle: "Manage your agent’s skills and tools.",
                       learnMore: URL(string: OCSkillsHub.skillsDocs),
                       openHelp: { model.openExternalURL(OCSkillsHub.skillsDocs) }) {
                if wide { wideHeadActions }
            }
            OCSkillsHubTabs(current: .skills) { model.openHub?($0) }
            controls
            OCSkillsNotices(model: model)
            sectionBody
        }
        .refreshable {
            if model.tab == .discover { await model.searchHub() }
            else { await model.loadAll() }
        }
        .onOpenClawEvents(client: model.client, matching: ["skills.changed"]) { _ in
            await model.loadAll()
        }
        .onChange(of: model.selectedAgentId) { _, _ in Task { await model.loadAll() } }
        #if DEBUG
        .task {
            if let section = OpenClawPageDebugHook.wantedTab(among: OpenClawSkillsModel.Tab.allCases,
                                                             bar: "openclaw.skills.sections", title: { $0.rawValue }) {
                model.tab = section
            }
        }
        #endif
        .toolbar {
            if !wide, model.availableAgentIds.count > 1 || canUpdateAll || model.canWrite {
                ToolbarItem(placement: .primaryAction) { moreMenu.ocBarGlyph() }
                    .ocBarItem()
            }
        }
        .sheet(item: $model.detailSkill) { skill in
            OpenClawSkillDetailSheet(model: model, skill: skill)
        }
        .sheet(item: $model.detailClawHub) { hub in
            OpenClawClawHubDetailSheet(model: model, detail: hub)
        }
        .sheet(item: wide ? .constant(nil) : $model.editingLibraryDetail) { detail in
            OpenClawLibraryEditorSheet(model: model, detail: detail)
        }
        .sheet(isPresented: $model.showCreateLibrarySheet) {
            OCSkillsNewLibrarySheet(model: model)
        }
    }

    // MARK: Head

    private var agentTitle: String { model.selectedAgentId.isEmpty ? "Default" : model.selectedAgentId }

    @ViewBuilder private var agentPicker: some View {
        Picker("Agent", selection: $model.selectedAgentId) {
            Text("Default agent").tag("")
            ForEach(model.availableAgentIds, id: \.self) { id in
                Text(id).tag(id)
            }
        }
        .disabled(model.busyKey != nil)
    }

    @ViewBuilder private var wideHeadActions: some View {
        if model.availableAgentIds.count > 1 {
            Menu { agentPicker } label: {
                OCMenuLabel(text: "Agent: \(agentTitle)", systemImage: "person.crop.square")
            }
            .accessibilityIdentifier("openclaw.skills.agent")
        }
        if model.tab == .library {
            if model.canWrite {
                Button { model.showCreateLibrarySheet = true } label: { Label("New Library Skill", systemImage: "plus") }
                    .ocButton(.primary)
                    .disabled(model.busyKey != nil)
            }
        } else if model.tab == .installed, canUpdateAll {
            Button { Task { await model.updateClawHubSkills(all: true) } } label: {
                Label(model.busyKey == "__update_all__" ? "Updating ClawHub Skills…" : "Update All ClawHub Skills",
                      systemImage: "arrow.triangle.2.circlepath")
            }
            .ocButton()
            .disabled(model.busyKey != nil)
        }
    }

    private var moreMenu: some View {
        Menu {
            if model.availableAgentIds.count > 1 { agentPicker }
            if canUpdateAll {
                Button { Task { await model.updateClawHubSkills(all: true) } } label: {
                    Label("Update All ClawHub Skills", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.busyKey != nil)
            }
            if model.canWrite {
                Button { model.showCreateLibrarySheet = true } label: { Label("New Library Skill", systemImage: "plus") }
                    .disabled(model.busyKey != nil)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("openclaw.skills.more")
    }

    // MARK: Section pills, search, filter chips

    private var sectionOptions: [(title: String, value: OpenClawSkillsModel.Tab)] {
        OpenClawSkillsModel.Tab.allCases.map { (title: $0.rawValue, value: $0) }
    }

    private var sectionPills: some View {
        OCSeg("Section", options: sectionOptions, selection: $model.tab)
    }

    /// With the look off on a phone the section control spans the column, as the hub's control above it does.
    private var sectionPillsFull: some View {
        HQSegmentedPicker("Section", options: sectionOptions, selection: $model.tab, wholeLabels: true)
            .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var searchRow: some View {
        switch model.tab {
        case .discover:
            HStack(spacing: dp(8)) {
                OCSearchField("Search ClawHub skills…", text: $model.searchQuery)
                    .submitLabel(.search)
                    .onSubmit { Task { await model.searchHub() } }
                Button("Search") { Task { await model.searchHub() } }.ocButton()
            }
        case .installed:
            OCSearchField("Search skills", text: $model.installedSearch)
        case .library:
            OCSearchField("Search library", text: $model.librarySearch)
        case .tools:
            OCSearchField("Search tools and groups", text: $model.toolSearch)
        }
    }

    private var filterChips: some View {
        HStack(spacing: dp(6)) {
            ForEach(OpenClawSkillsModel.InstalledFilter.allCases) { filter in
                OCHubFilterChip(title: filter.rawValue, count: model.count(filter), chosen: model.installedFilter == filter) {
                    model.installedFilter = filter
                }
            }
        }
    }

    @ViewBuilder private var sectionSummary: some View {
        switch model.tab {
        case .installed:
            filterChips
        case .discover:
            EmptyView()
        case .library:
            OCHint("\(model.libraryEntries.count) in the Skill Library")
        case .tools:
            if model.toolsError == nil && !model.toolsLoading && !model.loading {
                let tools = model.toolGroups.reduce(0) { $0 + $1.tools.count }
                OCHint("\(tools) tools in \(model.toolGroups.count) groups")
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if wide {
            searchRow
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(12)) {
                    sectionPills
                    Spacer(minLength: 0)
                    sectionSummary
                }
                VStack(alignment: .leading, spacing: dp(8)) {
                    ScrollView(.horizontal, showsIndicators: false) { sectionPills.padding(.horizontal, dp(1)) }
                    ScrollView(.horizontal, showsIndicators: false) { sectionSummary.padding(.horizontal, dp(1)) }
                }
            }
        } else {
            // Larger text sizes: the pills scroll rather than run off the phone's edge.
            ViewThatFits(in: .horizontal) {
                if OCLook.on { sectionPills } else { sectionPillsFull }
                ScrollView(.horizontal, showsIndicators: false) { sectionPills.padding(.horizontal, dp(1)) }
            }
            searchRow
            if model.tab == .installed {
                ScrollView(.horizontal, showsIndicators: false) { filterChips.padding(.horizontal, dp(1)) }
            }
        }
    }

    @ViewBuilder private var sectionBody: some View {
        switch model.tab {
        case .installed: OCSkillsInstalledSection(model: model, wide: wide)
        case .discover: OCSkillsHubSection(model: model)
        case .library: OCSkillsLibrarySection(model: model, wide: wide)
        case .tools: OCSkillsToolsSection(model: model, wide: wide)
        }
    }
}

// MARK: - Installed

private struct OCSkillsInstalledSection: View {
    var model: OpenClawSkillsModel
    var wide: Bool

    var body: some View {
        let shown = model.filteredSkills
        VStack(alignment: .leading, spacing: dp(12)) {
            if model.loading && model.skills.isEmpty {
                OCSkillsLoading(text: "Loading skills…")
            } else if model.skills.isEmpty {
                if model.errorMessage != nil {
                    Button("Try Again") { Task { await model.loadAll() } }.ocButton()
                } else {
                    OCEmpty("No installed skills", message: "Browse ClawHub to find skills for this agent.", systemImage: "square.grid.2x2") {
                        Button("Browse ClawHub") { model.tab = .discover }.ocButton(.primary)
                    }
                }
            } else if shown.isEmpty {
                OCEmpty("No matching skills", systemImage: "magnifyingglass") {
                    Button("Clear Filters") {
                        model.installedSearch = ""
                        model.installedFilter = .all
                    }.ocButton()
                }
            } else {
                OCGrid(minimum: 220) {
                    ForEach(shown) { skill in
                        OCSkillsInstalledCard(model: model, skill: skill, wide: wide)
                    }
                }
            }
            // The Curator's figures sit under the cards, out of the way of the list.
            if let curator = model.curatorCountsSummary { OCHint(curator).padding(.horizontal, dp(OCLook.on ? 2 : 16)) }
        }
    }
}

extension OpenClawSkillsModel.SkillItem {
    /// On and ready: the green dot.
    var isReady: Bool { enabled && eligible }

    /// Why the dot is grey, in two words.
    var missingWord: String? {
        if !missing.bins.isEmpty || !missing.anyBins.isEmpty { return "Missing bin" }
        if !missing.env.isEmpty { return "Missing key" }
        if !missing.config.isEmpty { return "Missing config" }
        if !missing.os.isEmpty { return "Other system" }
        if blockedByAllowlist || blockedByAgentFilter { return "Blocked" }
        return nil
    }

    var stateWord: String { !enabled ? "Disabled" : (eligible ? "Ready" : "Needs setup") }

    var sourceTitle: String {
        switch source {
        case "openclaw-bundled": "Bundled with OpenClaw"
        case "openclaw-managed": "Managed by OpenClaw"
        case "openclaw-workspace": "Agent workspace"
        case "openclaw-extra": "Additional skills"
        default: source
        }
    }
}

private struct OCSkillsInstalledCard: View {
    var model: OpenClawSkillsModel
    var skill: OpenClawSkillsModel.SkillItem
    var wide: Bool

    var body: some View {
        Button { model.openSkillDetail(skill) } label: {
            VStack(alignment: .leading, spacing: dp(10)) {
                HStack(alignment: .center, spacing: dp(10)) {
                    OCSkillsTile(emoji: skill.emoji)
                    VStack(alignment: .leading, spacing: dp(1)) {
                        Text(skill.name)
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                        Text(skill.sourceTitle)
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    OCDot(skill.isReady ? .ok : (skill.enabled ? .warn : .neutral))
                }
                if !skill.description.isEmpty {
                    Text(skill.description)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(2, reservesSpace: wide)
                        .multilineTextAlignment(.leading)
                }
                if !skill.isReady { foot }
            }
            .padding(dp(14))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .ocCardBack()
            .contentShape(Rectangle())
        }
        .ocPress()
        .contextMenu { menu }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(skill.name), \(skill.stateWord)")
        .accessibilityHint(skill.description)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("openclaw.skills.card.\(skill.skillKey)")
    }

    private var foot: some View {
        HStack(spacing: dp(8)) {
            if !skill.enabled {
                OCChip("Disabled")
            } else {
                OCChip("Needs setup", tone: .warn)
                if let word = skill.missingWord {
                    Text(word).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private var menu: some View {
        if model.isAdmin {
            Button {
                Task { await model.toggle(skill, enabled: !skill.enabled) }
            } label: {
                Label(skill.enabled ? "Disable" : "Enable", systemImage: skill.enabled ? "pause.circle" : "play.circle")
            }
            .disabled(model.busyKey != nil)
            ForEach(skill.matchingInstallOptions) { option in
                Button { Task { await model.runLocalInstall(skill: skill, option: option) } } label: {
                    Label(option.label, systemImage: "arrow.down.circle")
                }
                .disabled(model.busyKey != nil)
            }
        }
        Button { model.openSkillDetail(skill) } label: { Label("Details", systemImage: "info.circle") }
    }
}

// MARK: - ClawHub

private struct OCSkillsHubSection: View {
    var model: OpenClawSkillsModel

    var body: some View {
        OCSection("ClawHub Registry") {
            if model.searchingHub || model.displayedHubQuery != model.hubQuery {
                OCSkillsLoading(text: "Searching ClawHub…")
            } else if let error = model.hubError {
                OCEmpty("Couldn’t search ClawHub", message: error, systemImage: "exclamationmark.circle") {
                    Button("Try Again") { Task { await model.searchHub() } }.ocButton()
                }
            } else if model.hubResults.isEmpty {
                if model.hubQuery.isEmpty {
                    OCEmpty("No featured skills", message: "Search ClawHub by name or keyword.", systemImage: "magnifyingglass")
                } else {
                    OCEmpty("No matching skills", systemImage: "magnifyingglass") {
                        Button("Clear Search") { model.searchQuery = "" }.ocButton()
                    }
                }
            } else {
                OCGrid(minimum: 260) {
                    ForEach(model.hubResults) { item in
                        OCSkillsHubCard(model: model, item: item)
                    }
                }
            }
        }
        .task(id: model.hubQuery) {
            if !model.hubQuery.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled, model.displayedHubQuery != model.hubQuery else { return }
            await model.searchHub()
        }
    }
}

private struct OCSkillsHubCard: View {
    var model: OpenClawSkillsModel
    var item: OpenClawSkillsSupport.HubItem

    private var source: String {
        [item.ownerHandle.map { "@\($0)" }, item.version.map { "v\($0)" }, item.installRef].compactMap { $0 }.joined(separator: " · ")
    }

    private func inspect() {
        guard item.canFetchDetail, model.busyKey == nil else { return }
        Task { await model.inspectClawHubItem(item) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .center, spacing: dp(10)) {
                OCSkillsTile(systemName: "shippingbox")
                VStack(alignment: .leading, spacing: dp(1)) {
                    Text(item.displayName)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    Text(source)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if model.isAdmin {
                    Button(model.busyKey == item.installRef ? "Installing…" : "Install") {
                        Task { await model.installFromClawHub(item) }
                    }
                    .ocButton(.outline)
                    .disabled(model.busyKey != nil)
                }
            }
            if !item.summary.isEmpty {
                Text(item.summary)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
            }
            if item.trustState == "not-scanned-by-clawhub" {
                HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                    Image(systemName: "exclamationmark.shield").accessibilityHidden(true)
                    Text("Not scanned by ClawHub — review carefully before installing.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqOrange)
            }
        }
        .padding(dp(14))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .ocCardBack()
        .contentShape(Rectangle())
        .onTapGesture { inspect() }
        .contextMenu { menu }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Details") { inspect() }
        .accessibilityIdentifier("openclaw.skills.hub.\(item.installRef)")
    }

    @ViewBuilder private var menu: some View {
        if item.canFetchDetail {
            Button { inspect() } label: { Label("Details", systemImage: "info.circle") }
                .disabled(model.busyKey != nil)
        }
        if model.isAdmin {
            Button { Task { await model.installFromClawHub(item) } } label: { Label("Install", systemImage: "arrow.down.circle") }
                .disabled(model.busyKey != nil)
        }
        if model.canWrite {
            Button {
                Task { await model.importClawHubToLibrary(installRef: item.installRef, slug: item.slug, version: item.version) }
            } label: { Label("Import to Library", systemImage: "books.vertical") }
            .disabled(model.busyKey != nil)
        }
    }
}

// MARK: - Library

private struct OCSkillsLibrarySection: View {
    @Bindable var model: OpenClawSkillsModel
    var wide: Bool

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(16)) {
                listColumn.frame(width: dp(300))
                editorColumn
            }
        } else {
            listColumn
        }
    }

    private var sessionTitle: String {
        model.effectiveSessionChoices.first(where: { $0.key == model.librarySessionKey })?.label ?? "None"
    }

    private var listColumn: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            OCSeg("Scope", options: [(title: "All", value: "all"), (title: "Mine", value: "mine"), (title: "Team", value: "team")],
                  selection: $model.libraryScope)
                .onChange(of: model.libraryScope) { _, _ in Task { await model.loadLibrary() } }
            if let error = model.sessionListError {
                OCNotice(error, tone: .warn) {
                    Button("Retry") { Task { await model.loadTools(refreshSessions: true) } }.ocButton()
                }
            }
            if !model.effectiveSessionChoices.isEmpty {
                Menu {
                    Picker("Pin for session", selection: $model.librarySessionKey) {
                        Text("None").tag("")
                        ForEach(model.effectiveSessionChoices, id: \.key) { session in
                            Text(session.label).tag(session.key)
                        }
                    }
                } label: {
                    OCMenuLabel(text: "Pin for session: \(sessionTitle)")
                }
                .onChange(of: model.librarySessionKey) { _, _ in Task { await model.loadLibrary() } }
                .accessibilityIdentifier("openclaw.skills.library.session")
            }
            if let note = model.libraryDefaultNotice { OCHint(note) }
            if !wide, model.canWrite {
                Button { model.showCreateLibrarySheet = true } label: { Label("New Library Skill", systemImage: "plus") }
                    .ocButton(.secondary, fullWidth: true)
                    .disabled(model.busyKey != nil)
            }
            let shown = model.visibleLibraryEntries
            if model.libraryEntries.isEmpty && model.loading {
                OCSkillsLoading(text: "Loading library…")
            } else if model.libraryEntries.isEmpty {
                OCEmpty("Nothing in the library", message: "No personal or team skills saved in the Skill Library yet.",
                        systemImage: "books.vertical")
            } else if shown.isEmpty {
                OCEmpty("No matching library skills", systemImage: "magnifyingglass") {
                    Button("Clear Search") { model.librarySearch = "" }.ocButton()
                }
            } else {
                ForEach(shown) { entry in
                    OCSkillsLibraryCard(model: model, entry: entry, chosen: wide && model.editingLibraryDetail?.skillId == entry.id)
                }
            }
        }
    }

    @ViewBuilder private var editorColumn: some View {
        if let detail = model.editingLibraryDetail {
            OpenClawLibraryEditorContent(model: model, detail: detail, inSheet: false)
                .id("\(detail.skillId)@\(detail.revision)")
                .padding(dp(16))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .ocCardBack()
        } else {
            OCEmpty("Pick a skill", message: "Choose a library skill to read or edit it.", systemImage: "book")
                .ocCardBack()
        }
    }
}

private struct OCSkillsLibraryCard: View {
    var model: OpenClawSkillsModel
    var entry: OpenClawSkillsModel.LibraryRow
    var chosen: Bool

    private var source: String {
        [entry.shared ? "Team" : "Personal",
         entry.ownerLabel.isEmpty ? nil : entry.ownerLabel,
         entry.revision.isEmpty ? nil : "rev \(entry.revision.prefix(8))",
         entry.enabled ? nil : "Disabled"].compactMap { $0 }.joined(separator: " · ")
    }

    private func open() {
        guard model.busyKey == nil else { return }
        Task { await model.openLibraryEntry(entry) }
    }

    var body: some View {
        let pinned = model.pinnedLibraryIds.contains(entry.id)
        let canPin = !model.librarySessionKey.isEmpty && model.canWrite
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(10)) {
                OCSkillsTile(systemName: "book", side: 30)
                VStack(alignment: .leading, spacing: dp(1)) {
                    Text(entry.slug)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    Text(source).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                }
                Spacer(minLength: 0)
                if canPin {
                    Button(pinned ? "Pinned" : "Pin") { Task { await model.toggleSessionPin(row: entry) } }
                        .ocButton(pinned ? OCButtonKind.outline : OCButtonKind.secondary, iconOnly: false)
                        .disabled(model.busyKey != nil)
                }
                Button(entry.canEdit ? "Edit" : "Open") { open() }
                    .ocButton(.ghost)
                    .disabled(model.busyKey != nil)
            }
            if !entry.description.isEmpty {
                Text(entry.description)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(dp(12))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .ocCardBack()
        .overlay {
            if chosen {
                RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
                    .strokeBorder(OCColor.accent, lineWidth: dp(1))
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .contextMenu {
            Button { open() } label: { Label(entry.canEdit ? "Edit" : "Open", systemImage: "square.and.pencil") }
            if canPin {
                Button { Task { await model.toggleSessionPin(row: entry) } } label: {
                    Label(pinned ? "Unpin from session" : "Pin for session", systemImage: pinned ? "pin.slash" : "pin")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.skills.library.\(entry.slug)")
    }
}

/// New Library Skill: a slug and the first SKILL.md.
private struct OCSkillsNewLibrarySheet: View {
    @Bindable var model: OpenClawSkillsModel

    private var slugValid: Bool {
        OpenClawSkillsSupport.isValidLibrarySlug(model.newLibrarySlug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    var body: some View {
        NavigationStack {
            OCPage {
                OCSkillsNotices(model: model)
                OCSection("New library skill") {
                    OCCard {
                        OCFieldGroup("Slug", hint: "Small letters, numbers and dashes, for example code-review.") {
                            TextField("code-review", text: $model.newLibrarySlug)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .ocField(mono: true)
                        }
                    }
                }
                OCSection("SKILL.md content") {
                    OCSkillsEditor(text: $model.newLibraryContent, minHeight: 220, label: "SKILL.md content")
                }
            }
            .navigationTitle("New Library Skill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showCreateLibrarySheet = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await model.createLibrarySkill() } }
                        .disabled(model.busyKey != nil || !slugValid)
                }
            }
        }
    }
}

// MARK: - Tools

private struct OCSkillsToolsSection: View {
    @Bindable var model: OpenClawSkillsModel
    var wide: Bool
    @State private var open: Set<String> = []

    private var sessionTitle: String {
        model.effectiveSessionChoices.first(where: { $0.key == model.selectedEffectiveSessionKey })?.label ?? "All catalog tools"
    }

    var body: some View {
        let groups = model.visibleToolGroups
        VStack(alignment: .leading, spacing: dp(14)) {
            top
            if let error = model.toolsError {
                OCNotice(error, tone: .bad) {
                    Button("Retry") { Task { await model.loadTools() } }.ocButton()
                }
            } else if model.toolsLoading || (model.toolGroups.isEmpty && model.loading) {
                OCSkillsLoading(text: "Loading tools…")
            } else if model.toolGroups.isEmpty {
                OCEmpty("No tools", message: model.selectedEffectiveSessionKey.isEmpty
                        ? "This agent’s catalog is empty." : "No tools are available in this session.", systemImage: "wrench.and.screwdriver")
            } else if groups.isEmpty {
                OCEmpty("No matching tools", systemImage: "magnifyingglass") {
                    Button("Clear Search") { model.toolSearch = "" }.ocButton()
                }
            } else {
                ForEach(groups) { group in
                    OCSection(group.label, count: group.tools.count) {
                        OCGrid(minimum: 240) {
                            ForEach(group.tools) { tool in
                                let key = "\(group.id)/\(tool.id)"
                                OCSkillsToolCard(tool: tool, isOpen: open.contains(key)) { toggle(key) }
                            }
                        }
                    }
                }
            }
        }
    }

    private func toggle(_ key: String) {
        var next = open
        if next.contains(key) { next.remove(key) } else { next.insert(key) }
        if HQMotion.reduced { open = next } else { withAnimation(.easeOut(duration: HQMotion.fade)) { open = next } }
    }

    @ViewBuilder private var top: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if let error = model.sessionListError {
                OCNotice(error, tone: .warn) {
                    Button("Retry") { Task { await model.loadTools(refreshSessions: true) } }.ocButton()
                }
            }
            if !model.effectiveSessionChoices.isEmpty {
                Menu {
                    Picker("Effective session", selection: $model.selectedEffectiveSessionKey) {
                        Text("All catalog tools").tag("")
                        ForEach(model.effectiveSessionChoices, id: \.key) { session in
                            Text(session.label).tag(session.key)
                        }
                    }
                } label: {
                    OCMenuLabel(text: sessionTitle)
                }
                .onChange(of: model.selectedEffectiveSessionKey) { _, _ in Task { await model.loadTools() } }
                .accessibilityIdentifier("openclaw.skills.tools.session")
            }
            if !model.toolProfiles.isEmpty {
                let title = model.selectedEffectiveSessionKey.isEmpty ? "Catalog profiles" : "Session profile"
                OCHint("\(title) · \(model.toolProfiles.joined(separator: ", "))")
            }
            ForEach(model.effectiveToolNotices, id: \.self) { note in
                OCNotice(note, tone: .warn)
            }
        }
    }
}

private struct OCSkillsToolCard: View {
    var tool: OpenClawSkillsModel.ToolItem
    var isOpen: Bool
    var toggle: () -> Void

    private var riskTone: OCTone {
        switch tool.risk?.lowercased() {
        case "high": .bad
        case "medium": .warn
        default: .neutral
        }
    }

    var body: some View {
        Group {
            if tool.hasDetails {
                Button(action: toggle) { card }
                    .ocPress()
                    .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            } else {
                card.accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("openclaw.skills.tool.\(tool.id)")
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                Text(tool.label)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if tool.deniedBySession { OCSkillsMark(text: "DENIED", tone: .bad) }
                if let risk = tool.risk { OCSkillsMark(text: risk.uppercased(), tone: riskTone) }
                if tool.optional { OCSkillsMark(text: "opt") }
                if tool.hasDetails {
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3).accessibilityHidden(true)
                }
            }
            if !tool.description.isEmpty {
                Text(tool.description)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(isOpen || !tool.hasDetails ? nil : 2)
                    .multilineTextAlignment(.leading)
            }
            if !tool.summary.isEmpty {
                Text(tool.summary).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.leading)
            }
            if isOpen && tool.hasDetails { more }
        }
        .padding(dp(12))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .ocCardBack(.control)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var more: some View {
        if let full = tool.fullDescription, full != tool.description {
            Text(full)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        ForEach(tool.parameters) { param in
            Text("• \(param.name)\(param.required ? "*" : "")\(param.type.map { " (\($0))" } ?? "")\(param.description.map { ": \($0)" } ?? "")")
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
