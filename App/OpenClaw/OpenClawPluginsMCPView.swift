// OpenClaw-native Plugins Hub (`plugins.list`, `plugins.inspect`, `plugins.setEnabled`, `plugins.install`,
// `plugins.uninstall`, `plugins.catalog.*`, `plugins.uiDescriptors`) and MCP Servers & Apps (`config.get/patch`,
// `mcp.authLogin`, `mcp.app.discover`, `mcp.app.launch`).

import Observation
import SwiftUI
import UIKit

// MARK: - Plugins Hub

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

    struct InstalledPlugin: Identifiable, Hashable {
        var id: String
        var name: String
        var description: String
        var version: String?
        var state: String
        var enabled: Bool
        var removable: Bool
        var runtimeState: String?
        var error: String?
    }

    struct CatalogItem: Identifiable, Hashable {
        var id: String
        var name: String
        var summary: String
        var author: String?
        var version: String?
        var official: Bool
        var installed: Bool
        var packageName: String?
        var pluginId: String?
    }

    struct Category: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct UIDescriptor: Identifiable, Hashable {
        var id: String
        var label: String
        var pluginName: String
        var surface: String
        var description: String?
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
        var readme: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .installed
    var plugins: [InstalledPlugin] = []
    var catalogItems: [CatalogItem] = []
    var categories: [Category] = []
    var selectedCategory: String?
    var searchQuery = ""
    var uiDescriptors: [UIDescriptor] = []
    var inspection: PluginInspection?
    var loading = false
    var browsing = false
    var busyId: String?
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func loadInstalled() async {
        loading = true; errorMessage = nil; defer { loading = false }
        do {
            let res = try await client.call("plugins.list", .object([:]), timeout: .seconds(20))
            plugins = (res["plugins"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string, !id.isEmpty else { return nil }
                return InstalledPlugin(
                    id: id,
                    name: p["name"]?.string ?? id,
                    description: p["description"]?.string ?? "",
                    version: p["version"]?.string,
                    state: p["state"]?.string ?? "disabled",
                    enabled: p["enabled"]?.bool ?? false,
                    removable: p["removable"]?.bool ?? true,
                    runtimeState: p["runtime"]?["state"]?.string,
                    error: p["error"]?.string ?? p["runtime"]?["error"]?.string
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let ui = try? await client.call("plugins.uiDescriptors", .object([:]), timeout: .seconds(15)) {
            uiDescriptors = (ui["descriptors"]?.array ?? []).compactMap { d in
                guard let id = d["id"]?.string, let label = d["label"]?.string else { return nil }
                return UIDescriptor(
                    id: "\(d["pluginId"]?.string ?? ""):\(id)",
                    label: label,
                    pluginName: d["pluginName"]?.string ?? d["pluginId"]?.string ?? "Plugin",
                    surface: d["surface"]?.string ?? "tab",
                    description: d["description"]?.string
                )
            }
        }
    }

    func browseCatalog() async {
        browsing = true; errorMessage = nil; defer { browsing = false }
        if categories.isEmpty,
           let cats = try? await client.call("plugins.catalog.categories", .object([:]), timeout: .seconds(15)) {
            categories = (cats["categories"]?.array ?? []).compactMap { c in
                guard let slug = c["slug"]?.string, let label = c["label"]?.string else { return nil }
                return Category(id: slug, label: label)
            }
        }
        var params: [String: JSONValue] = ["pageSize": .number(40)]
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(q) }
        if let selectedCategory { params["category"] = .string(selectedCategory) }
        do {
            let res = try await client.call("plugins.catalog.browse", .object(params), timeout: .seconds(25))
            catalogItems = (res["items"]?.array ?? []).compactMap { item in
                guard let id = item["id"]?.string else { return nil }
                let cat = item["catalog"]?.object ?? [:]
                let local = item["local"]?.object ?? [:]
                return CatalogItem(
                    id: id,
                    name: cat["name"]?.string ?? id,
                    summary: cat["summary"]?.string ?? "",
                    author: cat["author"]?.string,
                    version: cat["latestVersion"]?.string,
                    official: cat["official"]?.bool ?? false,
                    installed: local["installed"]?.bool ?? false,
                    packageName: local["install"]?["packageName"]?.string ?? cat["packageName"]?.string,
                    pluginId: local["install"]?["pluginId"]?.string ?? local["pluginId"]?.string
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func toggle(_ plugin: InstalledPlugin, enabled: Bool) async {
        busyId = plugin.id; errorMessage = nil; noticeMessage = nil; defer { busyId = nil }
        do {
            let res = try await client.call("plugins.setEnabled", .object([
                "pluginId": .string(plugin.id),
                "enabled": .bool(enabled),
            ]), timeout: .seconds(25))
            let restart = res["restartRequired"]?.bool == true ? " (restart recommended)" : ""
            noticeMessage = "\(enabled ? "Enabled" : "Disabled") \(plugin.name)\(restart)."
            await loadInstalled()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func uninstall(_ plugin: InstalledPlugin) async {
        busyId = plugin.id; errorMessage = nil; noticeMessage = nil; defer { busyId = nil }
        do {
            _ = try await client.call("plugins.uninstall", .object([
                "pluginId": .string(plugin.id),
            ]), timeout: .seconds(30))
            noticeMessage = "Uninstalled \(plugin.name)."
            await loadInstalled()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func install(_ item: CatalogItem) async {
        busyId = item.id; errorMessage = nil; noticeMessage = nil; defer { busyId = nil }
        let params: [String: JSONValue]
        if let pkg = item.packageName, !pkg.isEmpty {
            params = ["source": .string("clawhub"), "packageName": .string(pkg), "enable": .bool(true)]
        } else {
            params = ["source": .string("official"), "pluginId": .string(item.pluginId ?? item.id), "enable": .bool(true)]
        }
        do {
            _ = try await client.call("plugins.install", .object(params), timeout: .seconds(60))
            noticeMessage = "Installed \(item.name)."
            await loadInstalled()
            await browseCatalog()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func inspect(_ plugin: InstalledPlugin) async {
        busyId = plugin.id; errorMessage = nil; defer { busyId = nil }
        do {
            let res = try await client.call("plugins.inspect", .object(["pluginId": .string(plugin.id)]), timeout: .seconds(20))
            let declared = res["declared"]?.object ?? [:]
            inspection = PluginInspection(
                id: plugin.id,
                name: res["plugin"]?["name"]?.string ?? plugin.name,
                version: res["plugin"]?["version"]?.string ?? plugin.version,
                description: res["plugin"]?["description"]?.string ?? plugin.description,
                tools: declared["tools"]?.array?.compactMap(\.string) ?? [],
                channels: declared["channels"]?.array?.compactMap(\.string) ?? [],
                providers: declared["providers"]?.array?.compactMap(\.string) ?? [],
                skills: declared["skills"]?.array?.compactMap(\.string) ?? [],
                mcpServers: declared["mcpServers"]?.array?.compactMap(\.string) ?? [],
                readme: res["overview"]?["readme"]?.string
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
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
            case .installed:
                Section {
                    if model.loading && model.plugins.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading OpenClaw plugins…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        }
                    } else if model.plugins.isEmpty {
                        Text("No plugins installed.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.plugins) { plugin in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(plugin.name)
                                            .font(Font.hq(.body).weight(.medium))
                                            .foregroundStyle(Color.hqLabel)
                                        let meta = [plugin.version.map { "v\($0)" }, plugin.runtimeState ?? plugin.state].compactMap { $0 }.joined(separator: " · ")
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
                                    .disabled(model.busyId == plugin.id)
                                }
                                if !plugin.description.isEmpty {
                                    Text(plugin.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                }
                                if let err = plugin.error, !err.isEmpty {
                                    Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                                }
                                HStack(spacing: 12) {
                                    Button("Inspect") { Task { await model.inspect(plugin) } }
                                        .font(Font.hq(.caption))
                                        .disabled(model.busyId != nil)
                                    if plugin.removable {
                                        Button("Uninstall", role: .destructive) { Task { await model.uninstall(plugin) } }
                                            .font(Font.hq(.caption))
                                            .disabled(model.busyId != nil)
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Installed Plugins (\(model.plugins.count))") }
                }

            case .catalog:
                Section {
                    HStack {
                        TextField("Search ClawHub plugins…", text: $model.searchQuery)
                            .font(Font.hq(.body))
                            .submitLabel(.search)
                            .onSubmit { Task { await model.browseCatalog() } }
                        Button("Search") { Task { await model.browseCatalog() } }
                            .font(Font.hq(.subheadline))
                            .disabled(model.browsing)
                    }
                    if !model.categories.isEmpty {
                        Picker("Category", selection: $model.selectedCategory) {
                            Text("All Categories").tag(String?.none)
                            ForEach(model.categories) { cat in
                                Text(cat.label).tag(String?.some(cat.id))
                            }
                        }
                        .font(Font.hq(.body))
                        .onChange(of: model.selectedCategory) { _, _ in
                            Task { await model.browseCatalog() }
                        }
                    }
                }

                Section {
                    if model.browsing {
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
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        let by = [item.author, item.version.map { "v\($0)" }, item.official ? "Official" : nil].compactMap { $0 }.joined(separator: " · ")
                                        if !by.isEmpty {
                                            Text(by).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                        }
                                    }
                                    Spacer()
                                    if item.installed {
                                        Text("Installed").font(Font.hq(.caption).weight(.medium)).foregroundStyle(Color.hqGreen)
                                    } else {
                                        Button(model.busyId == item.id ? "Installing…" : "Install") {
                                            Task { await model.install(item) }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(model.busyId != nil)
                                    }
                                }
                                if !item.summary.isEmpty {
                                    Text(item.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Plugin Catalog") }
                }

            case .surfaces:
                Section {
                    if model.uiDescriptors.isEmpty {
                        Text("No plugin UI surfaces registered on this gateway.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.uiDescriptors) { d in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(d.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    Text(d.surface).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                Text(d.pluginName).font(Font.hq(.caption)).foregroundStyle(Color.hqTint)
                                if let desc = d.description, !desc.isEmpty {
                                    Text(desc).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Registered Plugin Surfaces (\(model.uiDescriptors.count))") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadInstalled() }
        .sheet(item: $model.inspection) { info in
            NavigationStack {
                List {
                    Section {
                        if let v = info.version { LabeledContent("Version", value: v) }
                        if !info.description.isEmpty {
                            Text(info.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                        }
                    } header: { HQSectionLabel { Text("Overview") } }

                    if !info.tools.isEmpty {
                        Section { Text(info.tools.joined(separator: ", ")).font(Font.hq(.footnote)) }
                            header: { HQSectionLabel { Text("Tools (\(info.tools.count))") } }
                    }
                    if !info.channels.isEmpty {
                        Section { Text(info.channels.joined(separator: ", ")).font(Font.hq(.footnote)) }
                            header: { HQSectionLabel { Text("Channels") } }
                    }
                    if !info.skills.isEmpty {
                        Section { Text(info.skills.joined(separator: ", ")).font(Font.hq(.footnote)) }
                            header: { HQSectionLabel { Text("Skills") } }
                    }
                    if !info.mcpServers.isEmpty {
                        Section { Text(info.mcpServers.joined(separator: ", ")).font(Font.hq(.footnote)) }
                            header: { HQSectionLabel { Text("MCP Servers") } }
                    }
                    if let readme = info.readme, !readme.isEmpty {
                        Section {
                            Text(readme)
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel)
                                .textSelection(.enabled)
                        } header: { HQSectionLabel { Text("README") } }
                    }
                }
                .listStyle(.insetGrouped)
                .hqGroupedPage()
                .navigationTitle(info.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { model.inspection = nil } }
                }
            }
        }
    }
}

// MARK: - MCP Servers & MCP Apps

@MainActor
enum OpenClawMCPScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, sessionKey: String? = nil) -> UIViewController {
        let model = OpenClawMCPModel(client: client, account: account, sessionKey: sessionKey)
        let page = MorePageController(title: "MCP Servers", identifier: "openclaw.mcp.page", OpenClawMCPView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawMCPModel {
    struct ServerRow: Identifiable, Hashable {
        var id: String
        var commandOrUrl: String
        var enabled: Bool
        var transport: String
    }

    struct AppEntrypoint: Identifiable, Hashable {
        var id: String
        var serverName: String
        var toolName: String
        var title: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let sessionKey: String?

    var servers: [ServerRow] = []
    var appEntrypoints: [AppEntrypoint] = []
    var baseHash: String?
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    var showingAdd = false
    var draftName = ""
    var draftTransport = "stdio"
    var draftTarget = ""
    var draftArgs = ""

    init(client: any GatewayClient, account: GatewayAccount, sessionKey: String? = nil) {
        self.client = client
        self.account = account
        self.sessionKey = sessionKey
    }

    func load() async {
        loading = true; errorMessage = nil; defer { loading = false }
        do {
            let cfg = try await client.call("config.get", .object([:]), timeout: .seconds(15))
            baseHash = cfg["hash"]?.string
            let root = cfg["config"] ?? cfg["parsed"] ?? .object([:])
            let mcpMap = root["mcp"]?["servers"]?.object ?? root["mcpServers"]?.object ?? [:]
            servers = mcpMap.keys.sorted().map { name in
                let obj = mcpMap[name]?.object ?? [:]
                let url = obj["url"]?.string
                let cmd = obj["command"]?.string
                let enabled = obj["enabled"]?.bool ?? true
                return ServerRow(
                    id: name,
                    commandOrUrl: url ?? cmd ?? "Configured",
                    enabled: enabled,
                    transport: url != nil ? "http" : "stdio"
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        let key = sessionKey ?? "agent:main:main"
        if let apps = try? await client.call("mcp.app.discover", .object(["sessionKey": .string(key)]), timeout: .seconds(15)) {
            var list: [AppEntrypoint] = []
            for srv in apps["servers"]?.array ?? [] {
                let sName = srv["serverName"]?.string ?? ""
                for ep in srv["entrypoints"]?.array ?? [] {
                    guard let tool = ep["toolName"]?.string, let title = ep["title"]?.string else { continue }
                    list.append(AppEntrypoint(id: "\(sName):\(tool)", serverName: sName, toolName: tool, title: title))
                }
            }
            appEntrypoints = list
        }
    }

    func addServer() async {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = draftTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !target.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var serverObj: [String: JSONValue] = ["enabled": .bool(true)]
        if draftTransport == "http" {
            serverObj["url"] = .string(target)
        } else {
            serverObj["command"] = .string(target)
            let args = draftArgs.split(separator: " ").map(String.init).filter { !$0.isEmpty }
            if !args.isEmpty { serverObj["args"] = .array(args.map { .string($0) }) }
        }
        await patchServers([name: .object(serverObj)], message: "Added MCP server \(name).")
        showingAdd = false
        draftName = ""; draftTarget = ""; draftArgs = ""
    }

    func toggleServer(_ server: ServerRow, enabled: Bool) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        await patchServers([server.id: .object(["enabled": .bool(enabled)])], message: "\(enabled ? "Enabled" : "Disabled") \(server.id).")
    }

    func removeServer(_ server: ServerRow) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        await patchServers([server.id: .null], message: "Removed MCP server \(server.id).")
    }

    func startOAuth(_ server: ServerRow) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("mcp.authLogin", .object([
                "sessionId": .string(UUID().uuidString),
                "serverName": .string(server.id),
            ]), timeout: .seconds(20))
            noticeMessage = "Started OAuth login flow for \(server.id)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func launchApp(_ ep: AppEntrypoint) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("mcp.app.launch", .object([
                "sessionKey": .string(sessionKey ?? "agent:main:main"),
                "serverName": .string(ep.serverName),
                "toolName": .string(ep.toolName),
                "entrypointType": .string("global"),
            ]), timeout: .seconds(25))
            noticeMessage = "Launched \(ep.title)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func patchServers(_ map: [String: JSONValue], message: String) async {
        do {
            let patch: JSONValue = .object(["mcp": .object(["servers": .object(map)])])
            let raw = String(decoding: try patch.encoded(), as: UTF8.self)
            var params: [String: JSONValue] = ["raw": .string(raw)]
            if let baseHash, !baseHash.isEmpty { params["baseHash"] = .string(baseHash) }
            _ = try await client.call("config.patch", .object(params), timeout: .seconds(20))
            noticeMessage = message
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawMCPView: View {
    @Bindable var model: OpenClawMCPModel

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

            Section {
                if model.loading && model.servers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading MCP servers…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else if model.servers.isEmpty {
                    Text("No MCP servers configured in OpenClaw config yet.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.servers) { srv in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(srv.id).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Text("\(srv.transport.uppercased()) · \(srv.commandOrUrl)")
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Toggle("", isOn: Binding(
                                    get: { srv.enabled },
                                    set: { on in Task { await model.toggleServer(srv, enabled: on) } }
                                ))
                                .labelsHidden()
                                .disabled(model.busy)
                            }
                            HStack(spacing: 12) {
                                if srv.transport == "http" {
                                    Button("OAuth Login") { Task { await model.startOAuth(srv) } }
                                        .font(Font.hq(.caption))
                                        .disabled(model.busy)
                                }
                                Button("Remove", role: .destructive) { Task { await model.removeServer(srv) } }
                                    .font(Font.hq(.caption))
                                    .disabled(model.busy)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                Button("Add MCP Server…") { model.showingAdd = true }
                    .font(Font.hq(.body))
            } header: {
                HQSectionLabel { Text("MCP Servers (\(model.servers.count))") }
            }

            if !model.appEntrypoints.isEmpty {
                Section {
                    ForEach(model.appEntrypoints) { ep in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ep.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                Text("\(ep.serverName) · \(ep.toolName)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                            Spacer()
                            Button("Launch") { Task { await model.launchApp(ep) } }
                                .font(Font.hq(.caption))
                                .disabled(model.busy)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("MCP Apps") }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(isPresented: $model.showingAdd) {
            NavigationStack {
                Form {
                    Section {
                        TextField("Server name (e.g. linear)", text: $model.draftName)
                            .font(Font.hq(.body))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        HQSegmentedPicker("Transport", options: [("Stdio", "stdio"), ("HTTP/SSE", "http")], selection: $model.draftTransport)
                            .labelsHidden()
                        TextField(model.draftTransport == "http" ? "https://mcp.example.com" : "npx", text: $model.draftTarget)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if model.draftTransport == "stdio" {
                            TextField("Arguments (space-separated)", text: $model.draftArgs)
                                .font(Font.hqSystem(.body, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                    } header: {
                        HQSectionLabel { Text("MCP Server") }
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Add MCP Server")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingAdd = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await model.addServer() } }
                            .disabled(model.draftName.isEmpty || model.draftTarget.isEmpty || model.busy)
                    }
                }
            }
        }
    }
}
