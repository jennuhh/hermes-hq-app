// OpenClaw-native MCP Servers & MCP Apps (`config.mcp.servers.*`, `config.mcp.apps.enabled`,
// `mcp.app.{discover,launch,view,settings,onboard,mention}`, URL redaction, shell-quoted stdio args,
// `enabled: null` canonical re-enable, `replacePaths` on delete, and Origin-safe Control UI / CLI OAuth sign-in).

import Observation
import SwiftUI
import UIKit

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
        var displayTarget: String
        var rawTarget: String
        var argsLine: String
        var enabled: Bool
        var transport: String // "streamable-http" | "sse" | "stdio"
        var authMode: String
        var isOperatorOAuth: Bool
        var rawObject: [String: JSONValue]
    }

    struct AppEntrypoint: Identifiable, Hashable {
        /// Keyed by `server:tool:entrypointType` so one tool offering multiple entrypoint types never collides.
        var id: String { "\(serverName):\(toolName):\(entrypointType)" }
        var serverName: String
        var toolName: String
        var title: String
        var entrypointType: String // global | thread | file | settings
        var quickAction: Bool
    }

    struct OnboardingOffer: Identifiable, Hashable {
        var id: String { pluginId }
        var pluginId: String
        var title: String
    }

    struct ActiveAppView: Identifiable {
        var id: String { viewId }
        var viewId: String
        var title: String
        var serverName: String
        var standaloneUrl: URL?
        var htmlContent: String?
        var toolResultSummary: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()
    let explicitSessionKey: String?

    var servers: [ServerRow] = []
    var mcpAppsEnabled = false
    var appEntrypoints: [AppEntrypoint] = []
    var appSettingsServers: [String] = []
    var onboardingOffers: [OnboardingOffer] = []
    var baseHash: String?
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Add / Edit Server sheet
    var showingEditor = false
    var editingExistingName: String?
    var draftName = ""
    var draftTransport = "streamable-http" // streamable-http | sse | stdio
    var draftTarget = ""
    var draftArgs = ""
    var draftAuth = "" // "" | "oauth"

    // Remove confirmation
    var removeCandidate: ServerRow?

    // Active MCP App Viewer & Settings sheets
    var activeAppView: ActiveAppView?
    var settingsServerName: String?
    var settingsJSONText = ""

    // Mention search (`mcp.app.mention`)
    var mentionServerName = ""
    var mentionQuery = ""
    var mentionResults: [String] = []

    init(client: any GatewayClient, account: GatewayAccount, sessionKey: String? = nil) {
        self.client = client
        self.account = account
        self.explicitSessionKey = sessionKey
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "mcp.app.launch")
    }

    var activeSessionKey: String {
        if let k = explicitSessionKey, !k.isEmpty { return k }
        return client.openClawDefaultSessionKey
    }

    // MARK: Load

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(15))
            baseHash = snap.hash
            let mcpNode = snap.effectiveConfig["mcp"]
            mcpAppsEnabled = mcpNode?["apps"]?["enabled"]?.bool ?? false
            let mcpMap = mcpNode?["servers"]?.object ?? [:]
            servers = mcpMap.keys.sorted().map { name in
                let obj = mcpMap[name]?.object ?? [:]
                let url = RosterText.trimmed(obj["url"])
                let cmd = RosterText.trimmed(obj["command"])
                let explicitTransport = RosterText.trimmed(obj["transport"])
                let transport = explicitTransport ?? (url != nil ? "sse" : "stdio")
                let args = (obj["args"]?.array ?? []).compactMap(\.string).joined(separator: " ")
                let enabled = obj["enabled"]?.bool ?? true
                // Redact credentials from HTTP URLs; show command-only for stdio so secret args are never exposed!
                let displayTarget = url.map(OpenClawMCPSupport.redactURL) ?? cmd ?? "Configured"
                return ServerRow(
                    id: name,
                    displayTarget: displayTarget,
                    rawTarget: url ?? cmd ?? "",
                    argsLine: args,
                    enabled: enabled,
                    transport: transport,
                    authMode: RosterText.trimmed(obj["auth"]) ?? "",
                    isOperatorOAuth: OpenClawMCPSupport.isOperatorOAuthServer(obj),
                    rawObject: obj
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        await loadApps()
    }

    func loadApps() async {
        guard mcpAppsEnabled else {
            appEntrypoints = []
            onboardingOffers = []
            appSettingsServers = []
            return
        }
        do {
            let apps = try await client.openClawNativeRequest("mcp.app.discover", params: .object([
                "sessionKey": .string(activeSessionKey),
            ]), timeout: .seconds(15))
            var list: [AppEntrypoint] = []
            var settingsSrv: [String] = []
            for srv in apps["servers"]?.array ?? [] {
                let sName = srv["serverName"]?.string ?? ""
                if srv["settings"]?.object != nil, !sName.isEmpty { settingsSrv.append(sName) }
                for ep in srv["entrypoints"]?.array ?? [] {
                    guard let tool = ep["toolName"]?.string, let title = ep["title"]?.string else { continue }
                    let epType = ep["entrypoint"]?["type"]?.string ?? "global"
                    // `quickAction` on the wire is an object `{ target: { name, arguments } }` (only valid on `global`).
                    let rawQA = ep["entrypoint"]?["quickAction"]
                    let qa = epType == "global" && rawQA != nil && rawQA != .null && rawQA != .bool(false)
                    list.append(AppEntrypoint(serverName: sName, toolName: tool, title: title, entrypointType: epType, quickAction: qa))
                }
            }
            appEntrypoints = list
            appSettingsServers = settingsSrv
            if mentionServerName.isEmpty, let first = list.first?.serverName { mentionServerName = first }
            onboardingOffers = (apps["onboarding"]?.array ?? []).compactMap { o in
                guard let pid = RosterText.trimmed(o["pluginId"]) else { return nil }
                return OnboardingOffer(pluginId: pid, title: RosterText.trimmed(o["title"]) ?? pid)
            }
        } catch let err where !OpenClawErrors.isUnknownMethod(err) {
            errorMessage = OpenClawErrors.message(for: err)
        } catch {}
    }

    // MARK: Server CRUD

    func beginAdd() {
        editingExistingName = nil
        draftName = ""
        draftTransport = "streamable-http"
        draftTarget = ""
        draftArgs = ""
        draftAuth = ""
        showingEditor = true
    }

    func beginEdit(_ server: ServerRow) {
        editingExistingName = server.id
        draftName = server.id
        draftTransport = server.transport
        draftTarget = server.rawTarget
        draftArgs = server.argsLine
        draftAuth = server.authMode
        showingEditor = true
    }

    func saveServer() async {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = draftTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard OpenClawMCPSupport.isValidServerName(name) else {
            errorMessage = "Server name must start with a letter/digit and contain only letters, digits, '.', '_', or '-'."
            return
        }
        if editingExistingName == nil && servers.contains(where: { $0.id == name }) {
            errorMessage = "An MCP server named \"\(name)\" already exists."
            return
        }
        guard !target.isEmpty else {
            errorMessage = draftTransport == "stdio" ? "Command is required." : "URL is required."
            return
        }
        if draftTransport != "stdio" {
            guard let u = URL(string: target), let s = u.scheme?.lowercased(), s == "http" || s == "https" else {
                errorMessage = "HTTP/SSE MCP server target must be a valid http(s):// URL."
                return
            }
        }

        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }

        var serverObj: [String: JSONValue] = [:]
        var replacePaths: [String] = []
        if draftTransport == "stdio" {
            serverObj["command"] = .string(target)
            let args = OpenClawMCPSupport.splitShellArgs(draftArgs)
            if !args.isEmpty {
                serverObj["args"] = .array(args.map(JSONValue.string))
                replacePaths.append("mcp.servers.\(name).args")
            } else if editingExistingName != nil {
                serverObj["args"] = .null
                replacePaths.append("mcp.servers.\(name).args")
            }
            if editingExistingName != nil {
                serverObj["url"] = .null
                serverObj["transport"] = .null
            }
        } else {
            serverObj["url"] = .string(target)
            serverObj["transport"] = .string(draftTransport)
            if draftAuth == "oauth" { serverObj["auth"] = .string("oauth") }
            else if editingExistingName != nil { serverObj["auth"] = .null }
            if editingExistingName != nil {
                serverObj["command"] = .null
                serverObj["args"] = .null
                replacePaths.append("mcp.servers.\(name).args")
            }
        }

        let patch: JSONValue = .object(["mcp": .object(["servers": .object([name: .object(serverObj)])])])
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patch,
                note: editingExistingName == nil ? "mcp: add \(name)" : "mcp: update \(name)",
                baseHash: baseHash,
                replacePaths: replacePaths
            )
            showingEditor = false
            noticeMessage = editingExistingName == nil ? "Added MCP server \"\(name)\"." : "Updated MCP server \"\(name)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func toggleServer(_ server: ServerRow, enabled: Bool) async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        let patch = OpenClawMCPSupport.toggleServerPatch(name: server.id, enabled: enabled)
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patch, note: "mcp: toggle \(server.id)", baseHash: baseHash)
            noticeMessage = "\(enabled ? "Enabled" : "Disabled") \(server.id)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func removeServer(_ server: ServerRow) async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        let patch: JSONValue = .object(["mcp": .object(["servers": .object([server.id: .null])])])
        let replacePaths = OpenClawMCPSupport.removeServerReplacePaths(name: server.id, existingObj: server.rawObject)
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patch,
                note: "mcp: remove \(server.id)",
                baseHash: baseHash,
                replacePaths: replacePaths
            )
            removeCandidate = nil
            noticeMessage = "Removed MCP server \"\(server.id)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func setMCPAppsEnabled(_ enabled: Bool) async {
        let prev = mcpAppsEnabled
        mcpAppsEnabled = enabled
        busy = true
        errorMessage = nil
        defer { busy = false }
        let patch: JSONValue = .object(["mcp": .object(["apps": .object(["enabled": .bool(enabled)])])])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patch, note: "mcp: apps.enabled", baseHash: baseHash)
            noticeMessage = enabled ? "Enabled MCP Apps." : "Disabled MCP Apps."
            await load()
        } catch {
            mcpAppsEnabled = prev
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: OAuth Sign-In (Safe: NEVER sends `Origin` on main WebSocket!)

    func openOAuthSignIn(_ server: ServerRow) {
        if let raw = handshake?.controlUiUrl, let base = URL(string: raw) {
            let settingsURL = URL(string: "/settings/mcp", relativeTo: base)?.absoluteURL ?? base
            authBrowser.open(settingsURL)
            noticeMessage = "Opened Gateway Control UI to complete OAuth sign-in for \(server.id)."
        } else {
            UIPasteboard.general.string = "openclaw mcp login \(server.id)"
            noticeMessage = "Copied CLI command: `openclaw mcp login \(server.id)` (browser-origin OAuth requires Control UI or terminal)."
        }
    }

    // MARK: MCP Apps (`launch`, `view`, `settings`, `onboard`, `mention`)

    func launchApp(_ ep: AppEntrypoint, useQuickAction: Bool = false) async {
        guard ep.entrypointType != "file" else {
            errorMessage = "File-scoped MCP Apps require selecting a session file from Session Workspace."
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "sessionKey": .string(activeSessionKey),
            "serverName": .string(ep.serverName),
            "toolName": .string(ep.toolName),
            "entrypointType": .string(ep.entrypointType),
        ]
        if useQuickAction && ep.quickAction { params["quickAction"] = .bool(true) }
        do {
            let launched = try await client.openClawNativeRequest("mcp.app.launch", params: .object(params), timeout: .seconds(30))
            if let viewId = RosterText.trimmed(launched["viewId"]) {
                let viewRes = try await client.openClawNativeRequest("mcp.app.view", params: .object([
                    "sessionKey": .string(activeSessionKey),
                    "viewId": .string(viewId),
                ]), timeout: .seconds(20))
                let standalone = RosterText.trimmed(viewRes["standaloneUrl"]).flatMap { URL(string: $0, relativeTo: account.baseURL)?.absoluteURL }
                let html = RosterText.trimmed(viewRes["html"])
                let toolResultText = viewRes["toolResult"].flatMap { try? String(decoding: $0.encoded(), as: UTF8.self) }
                activeAppView = ActiveAppView(
                    viewId: viewId,
                    title: ep.title,
                    serverName: ep.serverName,
                    standaloneUrl: standalone,
                    htmlContent: html,
                    toolResultSummary: toolResultText
                )
            } else {
                noticeMessage = "Executed \(ep.title)."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openAppSettings(serverName: String) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("mcp.app.settings", params: .object([
                "sessionKey": .string(activeSessionKey),
                "serverName": .string(serverName),
                "action": .string("read"),
            ]), timeout: .seconds(20))
            if let data = try? res.encoded(),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
                settingsJSONText = String(decoding: pretty, as: UTF8.self)
            }
            settingsServerName = serverName
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func onboardPlugin(_ offer: OnboardingOffer) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("mcp.app.onboard", params: .object([
                "sessionKey": .string(activeSessionKey),
                "pluginId": .string(offer.pluginId),
                "idempotencyKey": .string(UUID().uuidString),
            ]), timeout: .seconds(25))
            noticeMessage = "Started onboarding for \(offer.title) in session."
            NotificationHub.shared.openChat?(activeSessionKey, nil)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func searchMentions() async {
        let q = mentionQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mentionServerName.isEmpty, !q.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("mcp.app.mention", params: .object([
                "sessionKey": .string(activeSessionKey),
                "serverName": .string(mentionServerName),
                "query": .string(String(q.prefix(2048))),
            ]), timeout: .seconds(15))
            mentionResults = (res["resources"]?.array ?? []).compactMap {
                RosterText.trimmed($0["name"]) ?? RosterText.trimmed($0["uri"])
            }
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
                                    Text("\(srv.transport.uppercased()) · \(srv.displayTarget)")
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
                                .disabled(model.busy || !model.isAdmin)
                            }
                            HStack(spacing: 12) {
                                if model.isAdmin {
                                    Button("Edit") { model.beginEdit(srv) }
                                        .font(Font.hq(.caption))
                                        .disabled(model.busy)
                                }
                                if srv.isOperatorOAuth && model.isAdmin {
                                    Button("Sign In (OAuth)") { model.openOAuthSignIn(srv) }
                                        .font(Font.hq(.caption))
                                        .disabled(model.busy)
                                }
                                if model.isAdmin {
                                    Button("Remove", role: .destructive) { model.removeCandidate = srv }
                                        .font(Font.hq(.caption))
                                        .disabled(model.busy)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if model.isAdmin {
                    Button("Add MCP Server…") { model.beginAdd() }
                        .font(Font.hq(.body))
                }
            } header: {
                HQSectionLabel { Text("MCP Servers (\(model.servers.count))") }
            }

            Section {
                Toggle("Enable MCP Apps", isOn: Binding(
                    get: { model.mcpAppsEnabled },
                    set: { next in Task { await model.setMCPAppsEnabled(next) } }
                ))
                .disabled(model.busy || !model.isAdmin)

                if model.mcpAppsEnabled {
                    if model.appEntrypoints.isEmpty {
                        Text("No MCP App entrypoints advertised for \(model.activeSessionKey).")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.appEntrypoints) { ep in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ep.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    Text("\(ep.serverName) · \(ep.toolName) (\(ep.entrypointType))")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                if ep.entrypointType == "file" {
                                    Text("Session File")
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel3)
                                } else {
                                    HStack(spacing: 8) {
                                        if ep.quickAction {
                                            Button("Quick") { Task { await model.launchApp(ep, useQuickAction: true) } }
                                                .font(Font.hq(.caption))
                                                .buttonStyle(.bordered)
                                                .disabled(model.busy || !model.canWrite)
                                        }
                                        Button("Launch") { Task { await model.launchApp(ep, useQuickAction: false) } }
                                            .font(Font.hq(.caption))
                                            .buttonStyle(.borderedProminent)
                                            .disabled(model.busy || !model.canWrite)
                                    }
                                }
                            }
                        }
                    }

                    ForEach(model.appSettingsServers, id: \.self) { srvName in
                        Button("App Settings: \(srvName)") {
                            Task { await model.openAppSettings(serverName: srvName) }
                        }
                        .font(Font.hq(.caption))
                    }

                    ForEach(model.onboardingOffers) { offer in
                        Button("Onboard \(offer.title)") {
                            Task { await model.onboardPlugin(offer) }
                        }
                        .font(Font.hq(.caption))
                    }

                    if !model.mentionServerName.isEmpty {
                        HStack {
                            TextField("Search @mentions in \(model.mentionServerName)…", text: $model.mentionQuery)
                            Button("Search") { Task { await model.searchMentions() } }
                                .font(Font.hq(.caption))
                                .disabled(model.busy || model.mentionQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        ForEach(model.mentionResults, id: \.self) { res in
                            Text(res).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("MCP Apps") }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed", "mcp.app.hostContextChanged", "mcp.app.resourceUpdated"]) { _ in
            await model.load()
        }
        .confirmationDialog(
            "Remove MCP server \"\(model.removeCandidate?.id ?? "")\"?",
            isPresented: Binding(get: { model.removeCandidate != nil }, set: { if !$0 { model.removeCandidate = nil } }),
            titleVisibility: .visible
        ) {
            if let srv = model.removeCandidate {
                Button("Remove", role: .destructive) { Task { await model.removeServer(srv) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $model.showingEditor) {
            NavigationStack {
                Form {
                    Section("MCP Server") {
                        TextField("Server name (e.g. linear)", text: $model.draftName)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disabled(model.editingExistingName != nil)
                        Picker("Transport", selection: $model.draftTransport) {
                            Text("Streamable HTTP").tag("streamable-http")
                            Text("SSE").tag("sse")
                            Text("Stdio").tag("stdio")
                        }
                        TextField(model.draftTransport == "stdio" ? "npx" : "https://mcp.example.com", text: $model.draftTarget)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        if model.draftTransport == "stdio" {
                            TextField("Arguments (supports quoted args)", text: $model.draftArgs)
                                .font(Font.hqSystem(.body, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        } else {
                            Picker("Authentication", selection: $model.draftAuth) {
                                Text("Default / Headers").tag("")
                                Text("OAuth").tag("oauth")
                            }
                        }
                    }
                }
                .hqGroupedPage()
                .navigationTitle(model.editingExistingName == nil ? "Add MCP Server" : "Edit \(model.editingExistingName ?? "")")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingEditor = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await model.saveServer() } }
                            .disabled(model.draftName.isEmpty || model.draftTarget.isEmpty || model.busy)
                    }
                }
            }
        }
        .sheet(item: $model.activeAppView) { view in
            NavigationStack {
                Group {
                    if let url = view.standaloneUrl {
                        OpenClawAuthenticatedWebSurface(title: view.title, url: url, headers: model.client.openClawHTTPHeaders)
                    } else if let html = view.htmlContent, !html.isEmpty {
                        OpenClawIsolatedHTMLSurface(title: view.title, html: html)
                    } else if let result = view.toolResultSummary {
                        ScrollView {
                            Text(result)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(16)
                                .textSelection(.enabled)
                        }
                        .background(Color.hqGroupedPage)
                    } else {
                        Text("MCP App launched (viewId: \(view.viewId)).")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                .navigationTitle(view.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { model.activeAppView = nil } }
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.settingsServerName != nil }, set: { if !$0 { model.settingsServerName = nil } })) {
            NavigationStack {
                ScrollView {
                    Text(model.settingsJSONText)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .background(Color.hqGroupedPage)
                .navigationTitle("\(model.settingsServerName ?? "App") Settings")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { model.settingsServerName = nil } }
                }
            }
        }
    }
}
