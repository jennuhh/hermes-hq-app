// OpenClaw-native Plugins Hub (`plugins.list`, `plugins.inspect`, `plugins.setEnabled`, `plugins.install` with
// 6-stage `plugins.install.progress`, Capability Consent & Install Policy Warning sheets, `plugins.uninstall`,
// `plugins.reload`, `plugins.refresh`, `plugins.catalog.{browse,categories,get}`, `plugins.skills.read`,
// `plugins.credentials.inspect`, `plugins.uiDescriptors`, and live `plugins.changed` WS updates).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawPluginsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawPluginsModel(client: client, account: account)
        let page = MorePageController(title: "Plugins", identifier: "openclaw.plugins.page", OpenClawPluginsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadInstalled() } }
        page.onAppear = { [weak model] in Task { await model?.loadInstalled() } }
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
                let resolved = rawPath.flatMap { URL(string: $0, relativeTo: account.baseURL)?.absoluteURL }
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
                let url = RosterText.trimmed(surfaceUrls[surf]).flatMap { URL(string: $0, relativeTo: account.baseURL)?.absoluteURL }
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
        browsing = true
        errorMessage = nil
        if !append { catalogRemoteError = nil }
        defer { browsing = false }

        if categories.isEmpty,
           let cats = try? await client.openClawNativeRequest("plugins.catalog.categories", params: .object([:]), timeout: .seconds(15)) {
            categories = (cats["categories"]?.array ?? []).compactMap { c in
                guard let slug = c["slug"]?.string, let label = c["label"]?.string else { return nil }
                return Category(id: slug, label: label)
            }
        }

        var params: [String: JSONValue] = [
            "pageSize": .number(40),
            "intent": .string(selectedIntent.rawValue),
        ]
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            // OpenClaw rejects `query` + `cursor` together (`plugins-CiKmNuLM.mjs:300-303`)!
            params["query"] = .string(q)
        } else if append, let cursor = catalogNextCursor, !cursor.isEmpty {
            params["cursor"] = .string(cursor)
        }
        if let selectedCategory { params["category"] = .string(selectedCategory) }

        do {
            let res = try await client.openClawNativeRequest("plugins.catalog.browse", params: .object(params), timeout: .seconds(25))
            catalogRemoteError = RosterText.trimmed(res["remoteError"])
            catalogNextCursor = RosterText.trimmed(res["nextCursor"])
            let rows: [CatalogItem] = (res["items"]?.array ?? []).compactMap { item in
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
                    pluginId: RosterText.trimmed(local["install"]?["pluginId"]) ?? RosterText.trimmed(local["pluginId"])
                )
            }
            if append {
                let seen = Set(catalogItems.map(\.id))
                catalogItems.append(contentsOf: rows.filter { !seen.contains($0.id) })
            } else {
                catalogItems = rows
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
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
            await loadInstalled()
            await browseCatalog()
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
            inspection = try await fetchInspection(pluginId: plugin.id)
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
            catalogDetail = CatalogDetail(
                id: item.id,
                name: item.name,
                summary: item.summary,
                author: RosterText.trimmed(det["author"]) ?? item.author,
                version: item.version,
                official: item.official,
                verification: RosterText.trimmed(det["verification"]?["tier"]) ?? item.verificationTier,
                security: RosterText.trimmed(det["security"]?["status"]),
                skills: (det["skills"]?.array ?? []).compactMap { $0.string ?? RosterText.trimmed($0["name"]) },
                mcpServers: (det["mcpServers"]?.array ?? []).compactMap { $0.string ?? RosterText.trimmed($0["name"]) },
                readme: RosterText.trimmed(det["readme"]),
                item: item
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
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
            readme: RosterText.trimmed(res["overview"]?["readme"])
        )
    }
}

struct OpenClawPluginsView: View {
    @Bindable var model: OpenClawPluginsModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawPluginsModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
                    .onChange(of: model.tab) { _, newValue in
                        if newValue == .catalog && model.catalogItems.isEmpty {
                            Task { await model.browseCatalog() }
                        }
                    }
            }

            if let prog = model.installProgressText {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(prog).font(Font.hq(.footnote)).foregroundStyle(Color.hqTint)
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
            case .installed: installedSections
            case .catalog: catalogSections
            case .surfaces: surfacesSection
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadInstalled() }
        .onOpenClawEvents(client: model.client, matching: ["plugins.changed", "plugins.install.progress", "plugins.controlUi.changed"]) { ev in
            if ev.name == "plugins.install.progress" {
                model.handleProgressEvent(ev)
            } else {
                await model.loadInstalled()
            }
        }
        .sheet(item: $model.inspection) { info in
            OpenClawPluginInspectionSheet(model: model, info: info)
        }
        .sheet(item: $model.catalogDetail) { detail in
            OpenClawPluginCatalogDetailSheet(model: model, detail: detail)
        }
        .sheet(item: $model.consentPrompt) { prompt in
            OpenClawPluginConsentSheet(prompt: prompt, onDismiss: { model.consentPrompt = nil })
        }
        .sheet(item: $model.openingSurface) { surface in
            if let url = surface.url {
                NavigationStack {
                    OpenClawAuthenticatedWebSurface(title: surface.label, url: url, headers: model.client.openClawHTTPHeaders)
                        .navigationTitle(surface.label)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) { Button("Done") { model.openingSurface = nil } }
                        }
                }
            }
        }
        .alert(item: $model.policyWarningPrompt) { warn in
            Alert(
                title: Text(warn.title),
                message: Text(warn.message),
                primaryButton: .destructive(Text("Acknowledge & Install")) {
                    Task { await warn.retryAction() }
                },
                secondaryButton: .cancel()
            )
        }
        .sheet(item: $model.uninstallCandidate) { plugin in
            NavigationStack {
                Form {
                    Section {
                        Text("Uninstall \"\(plugin.name)\" from this OpenClaw gateway?").font(Font.hq(.body))
                        Toggle("Keep plugin data files on disk", isOn: $model.uninstallKeepFiles)
                    }
                    Section {
                        Button("Uninstall \(plugin.name)", role: .destructive) {
                            Task { await model.confirmAndUninstall(plugin, keepFiles: model.uninstallKeepFiles) }
                        }
                        .disabled(model.mutationInFlight)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Confirm Uninstall")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.uninstallCandidate = nil } }
                }
            }
        }
    }

    @ViewBuilder
    private var installedSections: some View {
        if model.canMutate {
            Section {
                Button("Refresh Plugin Registry") { Task { await model.refreshAllPlugins() } }
                    .disabled(model.mutationInFlight)
            }
        }

        Section {
            if model.loading && model.installedPlugins.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading OpenClaw plugins…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            } else if model.installedPlugins.isEmpty {
                Text("No plugins installed.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.installedPlugins) { plugin in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(plugin.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                let meta = [plugin.version.map { "v\($0)" }, plugin.runtimeState ?? plugin.state, plugin.origin].compactMap { $0 }.joined(separator: " · ")
                                if !meta.isEmpty {
                                    Text(meta).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { plugin.enabled },
                                set: { on in Task { await model.toggle(plugin, enabled: on) } }
                            ))
                            .labelsHidden()
                            .disabled(!model.canMutate)
                        }
                        if !plugin.description.isEmpty {
                            Text(plugin.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                        }
                        if let err = plugin.error, !err.isEmpty {
                            Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                        }
                        HStack(spacing: 12) {
                            Button("Details & Config") { Task { await model.inspect(plugin) } }
                                .font(Font.hq(.caption))
                                .disabled(model.mutationInFlight)
                            if model.canMutate {
                                if plugin.origin != "bundled" {
                                    Button("Update") { Task { await model.updateInstalledPlugin(plugin) } }
                                        .font(Font.hq(.caption))
                                        .disabled(model.mutationInFlight)
                                }
                                Button("Reload") { Task { await model.reloadPlugin(plugin.id) } }
                                    .font(Font.hq(.caption))
                                    .disabled(model.mutationInFlight)
                                if plugin.removable {
                                    Button("Uninstall", role: .destructive) {
                                        model.uninstallKeepFiles = false
                                        model.uninstallCandidate = plugin
                                    }
                                    .font(Font.hq(.caption))
                                    .disabled(model.mutationInFlight)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("Installed Plugins (\(model.installedPlugins.count))") }
        }

        if !model.availablePlugins.isEmpty {
            Section {
                ForEach(model.availablePlugins) { plugin in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.name).font(Font.hq(.body).weight(.medium))
                            if !plugin.description.isEmpty {
                                Text(plugin.description).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                            }
                        }
                        Spacer()
                        if model.canMutate {
                            Button("Install") { Task { await model.installAvailablePlugin(plugin) } }
                                .buttonStyle(.borderedProminent)
                                .font(Font.hq(.caption))
                                .disabled(model.mutationInFlight)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Available Curated Plugins (\(model.availablePlugins.count))") }
            }
        }
    }

    @ViewBuilder
    private var catalogSections: some View {
        Section {
            HStack {
                TextField("Search ClawHub plugins…", text: $model.searchQuery)
                    .font(Font.hq(.body))
                    .submitLabel(.search)
                    .onSubmit { Task { await model.browseCatalog(append: false) } }
                Button("Search") { Task { await model.browseCatalog(append: false) } }
                    .font(Font.hq(.subheadline))
                    .disabled(model.browsing)
            }
            Picker("Intent", selection: $model.selectedIntent) {
                ForEach(OpenClawPluginsModel.CatalogIntent.allCases) { intent in
                    Text(intent.label).tag(intent)
                }
            }
            .onChange(of: model.selectedIntent) { _, _ in Task { await model.browseCatalog(append: false) } }

            if !model.categories.isEmpty {
                Picker("Category", selection: $model.selectedCategory) {
                    Text("All Categories").tag(String?.none)
                    ForEach(model.categories) { cat in Text(cat.label).tag(String?.some(cat.id)) }
                }
                .onChange(of: model.selectedCategory) { _, _ in Task { await model.browseCatalog(append: false) } }
            }
            if let remErr = model.catalogRemoteError {
                Label("Catalog warning: \(remErr)", systemImage: "exclamationmark.triangle")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqOrange)
            }
        }

        Section {
            if model.browsing && model.catalogItems.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading plugin catalog…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            } else if model.catalogItems.isEmpty {
                Text("No matching plugins found.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.catalogItems) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button {
                                Task { await model.openCatalogDetail(item) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    let by = [item.author, item.version.map { "v\($0)" }, item.official ? "Official" : nil, item.verificationTier].compactMap { $0 }.joined(separator: " · ")
                                    if !by.isEmpty {
                                        Text(by).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            Spacer()
                            if item.installed {
                                Text("Installed").font(Font.hq(.caption).weight(.medium)).foregroundStyle(Color.hqGreen)
                            } else if item.localAction == "unavailable" {
                                Text("Unavailable").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                            } else if model.canMutate {
                                Button("Install") { Task { await model.installCatalogItem(item) } }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(model.mutationInFlight)
                            }
                        }
                        if !item.summary.isEmpty {
                            Text(item.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if model.catalogNextCursor != nil && model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(model.browsing ? "Loading…" : "Load More Plugins") {
                        Task { await model.browseCatalog(append: true) }
                    }
                    .disabled(model.browsing)
                }
            }
        } header: {
            HQSectionLabel { Text("Plugin Catalog") }
        }
    }

    @ViewBuilder
    private var surfacesSection: some View {
        Section {
            if model.surfaces.isEmpty {
                Text("No plugin UI surfaces registered on this gateway.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.surfaces) { s in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Text("\(s.pluginName) · \(s.surface)").font(Font.hq(.caption)).foregroundStyle(Color.hqTint)
                            if let desc = s.description, !desc.isEmpty {
                                Text(desc).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                        Spacer()
                        if s.url != nil {
                            Button("Open") { model.openingSurface = s }
                                .font(Font.hq(.caption))
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        } header: {
            HQSectionLabel { Text("Registered Plugin Surfaces (\(model.surfaces.count))") }
        }
    }
}
