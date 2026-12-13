// OpenClaw-native Plugins Hub (`plugins.list`, `plugins.inspect`, `plugins.setEnabled`, `plugins.install` with
// 6-stage `plugins.install.progress`, Capability Consent & Install Policy Warning sheets, `plugins.uninstall`,
// `plugins.reload`, `plugins.refresh`, `plugins.catalog.{browse,categories,get}`, `plugins.skills.read`,
// `plugins.credentials.inspect`, `plugins.uiDescriptors`, and live `plugins.changed` WS updates).
//
// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift), as the web's store-style hub:
// head, the hub tabs (Plugins · Skills · Skill workshop), one search field, filter chips, then shelves of cards
// (Installed plugins, Featured, Trending, Available, Explore plugins) and the Plugin apps card. A card opens the
// plugin's own page (Plugins/OpenClawPluginDetailSheets.swift), pushed; consent and uninstall stay sheets.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawPluginsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, hubAgentId: String? = nil) -> UIViewController {
        let model = OpenClawPluginsModel(client: client, account: account)
        model.hubAgentId = hubAgentId
        let page = MorePageController(title: OpenClawPageTitle.plugins, identifier: "openclaw.plugins.page", OpenClawPluginsView(model: model))
        page.retained = [model]
        model.host = page
        page.keyRefresh = { [weak model] in Task { await model?.loadInstalled() } }
        page.onAppear = { [weak model] in
            model?.front = OpenClawPluginsModel.hubPage
            Task { await model?.loadInstalled() }
        }
        if !DeviceWord.isMac {
            // Reload and the page's menu: in the bar on a phone or an iPad, in the page's head on the Mac.
            let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
                Task { await model?.reloadEverything() }
            })
            refresh.accessibilityLabel = "Refresh"
            refresh.accessibilityIdentifier = "openclaw.plugins.refresh"
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
                UIAction(title: "Refresh Plugin Registry", image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak model] _ in
                    Task { await model?.refreshRegistryIfAllowed() }
                },
                UIAction(title: "Learn more", image: UIImage(systemName: "book")) { [weak model] _ in
                    model?.openDocs()
                },
            ]))
            more.accessibilityLabel = "More"
            more.accessibilityIdentifier = "openclaw.plugins.more"
            page.navigationItem.rightBarButtonItems = [more, refresh]
        }
        return page
    }
}

@MainActor @Observable
final class OpenClawPluginsModel {
    enum Tab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case catalog = "Catalog"
        case surfaces = "UI Surfaces"
        var id: String { rawValue }
    }

    enum CatalogIntent: String, CaseIterable, Identifiable {
        case all = "all"
        case featured = "featured"
        case trending = "trending"
        case official = "official"
        case bundled = "bundled"
        var id: String { rawValue }
        var label: String { rawValue.capitalized }
        var symbol: String {
            switch self {
            case .all: "square.grid.2x2"
            case .featured: "star"
            case .trending: "chart.bar"
            case .official: "checkmark.shield"
            case .bundled: "powerplug"
            }
        }
    }

    struct PluginRow: Identifiable, Hashable {
        var id: String
        var name: String
        var description: String
        var version: String?
        var origin: String?
        var installed: Bool
        var state: String
        var enabled: Bool
        /// Defaults to `false` (bundled & uninstalled rows are NOT removable!).
        var removable: Bool
        var runtimeState: String?
        var error: String?
        var catalogId: String?
        var clawhubPackage: String?
        var installSource: String?
        var installPluginId: String?
    }

    struct CatalogItem: Identifiable, Hashable {
        var id: String
        var name: String
        var summary: String
        var author: String?
        var version: String?
        var official: Bool
        var verificationTier: String?
        var installed: Bool
        var localAction: String // install | manage | unavailable
        var localInstallSource: String? // clawhub | official
        var packageName: String?
        var pluginId: String?
        var downloads: Int? = nil
        var categories: [String] = []
    }

    struct Category: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct SurfaceTabRow: Identifiable, Hashable {
        var id: String
        var label: String
        var pluginName: String
        var surface: String
        var description: String?
        var url: URL?
    }

    struct CredentialRow: Identifiable, Hashable {
        var id: String { path.joined(separator: ".") }
        var path: [String]
        var label: String
        var status: String
        var envVars: [String]
    }

    struct PluginInspection: Identifiable {
        var id: String
        var name: String
        var version: String?
        var description: String
        var tools: [String]
        var channels: [String]
        var providers: [String]
        var skills: [String]
        var mcpServers: [String]
        var trustDisposition: String?
        var trustReasons: [String]
        var unavailableSummary: String?
        var credentials: [CredentialRow]
        var mcpAuthNotes: [String]
        var reviewToken: String?
        var readme: String?
        /// What the plugin may do under the policy in force (`grants`); nil when the gateway does not say.
        var promptContextAllowed: Bool? = nil
        var conversationAllowed: Bool? = nil
        var modelOverrideAllowed: Bool? = nil
    }

    struct CatalogDetail: Identifiable {
        var id: String
        var name: String
        var summary: String
        var author: String?
        var version: String?
        var official: Bool
        var verification: String?
        var security: String?
        var skills: [String]
        var mcpServers: [String]
        var readme: String?
        var item: CatalogItem
        var securityAuditURL: String? = nil
        var repository: String? = nil
        var documentation: String? = nil
    }

    struct ConsentPrompt: Identifiable {
        var id = UUID().uuidString
        var title: String
        var widened: Bool
        var reviewToken: String
        var inspection: PluginInspection?
        var retryAction: @MainActor (String) async -> Void
    }

    struct PolicyWarningPrompt: Identifiable {
        var id = UUID().uuidString
        var title: String
        var message: String
        var retryAction: @MainActor () async -> Void
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private var activeInstallRequestId: String?
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()
    /// The hub page, to push a plugin's page, a whole shelf, or MCP from.
    @ObservationIgnored weak var host: UIViewController?
    /// The plugin page on show (popped after an uninstall, or once a catalog plugin is installed).
    @ObservationIgnored weak var detailPage: UIViewController?

    static let hubPage = "hub"
    static let docsURL = "https://docs.openclaw.ai/plugins/manage-plugins"
    /// Which of this model's pages is in front: the one that presents the consent, warning and uninstall sheets.
    var front = OpenClawPluginsModel.hubPage

    var tab: Tab = .installed
    var allPlugins: [PluginRow] = []
    var mutationAllowed = true
    var catalogItems: [CatalogItem] = []
    var categories: [Category] = []
    var selectedIntent: CatalogIntent = .all
    var selectedCategory: String?
    var searchQuery = ""
    var catalogNextCursor: String?
    var catalogRemoteError: String?
    /// Catalog results belong to the whole filter, including category chips and the search field.
    struct CatalogFilter: Equatable {
        var query: String
        var intent: CatalogIntent
        var category: String?
    }
    var catalogFilter: CatalogFilter { CatalogFilter(query: trimmedQuery, intent: selectedIntent, category: selectedCategory) }
    private var displayedFilter: CatalogFilter?
    var catalogPending: Bool { displayedFilter != catalogFilter }
    private(set) var catalogError: String?
    @ObservationIgnored private var catalogRequest = 0
    var featuredItems: [CatalogItem] = []
    var trendingItems: [CatalogItem] = []
    var showAllInstalled = false

    var surfaces: [SurfaceTabRow] = []
    var openingSurface: SurfaceTabRow?

    // Detail & consent sheets
    var inspection: PluginInspection?
    var catalogDetail: CatalogDetail?
    var consentPrompt: ConsentPrompt?
    var policyWarningPrompt: PolicyWarningPrompt?
    var uninstallCandidate: PluginRow?
    var uninstallKeepFiles = false

    // Single-flight lifecycle lock (OpenClaw server uses `withPluginLifecycleLease({ waitMs: 0 })`!)
    var mutationInFlight = false
    var installProgressText: String?
    var loading = false
    var browsing = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "plugins.install")
    }

    var canMutate: Bool { isAdmin && mutationAllowed && !mutationInFlight }
    /// This device may change plugins at all (a button shows, and greys while a change is on its way).
    var mayMutate: Bool { isAdmin && mutationAllowed }

    var trimmedQuery: String { searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// A search or a filter chip is on: the shelves give way to one grid of results.
    var isFiltering: Bool { !trimmedQuery.isEmpty || selectedIntent != .all || selectedCategory != nil }

    /// Installed plugins the search field's words name.
    var installedMatches: [PluginRow] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return [] }
        return installedPlugins.filter {
            $0.name.lowercased().contains(q) || $0.id.lowercased().contains(q) || $0.description.lowercased().contains(q)
        }
    }

    var installedPlugins: [PluginRow] { allPlugins.filter(\.installed) }
    var availablePlugins: [PluginRow] { allPlugins.filter { !$0.installed } }

    // MARK: Loading

    func loadInstalled() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("plugins.list", params: .object([:]), timeout: .seconds(20))
            mutationAllowed = res["mutationAllowed"]?.bool ?? true
            allPlugins = (res["plugins"]?.array ?? []).compactMap { p in
                guard let id = RosterText.trimmed(p["id"]) else { return nil }
                let inst = p["install"]
                return PluginRow(
                    id: id,
                    name: RosterText.trimmed(p["name"]) ?? id,
                    description: p["description"]?.string ?? "",
                    version: RosterText.trimmed(p["version"]),
                    origin: RosterText.trimmed(p["origin"]),
                    installed: p["installed"]?.bool ?? false,
                    state: p["state"]?.string ?? "disabled",
                    enabled: p["enabled"]?.bool ?? false,
                    removable: p["removable"]?.bool ?? false,
                    runtimeState: RosterText.trimmed(p["runtime"]?["state"]),
                    error: RosterText.trimmed(p["error"]) ?? RosterText.trimmed(p["runtime"]?["error"]),
                    catalogId: RosterText.trimmed(p["catalogId"]),
                    clawhubPackage: RosterText.trimmed(p["clawhubPackage"]) ?? RosterText.trimmed(inst?["packageName"]),
                    installSource: RosterText.trimmed(inst?["source"]),
                    installPluginId: RosterText.trimmed(inst?["pluginId"])
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let ui = try? await client.openClawNativeRequest("plugins.uiDescriptors", params: .object([:]), timeout: .seconds(15)) {
            let surfaceUrls = ui["pluginSurfaceUrls"]?.object ?? [:]
            var list: [SurfaceTabRow] = []
            for tab in ui["controlUiTabs"]?.array ?? [] {
                guard let id = RosterText.trimmed(tab["id"]) ?? RosterText.trimmed(tab["path"]),
                      let label = RosterText.trimmed(tab["label"]) ?? RosterText.trimmed(tab["title"]) else { continue }
                let rawPath = RosterText.trimmed(tab["url"]) ?? RosterText.trimmed(tab["path"])
                let resolved = rawPath.flatMap {
                    OpenClawDashboardsSupport.resolveSameOriginFrameURL(frameUrl: $0, gatewayBaseURL: account.baseURL)
                }
                list.append(SurfaceTabRow(
                    id: "tab:\(id)",
                    label: label,
                    pluginName: RosterText.trimmed(tab["pluginId"]) ?? "Plugin",
                    surface: "control-ui-tab",
                    description: RosterText.trimmed(tab["description"]),
                    url: resolved
                ))
            }
            for d in ui["descriptors"]?.array ?? [] {
                guard let id = RosterText.trimmed(d["id"]), let label = RosterText.trimmed(d["label"]) else { continue }
                let surf = d["surface"]?.string ?? "tab"
                let url = RosterText.trimmed(surfaceUrls[surf]).flatMap {
                    OpenClawDashboardsSupport.resolveSameOriginFrameURL(frameUrl: $0, gatewayBaseURL: account.baseURL)
                }
                list.append(SurfaceTabRow(
                    id: "\(d["pluginId"]?.string ?? ""):\(id)",
                    label: label,
                    pluginName: RosterText.trimmed(d["pluginName"]) ?? RosterText.trimmed(d["pluginId"]) ?? "Plugin",
                    surface: surf,
                    description: RosterText.trimmed(d["description"]),
                    url: url
                ))
            }
            surfaces = list
        }
    }

    func browseCatalog(append: Bool = false) async {
        guard !append || (!catalogPending && !browsing && trimmedQuery.isEmpty && catalogNextCursor != nil) else { return }
        let filter = catalogFilter
        catalogRequest += 1
        let request = catalogRequest
        browsing = true
        catalogError = nil
        if !append { catalogRemoteError = nil }
        defer { if request == catalogRequest { browsing = false } }

        if categories.isEmpty,
           let cats = try? await client.openClawNativeRequest("plugins.catalog.categories", params: .object([:]), timeout: .seconds(15)) {
            categories = (cats["categories"]?.array ?? []).compactMap { c in
                guard let slug = c["slug"]?.string, let label = c["label"]?.string else { return nil }
                return Category(id: slug, label: label)
            }
        }

        guard request == catalogRequest, filter == catalogFilter, !Task.isCancelled else { return }
        var params: [String: JSONValue] = [
            "pageSize": .number(40),
            "intent": .string(filter.intent.rawValue),
        ]
        let q = filter.query
        if !q.isEmpty {
            // OpenClaw rejects `query` + `cursor` together (`plugins-CiKmNuLM.mjs:300-303`)!
            params["query"] = .string(q)
        } else if append, let cursor = catalogNextCursor, !cursor.isEmpty {
            params["cursor"] = .string(cursor)
        }
        if let selectedCategory { params["category"] = .string(selectedCategory) }

        do {
            let res = try await client.openClawNativeRequest("plugins.catalog.browse", params: .object(params), timeout: .seconds(25))
            guard request == catalogRequest, filter == catalogFilter, !Task.isCancelled else { return }
            displayedFilter = filter
            catalogRemoteError = RosterText.trimmed(res["remoteError"])
            catalogNextCursor = RosterText.trimmed(res["nextCursor"])
            let rows = Self.catalogItems(from: res)
            if append {
                let seen = Set(catalogItems.map(\.id))
                catalogItems.append(contentsOf: rows.filter { !seen.contains($0.id) })
            } else {
                catalogItems = rows
            }
        } catch {
            guard request == catalogRequest, filter == catalogFilter, !Task.isCancelled else { return }
            if catalogPending {
                displayedFilter = filter
                catalogItems = []
                catalogNextCursor = nil
            }
            catalogError = OpenClawErrors.message(for: error)
        }
    }

    private static func catalogItems(from res: JSONValue) -> [CatalogItem] {
        (res["items"]?.array ?? []).compactMap { item in
            guard let id = item["id"]?.string else { return nil }
            let cat = item["catalog"]?.object ?? [:]
            let local = item["local"]?.object ?? [:]
            return CatalogItem(
                id: id,
                name: cat["name"]?.string ?? id,
                summary: cat["summary"]?.string ?? "",
                author: RosterText.trimmed(cat["author"]),
                version: RosterText.trimmed(cat["latestVersion"]),
                official: cat["official"]?.bool ?? false,
                verificationTier: RosterText.trimmed(cat["verificationTier"]),
                installed: local["installed"]?.bool ?? false,
                localAction: local["action"]?.string ?? "install",
                localInstallSource: RosterText.trimmed(local["install"]?["source"]),
                packageName: RosterText.trimmed(local["install"]?["packageName"]) ?? RosterText.trimmed(cat["packageName"]),
                pluginId: RosterText.trimmed(local["install"]?["pluginId"]) ?? RosterText.trimmed(local["pluginId"]),
                downloads: cat["downloads"]?.int,
                categories: (cat["categories"]?.array ?? []).compactMap(\.string)
            )
        }
    }

    /// One read of the catalog for a shelf (Featured, Trending), leaving the page's own results alone.
    func fetchCatalog(intent: CatalogIntent, pageSize: Int) async -> [CatalogItem] {
        guard let res = try? await client.openClawNativeRequest("plugins.catalog.browse", params: .object([
            "pageSize": .number(Double(pageSize)),
            "intent": .string(intent.rawValue),
        ]), timeout: .seconds(25)) else { return [] }
        return Self.catalogItems(from: res)
    }

    func loadShelves() async {
        featuredItems = await fetchCatalog(intent: .featured, pageSize: 8)
        trendingItems = await fetchCatalog(intent: .trending, pageSize: 8)
    }

    /// Reload: the installed list, the catalog on show and its shelves.
    func reloadEverything() async {
        await loadInstalled()
        await browseCatalog()
        await loadShelves()
    }

    func pick(intent: CatalogIntent) {
        guard selectedIntent != intent || selectedCategory != nil else { return }
        selectedCategory = nil
        selectedIntent = intent
    }

    func pick(category: String) {
        selectedIntent = .all
        selectedCategory = selectedCategory == category ? nil : category
    }

    func clearFilters() {
        searchQuery = ""
        selectedCategory = nil
        selectedIntent = .all
    }

    // MARK: Pages (a plugin's own page, a whole shelf, MCP, the hub's other tabs)

    func openDocs() { openExternal(Self.docsURL) }

    func openExternal(_ raw: String) {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    /// Plugins are gateway-wide, but returning to a sibling page should keep its chosen agent.
    var hubAgentId: String?

    func openHub(_ tab: OCSkillsHubTab) {
        OCSkillsHub.open(tab, from: host, client: client, account: account, agentId: hubAgentId)
    }

    func openMCP() {
        push(OpenClawMCPScreen.make(client: client, account: account))
    }

    func openShelf(_ shelf: OCPluginsShelf) {
        let id = "shelf:\(UUID().uuidString)"
        let page = MorePageController(title: shelf.title, identifier: "openclaw.plugins.shelf",
                                      OpenClawPluginShelfView(model: self, shelf: shelf, pageID: id))
        page.onAppear = { [weak self] in self?.front = id }
        push(page)
    }

    private func pushDetail(_ subject: OpenClawPluginDetailSubject) {
        let id = "detail:\(UUID().uuidString)"
        let page = MorePageController(title: subject.name, identifier: "openclaw.plugins.detail",
                                      OpenClawPluginDetailView(model: self, subject: subject, pageID: id))
        page.onAppear = { [weak self] in self?.front = id }
        detailPage = page
        push(page)
    }

    private func push(_ page: UIViewController) {
        page.navigationItem.largeTitleDisplayMode = .never
        host?.navigationController?.pushViewController(page, animated: true)
    }

    /// Leaves the plugin page on show (after an uninstall, or once its plugin is installed).
    func closeDetail() {
        guard let page = detailPage, let nav = page.navigationController, nav.topViewController === page else { return }
        nav.popViewController(animated: true)
    }

    /// A catalog card's tap: the installed plugin's page when it is installed here, the catalog's page otherwise.
    func open(_ item: CatalogItem) async {
        if item.installed, let pid = item.pluginId, let row = installedPlugins.first(where: { $0.id == pid }) {
            await inspect(row)
        } else {
            await openCatalogDetail(item)
        }
    }

    // MARK: Lifecycle Mutations (Single-Flight + Consent + Policy Warning + 6-Stage Progress)

    func handleProgressEvent(_ event: OpenClawServerEvent) {
        guard event.name == "plugins.install.progress" else { return }
        guard let expected = activeInstallRequestId else { return }
        let reqId = event.payload["requestId"]?.string ?? ""
        guard reqId == expected else { return }
        let stage = event.payload["stage"]?.string ?? "working"
        let status = event.payload["status"]?.string ?? ""
        installProgressText = "Installing: \(stage.capitalized) (\(status))"
    }

    func toggle(_ plugin: PluginRow, enabled: Bool, reviewToken: String? = nil) async {
        guard plugin.installed else { return }
        mutationInFlight = true
        errorMessage = nil
        noticeMessage = nil
        defer { mutationInFlight = false }

        var params: [String: JSONValue] = [
            "pluginId": .string(plugin.id),
            "enabled": .bool(enabled),
        ]
        if let reviewToken, !reviewToken.isEmpty {
            params["acknowledgeCapabilities"] = .object(["reviewToken": .string(reviewToken)])
        }
        do {
            let res = try await client.openClawNativeRequest("plugins.setEnabled", params: .object(params), timeout: .seconds(45))
            let restart = res["restartRequired"]?.bool == true ? " (restart recommended)" : ""
            noticeMessage = "\(enabled ? "Enabled" : "Disabled") \(plugin.name)\(restart)."
            await loadInstalled()
        } catch {
            if let consent = OpenClawPluginsSupport.extractCapabilityConsent(error),
               let token = consent.reviewToken {
                let insp = try? await fetchInspection(pluginId: consent.pluginId ?? plugin.id)
                consentPrompt = ConsentPrompt(
                    title: "Approve Capabilities for \(plugin.name)",
                    widened: consent.widened,
                    reviewToken: token,
                    inspection: insp,
                    retryAction: { [weak self] approvedToken in
                        await self?.toggle(plugin, enabled: enabled, reviewToken: approvedToken)
                    }
                )
            } else if let rpc = error as? RPCError, rpc.isTimeout {
                noticeMessage = "Updating \(plugin.name) is still running on the gateway. Pull to refresh shortly."
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func installCatalogItem(
        _ item: CatalogItem,
        mode: String = "install",
        acknowledgePolicyWarning: Bool = false,
        reviewToken: String? = nil
    ) async {
        guard let params = OpenClawPluginsSupport.buildCatalogInstallParams(
            localAction: item.localAction,
            localInstallSource: item.localInstallSource,
            packageName: item.packageName,
            pluginId: item.pluginId,
            catalogId: item.id,
            mode: mode,
            acknowledgePolicyWarning: acknowledgePolicyWarning,
            reviewToken: reviewToken
        ) else {
            errorMessage = "\(item.name) is unavailable for installation on this gateway."
            return
        }

        mutationInFlight = true
        errorMessage = nil
        noticeMessage = nil
        installProgressText = "Starting \(mode) for \(item.name)…"
        let reqId = "hq-plug-\(UUID().uuidString.prefix(10).lowercased())"
        // Register expected requestId BEFORE sending so early `plugins.install.progress` events are never missed!
        activeInstallRequestId = reqId
        defer {
            activeInstallRequestId = nil
            installProgressText = nil
            mutationInFlight = false
        }

        do {
            let res = try await client.openClawNativeRequest("plugins.install", params: params, timeout: .seconds(120), requestId: reqId)
            let restart = res["restartRequired"]?.bool == true ? " (restart recommended)" : ""
            noticeMessage = "\(mode == "update" ? "Updated" : "Installed") \(item.name)\(restart)."
            catalogDetail = nil
            if mode != "update" { closeDetail() }
            await loadInstalled()
            await browseCatalog()
            await loadShelves()
        } catch {
            if let consent = OpenClawPluginsSupport.extractCapabilityConsent(error),
               let token = consent.reviewToken {
                let insp = try? await fetchInspection(pluginId: consent.pluginId ?? item.pluginId, catalogId: item.id)
                consentPrompt = ConsentPrompt(
                    title: "Approve Capabilities for \(item.name)",
                    widened: consent.widened,
                    reviewToken: token,
                    inspection: insp,
                    retryAction: { [weak self] approvedToken in
                        await self?.installCatalogItem(item, mode: mode, acknowledgePolicyWarning: acknowledgePolicyWarning, reviewToken: approvedToken)
                    }
                )
            } else if OpenClawPluginsSupport.needsInstallPolicyWarningAck(error) {
                policyWarningPrompt = PolicyWarningPrompt(
                    title: "Install Policy Warning",
                    message: OpenClawErrors.message(for: error),
                    retryAction: { [weak self] in
                        await self?.installCatalogItem(item, mode: mode, acknowledgePolicyWarning: true, reviewToken: reviewToken)
                    }
                )
            } else if let rpc = error as? RPCError, rpc.isTimeout {
                noticeMessage = "Install of \(item.name) is still running on the gateway. Pull to refresh shortly."
            } else {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    func updateInstalledPlugin(_ plugin: PluginRow) async {
        let synthetic = CatalogItem(
            id: plugin.catalogId ?? plugin.id,
            name: plugin.name,
            summary: plugin.description,
            author: nil,
            version: plugin.version,
            official: plugin.origin == "official" || plugin.installSource == "official",
            verificationTier: nil,
            installed: true,
            localAction: "install",
            localInstallSource: plugin.installSource,
            packageName: plugin.clawhubPackage,
            pluginId: plugin.installPluginId ?? plugin.id
        )
        await installCatalogItem(synthetic, mode: "update")
    }

    func installAvailablePlugin(_ plugin: PluginRow) async {
        let synthetic = CatalogItem(
            id: plugin.catalogId ?? plugin.id,
            name: plugin.name,
            summary: plugin.description,
            author: nil,
            version: plugin.version,
            official: plugin.installSource == "official",
            verificationTier: nil,
            installed: false,
            localAction: "install",
            localInstallSource: plugin.installSource,
            packageName: plugin.clawhubPackage,
            pluginId: plugin.installPluginId ?? plugin.id
        )
        await installCatalogItem(synthetic, mode: "install")
    }

    func confirmAndUninstall(_ plugin: PluginRow, keepFiles: Bool) async {
        mutationInFlight = true
        errorMessage = nil
        noticeMessage = nil
        defer { mutationInFlight = false }
        var params: [String: JSONValue] = ["pluginId": .string(plugin.id)]
        if keepFiles { params["keepFiles"] = .bool(true) }
        do {
            _ = try await client.openClawNativeRequest("plugins.uninstall", params: .object(params), timeout: .seconds(45))
            uninstallCandidate = nil
            inspection = nil
            noticeMessage = "Uninstalled \(plugin.name)."
            await loadInstalled()
            // Leave the plugin page once the uninstall sheet has had the list's read to finish closing.
            closeDetail()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func reloadPlugin(_ pluginId: String) async {
        mutationInFlight = true
        errorMessage = nil
        defer { mutationInFlight = false }
        do {
            _ = try await client.openClawNativeRequest("plugins.reload", params: .object([
                "plugins": .array([.object(["pluginId": .string(pluginId)])]),
            ]), timeout: .seconds(45))
            noticeMessage = "Reloaded plugin \(pluginId)."
            await loadInstalled()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// The navigation bar's menu row: the head's button only shows to a device that may change plugins.
    func refreshRegistryIfAllowed() async {
        guard mayMutate else {
            errorMessage = "This device can't change plugins on this gateway."
            return
        }
        guard !mutationInFlight else { return }
        await refreshAllPlugins()
    }

    func refreshAllPlugins() async {
        mutationInFlight = true
        errorMessage = nil
        defer { mutationInFlight = false }
        do {
            _ = try await client.openClawNativeRequest("plugins.refresh", params: .object([:]), timeout: .seconds(45))
            noticeMessage = "Refreshed plugin inventory."
            await loadInstalled()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Inspect & Catalog Detail

    func inspect(_ plugin: PluginRow) async {
        errorMessage = nil
        do {
            let info = try await fetchInspection(pluginId: plugin.id)
            inspection = info
            pushDetail(.installed(info))
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openCatalogDetail(_ item: CatalogItem) async {
        errorMessage = nil
        do {
            let res = try await client.openClawNativeRequest("plugins.catalog.get", params: .object([
                "id": .string(item.id),
            ]), timeout: .seconds(20))
            let det = res["detail"] ?? .object([:])
            let detail = CatalogDetail(
                id: item.id,
                name: item.name,
                summary: item.summary,
                author: RosterText.trimmed(det["author"]) ?? item.author,
                version: item.version,
                official: item.official,
                verification: RosterText.trimmed(det["verification"]?["tier"]) ?? item.verificationTier,
                security: RosterText.trimmed(det["security"]?["verdict"]) ?? RosterText.trimmed(det["security"]?["status"]),
                skills: (det["skills"]?.array ?? []).compactMap { $0.string ?? RosterText.trimmed($0["name"]) },
                mcpServers: (det["mcpServers"]?.array ?? []).compactMap { $0.string ?? RosterText.trimmed($0["name"]) },
                readme: RosterText.trimmed(det["readme"]),
                item: item,
                securityAuditURL: RosterText.trimmed(det["security"]?["auditUrl"]),
                repository: RosterText.trimmed(det["repositoryUrl"]) ?? RosterText.trimmed(det["verification"]?["sourceRepo"]),
                documentation: RosterText.trimmed(det["documentationUrl"])
            )
            catalogDetail = detail
            pushDetail(.catalog(detail))
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private static func modelOverride(_ grants: JSONValue?) -> Bool? {
        let llm = grants?["llm"]?["allowModelOverride"]?.bool
        let sub = grants?["subagent"]?["allowModelOverride"]?.bool
        if llm == nil, sub == nil { return grants?.object == nil ? nil : false }
        return llm == true || sub == true
    }

    private func fetchInspection(pluginId: String?, catalogId: String? = nil) async throws -> PluginInspection {
        let params: JSONValue = if let pluginId, !pluginId.isEmpty {
            .object(["pluginId": .string(pluginId)])
        } else if let catalogId, !catalogId.isEmpty {
            .object(["catalogId": .string(catalogId)])
        } else {
            .object([:])
        }
        let res = try await client.openClawNativeRequest("plugins.inspect", params: params, timeout: .seconds(20))
        let declared = res["declared"]?.object ?? [:]
        let plug = res["plugin"]
        let creds: [CredentialRow] = (res["credentials"]?.array ?? []).compactMap { c in
            let path = (c["path"]?.array ?? []).compactMap(\.string)
            guard !path.isEmpty else { return nil }
            return CredentialRow(
                path: path,
                label: RosterText.trimmed(c["label"]) ?? path.joined(separator: "."),
                status: c["status"]?.string ?? "missing",
                envVars: (c["envVars"]?.array ?? []).compactMap(\.string)
            )
        }
        let mcpAuth: [String] = (res["mcpAuth"]?.array ?? []).compactMap { m in
            guard let name = m["serverName"]?.string, let st = m["state"]?.string else { return nil }
            return "\(name): \(st)"
        }
        let unavailCaps = (res["components"]?["unavailable"]?["capabilities"]?.array ?? []).compactMap(\.string)
        let id = RosterText.trimmed(plug?["id"]) ?? pluginId ?? catalogId ?? "plugin"
        return PluginInspection(
            id: id,
            name: RosterText.trimmed(plug?["name"]) ?? id,
            version: RosterText.trimmed(plug?["version"]),
            description: plug?["description"]?.string ?? "",
            tools: declared["tools"]?.array?.compactMap(\.string) ?? [],
            channels: declared["channels"]?.array?.compactMap(\.string) ?? [],
            providers: declared["providers"]?.array?.compactMap(\.string) ?? [],
            skills: declared["skills"]?.array?.compactMap(\.string) ?? [],
            mcpServers: declared["mcpServers"]?.array?.compactMap(\.string) ?? [],
            trustDisposition: RosterText.trimmed(res["trust"]?["disposition"]),
            trustReasons: (res["trust"]?["reasons"]?.array ?? []).compactMap(\.string),
            unavailableSummary: unavailCaps.isEmpty ? nil : unavailCaps.joined(separator: ", "),
            credentials: creds,
            mcpAuthNotes: mcpAuth,
            reviewToken: RosterText.trimmed(res["reviewToken"]),
            readme: RosterText.trimmed(res["overview"]?["readme"]),
            promptContextAllowed: res["grants"]?["hooks"]?["allowPromptInjection"]?["effective"]?.bool,
            conversationAllowed: res["grants"]?["hooks"]?["allowConversationAccess"]?["effective"]?.bool,
            modelOverrideAllowed: Self.modelOverride(res["grants"])
        )
    }
}


// MARK: - The hub page

struct OpenClawPluginsView: View {
    @Bindable var model: OpenClawPluginsModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage {
            OCPageHead(subtitle: "Add tools and services to OpenClaw.",
                       learnMore: URL(string: OpenClawPluginsModel.docsURL),
                       openHelp: { model.openDocs() }) {
                if DeviceWord.isMac { OCPluginsHeadActions(model: model) }
            }
            OCSkillsHubTabs(current: .plugins) { model.openHub($0) }
            OCSearchField("Search plugins", text: $model.searchQuery)
                .submitLabel(.search)
                .onSubmit { Task { await model.browseCatalog(append: false) } }
                .accessibilityIdentifier("openclaw.plugins.search")
            OCPluginsFilterChips(model: model)
            OCPluginsBanners(model: model)
            if model.isFiltering {
                OCPluginsResults(model: model, wide: wide)
            } else {
                OCPluginsShelves(model: model, wide: wide)
            }
        }
        .refreshable { await model.reloadEverything() }
        .task {
            if model.featuredItems.isEmpty && model.trendingItems.isEmpty { await model.loadShelves() }
        }
        .task(id: model.catalogFilter) {
            // The field searches as you type, a moment after the last key.
            if !model.trimmedQuery.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled, model.catalogPending else { return }
            await model.browseCatalog()
        }
        .onOpenClawEvents(client: model.client, matching: ["plugins.changed", "plugins.install.progress", "plugins.controlUi.changed"]) { ev in
            if ev.name == "plugins.install.progress" {
                model.handleProgressEvent(ev)
            } else {
                await model.loadInstalled()
            }
        }
        .modifier(OpenClawPluginSheets(model: model, page: OpenClawPluginsModel.hubPage))
    }
}

/// The head's buttons on the Mac (a phone and an iPad carry them in the navigation bar).
private struct OCPluginsHeadActions: View {
    var model: OpenClawPluginsModel

    var body: some View {
        if model.mayMutate {
            Button("Refresh Plugin Registry") { Task { await model.refreshAllPlugins() } }
                .ocButton()
                .disabled(model.mutationInFlight)
                .accessibilityIdentifier("openclaw.plugins.registry")
        }
        Button { Task { await model.reloadEverything() } } label: { Image(systemName: "arrow.clockwise") }
            .ocButton(.secondary, iconOnly: true)
            .disabled(model.loading)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("openclaw.plugins.refresh")
    }
}

// MARK: - Filter chips

private struct OCPluginsFilterChips: View {
    var model: OpenClawPluginsModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var selection: String {
        if let category = model.selectedCategory { return "category-\(category)" }
        return "intent-\(model.selectedIntent.id)"
    }

    var body: some View {
        Group {
            if sizeClass == .regular {
                OCChipFlow { chips }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: dp(6)) { chips }.padding(.horizontal, dp(1))
                    }
                    .onChange(of: selection, initial: true) { _, id in
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.plugins.filters")
    }

    @ViewBuilder private var chips: some View {
        ForEach(OpenClawPluginsModel.CatalogIntent.allCases) { intent in
            OCHubFilterChip(title: intent.label, systemImage: intent.symbol,
                            chosen: model.selectedCategory == nil && model.selectedIntent == intent) {
                model.pick(intent: intent)
            }
            .id("intent-\(intent.id)")
        }
        ForEach(model.categories) { category in
            OCHubFilterChip(title: category.label, systemImage: OCPluginsSymbols.category(category.id),
                            chosen: model.selectedCategory == category.id) {
                model.pick(category: category.id)
            }
            .id("category-\(category.id)")
        }
    }
}

@MainActor
enum OCPluginsSymbols {
    /// A small picture for a catalog category, by the words in its slug.
    static func category(_ slug: String) -> String {
        let s = slug.lowercased()
        if s.contains("channel") { return "bubble.left" }
        if s.contains("provider") { return "shippingbox" }
        if s.contains("model") { return "brain" }
        if s.contains("memory") { return "book" }
        if s.contains("context") { return "doc" }
        if s.contains("web") { return "globe" }
        if s.contains("voice") { return "mic" }
        if s.contains("media") { return "photo" }
        if s.contains("tool") { return "wrench.and.screwdriver" }
        if s.contains("runtime") { return "cpu" }
        if s.contains("gateway") { return "server.rack" }
        if s.contains("security") { return "lock" }
        return "tag"
    }

    /// A plugin card's own picture, from the words in its id and name, then from its catalog categories; the
    /// puzzle piece when nothing says more.
    static func plugin(id: String, name: String, categories: [String] = []) -> String {
        let s = "\(id) \(name)".lowercased()
        let table: [(words: [String], symbol: String)] = [
            (["calendar", "schedule", "cron"], "calendar"),
            (["mail", "inbox", "imap", "smtp"], "envelope"),
            (["telegram"], "paperplane"),
            (["whatsapp", "signal", "imessage", "sms", "slack", "discord", "matrix", "chat", "messag"], "bubble.left.and.bubble.right"),
            (["phone", "call", "voice", "speech", "tts", "talk"], "mic"),
            (["board", "kanban", "task", "todo"], "checklist"),
            (["github", "gitlab", "git", "code", "repo"], "chevron.left.forwardslash.chevron.right"),
            (["browser", "web", "search", "fetch", "http"], "globe"),
            (["memory", "notes", "wiki", "knowledge"], "book"),
            (["file", "drive", "storage", "docs"], "folder"),
            (["image", "photo", "camera", "video", "media"], "photo"),
            (["map", "location", "weather"], "map"),
            (["music", "audio", "podcast"], "music.note"),
            (["home", "light", "device"], "house"),
            (["database", "sql", "sheet", "table"], "tablecells"),
            (["security", "auth", "vault", "secret"], "lock"),
            (["model", "provider", "llm"], "brain"),
            (["terminal", "shell", "exec", "runtime"], "terminal"),
            (["gateway", "server", "proxy"], "server.rack"),
        ]
        if let hit = table.first(where: { row in row.words.contains(where: { s.contains($0) }) }) { return hit.symbol }
        for slug in categories {
            let symbol = category(slug)
            if symbol != "tag" { return symbol }
        }
        return "puzzlepiece.extension"
    }
}

// MARK: - Banners (install progress, saved, error, catalog warning)

struct OCPluginsBanners: View {
    var model: OpenClawPluginsModel
    var catalogWarning = true

    var body: some View {
        if let progress = model.installProgressText { OCPluginsProgressBanner(text: progress) }
        if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
        if catalogWarning && !model.catalogPending {
            if let error = model.catalogError {
                OCNotice(error, tone: .bad) {
                    Button("Try Again") { Task { await model.browseCatalog() } }.ocButton()
                }
            } else if let remote = model.catalogRemoteError {
                OCNotice("Catalog warning: \(remote)", tone: .warn)
            }
        }
    }
}

/// The slim install line: a spinner and the step the gateway is on, in the accent.
private struct OCPluginsProgressBanner: View {
    var text: String

    var body: some View {
        let look = OCLook.on
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        HStack(spacing: dp(8)) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(Font.hq(.footnote))
                .foregroundStyle(OCColor.accentText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(8))
        .background(OCColor.accent.opacity(look ? 0.08 : 0.12), in: shape)
        .overlay { if look { shape.strokeBorder(OCColor.accent.opacity(0.32), lineWidth: HQShape.hairline) } }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("openclaw.plugins.progress")
    }
}

// MARK: - Shelves

/// The shelves the hub page and the "View all" pages show.
enum OCPluginsShelf: String {
    case featured, trending

    var title: String {
        switch self {
        case .featured: "Featured"
        case .trending: "Trending"
        }
    }

    var intent: OpenClawPluginsModel.CatalogIntent {
        switch self {
        case .featured: .featured
        case .trending: .trending
        }
    }
}

/// A shelf's bold name, a grey note beside it, and a link or a count at the right.
private struct OCPluginsShelfHead: View {
    var title: String
    var note: String?
    var count: Int?
    var link: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            Text(title)
                .font(Font.hq(.headline))
                .foregroundStyle(Color.hqLabel)
                .accessibilityAddTraits(.isHeader)
            if let note {
                Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let count {
                Text(count.formatted()).font(Font.hq(.caption)).monospacedDigit().foregroundStyle(Color.hqLabel2)
            }
            if let link, let action {
                Button(link, action: action)
                    .buttonStyle(.plain)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .padding(.top, dp(4))
    }
}

/// Cards four across in a wide pane (as many as fit), one per row on a phone.
private struct OCPluginsCardGrid<Content: View>: View {
    var wide: Bool
    @ViewBuilder var content: Content

    var body: some View {
        if wide {
            OCGrid(minimum: 220) { content }
        } else {
            VStack(spacing: dp(8)) { content }
        }
    }
}

private struct OCPluginsShelves: View {
    @Bindable var model: OpenClawPluginsModel
    var wide: Bool

    var body: some View {
        installed
        if !model.featuredItems.isEmpty { catalogShelf(.featured, items: model.featuredItems) }
        if !model.trendingItems.isEmpty { catalogShelf(.trending, items: model.trendingItems) }
        if !model.availablePlugins.isEmpty { available }
        explore
        OCPluginsAppsCard(model: model, wide: wide)
    }

    // Installed plugins: a first row, then "Show all N" opens the rest in place.
    @ViewBuilder private var installed: some View {
        let all = model.installedPlugins
        let room = wide ? 4 : 2
        let shown = model.showAllInstalled ? all : Array(all.prefix(room))
        OCPluginsShelfHead(title: "Installed plugins",
                           link: all.count > room ? (model.showAllInstalled ? "Hide" : "Show all \(all.count)") : nil) {
            model.showAllInstalled.toggle()
        }
        if model.loading && all.isEmpty {
            OCPluginsLoading(text: "Loading plugins…")
        } else if all.isEmpty {
            OCCard { OCEmpty("No optional plugins installed", systemImage: "puzzlepiece.extension") }
        } else {
            OCPluginsCardGrid(wide: wide) {
                ForEach(shown) { plugin in OCPluginsInstalledCard(model: model, plugin: plugin) }
            }
        }
    }

    @ViewBuilder private func catalogShelf(_ shelf: OCPluginsShelf, items: [OpenClawPluginsModel.CatalogItem]) -> some View {
        OCPluginsShelfHead(title: shelf.title, link: "View all") { model.openShelf(shelf) }
        OCPluginsCardGrid(wide: wide) {
            ForEach(items.prefix(wide ? 8 : 2)) { item in OCPluginsCatalogCard(model: model, item: item) }
        }
    }

    @ViewBuilder private var available: some View {
        OCPluginsShelfHead(title: "Available", note: wide ? "Curated plugins that ship with OpenClaw" : "Curated plugins",
                           count: model.availablePlugins.count)
        OCPluginsCardGrid(wide: wide) {
            ForEach(model.availablePlugins) { plugin in OCPluginsAvailableCard(model: model, plugin: plugin) }
        }
    }

    @ViewBuilder private var explore: some View {
        OCPluginsShelfHead(title: "Explore plugins")
        if model.catalogPending || (model.browsing && model.catalogItems.isEmpty) {
            OCPluginsLoading(text: "Loading plugins…")
        } else if model.catalogItems.isEmpty {
            if model.catalogError == nil {
                OCCard {
                    OCEmpty("No catalog plugins available", systemImage: "puzzlepiece.extension") {
                        Button("Refresh") { Task { await model.browseCatalog() } }.ocButton()
                    }
                }
            }
        } else {
            OCPluginsCardGrid(wide: wide) {
                ForEach(model.catalogItems) { item in OCPluginsCatalogCard(model: model, item: item) }
            }
            OCPluginsLoadMore(model: model, wide: wide)
        }
    }
}

/// One grid in place of the shelves while a search or a filter chip is on: installed matches first.
private struct OCPluginsResults: View {
    @Bindable var model: OpenClawPluginsModel
    var wide: Bool

    private var title: String {
        if !model.trimmedQuery.isEmpty { return "Results" }
        if let slug = model.selectedCategory { return model.categories.first { $0.id == slug }?.label ?? "Results" }
        return model.selectedIntent.label
    }

    var body: some View {
        let installed = model.installedMatches
        let installedIds = Set(installed.map(\.id))
        let items = model.catalogPending ? [] : model.catalogItems.filter { item in !(item.pluginId.map(installedIds.contains) ?? false) }
        let waiting = model.catalogPending || (model.browsing && items.isEmpty)
        OCPluginsShelfHead(title: title, count: waiting ? nil : installed.count + items.count)
        if !installed.isEmpty || !items.isEmpty {
            OCPluginsCardGrid(wide: wide) {
                ForEach(installed) { plugin in OCPluginsInstalledCard(model: model, plugin: plugin) }
                ForEach(items) { item in OCPluginsCatalogCard(model: model, item: item) }
            }
        }
        if waiting {
            OCPluginsLoading(text: "Searching plugins…")
        } else if installed.isEmpty && items.isEmpty && model.catalogError == nil {
            OCCard {
                OCEmpty("No matching plugins", systemImage: "magnifyingglass") {
                    Button("Clear Filters") { model.clearFilters() }.ocButton()
                }
            }
        } else {
            OCPluginsLoadMore(model: model, wide: wide)
        }
    }
}

/// "Load more" under the catalog's cards, while the gateway holds a next page (a search has none).
private struct OCPluginsLoadMore: View {
    var model: OpenClawPluginsModel
    var wide: Bool

    var body: some View {
        if model.catalogNextCursor != nil && model.trimmedQuery.isEmpty {
            Button(model.browsing ? "Loading more…" : "Load more") {
                Task { await model.browseCatalog(append: true) }
            }
            .ocButton(.secondary, fullWidth: !wide)
            .frame(minWidth: wide ? dp(220) : nil)
            .frame(maxWidth: .infinity)
            .disabled(model.browsing)
            .accessibilityIdentifier("openclaw.plugins.loadmore")
        }
    }
}

struct OCPluginsLoading: View {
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

// MARK: - Cards

/// A plugin's square icon tile.
struct OCPluginsTile: View {
    var systemName = "puzzlepiece.extension"
    var side: CGFloat = 36

    var body: some View {
        Image(systemName: systemName)
            .font(Font.hq(side > 40 ? .title3 : .subheadline))
            .foregroundStyle(Color.hqLabel)
            .frame(width: dp(side), height: dp(side))
            .ocCardBack(side > 40 ? .control : .small, fill: OCColor.inset)
            .accessibilityHidden(true)
    }
}

/// What an installed plugin's state line says, in the web's words.
@MainActor
enum OCPluginsState {
    static func line(_ plugin: OpenClawPluginsModel.PluginRow) -> (text: String, tone: OCTone) {
        let state = (plugin.runtimeState ?? plugin.state).lowercased()
        if plugin.error?.isEmpty == false || state == "error" { return ("Needs attention", .bad) }
        if plugin.state.lowercased() == "needs-setup" || state == "needs-setup" { return ("Setup required", .warn) }
        if plugin.enabled { return ("Enabled", .ok) }
        return ("Installed · Disabled", .neutral)
    }
}

/// The shell every plugin card shares: tile, name, a grey line, a control at the right, then what the card adds.
private struct OCPluginsCardShell<Source: View, Trailing: View, Foot: View>: View {
    var name: String
    var symbol = "puzzlepiece.extension"
    var open: () -> Void
    @ViewBuilder var source: Source
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var foot: Foot

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(10)) {
                OCPluginsTile(systemName: symbol)
                VStack(alignment: .leading, spacing: dp(1)) {
                    Text(name)
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .lineLimit(1)
                    source
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                trailing
            }
            foot
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .ocCardBack()
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open \(name)", open)
    }
}

/// An installed plugin: its switch on the card, its state under it. The other actions (details, update, reload,
/// uninstall) are on a long press or a right click, and on the page a tap opens.
private struct OCPluginsInstalledCard: View {
    var model: OpenClawPluginsModel
    var plugin: OpenClawPluginsModel.PluginRow

    var body: some View {
        let state = OCPluginsState.line(plugin)
        OCPluginsCardShell(name: plugin.name, symbol: OCPluginsSymbols.plugin(id: plugin.id, name: plugin.name),
                           open: { Task { await model.inspect(plugin) } }) {
            Text([plugin.version.map { "v\($0)" }, plugin.origin].compactMap { $0 }.joined(separator: " · "))
        } trailing: {
            Toggle("Enable \(plugin.name)", isOn: Binding(
                get: { plugin.enabled },
                set: { on in Task { await model.toggle(plugin, enabled: on) } }
            ))
            .labelsHidden()
            .ocSwitch()
            .disabled(!model.canMutate)
        } foot: {
            HStack(spacing: dp(6)) {
                OCDot(state.tone)
                Text(state.text).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }
            if let error = plugin.error, !error.isEmpty {
                Text(error).font(Font.hq(.caption)).foregroundStyle(Color.hqRed).lineLimit(3)
            }
        }
        .contextMenu { actions }
        .accessibilityIdentifier("openclaw.plugins.installed.\(plugin.id)")
    }

    @ViewBuilder private var actions: some View {
        Button { Task { await model.inspect(plugin) } } label: { Label("Details and settings", systemImage: "info.circle") }
            .disabled(model.mutationInFlight)
        if model.mayMutate {
            if plugin.origin != "bundled" {
                Button { Task { await model.updateInstalledPlugin(plugin) } } label: { Label("Update", systemImage: "arrow.down.circle") }
                    .disabled(model.mutationInFlight)
            }
            Button { Task { await model.reloadPlugin(plugin.id) } } label: { Label("Reload", systemImage: "arrow.clockwise") }
                .disabled(model.mutationInFlight)
            if plugin.removable {
                Button(role: .destructive) {
                    model.uninstallKeepFiles = false
                    model.uninstallCandidate = plugin
                } label: { Label("Uninstall", systemImage: "trash") }
                .disabled(model.mutationInFlight)
            }
        }
    }
}

/// A ClawHub plugin: publisher and installs, two lines of what it does, Install or the Installed pill.
struct OCPluginsCatalogCard: View {
    var model: OpenClawPluginsModel
    var item: OpenClawPluginsModel.CatalogItem

    private var source: String {
        let publisher = item.official ? "Official" : (item.author ?? "Community")
        let installs = item.downloads.map { "\($0.formatted(.number.notation(.compactName))) installs" }
        return [publisher, installs].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        OCPluginsCardShell(name: item.name,
                           symbol: OCPluginsSymbols.plugin(id: item.id, name: item.name, categories: item.categories),
                           open: { Task { await model.open(item) } }) {
            Text(source)
        } trailing: {
            if item.installed {
                OCChip("Installed", tone: .ok)
            } else if item.localAction == "unavailable" {
                OCChip("Unavailable")
            } else if model.mayMutate {
                Button("Install") { Task { await model.installCatalogItem(item) } }
                    .ocButton(.outline)
                    .disabled(model.mutationInFlight)
                    .accessibilityLabel("Install \(item.name)")
            }
        } foot: {
            if !item.summary.isEmpty {
                Text(item.summary)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("openclaw.plugins.catalog.\(item.id)")
    }
}

/// A curated plugin that ships with OpenClaw and is not installed yet.
private struct OCPluginsAvailableCard: View {
    var model: OpenClawPluginsModel
    var plugin: OpenClawPluginsModel.PluginRow

    var body: some View {
        OCPluginsCardShell(name: plugin.name, symbol: OCPluginsSymbols.plugin(id: plugin.id, name: plugin.name),
                           open: { Task { await model.inspect(plugin) } }) {
            Text("\((plugin.origin ?? "bundled").capitalized) · \(Text("Curated").foregroundStyle(OCColor.accentText))")
        } trailing: {
            if model.mayMutate {
                Button("Install") { Task { await model.installAvailablePlugin(plugin) } }
                    .ocButton(.outline)
                    .disabled(model.mutationInFlight)
                    .accessibilityLabel("Install \(plugin.name)")
            }
        } foot: {
            if !plugin.description.isEmpty {
                Text(plugin.description)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("openclaw.plugins.available.\(plugin.id)")
    }
}

// MARK: - Plugin apps (the plugins' own pages)

private struct OCPluginsAppsCard: View {
    @Bindable var model: OpenClawPluginsModel
    var wide: Bool

    var body: some View {
        OCCard(spacing: 12) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text("Plugin apps")
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                Text("Open an app directly, without sending a message to your agent.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            OCDivider()
            if model.surfaces.isEmpty {
                Text("No plugin apps are available for this agent.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            } else if wide {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(24)), GridItem(.flexible())], alignment: .leading, spacing: dp(10)) {
                    ForEach(model.surfaces) { surface in OCPluginsAppRow(model: model, surface: surface) }
                }
            } else {
                ForEach(model.surfaces) { surface in OCPluginsAppRow(model: model, surface: surface) }
            }
            Button("Configure MCP servers") { model.openMCP() }
                .ocButton(.secondary, fullWidth: true)
                .accessibilityIdentifier("openclaw.plugins.mcp")
        }
        .accessibilityIdentifier("openclaw.plugins.apps")
    }
}

private struct OCPluginsAppRow: View {
    var model: OpenClawPluginsModel
    var surface: OpenClawPluginsModel.SurfaceTabRow

    var body: some View {
        HStack(spacing: dp(10)) {
            Image(systemName: "square.grid.2x2")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: dp(22))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(1)) {
                Text(surface.label).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel).lineLimit(1)
                Text("\(surface.pluginName) · \(surface.surface)")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                if let note = surface.description, !note.isEmpty {
                    Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if surface.url != nil {
                Button("Open") { model.openingSurface = surface }
                    .ocButton()
                    .accessibilityLabel("Open \(surface.label)")
            }
        }
    }
}

// MARK: - A whole shelf ("View all")

struct OpenClawPluginShelfView: View {
    @Bindable var model: OpenClawPluginsModel
    var shelf: OCPluginsShelf
    var pageID: String
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var items: [OpenClawPluginsModel.CatalogItem] = []
    @State private var loading = true

    var body: some View {
        let wide = sizeClass == .regular
        OCPage(subtitle: "Plugins from ClawHub") {
            OCPluginsBanners(model: model, catalogWarning: false)
            if loading && items.isEmpty {
                OCPluginsLoading(text: "Loading plugins…")
            } else if items.isEmpty {
                OCCard {
                    OCEmpty("No plugins in this collection", systemImage: "puzzlepiece.extension") {
                        Button("Refresh") { Task { await load() } }.ocButton().disabled(loading)
                    }
                }
            } else {
                OCPluginsCardGrid(wide: wide) {
                    ForEach(items) { item in OCPluginsCatalogCard(model: model, item: item) }
                }
            }
        }
        .refreshable { await load() }
        .task { await load() }
        .onChange(of: model.installedPlugins.count) { _, _ in Task { await load() } }
        .onOpenClawEvents(client: model.client, matching: ["plugins.install.progress"]) { ev in
            model.handleProgressEvent(ev)
        }
        .modifier(OpenClawPluginSheets(model: model, page: pageID))
    }

    private func load() async {
        loading = true
        let seed = shelf == .featured ? model.featuredItems : model.trendingItems
        if items.isEmpty { items = seed }
        let read = await model.fetchCatalog(intent: shelf.intent, pageSize: 40)
        if !read.isEmpty || seed.isEmpty { items = read }
        loading = false
    }
}

// MARK: - Sheets every plugins page shares (consent, policy warning, uninstall, a plugin app)

/// Presents the model's sheets from the page in front only, so a pushed plugin page shows them over itself.
struct OpenClawPluginSheets: ViewModifier {
    @Bindable var model: OpenClawPluginsModel
    var page: String

    private func front<Item>(_ binding: Binding<Item?>) -> Binding<Item?> {
        let isFront = model.front == page
        return Binding(get: { isFront ? binding.wrappedValue : nil }, set: { binding.wrappedValue = $0 })
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: front($model.consentPrompt)) { prompt in
                OpenClawPluginConsentSheet(prompt: prompt, onDismiss: { model.consentPrompt = nil })
            }
            .sheet(item: front($model.openingSurface)) { surface in
                if let url = surface.url {
                    NavigationStack {
                        OpenClawAuthenticatedWebSurface(
                            title: surface.label,
                            url: url,
                            gatewayBaseURL: model.account.baseURL,
                            headers: model.client.openClawHTTPHeaders
                        )
                            .navigationTitle(surface.label)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) { Button("Done") { model.openingSurface = nil } }
                            }
                    }
                }
            }
            .alert(item: front($model.policyWarningPrompt)) { warn in
                Alert(
                    title: Text(warn.title),
                    message: Text(warn.message),
                    primaryButton: .destructive(Text("Acknowledge & Install")) {
                        Task { await warn.retryAction() }
                    },
                    secondaryButton: .cancel()
                )
            }
            .sheet(item: front($model.uninstallCandidate)) { plugin in
                OpenClawPluginUninstallSheet(model: model, plugin: plugin)
            }
    }
}
