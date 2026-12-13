// OpenClaw-native MCP Servers & MCP Apps (`config.mcp.servers.*`, `config.mcp.apps.enabled`,
// `mcp.app.{discover,launch,view,settings,onboard,mention}`, URL redaction, shell-quoted stdio args,
// `enabled: null` canonical re-enable, `replacePaths` on delete, and Origin-safe Control UI / CLI OAuth sign-in).
//
// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift), top to bottom as the web's
// settings page: the Servers counts, the operator commands, Configured servers, then the MCP section with the MCP
// Apps switch and HQ's app launcher for the chat session.
// solid-ok: the Add server sheet is one of the OpenClaw pages, which draw their own page colour from the look kit.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawMCPScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, sessionKey: String? = nil) -> UIViewController {
        let model = OpenClawMCPModel(client: client, account: account, sessionKey: sessionKey)
        let page = MorePageController(title: OpenClawPageTitle.mcp, identifier: "openclaw.mcp.page", OpenClawMCPView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        if !DeviceWord.isMac {
            // Add server and the page's menu: in the bar on a phone or an iPad, in the page on the Mac.
            let add = UIBarButtonItem(image: UIImage(systemName: "plus"), primaryAction: UIAction { [weak model] _ in
                model?.beginAddIfAllowed()
            })
            add.accessibilityLabel = "Add server"
            add.accessibilityIdentifier = "openclaw.mcp.add"
            let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
                UIAction(title: "Refresh", image: UIImage(systemName: "arrow.clockwise")) { [weak model] _ in
                    Task { await model?.load() }
                },
                UIAction(title: "Learn more", image: UIImage(systemName: "book")) { [weak model] _ in
                    model?.openDocs()
                },
            ]))
            more.accessibilityLabel = "More"
            more.accessibilityIdentifier = "openclaw.mcp.more"
            page.navigationItem.rightBarButtonItems = [more, add]
        }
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
        /// The server's small tags, as the web shows them.
        var toolFilter = false
        var parallel = false
        var tls: String? = nil

        var tags: [String] {
            [toolFilter ? "tool filter" : nil, parallel ? "parallel" : nil, tls].compactMap { $0 }
        }

        /// "streamable-http · oauth", "sse · headers", "stdio".
        var kindLine: String {
            if transport == "stdio" { return "stdio" }
            return "\(transport) · \(authMode.isEmpty ? "headers" : authMode)"
        }

        var loginCommand: String { "openclaw mcp login \(id)" }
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
    static let docsURL = "https://docs.openclaw.ai/tools/mcp"
    static let operatorCommands = [
        "openclaw mcp status --verbose",
        "openclaw mcp doctor --probe",
        "openclaw mcp login <name>",
        "openclaw mcp reload",
    ]
    let explicitSessionKey: String?

    var servers: [ServerRow] = []
    private(set) var serverLoadError: String?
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
        serverLoadError = nil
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
                let args = (obj["args"]?.array ?? []).compactMap(\.string).map(Self.argumentForEditor).joined(separator: " ")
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
                    rawObject: obj,
                    toolFilter: Self.isSet(obj["toolFilter"]),
                    parallel: obj["supportsParallelToolCalls"]?.bool == true,
                    tls: obj["sslVerify"]?.bool == false ? "TLS verify off"
                        : (Self.isSet(obj["clientCert"]) || Self.isSet(obj["clientKey"]) ? "mTLS" : nil)
                )
            }
        } catch {
            serverLoadError = OpenClawErrors.message(for: error)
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

    private static func isSet(_ value: JSONValue?) -> Bool {
        switch value {
        case nil, .null?, .bool(false)?: false
        case .string(let text)?: !text.isEmpty
        default: true
        }
    }

    var enabledCount: Int { servers.filter(\.enabled).count }
    var oauthCount: Int { servers.filter { $0.authMode == "oauth" }.count }
    var filteredCount: Int { servers.filter(\.toolFilter).count }

    func openDocs() {
        guard let url = URL(string: Self.docsURL) else { return }
        authBrowser.open(url)
    }

    /// A tap on a command box: the command goes to the pasteboard.
    func copyCommand(_ command: String) {
        UIPasteboard.general.string = command
        Haptics.play(.light)
        errorMessage = nil
        noticeMessage = "Copied: \(command)"
    }

    /// The navigation bar's + on a phone (the page's own Add server button only shows to an admin).
    func beginAddIfAllowed() {
        guard isAdmin else {
            errorMessage = "This device can't change MCP servers on this gateway."
            return
        }
        beginAdd()
    }

    // MARK: Server CRUD

    /// Opening and saving a server must preserve argument boundaries, including spaces and empty strings.
    private static func argumentForEditor(_ value: String) -> String {
        guard value.isEmpty || value.contains(where: { $0.isWhitespace || "\"'\\".contains($0) }) else { return value }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    func beginAdd() {
        errorMessage = nil
        editingExistingName = nil
        draftName = ""
        draftTransport = "streamable-http"
        draftTarget = ""
        draftArgs = ""
        draftAuth = ""
        showingEditor = true
    }

    func beginEdit(_ server: ServerRow) {
        errorMessage = nil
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
            errorMessage = "Server names use letters, numbers, dots, dashes, or underscores."
            return
        }
        if editingExistingName == nil && servers.contains(where: { $0.id == name }) {
            errorMessage = "An MCP server named \"\(name)\" already exists."
            return
        }
        guard !target.isEmpty else {
            errorMessage = "Enter a URL for HTTP transports or a valid command line for stdio."
            return
        }
        if draftTransport != "stdio" {
            guard let u = URL(string: target), let s = u.scheme?.lowercased(), s == "http" || s == "https" else {
                errorMessage = "Enter a URL for HTTP transports or a valid command line for stdio."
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
                let standalone = RosterText.trimmed(viewRes["standaloneUrl"]).flatMap {
                    OpenClawDashboardsSupport.resolveSameOriginFrameURL(frameUrl: $0, gatewayBaseURL: account.baseURL)
                }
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

// MARK: - The page

struct OpenClawMCPView: View {
    @Bindable var model: OpenClawMCPModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var appsOpen = true

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage {
            OCPageHead(subtitle: "Connect and manage MCP servers that provide tools to OpenClaw.",
                       learnMore: URL(string: OpenClawMCPModel.docsURL),
                       openHelp: { model.openDocs() }) {
                if DeviceWord.isMac { headActions }
            }
            if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
            if let error = model.errorMessage, !model.showingEditor { OCNotice(error, tone: .bad) }
            if !model.servers.isEmpty { OCMCPCounts(model: model) }
            OCMCPServers(model: model, wide: wide)
            OCMCPAppsSection(model: model, wide: wide, isOpen: $appsOpen)
            OCMCPCommands(model: model, wide: wide)
        }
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
            OCMCPEditorSheet(model: model)
        }
        .sheet(item: $model.activeAppView) { view in
            OCMCPAppViewSheet(model: model, view: view)
        }
        .sheet(isPresented: Binding(get: { model.settingsServerName != nil }, set: { if !$0 { model.settingsServerName = nil } })) {
            NavigationStack {
                OCPage { OCCode(model.settingsJSONText) }
                    .navigationTitle("\(model.settingsServerName ?? "App") Settings")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { model.settingsServerName = nil } }
                    }
            }
        }
    }

    @ViewBuilder private var headActions: some View {
        Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
            .ocButton(.secondary, iconOnly: true)
            .disabled(model.loading)
            .accessibilityLabel("Refresh")
            .accessibilityIdentifier("openclaw.mcp.refresh")
    }
}

/// A section's small-caps name with a control at its right and a grey line under it (the web puts the hint above
/// the card, not below).
private struct OCMCPSectionHead<Trailing: View>: View {
    var title: String
    var hint: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                OCLabel(title)
                if let hint { OCHint(hint) }
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.horizontal, dp(OCLook.on ? 2 : 16))
        .padding(.top, dp(4))
    }
}

// MARK: - Servers: the four counts

private struct OCMCPCounts: View {
    var model: OpenClawMCPModel

    private var totals: some View {
        HStack(spacing: dp(8)) {
            OCStat("Servers", value: model.servers.count.formatted())
            OCStat("Enabled", value: model.enabledCount.formatted())
        }
    }

    private var features: some View {
        HStack(spacing: dp(8)) {
            OCStat("OAuth", value: model.oauthCount.formatted())
            OCStat("Filters", value: model.filteredCount.formatted())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Servers with tool filters")
                .accessibilityValue(model.filteredCount.formatted())
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: dp(8)) { totals; features }
            VStack(spacing: dp(8)) { totals; features }
        }
    }
}

// MARK: - Operator commands

private struct OCMCPCommands: View {
    var model: OpenClawMCPModel
    var wide: Bool

    var body: some View {
        OCMCPSectionHead(title: "MCP operator commands",
                         hint: wide ? "Status, diagnostics, auth, probing, and runtime reload." : nil) { EmptyView() }
        OCCard(spacing: 8) {
            if wide {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(8)), GridItem(.flexible())], spacing: dp(8)) {
                    ForEach(OpenClawMCPModel.operatorCommands, id: \.self) { OCMCPCommandBox(model: model, command: $0) }
                }
            } else {
                ForEach(OpenClawMCPModel.operatorCommands, id: \.self) { OCMCPCommandBox(model: model, command: $0) }
            }
        }
    }
}

/// A command in the code face; a tap copies it.
private struct OCMCPCommandBox: View {
    var model: OpenClawMCPModel
    var command: String

    var body: some View {
        Button { model.copyCommand(command) } label: {
            HStack(spacing: dp(8)) {
                Text(command)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "doc.on.doc")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, dp(10))
            .frame(minHeight: dp(DeviceWord.isMac ? 28 : 44))
            .ocCardBack(.control, fill: OCColor.inset)
        }
        .ocPress()
        .accessibilityLabel("Copy command: \(command)")
    }
}

// MARK: - Configured servers

private struct OCMCPServers: View {
    var model: OpenClawMCPModel
    var wide: Bool
    @State private var search = ""

    private var matches: [OpenClawMCPModel.ServerRow] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return model.servers }
        return model.servers.filter { server in
            let fields = [server.id, server.displayTarget, server.kindLine, server.enabled ? "Enabled" : "Disabled"]
            return (fields + server.tags).contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        let visible = matches
        OCMCPSectionHead(title: "Configured servers",
                         hint: wide && !model.servers.isEmpty ? "With automatic reload enabled, connections rebuild on next use." : nil) {
            if model.isAdmin && !model.servers.isEmpty {
                Button { model.beginAdd() } label: { Label("Add server", systemImage: "plus") }
                    .ocButton()
                    .disabled(model.busy)
                    .accessibilityIdentifier("openclaw.mcp.addserver")
            }
        }
        if let error = model.serverLoadError {
            OCNotice(error, tone: .bad) {
                Button("Try Again") { Task { await model.load() } }.ocButton().disabled(model.loading)
            }
        }
        if model.servers.count > 5 || (!model.servers.isEmpty && !search.isEmpty) {
            OCSearchField("Search servers", text: $search)
                .accessibilityIdentifier("openclaw.mcp.search")
        }
        if model.loading && model.servers.isEmpty {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Loading MCP servers…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(16))
            }
        } else if model.servers.isEmpty && model.serverLoadError == nil {
            OCCard {
                OCEmpty("No MCP servers configured", message: model.isAdmin
                        ? "Connect a server to give your agents access to its tools."
                        : "A gateway administrator can add a server here.", systemImage: "server.rack") {
                    if model.isAdmin {
                        Button { model.beginAdd() } label: { Label("Add server", systemImage: "plus") }
                            .ocButton(.primary)
                            .accessibilityIdentifier("openclaw.mcp.addserver")
                    }
                }
            }
        } else if visible.isEmpty {
            if !model.servers.isEmpty {
                OCEmpty("No matching servers", systemImage: "magnifyingglass") {
                    Button("Clear Search") { search = "" }.ocButton()
                }
            }
        } else if wide {
            OCRows {
                ForEach(visible) { server in
                    ViewThatFits(in: .horizontal) {
                        OCMCPServerWideRow(model: model, server: server)
                        OCMCPServerStack(model: model, server: server)
                    }
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(12))
                    .contextMenu { OCMCPServerMenu(model: model, server: server) }
                }
            }
        } else {
            ForEach(visible) { server in
                OCMCPServerStack(model: model, server: server)
                    .padding(.horizontal, dp(14))
                    .padding(.vertical, dp(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .ocCardBack()
                    .contextMenu { OCMCPServerMenu(model: model, server: server) }
            }
        }
    }
}

/// A server's name, its address in the code face, then its kind and tags.
private struct OCMCPServerFacts: View {
    var server: OpenClawMCPModel.ServerRow
    /// The Enabled dot sits in this line (a phone) or in its own column (a wide row).
    var showsState: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(server.id)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
            // Command arguments may contain credentials. Only show the sanitized target in the list.
            Text(server.displayTarget)
                .font(Font.hqSystem(.caption, design: .monospaced))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .truncationMode(.middle)
            OCFlowLayout(spacing: dp(6)) {
                Text(server.kindLine).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                if showsState { OCMCPServerState(enabled: server.enabled) }
                ForEach(server.tags, id: \.self) { OCChip($0) }
            }
        }
    }
}

private struct OCMCPServerState: View {
    var enabled: Bool

    var body: some View {
        HStack(spacing: dp(4)) {
            OCDot(enabled ? .ok : .neutral)
            Text(enabled ? "Enabled" : "Disabled").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One server across a wide card: facts, state, the login command, then Sign in, Edit, Disable or Enable, and the bin.
private struct OCMCPServerWideRow: View {
    var model: OpenClawMCPModel
    var server: OpenClawMCPModel.ServerRow

    var body: some View {
        HStack(alignment: .center, spacing: dp(10)) {
            OCMCPServerFacts(server: server, showsState: false)
                .frame(minWidth: dp(180), idealWidth: dp(240), maxWidth: .infinity, alignment: .leading)
            OCMCPServerState(enabled: server.enabled)
                .frame(width: dp(84), alignment: .leading)
            if server.authMode == "oauth" {
                OCMCPCommandBox(model: model, command: server.loginCommand)
                    .frame(width: dp(210))
            }
            if model.isAdmin {
                if server.isOperatorOAuth {
                    Button("Sign in") { model.openOAuthSignIn(server) }
                        .ocButton()
                        .disabled(model.busy)
                }
                Button("Edit") { model.beginEdit(server) }
                    .ocButton()
                    .disabled(model.busy)
                    .accessibilityLabel("Edit \(server.id)")
                Button(server.enabled ? "Disable" : "Enable") { Task { await model.toggleServer(server, enabled: !server.enabled) } }
                    .ocButton()
                    .disabled(model.busy)
                    .accessibilityLabel("\(server.enabled ? "Disable" : "Enable") \(server.id)")
                Button { model.removeCandidate = server } label: { Image(systemName: "trash") }
                    .ocButton(.danger, iconOnly: true)
                    .disabled(model.busy)
                    .accessibilityLabel("Remove \(server.id)")
            }
        }
        .accessibilityIdentifier("openclaw.mcp.server.\(server.id)")
    }
}

/// One server stacked for a phone: facts and HQ's switch, the login command, then full-width buttons.
private struct OCMCPServerStack: View {
    var model: OpenClawMCPModel
    var server: OpenClawMCPModel.ServerRow

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .top, spacing: dp(10)) {
                OCMCPServerFacts(server: server, showsState: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle("Enable \(server.id)", isOn: Binding(
                    get: { server.enabled },
                    set: { on in Task { await model.toggleServer(server, enabled: on) } }
                ))
                .labelsHidden()
                .ocSwitch()
                .disabled(model.busy || !model.isAdmin)
            }
            if server.authMode == "oauth" {
                OCMCPCommandBox(model: model, command: server.loginCommand)
            }
            if model.isAdmin {
                HStack(spacing: dp(8)) {
                    // The words stay in the label colour in both looks, so only the bin reads as a warm, risky button.
                    if server.isOperatorOAuth {
                        Button { model.openOAuthSignIn(server) } label: { Text("Sign in").foregroundStyle(Color.hqLabel) }
                            .ocButton(.secondary, fullWidth: true)
                            .disabled(model.busy)
                    }
                    Button { model.beginEdit(server) } label: { Text("Edit").foregroundStyle(Color.hqLabel) }
                        .ocButton(.secondary, fullWidth: true)
                        .disabled(model.busy)
                        .accessibilityLabel("Edit \(server.id)")
                    Button { model.removeCandidate = server } label: { Image(systemName: "trash") }
                        .ocButton(.danger, iconOnly: true)
                        .disabled(model.busy)
                        .accessibilityLabel("Remove \(server.id)")
                }
            }
        }
        .accessibilityIdentifier("openclaw.mcp.server.\(server.id)")
    }
}

/// The same actions on a long press or a right click.
private struct OCMCPServerMenu: View {
    var model: OpenClawMCPModel
    var server: OpenClawMCPModel.ServerRow

    var body: some View {
        if model.isAdmin {
            Button { model.beginEdit(server) } label: { Label("Edit", systemImage: "pencil") }
            if server.isOperatorOAuth {
                Button { model.openOAuthSignIn(server) } label: { Label("Sign in", systemImage: "person.badge.key") }
            }
            Button { Task { await model.toggleServer(server, enabled: !server.enabled) } } label: {
                Label(server.enabled ? "Disable" : "Enable", systemImage: server.enabled ? "pause.circle" : "play.circle")
            }
            Button(role: .destructive) { model.removeCandidate = server } label: { Label("Remove", systemImage: "trash") }
        }
        if server.authMode == "oauth" {
            Button { model.copyCommand(server.loginCommand) } label: { Label("Copy login command", systemImage: "doc.on.doc") }
        }
    }
}

// MARK: - The MCP section: MCP Apps and HQ's app launcher

private struct OCMCPAppsSection: View {
    @Bindable var model: OpenClawMCPModel
    var wide: Bool
    @Binding var isOpen: Bool

    private var enabled: Binding<Bool> {
        Binding(get: { model.mcpAppsEnabled }, set: { next in Task { await model.setMCPAppsEnabled(next) } })
    }

    var body: some View {
        OCMCPSectionHead(title: "MCP", hint: "Model Context Protocol server definitions") {
            Button { model.openDocs() } label: {
                Image(systemName: "questionmark.circle")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: dp(28), height: dp(28))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Help for MCP")
        }
        OCFold("MCP Apps",
               subtitle: "MCP Apps UI support. When enabled, configured MCP servers may provide interactive HTML views for their tool results.",
               isOpen: $isOpen) {
            OCToggleRow("MCP Apps Enabled",
                        subtitle: "Opt-in MCP Apps rendering and app-to-server bridge. Keep disabled unless you trust the configured MCP servers that provide app UI resources.",
                        isOn: enabled)
                .disabled(model.busy || !model.isAdmin)
                .accessibilityIdentifier("openclaw.mcp.apps.enabled")
            if wide && model.mcpAppsEnabled {
                // A wide pane keeps the launcher in the same card, under the switch.
                OCDivider().padding(.leading, dp(16))
                OCMCPAppRows(model: model, wide: true)
                OCDivider().padding(.leading, dp(16))
                OCMCPAppTools(model: model, wide: true)
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(12))
            }
        }
        if !wide && isOpen && model.mcpAppsEnabled {
            // A phone splits it into three cards (switch, apps, settings and search) so no button runs off the edge.
            OCSection("Apps in this chat session") {
                VStack(alignment: .leading, spacing: 0) { OCMCPAppRows(model: model, wide: false) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .ocCardBack()
            }
            OCCard { OCMCPAppTools(model: model, wide: false) }
        }
    }
}

/// One row per app the session offers: Launch on each, Quick where there is a quick action, "Session File" on file apps.
private struct OCMCPAppRows: View {
    var model: OpenClawMCPModel
    var wide: Bool

    var body: some View {
        if model.appEntrypoints.isEmpty {
            Text("No MCP App entrypoints advertised for \(model.activeSessionKey).")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(12))
        } else {
            ForEach(Array(model.appEntrypoints.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { OCDivider().padding(.leading, dp(16)) }
                OCRow(entry.title, subtitle: "\(entry.serverName) · \(entry.toolName) (\(entry.entrypointType))") {
                    if wide { OCRowIcon(systemName: "square.grid.2x2", tone: .neutral) }
                } trailing: {
                    OCMCPAppButtons(model: model, entry: entry)
                }
            }
        }
    }
}

private struct OCMCPAppButtons: View {
    var model: OpenClawMCPModel
    var entry: OpenClawMCPModel.AppEntrypoint

    var body: some View {
        if entry.entrypointType == "file" {
            Text("Session File")
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
        } else {
            HStack(spacing: dp(8)) {
                if entry.quickAction {
                    Button("Quick") { Task { await model.launchApp(entry, useQuickAction: true) } }
                        .ocButton(.outline)
                        .disabled(model.busy || !model.canWrite)
                        .accessibilityLabel("Quick action, \(entry.title)")
                }
                Button { Task { await model.launchApp(entry, useQuickAction: false) } } label: {
                    Label("Launch", systemImage: "play")
                }
                .ocButton(.primary)
                .disabled(model.busy || !model.canWrite)
                .accessibilityLabel("Launch \(entry.title)")
            }
        }
    }
}

/// App Settings, Onboard, and the @mention search with its results line.
private struct OCMCPAppTools: View {
    @Bindable var model: OpenClawMCPModel
    var wide: Bool

    private var hasButtons: Bool { !model.appSettingsServers.isEmpty || !model.onboardingOffers.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            if hasButtons {
                OCFlowLayout(spacing: dp(8)) {
                    ForEach(model.appSettingsServers, id: \.self) { name in
                        Button { Task { await model.openAppSettings(serverName: name) } } label: {
                            Label("App Settings: \(name)", systemImage: "slider.horizontal.3")
                        }
                        .ocButton()
                        .disabled(model.busy)
                    }
                    ForEach(model.onboardingOffers) { offer in
                        Button("Onboard \(offer.title)") { Task { await model.onboardPlugin(offer) } }
                            .ocButton()
                            .disabled(model.busy)
                    }
                }
            }
            if !model.mentionServerName.isEmpty {
                HStack(spacing: dp(8)) {
                    OCSearchField("Search @mentions in \(model.mentionServerName)…", text: $model.mentionQuery)
                        .submitLabel(.search)
                        .onSubmit { Task { await model.searchMentions() } }
                    Button("Search") { Task { await model.searchMentions() } }
                        .ocButton()
                        .disabled(model.busy || model.mentionQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !model.mentionResults.isEmpty {
                    Text(model.mentionResults.joined(separator: " · "))
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !hasButtons && model.mentionServerName.isEmpty {
                Text("No app settings or mentions are offered in this chat session.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
    }
}

// MARK: - Add server / Edit sheet

private struct OCMCPEditorSheet: View {
    @Bindable var model: OpenClawMCPModel

    private var isStdio: Bool { model.draftTransport == "stdio" }

    var body: some View {
        NavigationStack {
            OCPage {
                if let error = model.errorMessage { OCNotice(error, tone: .bad) }
                OCFieldGroup("Name") {
                    TextField("linear", text: $model.draftName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField(mono: true)
                        .disabled(model.editingExistingName != nil)
                        .accessibilityIdentifier("openclaw.mcp.editor.name")
                }
                OCFieldGroup("Transport") {
                    OCSeg("Transport", options: [("Streamable HTTP", "streamable-http"), ("SSE", "sse"), ("Stdio", "stdio")],
                          selection: $model.draftTransport)
                }
                OCFieldGroup(isStdio ? "Command" : "Server URL") {
                    TextField(isStdio ? "npx" : "https://mcp.example.com", text: $model.draftTarget)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(isStdio ? .default : .URL)
                        .ocField(mono: true)
                        .accessibilityIdentifier("openclaw.mcp.editor.target")
                }
                if isStdio {
                    OCFieldGroup("Arguments") {
                        TextField("-y files-mcp /Users/me/Documents", text: $model.draftArgs)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .ocField(mono: true)
                    }
                } else {
                    OCFieldGroup("Authentication") {
                        OCSeg("Authentication", options: [("Default / Headers", ""), ("OAuth", "oauth")], selection: $model.draftAuth)
                    }
                }
                OCHint(isStdio
                       ? "Enter the executable under Command. Use quotes around arguments that contain spaces."
                       : "Use an HTTP or HTTPS URL. Server names can contain letters, numbers, dots, dashes, and underscores.")
            }
            .disabled(model.busy)
            .navigationTitle(model.editingExistingName.map { "Edit \($0)" } ?? "Add server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.showingEditor = false }.disabled(model.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Saving…" : "Save") { Task { await model.saveServer() } }
                        .disabled(model.draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || model.draftTarget.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
        .interactiveDismissDisabled(model.busy)
        .presentationSizing(.form)
    }
}

// MARK: - A launched app

private struct OCMCPAppViewSheet: View {
    var model: OpenClawMCPModel
    var view: OpenClawMCPModel.ActiveAppView

    var body: some View {
        NavigationStack {
            Group {
                if let url = view.standaloneUrl {
                    OpenClawAuthenticatedWebSurface(
                        title: view.title,
                        url: url,
                        gatewayBaseURL: model.account.baseURL,
                        headers: model.client.openClawHTTPHeaders
                    )
                } else if let html = view.htmlContent, !html.isEmpty {
                    OpenClawIsolatedHTMLSurface(title: view.title, html: html)
                } else if let result = view.toolResultSummary {
                    OCPage { OCCode(result) }
                } else {
                    OCPage { OCNotice("MCP App launched (viewId: \(view.viewId)).", tone: .ok) }
                }
            }
            .navigationTitle(view.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { model.activeAppView = nil } }
            }
        }
    }
}
