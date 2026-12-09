// OpenClaw-native Model Providers & Setup (`models.authStatus`, `models.authSetApiKey`, `models.authLogout`,
// `models.authLogin`, `models.authOrderSet`, `models.probe`, `models.list`, `openclaw.setup.*`, `wizard.*`)
// and Web Search Settings (`webSearch.status`, `webSearch.test`, `tools.web.search.*`, provider credentials/config).

import Observation
import SwiftUI
import UIKit

// MARK: - Model Providers & Setup

@MainActor
enum OpenClawModelsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawModelsModel(client: client, account: account)
        let page = MorePageController(title: "Model Providers", identifier: "openclaw.models.page", OpenClawModelsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load(refresh: true) } }
        page.onAppear = { [weak model] in Task { await model?.load(refresh: false) } }
        return page
    }
}

@MainActor @Observable
final class OpenClawModelsModel {
    struct AgentChoice: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct LoginOption: Identifiable, Hashable {
        var id: String { authChoice }
        var authChoice: String
        var label: String
        var hint: String?
        var method: String?
    }

    struct ProviderCapability: Identifiable, Hashable {
        var id: String { provider }
        var provider: String
        var apiKeySupported: Bool
        var quickApiKeySetup: Bool
        var loginOptions: [LoginOption]
    }

    struct ProfileRow: Identifiable, Hashable {
        var id: String
        var type: String
        var status: String
        var source: String
        var email: String?
        var displayName: String?
        var expiryLabel: String?
        var logoutSupported: Bool
    }

    struct UsageWindow: Identifiable, Hashable {
        var id: String
        var label: String
        var usedPercent: Double
    }

    struct ProviderRow: Identifiable, Hashable {
        var id: String
        var displayName: String
        var status: String
        var expiryLabel: String?
        var apiKeySource: String?
        var apiKeyEnvVar: String?
        var apiKeySupported: Bool
        var profileOrderLocked: Bool
        var plan: String?
        var usageSummary: String?
        var windows: [UsageWindow]
        var profiles: [ProfileRow]
        var loginOptions: [LoginOption]

        /// Never show "Remove Key" for non-removable `env` keys (`hasConfigApiKey` does not exist in 2026.10.2).
        var canRemoveApiKey: Bool {
            if apiKeySource == "env" {
                return profiles.contains(where: { $0.type == "api_key" && $0.logoutSupported && $0.source != "env" })
            }
            if let src = apiKeySource, !src.isEmpty, src != "none" {
                return true
            }
            return profiles.contains(where: { $0.logoutSupported && $0.source != "env" })
        }

        var canProbe: Bool {
            status != "missing"
        }
    }

    struct ProfileProbeRow: Identifiable, Hashable {
        var id: String
        var label: String
        var status: String
        var latencyMs: Int?
        var error: String?
    }

    struct ProbeOutcome: Hashable {
        var status: String
        var latencyMs: Int?
        var error: String?
        var results: [ProfileProbeRow]
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var agentChoices: [AgentChoice] = [AgentChoice(id: "", label: "Gateway Default")]
    var selectedAgentId = "" // "" = default / omit agentId
    var searchQuery = ""

    var providers: [ProviderRow] = []
    var capabilities: [ProviderCapability] = []
    var unavailableBanner: String?
    var probeByProvider: [String: ProbeOutcome] = [:]

    // Default Models (`agents.defaults.model.{primary,fallbacks}`, `thinkingDefault`)
    var catalogModels: [String] = []
    var defaultPrimaryModel = ""
    var defaultFallbacks: [String] = []
    var originalFallbacks: JSONValue?
    var defaultThinking = ""
    var configBaseHash: String?
    var showingDefaultsEditor = false
    var newFallbackModel = ""

    var loading = false
    var busyProvider: String?
    var savingDefaults = false
    var errorMessage: String?
    var noticeMessage: String?

    // Sheets
    var editingProviderId: String?
    var editingProviderLabel = ""
    var apiKeyDraft = ""
    var showingAddProvider = false
    var guidedSetupModel: OpenClawGuidedSetupModel?
    var wizardModel: OpenClawWizardModel?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "models.authSetApiKey")
    }

    var filteredProviders: [ProviderRow] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return providers }
        return providers.filter {
            $0.id.lowercased().contains(q) || $0.displayName.lowercased().contains(q) || $0.status.lowercased().contains(q)
        }
    }

    // MARK: Loading

    func load(refresh: Bool) async {
        loading = true
        errorMessage = nil
        unavailableBanner = nil
        defer { loading = false }

        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            var list = [AgentChoice(id: "", label: "Gateway Default")]
            for a in agentsRes["agents"]?.array ?? [] {
                guard let id = a["id"]?.string, !id.isEmpty else { continue }
                let name = RosterText.trimmed(a["identity"]?["name"]) ?? RosterText.trimmed(a["name"]) ?? id
                list.append(AgentChoice(id: id, label: name))
            }
            agentChoices = list
        }

        var statusParams: [String: JSONValue] = ["refresh": .bool(refresh)]
        if !selectedAgentId.isEmpty { statusParams["agentId"] = .string(selectedAgentId) }

        do {
            let res = try await client.openClawNativeRequest("models.authStatus", params: .object(statusParams), timeout: .seconds(20))
            if let unavail = res["unavailable"]?.object {
                let code = RosterText.trimmed(unavail["code"]) ?? "UNAVAILABLE"
                let msg = RosterText.trimmed(unavail["message"]) ?? "Model authentication status unavailable."
                unavailableBanner = "\(msg) (\(code))"
            }

            let parsedCaps: [ProviderCapability] = (res["providerCapabilities"]?.array ?? []).compactMap { c in
                guard let p = c["provider"]?.string, !p.isEmpty else { return nil }
                let opts: [LoginOption] = (c["loginOptions"]?.array ?? []).compactMap { o in
                    guard let choice = RosterText.trimmed(o["authChoice"]) else { return nil }
                    return LoginOption(
                        authChoice: choice,
                        label: RosterText.trimmed(o["label"]) ?? choice,
                        hint: RosterText.trimmed(o["hint"]),
                        method: RosterText.trimmed(o["method"])
                    )
                }
                return ProviderCapability(
                    provider: p,
                    apiKeySupported: c["apiKeySupported"]?.bool ?? true,
                    quickApiKeySetup: c["quickApiKeySetup"]?.bool ?? false,
                    loginOptions: opts
                )
            }
            capabilities = parsedCaps
            let capMap = Dictionary(parsedCaps.map { ($0.provider, $0) }, uniquingKeysWith: { a, _ in a })

            providers = (res["providers"]?.array ?? []).compactMap { p in
                guard let id = p["provider"]?.string, !id.isEmpty else { return nil }
                let profs: [ProfileRow] = (p["profiles"]?.array ?? []).compactMap { pr in
                    guard let pid = pr["profileId"]?.string else { return nil }
                    return ProfileRow(
                        id: pid,
                        type: pr["type"]?.string ?? "api_key",
                        status: pr["status"]?.string ?? "ok",
                        source: pr["source"]?.string ?? "config",
                        email: RosterText.trimmed(pr["email"]),
                        displayName: RosterText.trimmed(pr["displayName"]),
                        expiryLabel: RosterText.trimmed(pr["expiry"]?["label"]),
                        logoutSupported: pr["logoutSupported"]?.bool ?? false
                    )
                }
                let wins: [UsageWindow] = (p["usage"]?["windows"]?.array ?? []).enumerated().compactMap { idx, w in
                    guard let label = w["label"]?.string, let pct = w["usedPercent"]?.double else { return nil }
                    return UsageWindow(id: "\(idx)-\(label)", label: label, usedPercent: pct)
                }
                let apiKeyObj = p["apiKey"]
                let cap = capMap[id]
                return ProviderRow(
                    id: id,
                    displayName: RosterText.trimmed(p["displayName"]) ?? id.capitalized,
                    status: p["status"]?.string ?? "missing",
                    expiryLabel: RosterText.trimmed(p["expiry"]?["label"]),
                    apiKeySource: RosterText.trimmed(apiKeyObj?["source"]),
                    apiKeyEnvVar: RosterText.trimmed(apiKeyObj?["envVar"]),
                    apiKeySupported: cap?.apiKeySupported ?? true,
                    profileOrderLocked: p["profileOrderLocked"]?.bool ?? false,
                    plan: RosterText.trimmed(p["usage"]?["plan"]),
                    usageSummary: RosterText.trimmed(p["usage"]?["summary"]),
                    windows: wins,
                    profiles: profs,
                    loginOptions: cap?.loginOptions ?? []
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        await loadDefaultModelsAndCatalog()
    }

    private func loadDefaultModelsAndCatalog() async {
        var listParams: [String: JSONValue] = ["includeDefaultModels": .bool(true)]
        if !selectedAgentId.isEmpty { listParams["agentId"] = .string(selectedAgentId) }
        if let mRes = try? await client.openClawNativeRequest("models.list", params: .object(listParams), timeout: .seconds(15)) {
            let ids = (mRes["models"]?.array ?? []).compactMap { m -> String? in
                guard let id = RosterText.trimmed(m["id"] ?? m["name"]) else { return nil }
                if let p = RosterText.trimmed(m["provider"]), !id.contains("/") {
                    return "\(p)/\(id)"
                }
                return id
            }
            catalogModels = Array(NSOrderedSet(array: ids).compactMap { $0 as? String })
        }

        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) {
            configBaseHash = snap.hash
            let defaults = snap.effectiveConfig["agents"]?["defaults"]
            if let primary = RosterText.trimmed(defaults?["model"]?["primary"] ?? defaults?["model"]) {
                defaultPrimaryModel = primary
            }
            originalFallbacks = defaults?["model"]?["fallbacks"]
            defaultFallbacks = (defaults?["model"]?["fallbacks"]?.array ?? []).compactMap(\.string)
            defaultThinking = RosterText.trimmed(defaults?["thinkingDefault"]) ?? ""
        }
    }

    // MARK: Actions

    func probe(_ provider: ProviderRow, profileId: String? = nil) async {
        busyProvider = provider.id
        errorMessage = nil
        noticeMessage = nil
        defer { busyProvider = nil }

        var params: [String: JSONValue] = [
            "provider": .string(provider.id),
            "timeoutMs": .number(15000),
        ]
        if let profileId, !profileId.isEmpty { params["profileId"] = .string(profileId) }
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }

        do {
            let res = try await client.openClawNativeRequest("models.probe", params: .object(params), timeout: .seconds(25))
            let rows: [ProfileProbeRow] = (res["results"]?.array ?? []).enumerated().compactMap { idx, r in
                ProfileProbeRow(
                    id: r["profileId"]?.string ?? "\(idx)",
                    label: RosterText.trimmed(r["label"]) ?? RosterText.trimmed(r["profileId"]) ?? "Profile \(idx + 1)",
                    status: r["status"]?.string ?? "unknown",
                    latencyMs: r["latencyMs"]?.int,
                    error: RosterText.trimmed(r["error"])
                )
            }
            probeByProvider[provider.id] = ProbeOutcome(
                status: res["status"]?.string ?? "unknown",
                latencyMs: res["latencyMs"]?.int,
                error: RosterText.trimmed(res["error"]),
                results: rows
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveApiKey(for providerId: String, label: String, key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busyProvider = providerId
        errorMessage = nil
        noticeMessage = nil
        defer { busyProvider = nil }

        var params: [String: JSONValue] = [
            "provider": .string(providerId),
            "apiKey": .string(trimmed),
        ]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }

        do {
            let res = try await client.openClawNativeRequest("models.authSetApiKey", params: .object(params), timeout: .seconds(20))
            editingProviderId = nil
            apiKeyDraft = ""
            let warn = RosterText.trimmed(res["warning"]).map { " Warning: \($0)" } ?? ""
            noticeMessage = "Saved API key for \(label).\(warn)"
            await load(refresh: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func logout(provider: ProviderRow, profileId: String? = nil) async {
        busyProvider = provider.id
        errorMessage = nil
        noticeMessage = nil
        defer { busyProvider = nil }

        var params: [String: JSONValue] = ["provider": .string(provider.id)]
        if let profileId, !profileId.isEmpty {
            params["profileIds"] = .array([.string(profileId)])
        } else {
            params["credentialType"] = .string("api_key")
        }
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }

        do {
            let res = try await client.openClawNativeRequest("models.authLogout", params: .object(params), timeout: .seconds(20))
            let aborted = (res["abortedRunIds"]?.array ?? []).count
            let warn = RosterText.trimmed(res["warning"])
            var msg = "Removed credentials for \(provider.displayName)."
            if aborted > 0 { msg += " Aborted \(aborted) active run(s)." }
            if let warn { msg += " \(warn)" }
            noticeMessage = msg
            await load(refresh: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func moveProfile(_ provider: ProviderRow, at index: Int, direction: Int) async {
        let target = index + direction
        guard target >= 0, target < provider.profiles.count else { return }
        var ids = provider.profiles.map(\.id)
        ids.swapAt(index, target)
        await setProfileOrder(provider: provider.id, profileIds: ids)
    }

    func resetProfileOrder(provider: ProviderRow) async {
        await setProfileOrder(provider: provider.id, profileIds: nil)
    }

    private func setProfileOrder(provider: String, profileIds: [String]?) async {
        busyProvider = provider
        errorMessage = nil
        noticeMessage = nil
        defer { busyProvider = nil }

        var params: [String: JSONValue] = ["provider": .string(provider)]
        if let profileIds { params["profileIds"] = .array(profileIds.map(JSONValue.string)) }
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }

        do {
            let res = try await client.openClawNativeRequest("models.authOrderSet", params: .object(params), timeout: .seconds(15))
            let warn = RosterText.trimmed(res["warning"]).map { " (\($0))" } ?? ""
            noticeMessage = (profileIds == nil ? "Reset auth profile order to automatic." : "Updated auth profile priority order.") + warn
            await load(refresh: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func startProviderLogin(providerLabel: String, option: LoginOption) {
        let sid = UUID().uuidString
        var params: [String: JSONValue] = [
            "sessionId": .string(sid),
            "authChoice": .string(option.authChoice),
        ]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        let wm = OpenClawWizardModel(
            client: client,
            flow: "setup",
            title: "\(providerLabel) — \(option.label)",
            startMethod: "models.authLogin",
            startParams: .object(params)
        )
        wm.sessionId = sid
        wizardModel = wm
    }

    func openGuidedSetup() {
        guidedSetupModel = OpenClawGuidedSetupModel(
            client: client,
            agentId: selectedAgentId.isEmpty ? nil : selectedAgentId
        )
    }

    func saveDefaultModels() async {
        savingDefaults = true
        errorMessage = nil
        noticeMessage = nil
        defer { savingDefaults = false }

        let primaryTrim = defaultPrimaryModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let thinkingTrim = defaultThinking.trimmingCharacters(in: .whitespacesAndNewlines)
        let fbPath = "agents.defaults.model.fallbacks"
        let replacePaths = OpenClawConfigSchemaSupport.needsReplacePath(original: originalFallbacks, updatedArrayCount: defaultFallbacks.count)
            ? [fbPath] : []

        let defaultsObj: [String: JSONValue] = [
            "model": .object([
                "primary": primaryTrim.isEmpty ? .null : .string(primaryTrim),
                "fallbacks": .array(defaultFallbacks.map(JSONValue.string)),
            ]),
            "thinkingDefault": thinkingTrim.isEmpty ? .null : .string(thinkingTrim),
        ]
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: .object(["agents": .object(["defaults": .object(defaultsObj)])]),
                note: "models: update default primary/fallbacks/thinking",
                baseHash: configBaseHash,
                replacePaths: replacePaths
            )
            showingDefaultsEditor = false
            noticeMessage = "Saved default models configuration."
            await load(refresh: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawModelsView: View {
    @Bindable var model: OpenClawModelsModel

    var body: some View {
        List {
            if model.agentChoices.count > 1 {
                Section {
                    Picker("Agent Scope", selection: $model.selectedAgentId) {
                        ForEach(model.agentChoices) { c in Text(c.label).tag(c.id) }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in
                        Task { await model.load(refresh: false) }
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
            if let unavail = model.unavailableBanner {
                Section {
                    Label(unavail, systemImage: "exclamationmark.octagon.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqOrange)
                }
            }

            Section {
                Button {
                    model.openGuidedSetup()
                } label: {
                    Label("Guided Model Setup & Detect…", systemImage: "wand.and.stars")
                }
                .disabled(!model.isAdmin)

                Button {
                    model.showingAddProvider = true
                } label: {
                    Label("Add / Connect Provider…", systemImage: "plus.circle")
                }
                .disabled(!model.isAdmin || model.capabilities.isEmpty)

                Button {
                    model.showingDefaultsEditor = true
                } label: {
                    HStack {
                        Label("Default Models & Fallbacks…", systemImage: "cpu")
                        Spacer()
                        if !model.defaultPrimaryModel.isEmpty {
                            Text(model.defaultPrimaryModel)
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .foregroundStyle(Color.hqLabel2)
                                .lineLimit(1)
                        }
                    }
                }
                .disabled(!model.isAdmin)
            } header: {
                HQSectionLabel { Text("Setup & Defaults") }
            }

            Section {
                TextField("Filter providers…", text: $model.searchQuery)
                    .font(Font.hq(.body))
            }

            Section {
                if model.loading && model.providers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading provider credentials…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else if model.filteredProviders.isEmpty {
                    Text(model.unavailableBanner != nil ? "Provider credentials are currently unavailable." : "No matching model providers.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.filteredProviders) { p in
                        providerRow(p)
                    }
                }
            } header: {
                HQSectionLabel { Text("Providers (\(model.filteredProviders.count))") }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load(refresh: true) }
        .onOpenClawEvents(client: model.client, matching: ["models.snapshot", "config.changed"]) { _ in
            await model.load(refresh: false)
        }
        .sheet(isPresented: Binding(get: { model.editingProviderId != nil }, set: { if !$0 { model.editingProviderId = nil; model.apiKeyDraft = "" } })) {
            apiKeySheet
        }
        .sheet(isPresented: $model.showingAddProvider) {
            addProviderSheet
        }
        .sheet(isPresented: $model.showingDefaultsEditor) {
            defaultsEditorSheet
        }
        .sheet(isPresented: Binding(get: { model.guidedSetupModel != nil }, set: { if !$0 { model.guidedSetupModel = nil } })) {
            if let setup = model.guidedSetupModel {
                OpenClawGuidedSetupSheet(setup: setup) { wizard in
                    model.guidedSetupModel = nil
                    model.wizardModel = wizard
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.wizardModel != nil }, set: {
            if !$0 {
                let wm = model.wizardModel
                model.wizardModel = nil
                if let wm { Task { await wm.cancel() } }
            }
        })) {
            if let wm = model.wizardModel {
                OpenClawWizardSheet(model: wm) {
                    model.wizardModel = nil
                    Task { await model.load(refresh: true) }
                }
            }
        }
    }

    private func providerRow(_ p: OpenClawModelsModel.ProviderRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(p.displayName).font(Font.hq(.body).weight(.semibold)).foregroundStyle(Color.hqLabel)
                Spacer()
                statusLabel(p.status)
            }
            if let src = p.apiKeyEnvVar ?? p.apiKeySource {
                Text("Credential source: \(src)" + (p.apiKeySource == "env" ? " (managed by environment)" : ""))
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
            if let plan = p.plan ?? p.usageSummary {
                Text(plan).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }
            ForEach(p.windows) { w in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(w.label).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                        Spacer()
                        Text("\(Int(w.usedPercent.rounded()))%").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                    }
                    ProgressView(value: min(max(w.usedPercent / 100.0, 0), 1))
                }
            }

            if !p.profiles.isEmpty {
                ForEach(Array(p.profiles.enumerated()), id: \.element.id) { idx, pr in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(pr.email ?? pr.displayName ?? pr.id)
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(Color.hqLabel)
                            Text([pr.type, pr.source, pr.status, pr.expiryLabel].compactMap { $0 }.joined(separator: " · "))
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel3)
                        }
                        Spacer()
                        if model.isAdmin {
                            if p.profiles.count > 1 && !p.profileOrderLocked {
                                if idx > 0 {
                                    Button { Task { await model.moveProfile(p, at: idx, direction: -1) } } label: {
                                        Image(systemName: "arrow.up").font(Font.hq(.caption2))
                                    }
                                    .buttonStyle(.plain)
                                }
                                if idx + 1 < p.profiles.count {
                                    Button { Task { await model.moveProfile(p, at: idx, direction: 1) } } label: {
                                        Image(systemName: "arrow.down").font(Font.hq(.caption2))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            Button("Probe") { Task { await model.probe(p, profileId: pr.id) } }
                                .font(Font.hq(.caption2))
                                .disabled(model.busyProvider != nil)
                            if pr.logoutSupported && pr.source != "env" {
                                Button(role: .destructive) { Task { await model.logout(provider: p, profileId: pr.id) } } label: {
                                    Image(systemName: "trash").font(Font.hq(.caption2)).foregroundStyle(Color.hqRed)
                                }
                                .buttonStyle(.plain)
                                .disabled(model.busyProvider != nil)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
            }

            if let probe = model.probeByProvider[p.id] {
                let ms = probe.latencyMs.map { " (\($0) ms)" } ?? ""
                Text("Probe: \(probe.status)\(ms)" + (probe.error.map { " — \($0)" } ?? ""))
                    .font(Font.hq(.caption))
                    .foregroundStyle(probe.status == "ok" ? Color.hqGreen : Color.hqRed)
                ForEach(probe.results) { pr in
                    let pMs = pr.latencyMs.map { " \($0)ms" } ?? ""
                    Text("• \(pr.label): \(pr.status)\(pMs)" + (pr.error.map { " — \($0)" } ?? ""))
                        .font(Font.hq(.caption2))
                        .foregroundStyle(pr.status == "ok" ? Color.hqGreen : Color.hqOrange)
                }
            }

            HStack(spacing: 12) {
                if p.apiKeySupported && model.isAdmin {
                    Button("Set API Key…") {
                        model.apiKeyDraft = ""
                        model.editingProviderId = p.id
                        model.editingProviderLabel = p.displayName
                    }
                    .font(Font.hq(.caption))
                    .disabled(model.busyProvider != nil)
                }
                if !p.loginOptions.isEmpty && model.isAdmin {
                    Menu("Sign In…") {
                        ForEach(p.loginOptions) { opt in
                            Button(opt.label) {
                                model.startProviderLogin(providerLabel: p.displayName, option: opt)
                            }
                        }
                    }
                    .font(Font.hq(.caption))
                    .disabled(model.busyProvider != nil)
                }
                if p.canProbe && model.isAdmin {
                    Button(model.busyProvider == p.id ? "Probing…" : "Test Probe") {
                        Task { await model.probe(p) }
                    }
                    .font(Font.hq(.caption))
                    .disabled(model.busyProvider != nil)
                }
                if p.canRemoveApiKey && model.isAdmin {
                    Button("Remove Key", role: .destructive) {
                        Task { await model.logout(provider: p) }
                    }
                    .font(Font.hq(.caption))
                    .disabled(model.busyProvider != nil)
                }
                if p.profiles.count > 1 && !p.profileOrderLocked && model.isAdmin {
                    Button("Reset Order") {
                        Task { await model.resetProfileOrder(provider: p) }
                    }
                    .font(Font.hq(.caption))
                    .disabled(model.busyProvider != nil)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var apiKeySheet: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("API Key", text: $model.apiKeyDraft)
                        .font(Font.hq(.body))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    HQSectionLabel { Text("\(model.editingProviderLabel) API Key") }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Set API Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.editingProviderId = nil; model.apiKeyDraft = "" }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let pid = model.editingProviderId {
                            Task { await model.saveApiKey(for: pid, label: model.editingProviderLabel, key: model.apiKeyDraft) }
                        }
                    }
                    .disabled(model.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyProvider != nil)
                }
            }
        }
    }

    private var addProviderSheet: some View {
        NavigationStack {
            List {
                ForEach(model.capabilities) { cap in
                    Section {
                        if cap.apiKeySupported {
                            Button("Connect with API Key…") {
                                model.showingAddProvider = false
                                model.apiKeyDraft = ""
                                model.editingProviderId = cap.provider
                                model.editingProviderLabel = cap.provider.capitalized
                            }
                        }
                        ForEach(cap.loginOptions) { opt in
                            Button {
                                model.showingAddProvider = false
                                model.startProviderLogin(providerLabel: cap.provider.capitalized, option: opt)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    if let hint = opt.hint, !hint.isEmpty {
                                        Text(hint).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                            }
                        }
                    } header: {
                        HQSectionLabel { Text(cap.provider.capitalized) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle("Add Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { model.showingAddProvider = false } }
            }
        }
    }

    private var defaultsEditorSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Primary model (provider/model)", text: $model.defaultPrimaryModel)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    if !model.catalogModels.isEmpty {
                        Menu("Pick from Catalog…") {
                            ForEach(model.catalogModels.prefix(40), id: \.self) { m in
                                Button(m) { model.defaultPrimaryModel = m }
                            }
                        }
                    }
                    Picker("Thinking Default", selection: $model.defaultThinking) {
                        Text("Gateway Default").tag("")
                        Text("Off").tag("off")
                        Text("Minimal").tag("minimal")
                        Text("Low").tag("low")
                        Text("Medium").tag("medium")
                        Text("High").tag("high")
                        Text("Max (xhigh)").tag("xhigh")
                    }
                } header: {
                    HQSectionLabel { Text("Primary & Thinking Defaults") }
                }

                Section {
                    ForEach(Array(model.defaultFallbacks.enumerated()), id: \.offset) { idx, fb in
                        HStack {
                            Text(fb).font(Font.hqSystem(.footnote, design: .monospaced))
                            Spacer()
                            Button(role: .destructive) {
                                model.defaultFallbacks.remove(at: idx)
                            } label: {
                                Image(systemName: "minus.circle.fill").foregroundStyle(Color.hqRed)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    HStack {
                        TextField("Add fallback model…", text: $model.newFallbackModel)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("Add") {
                            let val = model.newFallbackModel.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !val.isEmpty, !model.defaultFallbacks.contains(val) else { return }
                            model.defaultFallbacks.append(val)
                            model.newFallbackModel = ""
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Fallback Models") }
                } footer: {
                    HQSectionFooter { Text("Removing fallbacks automatically includes `replacePaths: [\"agents.defaults.model.fallbacks\"]` on `config.patch`.") }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Default Models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingDefaultsEditor = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.savingDefaults ? "Saving…" : "Save") {
                        Task { await model.saveDefaultModels() }
                    }
                    .disabled(model.savingDefaults)
                }
            }
        }
    }

    private func statusLabel(_ status: String) -> some View {
        let color: Color = switch status {
        case "ok", "static": Color.hqGreen
        case "expiring": Color.hqOrange
        case "expired": Color.hqRed
        default: Color.hqLabel3
        }
        return Text(status.capitalized)
            .font(Font.hq(.caption).weight(.medium))
            .foregroundStyle(color)
    }
}

// MARK: - Web Search Settings

@MainActor
enum OpenClawWebSearchScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawWebSearchModel(client: client, account: account)
        let page = MorePageController(title: "Web Search", identifier: "openclaw.websearch.page", OpenClawWebSearchView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawWebSearchModel {
    struct ProviderItem: Identifiable, Hashable {
        var id: String
        var pluginId: String?
        var label: String
        var hint: String
        var configured: Bool
        var installed: Bool
        var available: Bool
        var requiresCredential: Bool
        var credentialSource: String
        var credentialPath: String?
        var configPath: [String]
        var docsUrl: String?
        var signupUrl: String?
    }

    struct SearchHit: Identifiable, Hashable {
        var id: String
        var title: String
        var url: String
        var snippet: String
    }

    struct Citation: Identifiable, Hashable {
        var id: String { url }
        var url: String
        var title: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()

    var enabled = true
    var activeProvider: String?
    var resolvedAgentId = ""
    var modelRuntimeLabel: String?
    var routeKind = ""
    var routeLabel = ""
    var routeReason: String?
    var routeTestable = false
    var testProviderId: String?
    var testProviderLabel: String?
    var providers: [ProviderItem] = []

    // Optional route preview overrides (modelProvider + modelId ALWAYS sent together or neither)
    var previewAgentId = ""
    var previewModelRef = ""

    // Advanced `tools.web.search.*` config
    var configBaseHash: String?
    var maxResultsDraft = ""
    var timeoutSecondsDraft = ""
    var cacheTtlMinutesDraft = ""

    // Provider credential sheet
    var configuringProvider: ProviderItem?
    var providerCredentialDraft = ""

    // Live test
    var lastStatusPreviewKey = ""
    var testQuery = "OpenClaw gateway latest release"
    var testLatencyMs: Int?
    var testCached = false
    var testResults: [SearchHit] = []
    var testCitations: [Citation] = []
    var testContent: String?

    var loading = false
    var testing = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canRunTest: Bool {
        let managedTestable = (routeKind == "managed" && routeTestable)
        return managedTestable || (testProviderId?.isEmpty == false)
    }

    private var splitPreviewModel: (provider: String?, id: String?) {
        let trimmed = previewModelRef.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slash = trimmed.firstIndex(of: "/") else { return (nil, nil) }
        let p = String(trimmed[..<slash]).trimmingCharacters(in: .whitespaces)
        let m = String(trimmed[trimmed.index(after: slash)...]).trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, !m.isEmpty else { return (nil, nil) }
        return (p, m)
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        var params: [String: JSONValue] = [:]
        if !previewAgentId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            params["agentId"] = .string(previewAgentId.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let split = splitPreviewModel
        if let mp = split.provider, let mid = split.id {
            params["modelProvider"] = .string(mp)
            params["modelId"] = .string(mid)
        }

        do {
            let res = try await client.openClawNativeRequest("webSearch.status", params: .object(params), timeout: .seconds(15))
            lastStatusPreviewKey = "\(previewAgentId.trimmingCharacters(in: .whitespacesAndNewlines))|\(previewModelRef.trimmingCharacters(in: .whitespacesAndNewlines))"
            enabled = res["enabled"]?.bool ?? true
            activeProvider = RosterText.trimmed(res["provider"])
            resolvedAgentId = RosterText.trimmed(res["agentId"]) ?? ""
            modelRuntimeLabel = RosterText.trimmed(res["model"]?["runtimeLabel"]) ?? RosterText.trimmed(res["model"]?["id"])
            routeKind = res["route"]?["kind"]?.string ?? ""
            routeLabel = res["route"]?["label"]?.string ?? ""
            routeReason = RosterText.trimmed(res["route"]?["reason"])
            routeTestable = res["route"]?["testable"]?.bool ?? false
            testProviderId = RosterText.trimmed(res["testProvider"]?["id"])
            testProviderLabel = RosterText.trimmed(res["testProvider"]?["label"])

            providers = (res["providers"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string, !id.isEmpty else { return nil }
                return ProviderItem(
                    id: id,
                    pluginId: RosterText.trimmed(p["pluginId"]),
                    label: RosterText.trimmed(p["label"]) ?? id.capitalized,
                    hint: p["hint"]?.string ?? "",
                    configured: p["configured"]?.bool ?? false,
                    installed: p["installed"]?.bool ?? true,
                    available: p["available"]?.bool ?? false,
                    requiresCredential: p["requiresCredential"]?.bool ?? false,
                    credentialSource: p["credentialSource"]?.string ?? "none",
                    credentialPath: RosterText.trimmed(p["credentialPath"]),
                    configPath: (p["configPath"]?.array ?? []).compactMap(\.string),
                    docsUrl: RosterText.trimmed(p["docsUrl"]),
                    signupUrl: RosterText.trimmed(p["signupUrl"])
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) {
            configBaseHash = snap.hash
            let searchCfg = snap.effectiveConfig["tools"]?["web"]?["search"]
            maxResultsDraft = searchCfg?["maxResults"]?.int.map(String.init) ?? ""
            timeoutSecondsDraft = searchCfg?["timeoutSeconds"]?.int.map(String.init) ?? ""
            cacheTtlMinutesDraft = searchCfg?["cacheTtlMinutes"]?.int.map(String.init) ?? ""
        }
    }

    func setEnabled(_ next: Bool) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        let patchObj: JSONValue = .object([
            "tools": .object(["web": .object(["search": .object(["enabled": .bool(next)])])]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patchObj, note: "webSearch: set enabled", baseHash: configBaseHash)
            enabled = next
            noticeMessage = next ? "Web search enabled." : "Web search disabled."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func selectProvider(_ providerId: String?) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        let patchObj: JSONValue = .object([
            "tools": .object([
                "web": .object([
                    "search": .object([
                        "provider": providerId.map(JSONValue.string) ?? .null,
                    ]),
                ]),
            ]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patchObj, note: "webSearch: select provider", baseHash: configBaseHash)
            noticeMessage = "Updated search provider to \(providerId ?? "Automatic")."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveProviderCredential() async {
        guard let p = configuringProvider, let credPath = p.credentialPath, !credPath.isEmpty else {
            errorMessage = "This search provider does not expose a writable credential path."
            return
        }
        let val = providerCredentialDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }

        let patchObj = OpenClawWebSearchSupport.nestedPatch(dotPath: credPath, value: .string(val))
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patchObj, note: "webSearch: configure \(p.id) credential", baseHash: configBaseHash)
            configuringProvider = nil
            providerCredentialDraft = ""
            noticeMessage = "Saved API credential for \(p.label)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveAdvancedSearchOptions() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var searchObj: [String: JSONValue] = [:]
        searchObj["maxResults"] = Int(maxResultsDraft.trimmingCharacters(in: .whitespacesAndNewlines)).map { .number(Double($0)) } ?? .null
        searchObj["timeoutSeconds"] = Int(timeoutSecondsDraft.trimmingCharacters(in: .whitespacesAndNewlines)).map { .number(Double($0)) } ?? .null
        searchObj["cacheTtlMinutes"] = Int(cacheTtlMinutesDraft.trimmingCharacters(in: .whitespacesAndNewlines)).map { .number(Double($0)) } ?? .null

        let patchObj: JSONValue = .object(["tools": .object(["web": .object(["search": .object(searchObj)])])])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patchObj, note: "webSearch: update advanced options", baseHash: configBaseHash)
            noticeMessage = "Saved web search options."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runTest() async {
        let currentPreviewKey = "\(previewAgentId.trimmingCharacters(in: .whitespacesAndNewlines))|\(previewModelRef.trimmingCharacters(in: .whitespacesAndNewlines))"
        if currentPreviewKey != lastStatusPreviewKey {
            await load()
        }
        let split = splitPreviewModel
        let built = OpenClawWebSearchSupport.buildTestParams(
            query: testQuery,
            routeKind: routeKind,
            routeTestable: routeTestable,
            testProviderId: testProviderId,
            agentId: previewAgentId.isEmpty ? nil : previewAgentId,
            modelProvider: split.provider,
            modelId: split.id
        )
        switch built {
        case .failure(let err):
            errorMessage = err.message
            return
        case .success(let params):
            testing = true
            errorMessage = nil
            testResults = []
            testCitations = []
            testContent = nil
            testCached = false
            defer { testing = false }
            do {
                let res = try await client.openClawNativeRequest("webSearch.test", params: params, timeout: .seconds(30))
                testLatencyMs = res["latencyMs"]?.int
                testCached = res["cached"]?.bool ?? false
                if res["status"]?.string == "error" {
                    errorMessage = res["error"]?.string ?? "Web search test failed."
                    return
                }
                testContent = RosterText.trimmed(res["content"])
                testResults = (res["results"]?.array ?? []).enumerated().compactMap { idx, r in
                    guard let title = r["title"]?.string, let url = r["url"]?.string else { return nil }
                    return SearchHit(id: "\(idx)-\(url)", title: title, url: url, snippet: r["snippet"]?.string ?? "")
                }
                testCitations = (res["citations"]?.array ?? []).compactMap { c in
                    guard let url = c["url"]?.string, !url.isEmpty else { return nil }
                    return Citation(url: url, title: RosterText.trimmed(c["title"]) ?? url)
                }
                let ms = testLatencyMs.map { " (\($0) ms)" } ?? ""
                let cacheSuffix = testCached ? " [cached]" : ""
                noticeMessage = "Search test succeeded\(ms)\(cacheSuffix)."
            } catch {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }
}

struct OpenClawWebSearchView: View {
    @Bindable var model: OpenClawWebSearchModel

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
                Toggle("Enable Web Search", isOn: Binding(
                    get: { model.enabled },
                    set: { next in Task { await model.setEnabled(next) } }
                ))
                .disabled(model.busy || !model.isAdmin)

                LabeledContent("Effective Route") {
                    Text(model.routeLabel.isEmpty ? (model.enabled ? "Automatic" : "Disabled") : model.routeLabel)
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqLabel2)
                }
                if !model.routeKind.isEmpty {
                    LabeledContent("Route Kind", value: model.routeKind.capitalized)
                }
                if let runtime = model.modelRuntimeLabel {
                    LabeledContent("Model Runtime", value: runtime)
                }
                if let reason = model.routeReason {
                    Text(reason).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
                if model.routeKind == "native" || model.routeKind == "external" {
                    Text("This route uses model-native or external harness web search; test it directly in Chat, or configure a fallback provider below.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }
            } header: {
                HQSectionLabel { Text("Effective Search Route") }
            }

            Section {
                Button {
                    Task { await model.selectProvider(nil) }
                } label: {
                    HStack {
                        Text("Automatic").font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                        Spacer()
                        if model.activeProvider == nil {
                            Image(systemName: "checkmark").foregroundStyle(Color.hqTint)
                        }
                    }
                }
                .disabled(model.busy || !model.isAdmin)

                ForEach(model.providers) { p in
                    HStack(spacing: 10) {
                        Button {
                            Task { await model.selectProvider(p.id) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    let statusBits = [
                                        p.configured ? "Configured (\(p.credentialSource))" : "Not configured",
                                        p.installed ? nil : "Not installed",
                                        p.available ? nil : "Unavailable",
                                    ].compactMap { $0 }.joined(separator: " · ")
                                    Text(statusBits)
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(p.configured && p.available ? Color.hqGreen : Color.hqLabel3)
                                    if !p.hint.isEmpty {
                                        Text(p.hint).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                Spacer()
                                if model.activeProvider == p.id {
                                    Image(systemName: "checkmark").foregroundStyle(Color.hqTint)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy || !model.isAdmin)

                        if model.isAdmin && (p.credentialPath != nil || p.docsUrl != nil || p.signupUrl != nil) {
                            Button("Setup") {
                                model.providerCredentialDraft = ""
                                model.configuringProvider = p
                            }
                            .font(Font.hq(.caption))
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 2)
                }
            } header: {
                HQSectionLabel { Text("Search Providers") }
            }

            Section {
                TextField("Max results (blank = default)", text: $model.maxResultsDraft).keyboardType(.numberPad)
                TextField("Timeout seconds (blank = default)", text: $model.timeoutSecondsDraft).keyboardType(.numberPad)
                TextField("Cache TTL minutes (blank = default)", text: $model.cacheTtlMinutesDraft).keyboardType(.numberPad)
                Button(model.busy ? "Saving…" : "Save Search Options") {
                    Task { await model.saveAdvancedSearchOptions() }
                }
                .disabled(model.busy || !model.isAdmin)
            } header: {
                HQSectionLabel { Text("Search Parameters (`tools.web.search.*`)") }
            }

            Section {
                TextField("Test query (max 500 chars)", text: $model.testQuery)
                    .font(Font.hq(.body))
                if let tpLabel = model.testProviderLabel, model.routeKind != "managed" {
                    Text("Tests fallback provider: \(tpLabel)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
                Button(model.testing ? "Testing…" : "Run Live Search Test") {
                    Task { await model.runTest() }
                }
                .disabled(!model.canRunTest || !model.isAdmin || model.testing || model.testQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if !model.canRunTest {
                    Text("Live search test is disabled until a managed testable route or fallback test provider is configured.")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                }

                if let content = model.testContent {
                    Text(content).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                }
                ForEach(model.testResults) { hit in
                    Button {
                        model.openExternalURL(hit.url)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hit.title).font(Font.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Text(hit.url).font(Font.hq(.caption)).foregroundStyle(Color.hqTint).lineLimit(1)
                            if !hit.snippet.isEmpty {
                                Text(hit.snippet).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(3)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                if !model.testCitations.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Citations").font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqLabel2)
                        ForEach(model.testCitations) { cit in
                            Button(cit.title) { model.openExternalURL(cit.url) }
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqTint)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Live Test") }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed", "plugins.changed"]) { _ in
            await model.load()
        }
        .sheet(item: $model.configuringProvider) { p in
            NavigationStack {
                Form {
                    if let credPath = p.credentialPath {
                        Section {
                            SecureField("API Key / Credential", text: $model.providerCredentialDraft)
                                .font(Font.hqSystem(.body, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            Button(model.busy ? "Saving…" : "Save Credential") {
                                Task { await model.saveProviderCredential() }
                            }
                            .disabled(model.busy || model.providerCredentialDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } header: {
                            HQSectionLabel { Text("Provider Credential") }
                        } footer: {
                            HQSectionFooter { Text("Config path: \(credPath)") }
                        }
                    }
                    if p.docsUrl != nil || p.signupUrl != nil {
                        Section {
                            if let signup = p.signupUrl {
                                Button("Get API Key / Sign Up…") { model.openExternalURL(signup) }
                            }
                            if let docs = p.docsUrl {
                                Button("Provider Documentation…") { model.openExternalURL(docs) }
                            }
                        } header: {
                            HQSectionLabel { Text("Links") }
                        }
                    }
                }
                .hqGroupedPage()
                .navigationTitle("\(p.label) Setup")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Done") { model.configuringProvider = nil } }
                }
            }
        }
    }
}
