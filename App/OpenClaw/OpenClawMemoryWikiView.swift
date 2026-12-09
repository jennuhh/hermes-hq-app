// OpenClaw-native Memory Search (v1/v2), Memory Wiki (`wiki.*`), and Memory Engine/Add-On Settings.
// Never auto-runs `migrations.memory.plan` on open — Memory Import lives on its own dedicated lazy screen.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawMemoryWikiScreen {
    static func make(
        client: any GatewayClient,
        account: GatewayAccount,
        bots: [Bot],
        initialAgentId: String? = nil
    ) -> UIViewController {
        let model = OpenClawMemoryWikiModel(client: client, account: account, bots: bots, initialAgentId: initialAgentId)
        let page = MorePageController(title: "Memory & Wiki", identifier: "openclaw.memory.page", OpenClawMemoryWikiView(model: model))
        model.host = page
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadStatus() } }
        page.onAppear = { [weak model] in Task { await model?.loadStatus() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawMemoryWikiModel {
    enum Tab: String, CaseIterable, Identifiable {
        case search = "Search"
        case wiki = "Wiki"
        case settings = "Settings"
        var id: String { rawValue }
    }

    enum WikiSubTab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case insights = "Insights"
        case search = "Search"
        case tools = "Vault"
        var id: String { rawValue }
    }

    enum SourceFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case memory = "Memory"
        case sessions = "Sessions"
        var id: String { rawValue }
    }

    struct AgentChoice: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct SearchHit: Identifiable, Hashable {
        var id: String
        var path: String
        var snippet: String
        var score: Double?
        var startLine: Int?
        var endLine: Int?
        var source: String // "memory" | "sessions"
        var citation: String?
        // v2 provider-runtime reference (for `memory.get`)
        var providerId: String?
        var refId: String?
        var revision: String?
        var fragment: String?

        var canPreviewFile: Bool {
            if providerId != nil, refId != nil { return true }
            if source == "memory", (path == "MEMORY.md" || path.hasPrefix("memory/")) { return true }
            return false
        }
    }

    struct FilePreview: Identifiable {
        var id = UUID().uuidString
        var title: String
        var subtitle: String?
        var lines: [String]
        var startLineNumber: Int
        var highlightRange: ClosedRange<Int>?
        var truncated: Bool
    }

    struct WikiCluster: Identifiable, Hashable {
        var id: String { key }
        var key: String
        var label: String
        var itemCount: Int
        var claimCount: Int
        var questionCount: Int
        var contradictionCount: Int
        var items: [WikiItem]
    }

    struct WikiItem: Identifiable, Hashable {
        var id: String { pagePath }
        var pagePath: String
        var title: String
        var kind: String
        var snippet: String?
        var updatedAt: String?
        var claimCount: Int
        var questionCount: Int
        var contradictionCount: Int
        var claims: [String]
        var questions: [String]
        var contradictions: [String]
    }

    struct WikiOverviewData: Equatable {
        var totalPages: Int
        var totalClaims: Int
        var totalQuestions: Int
        var totalContradictions: Int
        var truncated: Bool
        var pageCounts: [(label: String, count: Int)]
        var clusters: [WikiCluster]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.totalPages == rhs.totalPages && lhs.totalClaims == rhs.totalClaims && lhs.clusters == rhs.clusters
        }
    }

    enum WikiAvailability: Equatable {
        case idle
        case loading
        case pluginDisabled
        case compileRequired(String)
        case rebuilding(retryAfterMs: Int, attempt: Int)
        case failed(String)
        case ready
    }

    struct WikiPageDocument: Identifiable {
        var id: String { lookup }
        var lookup: String
        var title: String
        var path: String
        var kind: String?
        var updatedAt: String?
        var provenanceLabel: String?
        var content: String
        var loadedEndLine: Int
        var totalLines: Int
        var truncated: Bool
    }

    struct WikiInsightItem: Identifiable, Hashable {
        var id: String { pagePath }
        var pagePath: String
        var title: String
        var riskLevel: String
        var digestStatus: String
        var summary: String
        var userMessages: Int
        var assistantMessages: Int
        var firstUserLine: String?
        var lastUserLine: String?
        var candidateSignals: [String]
        var correctionSignals: [String]
        var preferenceSignals: [String]
        var labels: [String]
    }

    struct WikiInsightCluster: Identifiable, Hashable {
        var id: String { key }
        var key: String
        var label: String
        var itemCount: Int
        var highRiskCount: Int
        var withheldCount: Int
        var items: [WikiInsightItem]
    }

    struct WikiSearchHit: Identifiable, Hashable {
        var id: String
        var lookup: String
        var title: String
        var kind: String
        var corpus: String
        var snippet: String
        var score: Double?
        var provenanceLabel: String?
        var matchedClaimId: String?
    }

    struct WikiStatusSummary: Equatable {
        var vaultScope: String
        var vaultMode: String
        var renderMode: String
        var vaultExists: Bool
        var vaultPath: String?
        var warnings: [String]
    }

    struct WikiLintIssue: Identifiable, Hashable {
        var id: String
        var severity: String
        var category: String
        var path: String?
        var message: String
    }

    struct WikiImportRun: Identifiable, Hashable {
        var id: String
        var importType: String
        var status: String
        var appliedAt: String?
        var conversationCount: Int
        var createdCount: Int
        var updatedCount: Int
        var skippedCount: Int
    }

    struct MemoryPluginRow: Identifiable, Hashable {
        var id: String
        var name: String
        var description: String?
        var kind: String
        var installed: Bool
        var enabled: Bool
        var mutationAllowed: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored weak var host: UIViewController?
    let bots: [Bot]

    var agentChoices: [AgentChoice]
    var selectedAgentId: String
    var tab: Tab = .search
    var wikiSubTab: WikiSubTab = .overview

    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Memory status & Search
    var memoryStatus: OpenClawMemoryStatus?
    var query = ""
    var sourceFilter: SourceFilter = .all
    var minScoreText = ""
    var searchResults: [SearchHit] = []
    var searchProvider = ""
    var searchMode = ""
    var searchStale = false
    var searchWarning: String?
    var searchAction: String?
    var searchProtocolVersion = 1
    var activeFilePreview: FilePreview?

    // Wiki state
    var wikiAvailability: WikiAvailability = .idle
    var wikiOverview: WikiOverviewData?
    var selectedWikiClusterKey: String?
    var expandedWikiItemPaths: Set<String> = []
    var activeWikiPage: WikiPageDocument?
    var loadingMoreWikiLines = false

    // Wiki Insights
    var wikiInsightClusters: [WikiInsightCluster] = []
    var wikiInsightsTruncated = false
    var selectedInsightClusterKey: String?
    var expandedInsightPaths: Set<String> = []
    var loadingInsights = false

    // Wiki Search
    var wikiQuery = ""
    var wikiSearchCorpus = "wiki" // wiki | memory | all
    var wikiSearchBackend = "shared" // shared | local
    var wikiSearchHits: [WikiSearchHit] = []

    // Wiki Vault & Tools
    var wikiStatus: WikiStatusSummary?
    var wikiLintIssues: [WikiLintIssue] = []
    var wikiDoctorFixes: [String] = []
    var wikiDoctorHealthy: Bool?
    var wikiImportRuns: [WikiImportRun] = []

    // Memory Engine & Add-On Settings
    var memorySlot: OpenClawMemorySlot = .auto("memory-core")
    var configBaseHash: String?
    var installedPlugins: [MemoryPluginRow] = []
    var citationsMode = "auto" // auto | on | off
    var activeMemoryMode = "escalate" // escalate | always | off
    var activeMemoryQueryMode = "recent" // message | recent | full
    var activeMemoryLogging = false

    @ObservationIgnored private var wikiRebuildRetryTask: Task<Void, Never>?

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
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canWriteWiki: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "wiki.compile")
    }

    var memoryEnginePlugins: [MemoryPluginRow] {
        installedPlugins.filter { $0.installed && $0.kind.lowercased().contains("memory") && $0.id != "active-memory" && $0.id != "memory-wiki" }
    }

    var activeMemoryPlugin: MemoryPluginRow? {
        installedPlugins.first(where: { $0.id == "active-memory" })
    }

    var memoryWikiPlugin: MemoryPluginRow? {
        installedPlugins.first(where: { $0.id == "memory-wiki" })
    }

    var slotOwnerPlugin: MemoryPluginRow? {
        guard let id = memorySlot.pluginId else { return nil }
        return installedPlugins.first(where: { $0.id == id })
    }

    // MARK: Agent Switching (Clears Stale Agent Data Immediately)

    func handleAgentChanged() async {
        wikiRebuildRetryTask?.cancel()
        query = ""
        searchResults = []
        searchProvider = ""
        searchMode = ""
        searchStale = false
        searchWarning = nil
        searchAction = nil
        wikiOverview = nil
        selectedWikiClusterKey = nil
        expandedWikiItemPaths = []
        wikiInsightClusters = []
        selectedInsightClusterKey = nil
        expandedInsightPaths = []
        wikiSearchHits = []
        wikiStatus = nil
        wikiLintIssues = []
        wikiDoctorFixes = []
        wikiDoctorHealthy = nil
        wikiImportRuns = []
        await loadStatus()
    }

    // MARK: Loading (NEVER runs `migrations.memory.plan`!)

    func loadStatus() async {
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

        if let rawStatus = try? await client.openClawNativeRequest(
            "doctor.memory.status",
            params: .object(["agentId": .string(selectedAgentId)]),
            timeout: .seconds(20)
        ) {
            memoryStatus = OpenClawMemoryStatus.parse(rawStatus, fallbackAgentId: selectedAgentId)
        }

        await loadSettingsState()

        if tab == .wiki {
            await loadWikiOverview()
        }
    }

    func loadSettingsState() async {
        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) {
            configBaseHash = snap.hash
            memorySlot = OpenClawMemorySlot.resolve(from: snap.effectiveConfig)
            if let cit = RosterText.trimmed(snap.effectiveConfig["memory"]?["citations"]) {
                citationsMode = cit
            }
            let amCfg = snap.effectiveConfig["plugins"]?["entries"]?["active-memory"]?["config"]
            if let mode = RosterText.trimmed(amCfg?["mode"]) { activeMemoryMode = mode }
            if let qm = RosterText.trimmed(amCfg?["queryMode"]) { activeMemoryQueryMode = qm }
            if let log = amCfg?["logging"]?.bool { activeMemoryLogging = log }
        }
        if let plRes = try? await client.openClawNativeRequest("plugins.list", params: .object([:]), timeout: .seconds(15)) {
            let arr = plRes["plugins"]?.array ?? plRes["items"]?.array ?? plRes.array ?? []
            installedPlugins = arr.compactMap { raw in
                guard let id = raw["id"]?.string, !id.isEmpty else { return nil }
                let kindVal: String = {
                    if let s = raw["kind"]?.string { return s }
                    if let arr = raw["kind"]?.array { return arr.compactMap(\.string).joined(separator: ",") }
                    return ""
                }()
                return MemoryPluginRow(
                    id: id,
                    name: RosterText.trimmed(raw["name"]) ?? id,
                    description: RosterText.trimmed(raw["description"]),
                    kind: kindVal,
                    installed: raw["installed"]?.bool ?? true,
                    enabled: raw["enabled"]?.bool ?? false,
                    mutationAllowed: raw["mutationAllowed"]?.bool ?? true
                )
            }
        }
    }

    // MARK: Memory Search (v1 + v2 provider-runtime + inline file preview)

    func runSearch() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true
        errorMessage = nil
        searchWarning = nil
        searchAction = nil
        searchStale = false
        defer { busy = false }

        // Use v2 when on provider-runtime OR when filtering by source (v2 filters `sources` server-side before `maxResults`).
        let preferV2 = memoryStatus?.isProviderRuntime == true || sourceFilter != .all
        let minScore = Double(minScoreText.trimmingCharacters(in: .whitespacesAndNewlines))

        do {
            if preferV2 {
                try await executeSearchV2(query: q, minScore: minScore)
            } else {
                do {
                    try await executeSearchV1(query: q, minScore: minScore)
                } catch {
                    let msg = OpenClawErrors.message(for: error).lowercased()
                    if msg.contains("version: 2") || msg.contains("provider runtime") {
                        try await executeSearchV2(query: q, minScore: minScore)
                    } else {
                        throw error
                    }
                }
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func executeSearchV1(query: String, minScore: Double?) async throws {
        var params: [String: JSONValue] = [
            "query": .string(query),
            "agentId": .string(selectedAgentId),
            "maxResults": .number(30),
        ]
        if let minScore, minScore > 0 { params["minScore"] = .number(minScore) }
        let res = try await client.openClawNativeRequest("memory.search", params: .object(params), timeout: .seconds(25))
        searchProtocolVersion = 1
        searchProvider = RosterText.trimmed(res["provider"]) ?? ""
        searchMode = RosterText.trimmed(res["searchMode"]) ?? ""
        searchStale = res["stale"]?.bool ?? false
        searchWarning = RosterText.trimmed(res["warning"])
        searchAction = RosterText.trimmed(res["action"])
        var hits: [SearchHit] = (res["results"]?.array ?? []).enumerated().compactMap { idx, r in
            let snippet = r["snippet"]?.string ?? r["text"]?.string ?? r["content"]?.string ?? ""
            let path = RosterText.trimmed(r["path"]) ?? RosterText.trimmed(r["title"]) ?? "Match #\(idx + 1)"
            guard !snippet.isEmpty || !path.isEmpty else { return nil }
            let src = (r["source"]?.string ?? "memory").lowercased()
            return SearchHit(
                id: "\(idx):\(path):\(r["startLine"]?.int ?? 0)",
                path: path,
                snippet: snippet,
                score: r["score"]?.double,
                startLine: r["startLine"]?.int,
                endLine: r["endLine"]?.int,
                source: src,
                citation: RosterText.trimmed(r["citation"])
            )
        }
        if sourceFilter != .all {
            let wanted = sourceFilter == .memory ? "memory" : "sessions"
            hits = hits.filter { $0.source == wanted }
        }
        searchResults = hits
    }

    private func executeSearchV2(query: String, minScore: Double?) async throws {
        var params: [String: JSONValue] = [
            "version": .number(2),
            "query": .string(query),
            "agentId": .string(selectedAgentId),
            "maxResults": .number(30),
        ]
        if let minScore, minScore > 0 { params["minScore"] = .number(minScore) }
        if sourceFilter == .memory {
            params["sources"] = .array([.string("memory")])
        } else if sourceFilter == .sessions {
            params["sources"] = .array([.string("sessions")])
        }
        let res = try await client.openClawNativeRequest("memory.search", params: .object(params), timeout: .seconds(25))
        searchProtocolVersion = 2
        searchProvider = RosterText.trimmed(res["providerId"]) ?? ""
        searchMode = res["coverage"]?.string == "partial" ? "partial" : "v2"
        searchResults = (res["hits"]?.array ?? []).enumerated().compactMap { idx, h in
            let ref = h["reference"]
            let firstCit = h["citations"]?.array?.first
            let path = RosterText.trimmed(ref?["id"]) ?? RosterText.trimmed(firstCit?["label"]) ?? "Match #\(idx + 1)"
            let excerpt = h["excerpt"]?.string ?? ""
            guard !excerpt.isEmpty || !path.isEmpty else { return nil }
            return SearchHit(
                id: "\(idx):\(path):\(firstCit?["startLine"]?.int ?? 0)",
                path: path,
                snippet: excerpt,
                score: h["score"]?.double,
                startLine: firstCit?["startLine"]?.int,
                endLine: firstCit?["endLine"]?.int,
                source: (h["source"]?.string ?? "memory").lowercased(),
                citation: RosterText.trimmed(firstCit?["label"]),
                providerId: RosterText.trimmed(ref?["providerId"]),
                refId: RosterText.trimmed(ref?["id"]),
                revision: RosterText.trimmed(ref?["revision"]),
                fragment: RosterText.trimmed(ref?["fragment"])
            )
        }
    }

    func openSearchHit(_ hit: SearchHit) async {
        guard hit.canPreviewFile else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }

        do {
            if let pid = hit.providerId, let rid = hit.refId {
                var refObj: [String: JSONValue] = ["providerId": .string(pid), "id": .string(rid)]
                if let rev = hit.revision { refObj["revision"] = .string(rev) }
                if let frag = hit.fragment { refObj["fragment"] = .string(frag) }
                let startFrom = max(1, (hit.startLine ?? 1) - 10)
                let res = try await client.openClawNativeRequest("memory.get", params: .object([
                    "agentId": .string(selectedAgentId),
                    "reference": .object(refObj),
                    "from": .number(Double(startFrom)),
                    "lines": .number(250),
                ]), timeout: .seconds(20))
                if res["status"]?.string == "not_found" {
                    errorMessage = "Memory backing document is no longer available."
                    return
                }
                let text = res["text"]?.string ?? ""
                let actualFrom = res["from"]?.int ?? startFrom
                let range: ClosedRange<Int>? = {
                    guard let s = hit.startLine else { return nil }
                    return s...max(s, hit.endLine ?? s)
                }()
                activeFilePreview = FilePreview(
                    title: hit.path,
                    subtitle: hit.citation ?? pid,
                    lines: text.components(separatedBy: .newlines),
                    startLineNumber: actualFrom,
                    highlightRange: range,
                    truncated: res["truncated"]?.bool ?? false
                )
            } else {
                let res = try await client.openClawNativeRequest("agents.workspace.get", params: .object([
                    "agentId": .string(selectedAgentId),
                    "path": .string(hit.path),
                ]), timeout: .seconds(20))
                let file = res["file"] ?? res
                let text = file["content"]?.string ?? ""
                let range: ClosedRange<Int>? = {
                    guard let s = hit.startLine else { return nil }
                    return s...max(s, hit.endLine ?? s)
                }()
                activeFilePreview = FilePreview(
                    title: hit.path,
                    subtitle: hit.citation,
                    lines: text.components(separatedBy: .newlines),
                    startLineNumber: 1,
                    highlightRange: range,
                    truncated: false
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Memory Wiki (`wiki.*` — 45-60s timeouts + error discrimination)

    func loadWikiOverview(rebuildAttempt: Int = 0) async {
        wikiRebuildRetryTask?.cancel()

        // Discriminate disabled memory-wiki plugin via handshake method list OR plugin state.
        if let h = handshake, h.isPopulated, !h.supportsMethod("wiki.overview") {
            wikiAvailability = .pluginDisabled
            wikiOverview = nil
            return
        }
        if let wikiPl = memoryWikiPlugin, wikiPl.installed, !wikiPl.enabled {
            wikiAvailability = .pluginDisabled
            wikiOverview = nil
            return
        }

        if rebuildAttempt == 0 {
            wikiAvailability = .loading
        }
        errorMessage = nil

        do {
            let wk = try await client.openClawNativeRequest(
                "wiki.overview",
                params: .object(["agentId": .string(selectedAgentId)]),
                timeout: .seconds(50)
            )
            let countsObj = wk["pageCounts"]
            let counts: [(String, Int)] = [
                ("Syntheses", countsObj?["synthesis"]?.int ?? 0),
                ("Entities", countsObj?["entity"]?.int ?? 0),
                ("Concepts", countsObj?["concept"]?.int ?? 0),
                ("Sources", countsObj?["source"]?.int ?? 0),
                ("Reports", countsObj?["report"]?.int ?? 0),
            ].filter { $0.1 > 0 }

            let clusters: [WikiCluster] = (wk["clusters"]?.array ?? []).compactMap { cl in
                guard let key = cl["key"]?.string, !key.isEmpty else { return nil }
                let items: [WikiItem] = (cl["items"]?.array ?? []).compactMap { item in
                    guard let path = item["pagePath"]?.string, let title = item["title"]?.string else { return nil }
                    return WikiItem(
                        pagePath: path,
                        title: title,
                        kind: item["kind"]?.string ?? cl["label"]?.string ?? "page",
                        snippet: RosterText.trimmed(item["snippet"]),
                        updatedAt: RosterText.trimmed(item["updatedAt"]),
                        claimCount: item["claimCount"]?.int ?? 0,
                        questionCount: item["questionCount"]?.int ?? 0,
                        contradictionCount: item["contradictionCount"]?.int ?? 0,
                        claims: (item["claims"]?.array ?? []).compactMap(\.string),
                        questions: (item["questions"]?.array ?? []).compactMap(\.string),
                        contradictions: (item["contradictions"]?.array ?? []).compactMap(\.string)
                    )
                }
                return WikiCluster(
                    key: key,
                    label: RosterText.trimmed(cl["label"]) ?? key.capitalized,
                    itemCount: cl["itemCount"]?.int ?? items.count,
                    claimCount: cl["claimCount"]?.int ?? 0,
                    questionCount: cl["questionCount"]?.int ?? 0,
                    contradictionCount: cl["contradictionCount"]?.int ?? 0,
                    items: items
                )
            }

            wikiOverview = WikiOverviewData(
                totalPages: wk["totalPages"]?.int ?? 0,
                totalClaims: wk["totalClaims"]?.int ?? 0,
                totalQuestions: wk["totalQuestions"]?.int ?? 0,
                totalContradictions: wk["totalContradictions"]?.int ?? 0,
                truncated: wk["truncated"]?.bool ?? false,
                pageCounts: counts,
                clusters: clusters
            )
            if selectedWikiClusterKey == nil || !clusters.contains(where: { $0.key == selectedWikiClusterKey }) {
                selectedWikiClusterKey = clusters.first?.key
            }
            wikiAvailability = .ready
        } catch {
            let rpc = error as? RPCError
            let state = rpc?.data?["state"]?.string?.lowercased()
            if OpenClawErrors.isUnknownMethod(error) {
                wikiAvailability = .pluginDisabled
            } else if state == "compile-required" {
                wikiAvailability = .compileRequired(OpenClawErrors.message(for: error))
            } else if state == "rebuilding" {
                let waitMs = min(max(OpenClawErrors.retryAfterMs(for: error) ?? 1000, 500), 5000)
                wikiAvailability = .rebuilding(retryAfterMs: waitMs, attempt: rebuildAttempt + 1)
                if rebuildAttempt < 5 {
                    wikiRebuildRetryTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(waitMs))
                        guard let self, !Task.isCancelled else { return }
                        await self.loadWikiOverview(rebuildAttempt: rebuildAttempt + 1)
                    }
                }
            } else {
                wikiAvailability = .failed(OpenClawErrors.message(for: error))
            }
        }
    }

    func openWikiPage(lookup: String, fallbackTitle: String) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("wiki.get", params: .object([
                "lookup": .string(lookup),
                "agentId": .string(selectedAgentId),
                "fromLine": .number(1),
                "lineCount": .number(1000),
            ]), timeout: .seconds(45))
            if res.isNull {
                errorMessage = "Wiki page \"\(lookup)\" was not found."
                return
            }
            let content = res["content"]?.string ?? ""
            let fromLine = res["fromLine"]?.int ?? 1
            let lineCount = res["lineCount"]?.int ?? content.components(separatedBy: .newlines).count
            let totalLines = res["totalLines"]?.int ?? (fromLine + lineCount - 1)
            activeWikiPage = WikiPageDocument(
                lookup: lookup,
                title: RosterText.trimmed(res["title"]) ?? fallbackTitle,
                path: RosterText.trimmed(res["path"]) ?? lookup,
                kind: RosterText.trimmed(res["kind"]),
                updatedAt: RosterText.trimmed(res["updatedAt"]),
                provenanceLabel: RosterText.trimmed(res["provenanceLabel"]),
                content: content,
                loadedEndLine: max(fromLine + lineCount - 1, 1),
                totalLines: totalLines,
                truncated: res["truncated"]?.bool ?? false
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadMoreWikiPageLines() async {
        guard var doc = activeWikiPage, doc.truncated, !loadingMoreWikiLines else { return }
        loadingMoreWikiLines = true
        defer { loadingMoreWikiLines = false }
        let nextFrom = doc.loadedEndLine + 1
        do {
            let res = try await client.openClawNativeRequest("wiki.get", params: .object([
                "lookup": .string(doc.lookup),
                "agentId": .string(selectedAgentId),
                "fromLine": .number(Double(nextFrom)),
                "lineCount": .number(1000),
            ]), timeout: .seconds(45))
            guard !res.isNull else {
                doc.truncated = false
                activeWikiPage = doc
                return
            }
            let extra = res["content"]?.string ?? ""
            if !extra.isEmpty {
                doc.content += "\n" + extra
            }
            let addedLines = res["lineCount"]?.int ?? extra.components(separatedBy: .newlines).count
            doc.loadedEndLine = nextFrom + max(addedLines - 1, 0)
            if let total = res["totalLines"]?.int { doc.totalLines = total }
            doc.truncated = res["truncated"]?.bool ?? false
            activeWikiPage = doc
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadWikiInsights() async {
        loadingInsights = true
        errorMessage = nil
        defer { loadingInsights = false }
        do {
            let res = try await client.openClawNativeRequest(
                "wiki.importInsights",
                params: .object(["agentId": .string(selectedAgentId)]),
                timeout: .seconds(50)
            )
            wikiInsightsTruncated = res["truncated"]?.bool ?? false
            let clusters: [WikiInsightCluster] = (res["clusters"]?.array ?? []).compactMap { cl in
                guard let key = cl["key"]?.string, !key.isEmpty else { return nil }
                let items: [WikiInsightItem] = (cl["items"]?.array ?? []).compactMap { it in
                    guard let path = it["pagePath"]?.string, let title = it["title"]?.string else { return nil }
                    return WikiInsightItem(
                        pagePath: path,
                        title: title,
                        riskLevel: it["riskLevel"]?.string ?? "low",
                        digestStatus: it["digestStatus"]?.string ?? "available",
                        summary: it["summary"]?.string ?? "",
                        userMessages: it["userMessageCount"]?.int ?? 0,
                        assistantMessages: it["assistantMessageCount"]?.int ?? 0,
                        firstUserLine: RosterText.trimmed(it["firstUserLine"]),
                        lastUserLine: RosterText.trimmed(it["lastUserLine"]),
                        candidateSignals: (it["candidateSignals"]?.array ?? []).compactMap(\.string),
                        correctionSignals: (it["correctionSignals"]?.array ?? []).compactMap(\.string),
                        preferenceSignals: (it["preferenceSignals"]?.array ?? []).compactMap(\.string),
                        labels: (it["labels"]?.array ?? []).compactMap(\.string)
                    )
                }
                return WikiInsightCluster(
                    key: key,
                    label: RosterText.trimmed(cl["label"]) ?? key.capitalized,
                    itemCount: cl["itemCount"]?.int ?? items.count,
                    highRiskCount: cl["highRiskCount"]?.int ?? 0,
                    withheldCount: cl["withheldCount"]?.int ?? 0,
                    items: items
                )
            }
            wikiInsightClusters = clusters
            if selectedInsightClusterKey == nil || !clusters.contains(where: { $0.key == selectedInsightClusterKey }) {
                selectedInsightClusterKey = clusters.first?.key
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runWikiSearch() async {
        let q = wikiQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            // `wiki.search` returns a direct JSON array!
            let res = try await client.openClawNativeRequest("wiki.search", params: .object([
                "agentId": .string(selectedAgentId),
                "query": .string(q),
                "maxResults": .number(25),
                "corpus": .string(wikiSearchCorpus),
                "backend": .string(wikiSearchBackend),
            ]), timeout: .seconds(45))
            let arr = res.array ?? res["results"]?.array ?? []
            wikiSearchHits = arr.enumerated().compactMap { idx, r in
                let lookup = RosterText.trimmed(r["lookup"]) ?? RosterText.trimmed(r["path"]) ?? ""
                let title = RosterText.trimmed(r["title"]) ?? lookup
                guard !title.isEmpty else { return nil }
                return WikiSearchHit(
                    id: "\(idx):\(lookup):\(title)",
                    lookup: lookup.isEmpty ? title : lookup,
                    title: title,
                    kind: r["kind"]?.string ?? "page",
                    corpus: r["corpus"]?.string ?? "wiki",
                    snippet: r["snippet"]?.string ?? "",
                    score: r["score"]?.double,
                    provenanceLabel: RosterText.trimmed(r["provenanceLabel"]),
                    matchedClaimId: RosterText.trimmed(r["matchedClaimId"])
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadWikiTools() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let st = try await client.openClawNativeRequest("wiki.status", params: .object(["agentId": .string(selectedAgentId)]), timeout: .seconds(45))
            let warnings = (st["warnings"]?.array ?? []).compactMap { $0["message"]?.string ?? $0["code"]?.string }
            wikiStatus = WikiStatusSummary(
                vaultScope: st["vaultScope"]?.string ?? "global",
                vaultMode: st["vaultMode"]?.string ?? "isolated",
                renderMode: st["renderMode"]?.string ?? "native",
                vaultExists: st["vaultExists"]?.bool ?? false,
                vaultPath: RosterText.trimmed(st["vaultPath"]),
                warnings: warnings
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let runsRes = try? await client.openClawNativeRequest("wiki.importRuns", params: .object([
            "agentId": .string(selectedAgentId),
            "limit": .number(15),
        ]), timeout: .seconds(30)) {
            wikiImportRuns = (runsRes["runs"]?.array ?? []).compactMap { r in
                guard let rid = r["runId"]?.string, !rid.isEmpty else { return nil }
                return WikiImportRun(
                    id: rid,
                    importType: r["importType"]?.string ?? "import",
                    status: r["status"]?.string ?? "applied",
                    appliedAt: RosterText.trimmed(r["appliedAt"]),
                    conversationCount: r["conversationCount"]?.int ?? 0,
                    createdCount: r["createdCount"]?.int ?? 0,
                    updatedCount: r["updatedCount"]?.int ?? 0,
                    skippedCount: r["skippedCount"]?.int ?? 0
                )
            }
        }
    }

    func runWikiAction(_ method: String, label: String) async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest(method, params: .object(["agentId": .string(selectedAgentId)]), timeout: .seconds(60))
            switch method {
            case "wiki.compile":
                let updated = res["updatedFiles"]?.array?.count ?? 0
                let claims = res["claimCount"]?.int ?? 0
                noticeMessage = "Compiled vault (\(claims) claims, \(updated) updated file(s))."
                await loadWikiOverview()
            case "wiki.lint":
                let issues: [WikiLintIssue] = (res["issues"]?.array ?? []).enumerated().compactMap { idx, i in
                    guard let msg = i["message"]?.string else { return nil }
                    return WikiLintIssue(
                        id: "\(idx):\(i["code"]?.string ?? ""):\(i["path"]?.string ?? "")",
                        severity: i["severity"]?.string ?? "warning",
                        category: i["category"]?.string ?? "general",
                        path: RosterText.trimmed(i["path"]),
                        message: msg
                    )
                }
                wikiLintIssues = issues
                noticeMessage = issues.isEmpty ? "Lint passed with 0 issues." : "Lint found \(issues.count) issue(s)."
            case "wiki.doctor":
                wikiDoctorHealthy = res["healthy"]?.bool
                wikiDoctorFixes = (res["fixes"]?.array ?? []).compactMap { $0["message"]?.string ?? $0["code"]?.string }
                let warnCount = res["warningCount"]?.int ?? 0
                noticeMessage = (wikiDoctorHealthy == true) ? "Wiki vault is healthy." : "Wiki doctor reported \(warnCount) warning(s)."
            case "wiki.init":
                noticeMessage = "Initialized wiki vault."
                await loadWikiTools()
                await loadWikiOverview()
            case "wiki.bridge.import":
                noticeMessage = "Synced memory-bridge artifacts into wiki."
                await loadWikiOverview()
            default:
                noticeMessage = "\(label) completed."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Memory Engine & Add-On Settings

    func setMemoryEngineSlot(_ newSlot: String) async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        let patchObj: JSONValue = .object([
            "plugins": .object([
                "slots": .object([
                    "memory": .string(newSlot),
                ]),
            ]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patchObj,
                note: "memory: select engine slot \(newSlot)",
                baseHash: configBaseHash
            )
            noticeMessage = newSlot == "none" ? "Memory engine turned off." : "Selected memory engine \(newSlot)."
            await loadStatus()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func setPluginEnabled(pluginId: String, enabled: Bool) async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("plugins.setEnabled", params: .object([
                "pluginId": .string(pluginId),
                "enabled": .bool(enabled),
            ]), timeout: .seconds(30))
            noticeMessage = enabled ? "Enabled \(pluginId)." : "Disabled \(pluginId)."
            await loadSettingsState()
            if pluginId == "memory-wiki" && enabled && tab == .wiki {
                await loadWikiOverview()
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveMemoryPreferences() async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        var root: [String: JSONValue] = [
            "memory": .object([
                "citations": .string(citationsMode),
            ]),
        ]
        if activeMemoryPlugin != nil {
            root["plugins"] = .object([
                "entries": .object([
                    "active-memory": .object([
                        "config": .object([
                            "mode": .string(activeMemoryMode),
                            "queryMode": .string(activeMemoryQueryMode),
                            "logging": .bool(activeMemoryLogging),
                        ]),
                    ]),
                ]),
            ])
        }
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: .object(root),
                note: "memory: update citations and active-memory settings",
                baseHash: configBaseHash
            )
            noticeMessage = "Saved memory preferences."
            await loadSettingsState()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Shortcuts

    func openDreaming() {
        let vc = OpenClawDreamingScreen.make(client: client, account: account, bots: bots, initialAgentId: selectedAgentId)
        host?.navigationController?.pushViewController(vc, animated: true)
    }

    func openMemoryImport() {
        let vc = OpenClawMemoryImportScreen.make(client: client, account: account, bots: bots, initialAgentId: selectedAgentId)
        host?.navigationController?.pushViewController(vc, animated: true)
    }
}

struct OpenClawMemoryWikiView: View {
    @Bindable var model: OpenClawMemoryWikiModel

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
                        Task { await model.handleAgentChanged() }
                    }
                }
            }

            Section {
                HQSegmentedPicker(
                    "View",
                    options: OpenClawMemoryWikiModel.Tab.allCases.map { ($0.rawValue, $0) },
                    selection: $model.tab
                )
                .labelsHidden()
                .onChange(of: model.tab) { _, next in
                    if next == .wiki, model.wikiAvailability == .idle {
                        Task { await model.loadWikiOverview() }
                    } else if next == .settings {
                        Task { await model.loadSettingsState() }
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
            case .search:
                searchSections
            case .wiki:
                OpenClawWikiTabSections(model: model)
            case .settings:
                settingsSections
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadStatus() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed", "plugins.changed", "plugins.controlUi.changed"]) { _ in
            await model.loadStatus()
        }
        .sheet(item: $model.activeFilePreview) { preview in
            OpenClawMemoryFilePreviewSheet(preview: preview)
        }
        .sheet(item: $model.activeWikiPage) { _ in
            OpenClawWikiPageSheet(model: model)
        }
    }

    // MARK: Search Tab

    @ViewBuilder private var searchSections: some View {
        Section {
            HStack {
                TextField("Search agent memories…", text: $model.query)
                    .font(Font.hq(.body))
                    .submitLabel(.search)
                    .onSubmit { Task { await model.runSearch() } }
                Button(model.busy ? "…" : "Search") {
                    Task { await model.runSearch() }
                }
                .font(Font.hq(.subheadline))
                .disabled(model.busy)
            }
            HQSegmentedPicker(
                "Source",
                options: OpenClawMemoryWikiModel.SourceFilter.allCases.map { ($0.rawValue, $0) },
                selection: $model.sourceFilter
            )
            .labelsHidden()
            TextField("Min score (optional, e.g. 0.5)", text: $model.minScoreText)
                .font(Font.hq(.footnote))
                .keyboardType(.decimalPad)
        }

        if model.searchStale || model.searchWarning != nil || model.searchAction != nil {
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Label(
                        model.searchWarning ?? "Memory index may be stale.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqOrange)
                    if let action = model.searchAction {
                        Text(action)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
            }
        }

        Section {
            if model.searchResults.isEmpty {
                Text("Enter a query to search semantic and full-text memory on your OpenClaw gateway (supports v1 & v2 provider-runtime).")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.searchResults) { hit in
                    Button {
                        Task { await model.openSearchHit(hit) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(hit.source == "sessions" ? "Sessions" : "Memory")
                                    .font(Font.hq(.caption2).weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.hqTint.opacity(0.12))
                                    .foregroundStyle(Color.hqTint)
                                    .clipShape(Capsule())
                                Text(lineLocationLabel(hit))
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel)
                                    .lineLimit(1)
                                Spacer()
                                if let score = hit.score {
                                    Text(String(format: "%.2f", score))
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                                if hit.canPreviewFile {
                                    Image(systemName: "chevron.right")
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                            }
                            Text(hit.snippet)
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                    .disabled(!hit.canPreviewFile)
                }
            }
        } header: {
            let modeLabel: String = {
                switch model.searchMode.lowercased() {
                case "hybrid": "Hybrid"
                case "fts-only": "Keyword"
                case "v2": "v2 Runtime"
                case "partial": "Partial v2"
                default: model.searchMode
                }
            }()
            let parts = [
                model.searchResults.isEmpty ? "Results" : "Results (\(model.searchResults.count))",
                model.searchProvider.isEmpty ? nil : model.searchProvider,
                modeLabel.isEmpty ? nil : modeLabel,
            ].compactMap { $0 }
            HQSectionLabel { Text(parts.joined(separator: " · ")) }
        }
    }

    // MARK: Settings Tab

    @ViewBuilder private var settingsSections: some View {
        Section {
            let currentSlotId = model.memorySlot.pluginId ?? "none"
            Picker("Memory Engine", selection: Binding(
                get: { currentSlotId },
                set: { next in Task { await model.setMemoryEngineSlot(next) } }
            )) {
                Text("Off (none)").tag("none")
                if !model.memoryEnginePlugins.contains(where: { $0.id == "memory-core" }) {
                    Text("OpenClaw Memory (memory-core)").tag("memory-core")
                }
                ForEach(model.memoryEnginePlugins) { pl in
                    Text(pl.name).tag(pl.id)
                }
            }
            .disabled(model.busy || !model.isAdmin)

            if let owner = model.slotOwnerPlugin, !owner.enabled {
                HStack {
                    Text("\(owner.name) is currently disabled.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                    Spacer()
                    Button("Enable") {
                        Task { await model.setPluginEnabled(pluginId: owner.id, enabled: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || !model.isAdmin)
                }
            }
        } header: {
            HQSectionLabel { Text("Memory Engine (`plugins.slots.memory`)") }
        }

        Section {
            if let am = model.activeMemoryPlugin {
                Toggle("Active Memory", isOn: Binding(
                    get: { am.enabled },
                    set: { next in Task { await model.setPluginEnabled(pluginId: am.id, enabled: next) } }
                ))
                .disabled(model.busy || !model.isAdmin || !am.mutationAllowed)
            }
            if let mw = model.memoryWikiPlugin {
                Toggle("Memory Wiki", isOn: Binding(
                    get: { mw.enabled },
                    set: { next in Task { await model.setPluginEnabled(pluginId: mw.id, enabled: next) } }
                ))
                .disabled(model.busy || !model.isAdmin || !mw.mutationAllowed)
            }
            if model.activeMemoryPlugin == nil && model.memoryWikiPlugin == nil {
                Text("Memory add-on plugins (`active-memory`, `memory-wiki`) were not reported by `plugins.list`.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        } header: {
            HQSectionLabel { Text("Memory Add-Ons") }
        }

        Section {
            Picker("Memory Citations", selection: $model.citationsMode) {
                Text("Auto").tag("auto")
                Text("On").tag("on")
                Text("Off").tag("off")
            }
            .disabled(!model.isAdmin)

            if model.activeMemoryPlugin != nil {
                Picker("Active Memory Mode", selection: $model.activeMemoryMode) {
                    Text("Escalate").tag("escalate")
                    Text("Always").tag("always")
                    Text("Off").tag("off")
                }
                .disabled(!model.isAdmin)

                Picker("Active Memory Query", selection: $model.activeMemoryQueryMode) {
                    Text("Message").tag("message")
                    Text("Recent").tag("recent")
                    Text("Full").tag("full")
                }
                .disabled(!model.isAdmin)

                Toggle("Active Memory Logging", isOn: $model.activeMemoryLogging)
                    .disabled(!model.isAdmin)
            }

            Button(model.busy ? "Saving…" : "Save Memory Preferences") {
                Task { await model.saveMemoryPreferences() }
            }
            .disabled(model.busy || !model.isAdmin)
        } header: {
            HQSectionLabel { Text("Search & Recall Preferences") }
        }

        Section {
            Button {
                model.openDreaming()
            } label: {
                Label("Dreaming & Dream Diary…", systemImage: "moon.stars")
            }
            Button {
                model.openMemoryImport()
            } label: {
                Label("Memory Import & Session Backfill…", systemImage: "square.and.arrow.down")
            }
        } header: {
            HQSectionLabel { Text("Related Memory Tools") }
        }
    }

    private func lineLocationLabel(_ hit: OpenClawMemoryWikiModel.SearchHit) -> String {
        if let s = hit.startLine, let e = hit.endLine {
            return "\(hit.path) · L\(s)–\(e)"
        }
        if let s = hit.startLine {
            return "\(hit.path) · L\(s)"
        }
        return hit.path
    }
}
