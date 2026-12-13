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
        let page = MorePageController(title: OpenClawPageTitle.models, identifier: "openclaw.models.page", OpenClawModelsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load(refresh: true) } }
        page.onAppear = { [weak model] in Task { await model?.load(refresh: false) } }

        // The catalog and admin scope arrive after navigation. Resolve availability when the menu opens.
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak model] completion in
                guard let model else { completion([]); return }
                completion([
                    UIAction(title: "Guided model setup", image: UIImage(systemName: "wand.and.stars"),
                             attributes: model.isAdmin ? [] : .disabled) { [weak model] _ in
                        guard let model, model.isAdmin else { return }
                        model.openGuidedSetup()
                    },
                    UIAction(title: "Connect provider", image: UIImage(systemName: "plus.circle"),
                             attributes: model.isAdmin && !model.capabilities.isEmpty ? [] : .disabled) { [weak model] _ in
                        guard let model, model.isAdmin, !model.capabilities.isEmpty else { return }
                        model.showingAddProvider = true
                    }
                ])
            }
        ]))
        more.accessibilityLabel = "More"
        more.accessibilityIdentifier = "openclaw.models.more"
        let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
            Task { @MainActor in await model?.load(refresh: true) }
        })
        refresh.accessibilityLabel = "Refresh"
        refresh.accessibilityIdentifier = "openclaw.models.refresh"
        page.navigationItem.rightBarButtonItems = [more, refresh]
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
        var resetAt: Date?
    }

    /// The catalog's models of one provider, for a picker's menu.
    struct CatalogGroup: Identifiable, Hashable {
        var id: String { provider }
        var provider: String
        var models: [String]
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

    var agentChoices: [AgentChoice] = [AgentChoice(id: "", label: "Gateway default")]
    var selectedAgentId = "" // "" = default / omit agentId
    var searchQuery = ""
    @ObservationIgnored private var providerRequest = 0

    var providers: [ProviderRow] = []
    var capabilities: [ProviderCapability] = []
    var unavailableBanner: String?
    var probeByProvider: [String: ProbeOutcome] = [:]

    // Default Models (`agents.defaults.model.{primary,fallbacks}`, `thinkingDefault`)
    var catalogModels: [String] = []
    /// A model's own name by its `provider/model` id, where the catalog gives one.
    var catalogNames: [String: String] = [:]
    /// The models the gateway offers for decisions (the whole catalog when it names none).
    var decisionCatalog: [String] = []
    /// The small model Automatic stands for, when the gateway says.
    var automaticUtilityModel: String?
    /// `agents.defaults.utilityModel`: nil is Automatic, "" is Disabled.
    var defaultUtilityModel: String?
    /// `agents.defaults.decisionModel`: "" is Disabled.
    var defaultDecisionModel = ""
    /// `agents.defaults.fastModeDefault` as the pill shows it: "" (Default), "auto", "on", "off".
    var defaultFastMode = ""
    var defaultPrimaryModel = ""
    var defaultFallbacks: [String] = []
    var originalFallbacks: JSONValue?
    var defaultThinking = ""
    var configBaseHash: String?
    var showingDefaultsEditor = false
    var newFallbackModel = ""
    /// The fallback sheet's list, saved with its Save.
    var fallbackDraft: [String] = []
    var showingCustomModel = false
    var customModelDraft = ""
    var addProviderQuery = ""
    /// When the provider list was last read.
    var updatedAt: Date?
    /// What the gateway found, while no model works yet (the AI setup cards at the top of the page).
    var setupProbe: OpenClawGuidedSetupModel?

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

    var agentLabel: String {
        agentChoices.first(where: { $0.id == selectedAgentId })?.label ?? selectedAgentId
    }

    /// Keep short names for unambiguous choices. If two providers offer the same name, keep
    /// the provider visible on the closed row too. Versions within one provider need the full ID.
    static func displayNames(_ names: [String: String]) -> [String: String] {
        let matches = Dictionary(grouping: names.keys) { names[$0]?.lowercased() }
        var result = names
        for refs in matches.values where refs.count > 1 {
            let providers = Dictionary(grouping: refs) { String($0.prefix { $0 != "/" }) }
            for (provider, variants) in providers {
                for ref in variants {
                    if variants.count == 1, ref.contains("/"), let name = names[ref] {
                        result[ref] = "\(name) · \(provider)"
                    } else {
                        result[ref] = ref
                    }
                }
            }
        }
        return result
    }

    func modelName(_ ref: String) -> String { catalogNames[ref] ?? ref }

    func modelCount(for providerId: String) -> Int {
        let prefix = providerId + "/"
        return catalogModels.filter { $0.hasPrefix(prefix) }.count
    }

    func displayName(forProvider id: String) -> String {
        providers.first(where: { $0.id == id })?.displayName ?? id.capitalized
    }

    static func groups(_ refs: [String]) -> [CatalogGroup] {
        var order: [String] = []
        var byProvider: [String: [String]] = [:]
        for ref in refs {
            let provider = ref.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ref
            if byProvider[provider] == nil { order.append(provider) }
            byProvider[provider, default: []].append(ref)
        }
        return order.map { CatalogGroup(provider: $0, models: byProvider[$0] ?? []) }
    }

    var fallbackSummary: String {
        guard let first = defaultFallbacks.first else { return "No fallback model" }
        let more = defaultFallbacks.count - 1
        return more > 0 ? "\(modelName(first)) + \(more) more" : modelName(first)
    }

    var filteredCapabilities: [ProviderCapability] {
        let q = addProviderQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return capabilities }
        return capabilities.filter {
            $0.provider.lowercased().contains(q) || displayName(forProvider: $0.provider).lowercased().contains(q)
        }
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
        providerRequest += 1
        let request = providerRequest
        loading = true
        errorMessage = nil
        unavailableBanner = nil
        defer { if request == providerRequest { loading = false } }

        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            var list = [AgentChoice(id: "", label: "Gateway default")]
            for a in agentsRes["agents"]?.array ?? [] {
                guard let id = a["id"]?.string, !id.isEmpty else { continue }
                let name = RosterText.trimmed(a["identity"]?["name"]) ?? RosterText.trimmed(a["name"]) ?? id
                list.append(AgentChoice(id: id, label: name))
            }
            agentChoices = list
        }

        guard request == providerRequest else { return }
        var statusParams: [String: JSONValue] = ["refresh": .bool(refresh)]
        if !selectedAgentId.isEmpty { statusParams["agentId"] = .string(selectedAgentId) }

        do {
            let res = try await client.openClawNativeRequest("models.authStatus", params: .object(statusParams), timeout: .seconds(20))
            guard request == providerRequest else { return }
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
                    var reset: Date?
                    if case .number(let stamp)? = w["resetAt"], stamp > 0 {
                        reset = Date(timeIntervalSince1970: stamp > 100_000_000_000 ? stamp / 1000 : stamp)
                    }
                    return UsageWindow(id: "\(idx)-\(label)", label: label, usedPercent: pct, resetAt: reset)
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
            updatedAt = Date()
        } catch {
            guard request == providerRequest else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }

        await loadDefaultModelsAndCatalog()
        await checkSetup()
    }

    /// While no model works (no default model, an empty catalog, or no provider signed in) the page shows what the
    /// gateway found, as the guided setup does. A gateway without the setup methods shows nothing extra.
    private func checkSetup() async {
        let needs = defaultPrimaryModel.isEmpty || catalogModels.isEmpty
            || (!providers.isEmpty && providers.allSatisfy { $0.status == "missing" })
        guard needs else { setupProbe = nil; return }
        let agent = selectedAgentId.isEmpty ? nil : selectedAgentId
        let probe: OpenClawGuidedSetupModel
        if let kept = setupProbe, kept.agentId == agent { probe = kept } else {
            probe = OpenClawGuidedSetupModel(client: client, agentId: agent)
        }
        await probe.detect()
        setupProbe = probe.errorMessage == nil && !probe.setupComplete ? probe : nil
    }

    private func loadDefaultModelsAndCatalog() async {
        var listParams: [String: JSONValue] = ["includeDefaultModels": .bool(true)]
        if !selectedAgentId.isEmpty { listParams["agentId"] = .string(selectedAgentId) }
        if let mRes = try? await client.openClawNativeRequest("models.list", params: .object(listParams), timeout: .seconds(15)) {
            var names: [String: String] = [:]
            func ref(_ m: JSONValue) -> String? {
                guard let id = RosterText.trimmed(m["id"] ?? m["name"]) else { return nil }
                if let p = RosterText.trimmed(m["provider"]), !id.contains("/") {
                    return "\(p)/\(id)"
                }
                return id
            }
            let ids = (mRes["models"]?.array ?? []).compactMap { m -> String? in
                guard let made = ref(m) else { return nil }
                if let name = RosterText.trimmed(m["name"]), name != made { names[made] = name }
                return made
            }
            catalogModels = Array(NSOrderedSet(array: ids).compactMap { $0 as? String })
            let decisions = (mRes["decisionModels"]?.array ?? []).compactMap { m -> String? in
                guard let made = ref(m) else { return nil }
                if names[made] == nil, let name = RosterText.trimmed(m["name"]) { names[made] = name }
                return made
            }
            catalogNames = Self.displayNames(names)
            decisionCatalog = decisions.isEmpty ? catalogModels : Array(NSOrderedSet(array: decisions).compactMap { $0 as? String })
            automaticUtilityModel = RosterText.trimmed(mRes["defaultModels"]?["automaticUtilityModel"])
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
            defaultUtilityModel = defaults?["utilityModel"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            defaultDecisionModel = RosterText.trimmed(defaults?["decisionModel"]) ?? ""
            switch defaults?["fastModeDefault"] {
            case .bool(let on)?: defaultFastMode = on ? "on" : "off"
            case .string(let mode)? where mode == "auto" || mode == "ultrafast": defaultFastMode = mode
            default: defaultFastMode = ""
            }
        }
    }

    // MARK: Defaults (each picker saves at once, as the web page's do)

    /// Merges `defaults` into `agents.defaults`. A failed save says why and reads the stored values back.
    private func patchDefaults(_ defaults: [String: JSONValue], note: String, replacePaths: [String] = []) async -> Bool {
        savingDefaults = true
        errorMessage = nil
        noticeMessage = nil
        defer { savingDefaults = false }
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: .object(["agents": .object(["defaults": .object(defaults)])]),
                note: note,
                baseHash: configBaseHash,
                replacePaths: replacePaths
            )
            noticeMessage = "Saved model defaults."
            await load(refresh: false)
            return true
        } catch {
            let message = OpenClawErrors.message(for: error)
            await loadDefaultModelsAndCatalog()
            errorMessage = message
            return false
        }
    }

    /// `agents.defaults.model` with this list of fallbacks (the main model rides along, so a model stored as one
    /// plain id keeps it), and the path to replace when the list got shorter.
    private func modelPatch(primary: String, fallbacks: [String]) -> (object: JSONValue, replacePaths: [String]) {
        var object: [String: JSONValue] = [:]
        if !primary.isEmpty { object["primary"] = .string(primary) }
        var paths: [String] = []
        if !fallbacks.isEmpty || !(originalFallbacks?.array ?? []).isEmpty {
            object["fallbacks"] = .array(fallbacks.map(JSONValue.string))
            if OpenClawConfigSchemaSupport.needsReplacePath(original: originalFallbacks, updatedArrayCount: fallbacks.count) {
                paths = ["agents.defaults.model.fallbacks"]
            }
        }
        return (.object(object), paths)
    }

    /// The main model (a catalog pick, or a typed `provider/model`). It leaves the fallbacks when it was one.
    func setPrimary(_ raw: String) async {
        let next = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty, next != defaultPrimaryModel else { return }
        let kept = defaultFallbacks.filter { $0 != next }
        defaultPrimaryModel = next
        defaultFallbacks = kept
        let patch = modelPatch(primary: next, fallbacks: kept)
        _ = await patchDefaults(["model": patch.object], note: "models: update default model", replacePaths: patch.replacePaths)
    }

    func openFallbackEditor() {
        fallbackDraft = defaultFallbacks
        newFallbackModel = ""
        errorMessage = nil
        showingDefaultsEditor = true
    }

    func addFallbackDraft() {
        let value = newFallbackModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !fallbackDraft.contains(value) else { return }
        fallbackDraft.append(value)
        newFallbackModel = ""
    }

    func moveFallbackDraft(from index: Int, by step: Int) {
        let target = index + step
        guard fallbackDraft.indices.contains(index), fallbackDraft.indices.contains(target) else { return }
        fallbackDraft.swapAt(index, target)
    }

    /// A dragged fallback takes the place of the one it was dropped on.
    func moveFallbackDraft(_ dragged: String, onto target: String) {
        guard dragged != target, let from = fallbackDraft.firstIndex(of: dragged),
              let to = fallbackDraft.firstIndex(of: target) else { return }
        fallbackDraft.remove(at: from)
        fallbackDraft.insert(dragged, at: to)
    }

    func saveFallbacks() async {
        let list = fallbackDraft
        let patch = modelPatch(primary: defaultPrimaryModel.trimmingCharacters(in: .whitespacesAndNewlines), fallbacks: list)
        defaultFallbacks = list
        if await patchDefaults(["model": patch.object], note: "models: update default fallbacks", replacePaths: patch.replacePaths) {
            showingDefaultsEditor = false
        }
    }

    /// nil: Automatic. "": Disabled.
    func setUtilityModel(_ next: String?) async {
        guard next != defaultUtilityModel else { return }
        defaultUtilityModel = next
        _ = await patchDefaults(["utilityModel": next.map(JSONValue.string) ?? .null], note: "models: update utility model")
    }

    /// "": Disabled.
    func setDecisionModel(_ next: String) async {
        guard next != defaultDecisionModel else { return }
        defaultDecisionModel = next
        _ = await patchDefaults(["decisionModel": next.isEmpty ? .null : .string(next)], note: "models: update decision model")
    }

    /// "": the model's own thinking.
    func setThinking(_ next: String) async {
        guard next != defaultThinking else { return }
        defaultThinking = next
        _ = await patchDefaults(["thinkingDefault": next.isEmpty ? .null : .string(next)], note: "models: update default thinking")
    }

    /// "" (the model's own), "auto", "on", "off".
    func setFastMode(_ next: String) async {
        guard next != defaultFastMode else { return }
        defaultFastMode = next
        let value: JSONValue = switch next {
        case "": .null
        case "on": .bool(true)
        case "off": .bool(false)
        default: .string(next)
        }
        _ = await patchDefaults(["fastModeDefault": value], note: "models: update default fast mode")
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

    /// A dragged account takes the place of the one it was dropped on.
    func moveProfile(_ provider: ProviderRow, id: String, onto targetId: String) async {
        var ids = provider.profiles.map(\.id)
        guard id != targetId, let from = ids.firstIndex(of: id), let to = ids.firstIndex(of: targetId) else { return }
        ids.remove(at: from)
        ids.insert(id, at: to)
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


// MARK: Shared pieces of the two pages

/// One setting of a card: its name (an ⓘ opens a line of help), a grey line, and the control at the right, or under
/// the words where the control is wide and the page is narrow.
private struct OpenClawSettingRow<Control: View>: View {
    var title: String
    var subtitle: String?
    var help: String?
    var stacked = false
    @ViewBuilder var control: Control
    @State private var showsHelp = false

    var body: some View {
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: dp(8)) {
                    words
                    control
                }
            } else {
                HStack(alignment: .center, spacing: dp(12)) {
                    words.frame(maxWidth: .infinity, alignment: .leading)
                    control
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 36 : 44), alignment: .leading)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            HStack(spacing: dp(6)) {
                Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                if help != nil {
                    Button {
                        if HQMotion.reduced { showsHelp.toggle() } else {
                            withAnimation(.easeOut(duration: HQMotion.fade)) { showsHelp.toggle() }
                        }
                    } label: {
                        Image(systemName: "info.circle").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                            .frame(minWidth: DeviceWord.isMac ? dp(28) : 44, minHeight: dp(20))
                            .contentShape(Rectangle())
                            .ocTapRoom(drawn: dp(20))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About \(title)")
                }
            }
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showsHelp, let help {
                Text(help).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A provider's letter in a small tile, where OpenClaw's page shows its logo.
private struct OpenClawProviderTile: View {
    var name: String
    var size: CGFloat = 30

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous)
        Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
            .font(Font.hq(.footnote, weight: .semibold))
            .foregroundStyle(OCColor.accentText)
            .frame(width: dp(size), height: dp(size))
            .background(OCColor.inset, in: shape)
            .overlay { shape.strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) }
            .accessibilityHidden(true)
    }
}

/// A pull-down's label as a field across the whole row (a phone's stacked setting): the pick at the left, the mark at
/// the right edge.
private struct OpenClawWideMenuLabel: View {
    var text: String

    var body: some View {
        HStack(spacing: dp(8)) {
            Text(text)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: OCLook.on ? "chevron.down" : "chevron.up.chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocField()
        .contentShape(Rectangle())
    }
}

/// A red line inside a card or a sheet (a failed save or test).
private struct OpenClawInlineError: View {
    var text: String

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
        }
        .font(Font.hq(.footnote))
        .foregroundStyle(Color.hqRed)
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A menu's choices: one line each, ticked when chosen.
private struct OpenClawMenuChoice: View {
    var title: String
    var chosen: Bool
    var action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            if chosen { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }
}

/// The catalog as a menu's items, a section per provider.
private struct OpenClawModelMenuItems: View {
    var groups: [OpenClawModelsModel.CatalogGroup]
    var chosen: String?
    var name: @MainActor (String) -> String
    var pick: @MainActor (String) -> Void

    var body: some View {
        ForEach(groups) { group in
            Section(group.provider) {
                ForEach(group.models, id: \.self) { ref in
                    OpenClawMenuChoice(title: name(ref), chosen: ref == chosen) { pick(ref) }
                }
            }
        }
    }
}

// MARK: - Models page

struct OpenClawModelsView: View {
    @Bindable var model: OpenClawModelsModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage {
            // MorePageController owns the title, refresh and provider commands at every width.
            OCPageHead(
                subtitle: "An agent’s own settings take priority. View them in \(OpenClawPageTitle.files) → Overview.",
                learnMore: URL(string: "https://docs.openclaw.ai/concepts/model-providers"),
                helpIdentifier: "openclaw.models.learnmore"
            ) { EmptyView() }
            strip
            if let probe = model.setupProbe {
                setupCard
                OpenClawGuidedSetupContent(setup: probe) { wizard in model.wizardModel = wizard }
            }
            OpenClawModelsDefaultsCard(model: model)
            OpenClawModelsAccess(model: model, wide: wide)
        }
        .refreshable { await model.load(refresh: true) }
        .onOpenClawEvents(client: model.client, matching: ["models.snapshot", "config.changed"]) { _ in
            await model.load(refresh: false)
        }
        .modifier(OpenClawModelsSheets(model: model))
    }

    /// Saved, or what went wrong: one thin strip under the subtitle.
    @ViewBuilder private var strip: some View {
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        } else if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
    }

    /// No model works yet: the way to the first one.
    private var setupCard: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead("AI setup")
            OCCard {
                if wide {
                    HStack(alignment: .center, spacing: dp(12)) {
                        setupWords.frame(maxWidth: .infinity, alignment: .leading)
                        OCChip("Model required", tone: .warn, dot: true)
                        setupButton
                    }
                } else {
                    setupWords
                    HStack(spacing: dp(10)) {
                        OCChip("Model required", tone: .warn, dot: true)
                        Spacer(minLength: 0)
                        setupButton
                    }
                }
            }
        }
    }

    private var setupWords: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text("Connect a verified AI model").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
            Text("Choose a provider and verify the model OpenClaw will use.").font(OCLook.rowNote)
                .foregroundStyle(Color.hqLabel2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var setupButton: some View {
        Button("Connect provider") { model.showingAddProvider = true }
            .ocButton(.primary)
            .disabled(!model.isAdmin || model.capabilities.isEmpty)
            .accessibilityIdentifier("openclaw.models.setup.connect")
    }
}

/// The page's sheets: Set API key, Connect a provider, Fallback models, the guided setup, a sign-in wizard, and the
/// small field for a custom model id.
private struct OpenClawModelsSheets: ViewModifier {
    @Bindable var model: OpenClawModelsModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { model.editingProviderId != nil },
                                        set: { if !$0 { model.editingProviderId = nil; model.apiKeyDraft = "" } })) {
                OpenClawModelsKeySheet(model: model)
            }
            .sheet(isPresented: $model.showingAddProvider) {
                OpenClawModelsConnectSheet(model: model)
            }
            .sheet(isPresented: $model.showingDefaultsEditor) {
                OpenClawModelsFallbackSheet(model: model)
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
            .alert("Custom model id", isPresented: $model.showingCustomModel) {
                TextField("provider/model", text: $model.customModelDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let typed = model.customModelDraft
                    Task { await model.setPrimary(typed) }
                }
            } message: {
                Text("Type a local or custom model as provider/model.")
            }
    }
}

// MARK: Defaults for all agents

/// Keep the chooser in the background so its entire row opens the menu, except for
/// the independent help button. Only the words rearrange when the column gets narrow.
private struct OpenClawModelChoice<Control: View>: View {
    var title: String
    var value: String
    var note: String?
    var help: String?
    var opensEditor = false
    @ViewBuilder var control: Control
    @State private var showsHelp = false

    var body: some View {
        HStack(spacing: dp(8)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                HQFormRow(value: value, valueFont: OCLook.rowTitle, controlSuppliesValue: true) {
                    HStack(spacing: 0) {
                        Text(title)
                            .font(OCLook.rowTitle.weight(.medium))
                            .foregroundStyle(Color.hqLabel)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        if help != nil {
                            Button {
                                showsHelp.toggle()
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(OCLook.rowNote)
                                    .foregroundStyle(Color.hqLabel2)
                                    .frame(minWidth: DeviceWord.isMac ? dp(28) : 44, minHeight: dp(20))
                                    .contentShape(Rectangle())
                                    .ocTapRoom(drawn: dp(20))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("About \(title)")
                            .accessibilityValue(showsHelp ? "Expanded" : "Collapsed")
                        }
                    }
                }
                if let explanation = showsHelp ? help : note {
                    Text(explanation)
                        .font(OCLook.rowNote)
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                        .allowsHitTesting(false)
                }
            }
            Image(systemName: opensEditor ? "chevron.forward" : "chevron.up.chevron.down")
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .frame(minWidth: dp(20))
                .fixedSize()
                .accessibilityHidden(true)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, minHeight: DeviceWord.isMac ? dp(36) : 44, alignment: .leading)
        .background {
            control
                .accessibilityLabel(title)
                .accessibilityValue(value)
        }
    }
}

private struct OpenClawModelsDefaultsCard: View {
    @Bindable var model: OpenClawModelsModel
    @Environment(\.dynamicTypeSize) private var typeSize

    private var groups: [OpenClawModelsModel.CatalogGroup] { OpenClawModelsModel.groups(model.catalogModels) }
    private var primaryLabel: String {
        model.defaultPrimaryModel.isEmpty ? "Select a model" : model.modelName(model.defaultPrimaryModel)
    }
    private var decisionLabel: String {
        model.defaultDecisionModel.isEmpty ? "Disabled" : model.modelName(model.defaultDecisionModel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead("Defaults for all agents")
            OCRows {
                if model.catalogModels.isEmpty && !model.loading { noModels }
                primaryRow
                utilityRow
                decisionRow
                fallbackRow
            }
            .hqFormGroup([
                ("Model", primaryLabel), ("Utility Model", utilityLabel),
                ("Decision Model", decisionLabel), ("Fallback Model", model.fallbackSummary)
            ], minimum: HQContainerWidth.medium)
            .disabled(!model.isAdmin || model.savingDefaults)
            OCRows {
                thinkingRow
                fastRow
            }
            .disabled(!model.isAdmin || model.savingDefaults)
            if !model.isAdmin {
                OCHint("Browsing only. Model changes need admin access.").padding(.horizontal, dp(OCLook.on ? 2 : 16))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.models.defaults")
    }

    private var noModels: some View {
        Text("Configure a chat provider to select a primary, utility, or fallback model.")
            .font(Font.hq(.footnote))
            .foregroundStyle(Color.hqOrange)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.hqOrange.opacity(0.1))
    }

    private var primaryRow: some View {
        OpenClawModelChoice(title: "Model", value: primaryLabel) {
            Menu {
                OpenClawModelMenuItems(groups: groups, chosen: model.defaultPrimaryModel, name: model.modelName) { ref in
                    Task { await model.setPrimary(ref) }
                }
                Divider()
                Button("Custom model id…") {
                    model.customModelDraft = model.defaultPrimaryModel
                    model.showingCustomModel = true
                }
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .accessibilityIdentifier("openclaw.models.defaults.model")
        }
    }

    private var utilityLabel: String {
        switch model.defaultUtilityModel {
        case nil: return model.automaticUtilityModel.map { "Auto · \(model.modelName($0))" } ?? "Auto"
        case ""?: return "Disabled"
        case let ref?: return model.modelName(ref)
        }
    }

    private var utilityRow: some View {
        OpenClawModelChoice(
            title: "Utility Model",
            value: utilityLabel,
            help: "Handles generated titles, progress narration and session summaries. Auto uses the main provider’s recommended small model when available. Otherwise, the main model generates titles."
        ) {
            Menu {
                OpenClawMenuChoice(title: model.automaticUtilityModel.map { "Auto · \(model.modelName($0))" } ?? "Auto",
                                   chosen: model.defaultUtilityModel == nil) {
                    Task { await model.setUtilityModel(nil) }
                }
                OpenClawMenuChoice(title: "Disabled", chosen: model.defaultUtilityModel == "") {
                    Task { await model.setUtilityModel("") }
                }
                OpenClawModelMenuItems(groups: groups, chosen: model.defaultUtilityModel, name: model.modelName) { ref in
                    Task { await model.setUtilityModel(ref) }
                }
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .disabled(model.catalogModels.isEmpty)
            .accessibilityIdentifier("openclaw.models.defaults.utility")
        }
    }

    private var decisionRow: some View {
        OpenClawModelChoice(
            title: "Decision Model",
            value: decisionLabel,
            note: "Typed choices, scores and yes/no answers require a decision model. The chat model cannot take its place."
        ) {
            Menu {
                OpenClawMenuChoice(title: "Disabled", chosen: model.defaultDecisionModel.isEmpty) {
                    Task { await model.setDecisionModel("") }
                }
                OpenClawModelMenuItems(groups: OpenClawModelsModel.groups(model.decisionCatalog),
                                       chosen: model.defaultDecisionModel, name: model.modelName) { ref in
                    Task { await model.setDecisionModel(ref) }
                }
            } label: {
                Color.clear.contentShape(Rectangle())
            }
            .accessibilityIdentifier("openclaw.models.defaults.decision")
        }
    }

    private var fallbackRow: some View {
        OpenClawModelChoice(title: "Fallback Model", value: model.fallbackSummary, opensEditor: true) {
            Button { model.openFallbackEditor() } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit which models are tried in order when the main model fails.")
            .accessibilityIdentifier("openclaw.models.defaults.fallback")
        }
    }

    private var thinking: Binding<String> {
        Binding(get: { model.defaultThinking }, set: { next in
            guard next != model.defaultThinking else { return }
            Task { await model.setThinking(next) }
        })
    }

    private static let thinkingShort: [(title: String, value: String)] = [
        ("Default", ""), ("Off", "off"), ("Low", "low"), ("Medium", "medium"), ("High", "high"),
    ]
    private static let thinkingAll: [(title: String, value: String)] = [
        ("Default", ""), ("Off", "off"), ("Minimal", "minimal"), ("Low", "low"), ("Medium", "medium"), ("High", "high"),
        ("Max", "xhigh"),
    ]

    /// Every level, and the stored one when it is none of them.
    private var thinkingOptions: [(title: String, value: String)] {
        let current = model.defaultThinking
        if Self.thinkingAll.contains(where: { $0.value == current }) { return Self.thinkingAll }
        return Self.thinkingAll + [(current.capitalized, current)]
    }

    /// What the phone's More holds: Minimal, Max, and a stored level that is none of the pill's.
    private var thinkingMore: [(title: String, value: String)] {
        thinkingOptions.filter { option in !Self.thinkingShort.contains(where: { $0.value == option.value }) }
    }

    private var thinkingRow: some View {
        OpenClawSettingRow(
            title: "Thinking",
            help: "Sets the default thinking level for new sessions. OpenClaw uses the closest level supported by the chosen model. Default uses that model’s own policy.",
            stacked: true
        ) {
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    segments("Thinking", options: thinkingOptions, selection: thinking)
                    HStack(spacing: dp(8)) {
                        segments("Thinking", options: Self.thinkingShort, selection: thinking)
                        levelMenu("More thinking levels", options: thinkingMore, selection: thinking, fallback: "More")
                            .fixedSize()
                    }
                }
                levelMenu("Thinking", options: thinkingOptions, selection: thinking)
            }
        }
    }

    @ViewBuilder private func segments(_ label: String, options: [(title: String, value: String)],
                                       selection: Binding<String>) -> some View {
        if OCLook.on {
            OCSeg(label, options: options, selection: selection, fills: true)
        } else {
            HQSegmentedPicker(label, options: options, selection: selection, keepsLabelsWhole: true)
        }
    }

    private func levelMenu(_ label: String, options: [(title: String, value: String)],
                           selection: Binding<String>, fallback: String = "") -> some View {
        let current = options.first { $0.value == selection.wrappedValue }?.title ?? fallback
        return Menu {
            ForEach(options, id: \.value) { option in
                OpenClawMenuChoice(title: option.title, chosen: option.value == selection.wrappedValue) {
                    selection.wrappedValue = option.value
                }
            }
        } label: {
            HStack(spacing: dp(6)) {
                Text(current).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down").font(OCLook.rowNote)
            }
            .font(OCLook.rowTitle)
            .foregroundStyle(OCColor.accentText)
            .frame(minHeight: DeviceWord.isMac ? dp(28) : 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(current)
    }

    private var fast: Binding<String> {
        Binding(get: { model.defaultFastMode }, set: { next in
            guard next != model.defaultFastMode else { return }
            Task { await model.setFastMode(next) }
        })
    }

    private var fastOptions: [(title: String, value: String)] {
        var options: [(title: String, value: String)] = [("Default", ""), ("Auto", "auto"), ("On", "on"), ("Off", "off")]
        if model.defaultFastMode == "ultrafast" { options.append(("Ultrafast", "ultrafast")) }
        return options
    }

    private var fastRow: some View {
        OpenClawSettingRow(
            title: "Fast Mode",
            help: "Sets the global default for new sessions. Auto starts in fast mode and returns to standard mode after the model's configured interval; On and Off keep that behavior fixed. Default uses the selected model's fast-mode policy. Unlike Auto, Default does not enable fast mode by itself.",
            stacked: true
        ) {
            ViewThatFits(in: .horizontal) {
                if !typeSize.isAccessibilitySize {
                    segments("Fast Mode", options: fastOptions, selection: fast)
                }
                levelMenu("Fast Mode", options: fastOptions, selection: fast)
            }
        }
    }
}

// MARK: Provider access

private struct OpenClawModelsAccess: View {
    @Bindable var model: OpenClawModelsModel
    var wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            OpenClawModelsSectionHead(
                "Provider access", count: model.providers.count,
                hint: "Manage connections for the selected agent. Global defaults above apply to all agents."
            ) {
                if wide {
                    HStack(spacing: dp(8)) {
                        agentMenu
                        connectButton
                        updated
                    }
                }
            }
            if !wide {
                HStack(spacing: dp(8)) {
                    agentMenu
                    Spacer(minLength: 0)
                    connectButton
                }
            }
            if !model.providers.isEmpty || !model.searchQuery.isEmpty {
                OCSearchField("Search providers…", text: $model.searchQuery)
                    .accessibilityIdentifier("openclaw.models.search")
            }
            if let unavailable = model.unavailableBanner {
                OCNotice("Provider credentials are currently unavailable. \(unavailable)", tone: .warn)
            }
            list
            if !wide { updated }
        }
    }

    @ViewBuilder private var agentMenu: some View {
        if model.agentChoices.count > 1 {
            Menu {
                ForEach(model.agentChoices) { choice in
                    OpenClawMenuChoice(title: choice.label, chosen: choice.id == model.selectedAgentId) {
                        guard choice.id != model.selectedAgentId else { return }
                        model.selectedAgentId = choice.id
                        model.providers = []
                        model.capabilities = []
                        model.probeByProvider = [:]
                        model.updatedAt = nil
                        Task { await model.load(refresh: false) }
                    }
                }
            } label: {
                OCMenuLabel(text: "Agent: \(model.agentLabel)")
            }
            .accessibilityIdentifier("openclaw.models.agent")
        }
    }

    private var connectButton: some View {
        Button("Connect provider") { model.showingAddProvider = true }
            .ocButton()
            .disabled(!model.isAdmin || model.capabilities.isEmpty)
            .accessibilityIdentifier("openclaw.models.connect")
    }

    @ViewBuilder private var updated: some View {
        if let at = model.updatedAt {
            OCHint(model.loading ? "Refreshing…" : "Updated \(at.formatted(date: .omitted, time: .shortened))")
                .fixedSize()
                .padding(.horizontal, dp(wide ? 0 : (OCLook.on ? 2 : 16)))
        }
    }

    @ViewBuilder private var list: some View {
        if model.loading && model.providers.isEmpty {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Loading provider credentials…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if model.providers.isEmpty {
            if model.unavailableBanner != nil || model.errorMessage != nil {
                Button("Retry") { Task { await model.load(refresh: true) } }.ocButton()
            } else {
                OCCard {
                    OCEmpty("No model providers configured", message: model.isAdmin
                            ? "Sign in to a provider or add an API key to get started."
                            : "A gateway administrator can connect a model provider.", systemImage: "key") {
                        if model.isAdmin && model.capabilities.isEmpty {
                            Button("Guided model setup") { model.openGuidedSetup() }.ocButton(.primary)
                        }
                    }
                }
            }
        } else if model.filteredProviders.isEmpty {
            OCEmpty("No matching providers", systemImage: "magnifyingglass") {
                Button("Clear Search") { model.searchQuery = "" }.ocButton()
            }
        } else {
            ForEach(model.filteredProviders) { provider in
                OpenClawProviderCard(model: model, provider: provider, wide: wide)
            }
        }
    }
}

/// One provider: its name and state, its accounts in the order they are tried, usage, the last test, and the actions.
private struct OpenClawProviderCard: View {
    @Bindable var model: OpenClawModelsModel
    var provider: OpenClawModelsModel.ProviderRow
    var wide: Bool
    @State private var openDetails: Set<String> = []

    private typealias Profile = OpenClawModelsModel.ProfileRow

    private var busy: Bool { model.busyProvider != nil }
    private var reorderable: Bool { model.isAdmin && provider.profiles.count > 1 && !provider.profileOrderLocked }
    private var canConnect: Bool { model.isAdmin && provider.profiles.isEmpty && !provider.loginOptions.isEmpty }
    private var canSetKey: Bool { model.isAdmin && provider.apiKeySupported }
    private var hasActions: Bool {
        model.isAdmin && (provider.canProbe || canConnect || canSetKey || provider.canRemoveApiKey || (reorderable && !wide))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: dp(12)) {
                header
                if !provider.profiles.isEmpty { profiles }
                if provider.profiles.isEmpty || provider.apiKeySource != nil || provider.apiKeyEnvVar != nil { credentials }
                usage
                if let probe = model.probeByProvider[provider.id] { probeResult(probe) }
            }
            .padding(.horizontal, dp(16))
            .padding(.top, dp(14))
            .padding(.bottom, dp(12))
            if hasActions {
                OCDivider()
                actions
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(10))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.models.provider.\(provider.id)")
    }

    // MARK: Head

    private var subline: String {
        let count = model.modelCount(for: provider.id)
        var bits = [provider.id]
        if count > 0 { bits.append(count == 1 ? "1 model" : "\(count) models") }
        if !wide, let plan = provider.plan { bits.append(plan) }
        if let expiry = provider.expiryLabel { bits.append(expiry) }
        return bits.joined(separator: " · ")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: dp(10)) {
            OpenClawProviderTile(name: provider.displayName)
            VStack(alignment: .leading, spacing: dp(1)) {
                Text(provider.displayName).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                Text(subline).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if wide, let plan = provider.plan {
                Text(plan).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2).lineLimit(1)
            }
            OpenClawStateWords(text: Self.statusWords(provider.status), tone: Self.statusTone(provider.status))
        }
    }

    static func statusWords(_ status: String) -> String {
        switch status {
        case "ok": "Signed in"
        case "static": "Credentials configured"
        case "expiring": "Expiring"
        case "expired": "Expired"
        case "missing": "Not signed in"
        default: status.capitalized
        }
    }

    static func statusTone(_ status: String) -> OCTone {
        switch status {
        case "ok", "static": .ok
        case "expiring": .warn
        case "expired": .bad
        default: .neutral
        }
    }

    // MARK: Credentials

    private var credentialWords: String {
        switch provider.apiKeySource {
        case "env"?: return provider.apiKeyEnvVar.map { "API key from environment (\($0))" } ?? "API key from environment"
        case "config"?: return "API key set in config"
        case let source? where !source.isEmpty && source != "none": return "API key: \(source)"
        default:
            if let name = provider.apiKeyEnvVar { return "API key from environment (\(name))" }
            return provider.profiles.isEmpty ? "Not configured" : "Accounts only"
        }
    }

    private var credentials: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(10)) {
            Text("Credentials for \(model.agentLabel)").font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
            Spacer(minLength: 0)
            Text(credentialWords).font(Font.hq(.footnote, weight: .semibold)).foregroundStyle(Color.hqLabel)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Accounts

    private var profilesNote: String {
        let count = provider.profiles.count == 1 ? "1 account" : "\(provider.profiles.count) accounts"
        if reorderable { return count + "\nDrag to set your preferred account order." }
        if provider.profiles.count > 1 && provider.profileOrderLocked { return count + "\nPriority is managed by provider configuration." }
        return count
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .top, spacing: dp(8)) {
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text("Provider profiles").font(Font.hq(.footnote, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    Text(profilesNote).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if wide && reorderable { clearOrderButton }
                if model.isAdmin && (!provider.loginOptions.isEmpty || provider.apiKeySupported) { addAccountMenu }
            }
            ForEach(Array(provider.profiles.enumerated()), id: \.element.id) { index, profile in
                accountRow(profile, at: index)
            }
        }
    }

    private var clearOrderButton: some View {
        Button("Clear custom order") { Task { await model.resetProfileOrder(provider: provider) } }
            .ocButton(.ghost)
            .disabled(busy)
    }

    private var addAccountMenu: some View {
        Menu {
            ForEach(provider.loginOptions) { option in
                Button(option.label) { model.startProviderLogin(providerLabel: provider.displayName, option: option) }
            }
            if provider.apiKeySupported {
                Button("Set API key…") { editKey() }
            }
        } label: {
            OCMenuLabel(text: "Add account")
        }
        .disabled(busy)
        .accessibilityIdentifier("openclaw.models.provider.\(provider.id).add")
    }

    private func editKey() {
        model.apiKeyDraft = ""
        model.errorMessage = nil
        model.editingProviderLabel = provider.displayName
        model.editingProviderId = provider.id
    }

    private func name(_ profile: Profile) -> String { profile.email ?? profile.displayName ?? profile.id }

    private func typeWords(_ profile: Profile) -> String {
        switch profile.type {
        case "api_key": "API key"
        case "oauth": "Sign-in"
        case "token": "Token"
        default: profile.type
        }
    }

    private func sourceWords(_ profile: Profile) -> String {
        switch profile.source {
        case "env": "Gateway environment"
        case "config": "Provider config"
        default: profile.source
        }
    }

    private func stateWords(_ profile: Profile) -> String {
        switch profile.status {
        case "ok": profile.type == "api_key" ? (wide ? "Credentials configured" : "Configured") : "Signed in"
        case "static": wide ? "Credentials configured" : "Configured"
        default: Self.statusWords(profile.status)
        }
    }

    private func initials(_ profile: Profile) -> String {
        let letters = name(profile).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(2).compactMap(\.first)
        return String(letters).uppercased()
    }

    private func canLogOut(_ profile: Profile) -> Bool { model.isAdmin && profile.logoutSupported && profile.source != "env" }

    private func toggleDetails(_ id: String) {
        let flip = { if openDetails.contains(id) { openDetails.remove(id) } else { openDetails.insert(id) } }
        if HQMotion.reduced { flip() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { flip() } }
    }

    private func accountRow(_ profile: Profile, at index: Int) -> some View {
        let open = openDetails.contains(profile.id)
        return VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(10)) {
                if reorderable {
                    Image(systemName: "line.3.horizontal")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel3)
                        .frame(width: dp(18), height: dp(30))
                        .contentShape(Rectangle())
                        .draggable(profile.id)
                        .accessibilityHidden(true)
                }
                Text(initials(profile))
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: dp(26), height: dp(26))
                    .background(OCColor.inset, in: RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(1)) {
                    Text(name(profile)).font(Font.hq(.footnote, weight: .semibold)).foregroundStyle(Color.hqLabel)
                        .lineLimit(1).truncationMode(.middle)
                    Text("\(typeWords(profile)) · \(sourceWords(profile))").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                    Button { toggleDetails(profile.id) } label: {
                        HStack(spacing: dp(4)) {
                            Image(systemName: "chevron.right").font(Font.hq(.caption2, weight: .semibold))
                                .rotationEffect(.degrees(open ? 90 : 0))
                            Text("Details").font(Font.hq(.caption))
                        }
                        .foregroundStyle(Color.hqLabel2)
                        .padding(.vertical, dp(2))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Details for \(name(profile))")
                    .accessibilityValue(open ? "Open" : "Closed")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                OpenClawStateWords(text: stateWords(profile), tone: Self.statusTone(profile.status))
                if canLogOut(profile) {
                    Button { Task { await model.logout(provider: provider, profileId: profile.id) } } label: {
                        Image(systemName: "rectangle.portrait.and.arrow.right").font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                            .frame(width: dp(28), height: dp(28))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityLabel("Log out \(name(profile))")
                }
            }
            if open { details(profile) }
        }
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { dropped, _ in
            guard reorderable, let id = dropped.first, id != profile.id,
                  provider.profiles.contains(where: { $0.id == id }) else { return false }
            Task { await model.moveProfile(provider, id: id, onto: profile.id) }
            return true
        }
        .contextMenu {
            if reorderable {
                if index > 0 {
                    Button { Task { await model.moveProfile(provider, at: index, direction: -1) } } label: {
                        Label("Move up", systemImage: "arrow.up")
                    }
                }
                if index + 1 < provider.profiles.count {
                    Button { Task { await model.moveProfile(provider, at: index, direction: 1) } } label: {
                        Label("Move down", systemImage: "arrow.down")
                    }
                }
            }
            if model.isAdmin {
                Button { Task { await model.probe(provider, profileId: profile.id) } } label: {
                    Label("Test connection", systemImage: "bolt.horizontal")
                }
                .disabled(busy)
            }
            if canLogOut(profile) {
                Button(role: .destructive) { Task { await model.logout(provider: provider, profileId: profile.id) } } label: {
                    Label("Log out", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .disabled(busy)
            }
        }
    }

    /// Under Details: where the credential comes from, and this account's own test.
    private func details(_ profile: Profile) -> some View {
        let tested = model.probeByProvider[provider.id]?.results.first(where: { $0.id == profile.id })
        let facts = [
            "Type: \(typeWords(profile))", "Source: \(sourceWords(profile))", "Status: \(profile.status)",
            profile.expiryLabel.map { "Expires: \($0)" }, "Id: \(profile.id)",
        ].compactMap { $0 }.joined(separator: "\n")
        return VStack(alignment: .leading, spacing: dp(8)) {
            OCCode(facts)
            if let tested {
                OpenClawStateWords(text: Self.probeLine(status: tested.status, latencyMs: tested.latencyMs, error: tested.error),
                                   tone: Self.probeTone(tested.status), wraps: true)
            }
            if model.isAdmin {
                HStack(spacing: dp(8)) {
                    Button("Test connection") { Task { await model.probe(provider, profileId: profile.id) } }
                        .ocButton()
                        .disabled(busy)
                        .accessibilityLabel("Test connection for \(name(profile))")
                    if reorderable {
                        if index(of: profile) > 0 {
                            Button { Task { await model.moveProfile(provider, at: index(of: profile), direction: -1) } } label: {
                                Image(systemName: "arrow.up")
                            }
                            .ocButton(iconOnly: true)
                            .disabled(busy)
                            .accessibilityLabel("Move \(name(profile)) up")
                        }
                        if index(of: profile) + 1 < provider.profiles.count {
                            Button { Task { await model.moveProfile(provider, at: index(of: profile), direction: 1) } } label: {
                                Image(systemName: "arrow.down")
                            }
                            .ocButton(iconOnly: true)
                            .disabled(busy)
                            .accessibilityLabel("Move \(name(profile)) down")
                        }
                    }
                }
            }
        }
        .padding(.leading, dp(reorderable ? 64 : 36))
    }

    private func index(of profile: Profile) -> Int { provider.profiles.firstIndex(where: { $0.id == profile.id }) ?? 0 }

    // MARK: Usage

    private var usage: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCLabel("Global usage and cost")
            if provider.windows.isEmpty && provider.usageSummary == nil {
                OCHint("No live usage data reported by this provider.")
            }
            if let summary = provider.usageSummary {
                Text(summary).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(provider.windows) { window in usageWindow(window) }
        }
    }

    private func usageWindow(_ window: OpenClawModelsModel.UsageWindow) -> some View {
        let left = min(max(100 - window.usedPercent, 0), 100)
        let tone: Color = left > 25 ? Color.hqGreen : (left > 10 ? Color.hqOrange : Color.hqRed)
        return VStack(alignment: .leading, spacing: dp(4)) {
            HStack {
                Text(window.label).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
                Text("\(Int(left.rounded()))% left").font(Font.hq(.footnote, weight: .semibold)).foregroundStyle(Color.hqLabel)
            }
            Capsule().fill(OCColor.inset).frame(height: dp(4))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule().fill(tone).frame(width: geo.size.width * CGFloat(left) / 100)
                    }
                }
                .accessibilityHidden(true)
            if let reset = window.resetAt {
                Text("Resets \(reset.formatted(date: .abbreviated, time: .shortened))").font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Test result

    static func probeWords(_ status: String) -> String {
        switch status {
        case "ok": "Connected"
        case "auth": "Authentication failed"
        case "rate_limit": "Rate limited"
        case "billing": "Billing problem"
        case "timeout": "Timed out"
        case "format": "Invalid response"
        case "no_model": "No models available"
        case "partial": "Connected with warnings"
        default: "Connection failed"
        }
    }

    static func probeTone(_ status: String) -> OCTone {
        switch status {
        case "ok": .ok
        case "partial", "rate_limit": .warn
        default: .bad
        }
    }

    static func probeLine(status: String, latencyMs: Int?, error: String?) -> String {
        var line = probeWords(status)
        if let latencyMs { line += " · \(latencyMs) ms" }
        if let error, !error.isEmpty { line += " · \(error)" }
        return line
    }

    private func probeResult(_ probe: OpenClawModelsModel.ProbeOutcome) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OpenClawStateWords(text: Self.probeLine(status: probe.status, latencyMs: probe.latencyMs, error: probe.error),
                               tone: Self.probeTone(probe.status), wraps: true)
            if !probe.results.isEmpty {
                Text(probe.results.map { "\($0.label): \(Self.probeLine(status: $0.status, latencyMs: $0.latencyMs, error: $0.error))" }
                    .joined(separator: "\n"))
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        OCChipFlow {
            if provider.canProbe {
                Button(model.busyProvider == provider.id ? "Testing…" : "Test connection") { Task { await model.probe(provider) } }
                    .ocButton()
                    .disabled(busy)
            }
            if canConnect {
                Menu {
                    ForEach(provider.loginOptions) { option in
                        Button(option.label) { model.startProviderLogin(providerLabel: provider.displayName, option: option) }
                    }
                } label: {
                    OCMenuLabel(text: "Connect provider")
                }
                .disabled(busy)
            }
            if canSetKey {
                Button("Set API key") { editKey() }
                    .ocButton()
                    .disabled(busy)
            }
            if provider.canRemoveApiKey {
                Button("Remove key") { Task { await model.logout(provider: provider) } }
                    .ocButton(.danger)
                    .disabled(busy)
            }
            if reorderable && !wide { clearOrderButton }
        }
    }
}

/// A state as a dot and its words.
private struct OpenClawStateWords: View {
    var text: String
    var tone: OCTone
    var wraps = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
            OCDot(tone)
            Text(text).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                .lineLimit(wraps ? nil : 1)
                .fixedSize(horizontal: !wraps, vertical: wraps)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: Sheets of the Models page

/// Set API key: one secure field. The key goes to the gateway and is never shown again.
private struct OpenClawModelsKeySheet: View {
    @Bindable var model: OpenClawModelsModel

    private var typed: String { model.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func close() {
        model.editingProviderId = nil
        model.apiKeyDraft = ""
    }

    var body: some View {
        NavigationStack {
            OCPage {
                VStack(alignment: .leading, spacing: dp(8)) {
                    OCLabel("\(model.editingProviderLabel) API key")
                    SecureField("Enter provider API key", text: $model.apiKeyDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .ocField(mono: true)
                        .accessibilityIdentifier("openclaw.models.key.field")
                    OCHint("Saved to the gateway for \(model.agentLabel). The key is never shown again.")
                }
                if let err = model.errorMessage { OCNotice(err, tone: .bad) }
            }
            .navigationTitle("Set API key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { close() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busyProvider != nil ? "Saving…" : "Save") {
                        if let id = model.editingProviderId {
                            Task { await model.saveApiKey(for: id, label: model.editingProviderLabel, key: model.apiKeyDraft) }
                        }
                    }
                    .disabled(typed.isEmpty || model.busyProvider != nil)
                }
            }
        }
        // solid-ok: the OpenClaw pages' small sheets draw the look kit's own page (OCPage), in both looks.
        .presentationDetents([.medium, .large])
    }
}

/// Fallback models: the list in the order it is tried, with add, remove and reorder.
private struct OpenClawModelsFallbackSheet: View {
    @Bindable var model: OpenClawModelsModel

    @Environment(\.dynamicTypeSize) private var typeSize

    private var target: CGFloat { DeviceWord.isMac ? dp(28) : 44 }

    var body: some View {
        NavigationStack {
            OCPage {
                if model.fallbackDraft.isEmpty {
                    OCCard { OCEmpty("No fallback model") }
                } else {
                    OCRows {
                        ForEach(Array(model.fallbackDraft.enumerated()), id: \.offset) { index, ref in row(ref, at: index) }
                    }
                }
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(8)))
                    : AnyLayout(HStackLayout(spacing: dp(8)))
                layout {
                    TextField("Add fallback model…", text: $model.newFallbackModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { model.addFallbackDraft() }
                        .ocField(mono: true)
                        .accessibilityIdentifier("openclaw.models.fallback.field")
                    HStack(spacing: dp(8)) {
                        if !pickable.isEmpty {
                            Menu {
                                OpenClawModelMenuItems(groups: OpenClawModelsModel.groups(pickable), chosen: nil, name: model.modelName) { ref in
                                    model.newFallbackModel = ref
                                    model.addFallbackDraft()
                                }
                            } label: {
                                Image(systemName: "list.bullet")
                                    .font(Font.hq(.subheadline))
                                    .foregroundStyle(Color.hqLabel)
                                    .frame(minWidth: target, minHeight: target)
                                    .ocFieldBack()
                            }
                            .accessibilityLabel("Pick from the catalog")
                        }
                        Button("Add") { model.addFallbackDraft() }
                            .ocButton()
                            .disabled(model.newFallbackModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: dp(6)) {
                    OCHint("Tried top to bottom when the main model fails.")
                    if model.fallbackDraft.count > 1 { OCHint("Drag to reorder.") }
                }
                if let err = model.errorMessage { OCNotice(err, tone: .bad) }
            }
            .navigationTitle("Fallback models")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingDefaultsEditor = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.savingDefaults ? "Saving…" : "Save") { Task { await model.saveFallbacks() } }
                        .disabled(model.savingDefaults || !model.isAdmin)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    /// Catalog models that are neither the main model nor on the list yet.
    private var pickable: [String] {
        model.catalogModels.filter { $0 != model.defaultPrimaryModel && !model.fallbackDraft.contains($0) }
    }

    private func row(_ ref: String, at index: Int) -> some View {
        let name = model.modelName(ref)
        return HStack(spacing: dp(8)) {
            Text(name)
                .font(name == ref ? OCLook.mono : OCLook.rowTitle)
                .foregroundStyle(Color.hqLabel)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityValue("\(index + 1) of \(model.fallbackDraft.count)")
                .accessibilityActions { reorderActions(at: index) }
            if model.fallbackDraft.count > 1 {
                Image(systemName: "line.3.horizontal")
                    .font(OCLook.rowNote)
                    .foregroundStyle(Color.hqLabel2)
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(Rectangle())
                    .draggable(ref)
                    .accessibilityHidden(true)
            }
            Button {
                if model.fallbackDraft.indices.contains(index) { model.fallbackDraft.remove(at: index) }
            } label: {
                Image(systemName: "trash").font(OCLook.rowNote).foregroundStyle(Color.hqRed)
                    .frame(minWidth: target, minHeight: target)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(name)")
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(8))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 36 : 44), alignment: .leading)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { dropped, _ in
            guard let moved = dropped.first, moved != ref, model.fallbackDraft.contains(moved) else { return false }
            model.moveFallbackDraft(moved, onto: ref)
            return true
        }
        .contextMenu {
            reorderActions(at: index)
            Button(role: .destructive) {
                if model.fallbackDraft.indices.contains(index) { model.fallbackDraft.remove(at: index) }
            } label: { Label("Remove", systemImage: "trash") }
        }
    }

    @ViewBuilder private func reorderActions(at index: Int) -> some View {
        if index > 0 {
            Button { model.moveFallbackDraft(from: index, by: -1) } label: { Label("Move up", systemImage: "arrow.up") }
        }
        if index + 1 < model.fallbackDraft.count {
            Button { model.moveFallbackDraft(from: index, by: 1) } label: { Label("Move down", systemImage: "arrow.down") }
        }
    }
}

/// Connect a provider: one tile per provider with its sign-in methods; On this Gateway opens the guided setup.
private struct OpenClawModelsConnectSheet: View {
    @Bindable var model: OpenClawModelsModel

    private typealias Capability = OpenClawModelsModel.ProviderCapability

    var body: some View {
        NavigationStack {
            OCPage {
                OCHint("Save credentials for this agent. Choose the active model separately.")
                OCSearchField("Search providers…", text: $model.addProviderQuery)
                    .accessibilityIdentifier("openclaw.models.connect.search")
                if model.capabilities.isEmpty {
                    OCEmpty("No providers are available to connect.")
                } else if model.filteredCapabilities.isEmpty {
                    OCEmpty("No matching providers", systemImage: "magnifyingglass") {
                        Button("Clear Search") { model.addProviderQuery = "" }.ocButton()
                    }
                }
                ForEach(model.filteredCapabilities) { capability in tile(capability) }
                Button {
                    model.showingAddProvider = false
                    model.openGuidedSetup()
                } label: {
                    Label("On this Gateway", systemImage: "wand.and.stars")
                }
                .ocButton()
                .accessibilityIdentifier("openclaw.models.connect.gateway")
            }
            .navigationTitle("Connect a provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { model.showingAddProvider = false } }
            }
        }
    }

    private func methods(_ capability: Capability) -> String {
        ((capability.apiKeySupported ? ["API key"] : []) + capability.loginOptions.map(\.label)).joined(separator: " · ")
    }

    private func connectWithKey(_ capability: Capability) {
        model.showingAddProvider = false
        model.apiKeyDraft = ""
        model.errorMessage = nil
        model.editingProviderLabel = model.displayName(forProvider: capability.provider)
        model.editingProviderId = capability.provider
    }

    private func signIn(_ capability: Capability, _ option: OpenClawModelsModel.LoginOption) {
        model.showingAddProvider = false
        model.startProviderLogin(providerLabel: model.displayName(forProvider: capability.provider), option: option)
    }

    private func face(_ capability: Capability) -> some View {
        let name = model.displayName(forProvider: capability.provider)
        let line = methods(capability)
        return HStack(spacing: dp(12)) {
            OpenClawProviderTile(name: name)
            VStack(alignment: .leading, spacing: dp(1)) {
                Text(name).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                Text(line.isEmpty ? "No account connection methods are available." : line)
                    .font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(Font.hq(.footnote, weight: .semibold)).foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, dp(14))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
        .contentShape(Rectangle())
    }

    @ViewBuilder private func tile(_ capability: Capability) -> some View {
        let count = (capability.apiKeySupported ? 1 : 0) + capability.loginOptions.count
        if count == 1 {
            Button {
                if let option = capability.loginOptions.first { signIn(capability, option) } else { connectWithKey(capability) }
            } label: { face(capability) }
            .ocPress()
            .accessibilityIdentifier("openclaw.models.connect.\(capability.provider)")
        } else if count > 1 {
            Menu {
                if capability.apiKeySupported {
                    Button("Connect with API key…") { connectWithKey(capability) }
                }
                ForEach(capability.loginOptions) { option in
                    Button { signIn(capability, option) } label: {
                        Text(option.label)
                        if let hint = option.hint, !hint.isEmpty { Text(hint) }
                    }
                }
            } label: { face(capability) }
            .accessibilityIdentifier("openclaw.models.connect.\(capability.provider)")
        } else {
            face(capability).opacity(0.56)
        }
    }
}

// MARK: - Web Search Settings

@MainActor
enum OpenClawWebSearchScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawWebSearchModel(client: client, account: account)
        let page = MorePageController(title: OpenClawPageTitle.search, identifier: "openclaw.websearch.page", OpenClawWebSearchView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        model.host = page

        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: [
            UIAction(title: "Refresh search status", image: UIImage(systemName: "arrow.clockwise")) { [weak model] _ in
                Task { @MainActor in await model?.load() }
            },
            UIAction(title: "Add search providers", image: UIImage(systemName: "puzzlepiece.extension")) { [weak model] _ in
                Task { @MainActor in model?.openPlugins() }
            },
        ]))
        more.accessibilityLabel = "More"
        more.accessibilityIdentifier = "openclaw.websearch.more"
        let refresh = UIBarButtonItem(image: UIImage(systemName: "arrow.clockwise"), primaryAction: UIAction { [weak model] _ in
            Task { @MainActor in await model?.load() }
        })
        refresh.accessibilityLabel = "Refresh"
        refresh.accessibilityIdentifier = "openclaw.websearch.refresh"
        page.navigationItem.rightBarButtonItems = [more, refresh]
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

    struct AgentChoice: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct ModelChoice: Identifiable, Hashable {
        var id: String      // provider/model
        var name: String
    }

    /// How the last search test went, for the Search health row.
    enum TestState: Equatable {
        case untested, running, succeeded, failed
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()
    /// The page, for pushing Plugins from a row.
    @ObservationIgnored weak var host: UIViewController?

    var agentChoices: [AgentChoice] = []
    var modelChoices: [ModelChoice] = []
    /// The agent's own model (`provider/model`), as the gateway resolved it with no model picked here.
    var agentDefaultModelRef: String?
    /// The model the shown route is for (`provider/model`).
    var routeModelRef: String?
    /// The provider whose setup rows show in Provider setup.
    var setupProviderId = ""
    var showsAdvanced = false
    var testState: TestState = .untested
    /// A failed test's reason, shown inside the Search health card.
    var testError: String?
    /// The provider that answered the last test.
    var testedProvider: String?
    /// A failed key save's reason, shown inside the Provider setup card.
    var credentialError: String?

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

    // The shown provider's key (Provider setup)
    var providerCredentialDraft = ""

    // Live test
    var lastStatusPreviewKey = ""
    var testQuery = "OpenClaw documentation"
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

    var setupProvider: ProviderItem? { providers.first(where: { $0.id == setupProviderId }) }

    /// The agent the route is shown for: the one picked here, else the one the gateway resolved.
    var shownAgentId: String {
        let picked = previewAgentId.trimmingCharacters(in: .whitespacesAndNewlines)
        return picked.isEmpty ? resolvedAgentId : picked
    }

    var shownAgentLabel: String {
        let id = shownAgentId
        return agentChoices.first(where: { $0.id == id })?.label ?? (id.isEmpty ? "Default" : id)
    }

    var activeProviderLabel: String {
        guard let id = activeProvider, !id.isEmpty else { return "Automatic" }
        return providers.first(where: { $0.id == id })?.label ?? id
    }

    func pickAgent(_ id: String) async {
        guard id != shownAgentId else { return }
        previewAgentId = id
        previewModelRef = ""
        await load()
    }

    func pickModel(_ ref: String) async {
        guard ref != previewModelRef else { return }
        previewModelRef = ref
        await load()
    }

    /// Plugins, over this page (All provider settings, Add search providers).
    func openPlugins() {
        guard let navigation = host?.navigationController else { return }
        navigation.pushViewController(OpenClawPluginsScreen.make(client: client, account: account), animated: true)
    }

    /// A new chat with the shown agent (and the model picked here). Nothing is sent.
    func testInChat() {
        let agent = shownAgentId
        guard let app = M2Wiring.model, let root = MainTabController.current,
              let bot = app.bots.first(where: { $0.id == agent }) else {
            testError = "Couldn’t open a chat with \(shownAgentLabel) from here. Start one from Bots."
            return
        }
        var start: [String: JSONValue] = [:]
        let split = splitPreviewModel
        if let provider = split.provider, let id = split.id {
            start["model"] = .string(id)
            start["provider"] = .string(provider)
        }
        let chat = start.isEmpty ? app.newChat(for: bot, folder: nil) : app.newChat(for: bot, folder: nil, start: start)
        if root.presentedViewController != nil { root.dismiss(animated: true) }
        root.select(.bots)
        let bots = root.botsViewController
        bots.navigationController?.popToRootViewController(animated: false)
        bots.push(chat)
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

        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            agentChoices = (agentsRes["agents"]?.array ?? []).compactMap { a in
                guard let id = a["id"]?.string, !id.isEmpty, a["kind"]?.string != "system" else { return nil }
                let name = RosterText.trimmed(a["identity"]?["name"]) ?? RosterText.trimmed(a["name"]) ?? id
                return AgentChoice(id: id, label: name)
            }
        }
        var listParams: [String: JSONValue] = [:]
        if let agent = params["agentId"] { listParams["agentId"] = agent }
        if let mRes = try? await client.openClawNativeRequest("models.list", params: .object(listParams), timeout: .seconds(15)) {
            var seen = Set<String>()
            modelChoices = (mRes["models"]?.array ?? []).compactMap { m in
                guard let id = RosterText.trimmed(m["id"] ?? m["name"]) else { return nil }
                var ref = id
                if let p = RosterText.trimmed(m["provider"]), !id.contains("/") { ref = "\(p)/\(id)" }
                guard ref.contains("/"), seen.insert(ref).inserted else { return nil }
                return ModelChoice(id: ref, name: RosterText.trimmed(m["name"]) ?? ref)
            }
        }

        do {
            let res = try await client.openClawNativeRequest("webSearch.status", params: .object(params), timeout: .seconds(15))
            lastStatusPreviewKey = "\(previewAgentId.trimmingCharacters(in: .whitespacesAndNewlines))|\(previewModelRef.trimmingCharacters(in: .whitespacesAndNewlines))"
            enabled = res["enabled"]?.bool ?? true
            activeProvider = RosterText.trimmed(res["provider"])
            resolvedAgentId = RosterText.trimmed(res["agentId"]) ?? ""
            modelRuntimeLabel = RosterText.trimmed(res["model"]?["runtimeLabel"]) ?? RosterText.trimmed(res["model"]?["id"])
            if let provider = RosterText.trimmed(res["model"]?["provider"]), let id = RosterText.trimmed(res["model"]?["id"]) {
                routeModelRef = "\(provider)/\(id)"
            } else {
                routeModelRef = nil
            }
            if split.provider == nil { agentDefaultModelRef = routeModelRef }
            routeKind = res["route"]?["kind"]?.string ?? ""
            routeLabel = res["route"]?["label"]?.string ?? ""
            routeReason = RosterText.trimmed(res["route"]?["reason"])
            routeTestable = res["route"]?["testable"]?.bool ?? false
            testProviderId = RosterText.trimmed(res["testProvider"]?["id"])
            testProviderLabel = RosterText.trimmed(res["testProvider"]?["label"])

            let listed: [ProviderItem] = (res["providers"]?.array ?? []).compactMap { p in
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
            providers = listed.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
            if !providers.contains(where: { $0.id == setupProviderId }) {
                let active = activeProvider ?? RosterText.trimmed(res["route"]?["provider"])
                setupProviderId = providers.first(where: { $0.id == active })?.id
                    ?? providers.first(where: { $0.available && $0.configured })?.id
                    ?? providers.first?.id ?? ""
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
        guard let p = setupProvider, let credPath = p.credentialPath, !credPath.isEmpty else {
            credentialError = "This search provider has no key that can be saved from here."
            return
        }
        let val = providerCredentialDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !val.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; credentialError = nil; defer { busy = false }

        let patchObj = OpenClawWebSearchSupport.nestedPatch(dotPath: credPath, value: .string(val))
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patchObj, note: "webSearch: configure \(p.id) credential", baseHash: configBaseHash)
            providerCredentialDraft = ""
            noticeMessage = "Saved API credential for \(p.label)."
            await load()
        } catch {
            credentialError = OpenClawErrors.message(for: error)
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
            testError = err.message
            testState = .failed
            return
        case .success(let params):
            testing = true
            testState = .running
            testError = nil
            testedProvider = nil
            testLatencyMs = nil
            testResults = []
            testCitations = []
            testContent = nil
            testCached = false
            defer { testing = false }
            do {
                let res = try await client.openClawNativeRequest("webSearch.test", params: params, timeout: .seconds(30))
                testLatencyMs = res["latencyMs"]?.int
                testCached = res["cached"]?.bool ?? false
                testedProvider = RosterText.trimmed(res["provider"])
                if res["status"]?.string == "error" {
                    testError = res["error"]?.string ?? "Web search test failed."
                    testState = .failed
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
                testState = .succeeded
            } catch {
                testError = OpenClawErrors.message(for: error)
                testState = .failed
            }
        }
    }

    /// Results and citations as one list of sources, each link once.
    var testSources: [SearchHit] {
        var seen = Set<String>()
        var out: [SearchHit] = []
        for hit in testResults where seen.insert(hit.url).inserted { out.append(hit) }
        for cit in testCitations where seen.insert(cit.url).inserted {
            out.append(SearchHit(id: "c-\(cit.url)", title: cit.title, url: cit.url, snippet: ""))
        }
        return out
    }
}


// MARK: - Search page

struct OpenClawWebSearchView: View {
    @Bindable var model: OpenClawWebSearchModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage(subtitle: "Search settings apply to all agents. Choose an agent and model to see which provider they use.", actions: {
            if DeviceWord.isMac {
                Button {
                    Task { await model.load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .ocButton(iconOnly: true)
                .disabled(model.loading)
                .accessibilityLabel("Refresh")
            }
        }, content: {
            strip
            OpenClawSearchSettingsCard(model: model, wide: wide)
            OpenClawSearchRouteCard(model: model, wide: wide)
            OpenClawSearchHealthCard(model: model, wide: wide)
            OpenClawSearchSetupCard(model: model, wide: wide)
            OpenClawSearchAdvancedCard(model: model, wide: wide)
        })
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed", "plugins.changed"]) { _ in
            await model.load()
        }
    }

    /// What went wrong or what was saved, then who may change this page.
    @ViewBuilder private var strip: some View {
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        } else if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
        if !model.isAdmin {
            OCNotice("An administrator can change search settings and credentials.", systemImage: "lock")
        }
    }
}

// MARK: Search settings

private struct OpenClawSearchSettingsCard: View {
    @Bindable var model: OpenClawWebSearchModel
    var wide: Bool

    private var enabled: Binding<Bool> {
        Binding(get: { model.enabled }, set: { next in
            guard next != model.enabled else { return }
            Task { await model.setEnabled(next) }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCRows {
                OCToggleRow("Web search", subtitle: "Allow agents to find up-to-date information on the web.", isOn: enabled)
                    .accessibilityIdentifier("openclaw.websearch.enabled")
                OpenClawSettingRow(
                    title: "Search provider",
                    subtitle: "Use the model’s own search when available, then the selected provider.",
                    stacked: !wide
                ) {
                    Menu {
                        OpenClawMenuChoice(title: "Automatic", chosen: (model.activeProvider ?? "").isEmpty) {
                            Task { await model.selectProvider(nil) }
                        }
                        ForEach(model.providers) { provider in
                            OpenClawMenuChoice(title: provider.label, chosen: provider.id == model.activeProvider) {
                                Task { await model.selectProvider(provider.id) }
                            }
                        }
                    } label: {
                        if wide { OCMenuLabel(text: model.activeProviderLabel) } else { OpenClawWideMenuLabel(text: model.activeProviderLabel) }
                    }
                    .accessibilityIdentifier("openclaw.websearch.provider")
                }
            }
            .disabled(!model.isAdmin || model.busy)
        }
    }
}

// MARK: Search for this model

private struct OpenClawSearchRouteCard: View {
    @Bindable var model: OpenClawWebSearchModel
    var wide: Bool

    private var modelLabel: String {
        let picked = model.previewModelRef.trimmingCharacters(in: .whitespacesAndNewlines)
        if picked.isEmpty {
            return model.agentDefaultModelRef.map { "Agent default · \($0)" } ?? "Agent default"
        }
        return model.modelChoices.first(where: { $0.id == picked })?.name ?? picked
    }

    static func routeWords(_ kind: String) -> String {
        switch kind {
        case "native": "Native search"
        case "external": "Check in chat"
        case "managed", "provider": "Provider search"
        case "disabled", "off": "Off"
        case "unavailable": "Unavailable"
        default: kind.isEmpty ? "Unknown" : kind.capitalized
        }
    }

    static func routeTone(_ kind: String) -> OCTone {
        switch kind {
        case "unavailable": .warn
        case "disabled", "off", "external", "": .neutral
        default: .ok
        }
    }

    /// The grey line under the route: the gateway's reason, or a plain sentence for the kind when it sent none.
    private var routeNote: String? {
        if let reason = model.routeReason, !reason.isEmpty { return reason }
        switch model.routeKind {
        case "native": return "The model searches the web itself."
        case "managed", "provider": return "The gateway runs the search with the chosen provider."
        case "external": return "This model's search can only be checked in a chat."
        case "disabled", "off": return "Web search is off for this agent and model."
        case "unavailable": return "No search provider is ready for this agent and model."
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead("Search for this model")
            OCRows {
                OpenClawSettingRow(title: "Agent") {
                    Menu {
                        ForEach(model.agentChoices) { choice in
                            OpenClawMenuChoice(title: choice.label, chosen: choice.id == model.shownAgentId) {
                                Task { await model.pickAgent(choice.id) }
                            }
                        }
                    } label: {
                        OCMenuLabel(text: model.shownAgentLabel)
                    }
                    .disabled(model.agentChoices.count < 2)
                    .accessibilityIdentifier("openclaw.websearch.agent")
                }
                OpenClawSettingRow(title: "Model", subtitle: model.modelRuntimeLabel, stacked: !wide) {
                    Menu {
                        OpenClawMenuChoice(title: model.agentDefaultModelRef.map { "Agent default · \($0)" } ?? "Agent default",
                                           chosen: model.previewModelRef.isEmpty) {
                            Task { await model.pickModel("") }
                        }
                        ForEach(model.modelChoices) { choice in
                            OpenClawMenuChoice(title: choice.name, chosen: choice.id == model.previewModelRef) {
                                Task { await model.pickModel(choice.id) }
                            }
                        }
                    } label: {
                        if wide { OCMenuLabel(text: modelLabel) } else { OpenClawWideMenuLabel(text: modelLabel) }
                    }
                    .accessibilityIdentifier("openclaw.websearch.model")
                }
                OpenClawSettingRow(
                    title: model.routeLabel.isEmpty ? "Search route" : model.routeLabel,
                    subtitle: routeNote,
                    stacked: !wide
                ) {
                    OCChip(Self.routeWords(model.routeKind), tone: Self.routeTone(model.routeKind), dot: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("openclaw.websearch.route")
            }
            .disabled(model.loading)
        }
    }
}

// MARK: Search health

private struct OpenClawSearchHealthCard: View {
    @Bindable var model: OpenClawWebSearchModel
    var wide: Bool

    private var query: String { model.testQuery.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canTest: Bool { model.canRunTest && model.isAdmin && !model.testing && !query.isEmpty }

    private var healthWords: String {
        switch model.testState {
        case .untested: "Not tested"
        case .running: "Searching…"
        case .succeeded: "Search succeeded"
        case .failed: "Search failed"
        }
    }

    private var healthTone: OCTone {
        switch model.testState {
        case .untested, .running: .neutral
        case .succeeded: .ok
        case .failed: .bad
        }
    }

    /// "provider · 420 ms · Cached result", once a search has run.
    private var healthDetail: String? {
        var bits: [String] = []
        if let id = model.testedProvider {
            bits.append(model.providers.first(where: { $0.id == id })?.label ?? id)
        }
        if let ms = model.testLatencyMs { bits.append("\(ms) ms") }
        if model.testCached { bits.append("Cached result") }
        return bits.isEmpty ? nil : bits.joined(separator: " · ")
    }

    private var testTitle: String {
        if model.testing { return "Searching…" }
        if let label = model.testProviderLabel, !label.isEmpty { return "Test \(label)" }
        return "Test search"
    }

    /// Why the test button is off, in plain words.
    private var testNote: String? {
        if !model.isAdmin { return "An administrator can run a test search." }
        if !model.canRunTest { return "This route can't be tested from here. Test it in a chat." }
        if let label = model.testProviderLabel, !label.isEmpty, model.routeKind != "managed" {
            return "Tests fallback provider: \(label)"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead(
                "Search health",
                hint: "Configuration alone does not verify access. Run a search to check the current route."
            ) {
                if wide { refreshButton }
            }
            if !wide { refreshButton.padding(.horizontal, dp(OCLook.on ? 2 : 16)) }
            OCRows {
                OpenClawSettingRow(title: "Search health", subtitle: healthDetail) {
                    OCChip(healthWords, tone: healthTone, dot: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("openclaw.websearch.health")
                OpenClawSettingRow(title: "Search query", stacked: !wide) {
                    TextField("What would you like to find?", text: $model.testQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .onSubmit { if canTest { Task { await model.runTest() } } }
                        .ocField()
                        .frame(maxWidth: wide ? dp(260) : .infinity)
                        .accessibilityIdentifier("openclaw.websearch.query")
                }
                OpenClawSettingRow(title: "Test search", subtitle: testNote, stacked: !wide) {
                    Button(testTitle) { Task { await model.runTest() } }
                        .ocButton(.primary)
                        .disabled(!canTest)
                        .accessibilityIdentifier("openclaw.websearch.test")
                }
                OpenClawSettingRow(
                    title: "Test in chat",
                    subtitle: "Open a new chat with this agent and model selected. Nothing is sent automatically.",
                    stacked: !wide
                ) {
                    Button("Test in chat") { model.testInChat() }
                        .ocButton()
                        .accessibilityIdentifier("openclaw.websearch.testinchat")
                }
                if let err = model.testError { OpenClawInlineError(text: err) }
                if model.testState == .succeeded { results }
            }
        }
    }

    private var refreshButton: some View {
        Button("Refresh search status") { Task { await model.load() } }
            .ocButton()
            .disabled(model.loading)
            .accessibilityIdentifier("openclaw.websearch.refreshstatus")
    }

    @ViewBuilder private var results: some View {
        if let answer = model.testContent, !answer.isEmpty {
            VStack(alignment: .leading, spacing: dp(6)) {
                OCLabel("Answer")
                Text(answer).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if model.testSources.isEmpty {
            if (model.testContent ?? "").isEmpty {
                Text("The provider returned no results for this query.")
                    .font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(12))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(alignment: .leading, spacing: dp(10)) {
                OCLabel("Sources", count: model.testSources.count)
                ForEach(model.testSources) { hit in source(hit) }
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func source(_ hit: OpenClawWebSearchModel.SearchHit) -> some View {
        Button { model.openExternalURL(hit.url) } label: {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(hit.title).font(Font.hq(.footnote, weight: .semibold)).foregroundStyle(OCColor.accentText)
                    .multilineTextAlignment(.leading)
                Text(hit.url).font(OCLook.mono).foregroundStyle(Color.hqLabel2).lineLimit(1).truncationMode(.middle)
                if !hit.snippet.isEmpty {
                    Text(hit.snippet).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2).lineLimit(3)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityHint("Opens the page")
    }
}

// MARK: Provider setup

private struct OpenClawSearchSetupCard: View {
    @Bindable var model: OpenClawWebSearchModel
    var wide: Bool

    private typealias Provider = OpenClawWebSearchModel.ProviderItem

    static func stateWords(_ provider: OpenClawWebSearchModel.ProviderItem) -> String {
        if !provider.installed { return "Install plugin to use" }
        if !provider.available { return "Enable plugin to use" }
        return provider.configured ? "Configured" : "Needs setup"
    }

    static func stateTone(_ provider: OpenClawWebSearchModel.ProviderItem) -> OCTone {
        if !provider.installed || !provider.available { return .neutral }
        return provider.configured ? .ok : .warn
    }

    static func sourceWords(_ provider: OpenClawWebSearchModel.ProviderItem) -> String {
        switch provider.credentialSource {
        case "config": "Saved credential"
        case "secretRef": "Secret reference"
        case "env": "Gateway environment"
        case "auth-profile": "Connected account"
        case "none": provider.requiresCredential ? "Credential missing" : "No separate API key required"
        case "missing": "Credential missing"
        default: provider.credentialSource
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead(
                "Provider setup",
                hint: "Configure a provider for OpenClaw web search. External harnesses may also supply their own search tools.")
            OCRows {
                if model.providers.isEmpty {
                    OCEmpty(model.loading ? "Loading search providers…" : "No search providers yet",
                            message: model.loading ? nil : "Install a search plugin to add one.")
                } else {
                    pickerRow
                    if let provider = model.setupProvider { rows(provider) }
                }
                OpenClawSettingRow(
                    title: "Add search providers",
                    subtitle: "Install a search plugin, or configure a custom endpoint with a compatible provider.",
                    stacked: !wide
                ) {
                    Button("Plugins") { model.openPlugins() }
                        .ocButton()
                        .accessibilityLabel("Add search providers")
                        .accessibilityIdentifier("openclaw.websearch.addproviders")
                }
            }
        }
    }

    private var pickerRow: some View {
        OpenClawSettingRow(title: "Configure provider", subtitle: model.setupProvider?.hint, stacked: !wide) {
            Menu {
                ForEach(model.providers) { provider in
                    Button {
                        guard provider.id != model.setupProviderId else { return }
                        model.setupProviderId = provider.id
                        model.providerCredentialDraft = ""
                        model.credentialError = nil
                    } label: {
                        if provider.id == model.setupProviderId {
                            Label("\(provider.label) · \(Self.stateWords(provider))", systemImage: "checkmark")
                        } else {
                            Text("\(provider.label) · \(Self.stateWords(provider))")
                        }
                    }
                }
            } label: {
                OCMenuLabel(text: model.setupProvider?.label ?? "Choose a provider")
            }
            .accessibilityIdentifier("openclaw.websearch.setup.provider")
        }
    }

    @ViewBuilder private func rows(_ provider: Provider) -> some View {
        OpenClawSettingRow(title: "Configuration", subtitle: Self.sourceWords(provider)) {
            OCChip(Self.stateWords(provider), tone: Self.stateTone(provider), dot: true)
        }
        .accessibilityElement(children: .combine)
        if provider.credentialPath != nil {
            OpenClawSettingRow(title: "\(provider.label) API key", subtitle: "Saved on the gateway. Never shown again.", stacked: true) {
                HStack(spacing: dp(8)) {
                    SecureField(provider.configured ? "Enter a new key" : "Enter API key", text: $model.providerCredentialDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await model.saveProviderCredential() } }
                        .ocField(mono: true)
                        .accessibilityIdentifier("openclaw.websearch.setup.key")
                    Button(model.busy ? "Saving…" : "Save") { Task { await model.saveProviderCredential() } }
                        .ocButton(.primary)
                        .disabled(model.busy || model.providerCredentialDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("openclaw.websearch.setup.save")
                }
            }
            .disabled(!model.isAdmin)
            if let err = model.credentialError { OpenClawInlineError(text: err) }
        }
        if provider.pluginId != nil {
            OpenClawSettingRow(
                title: "All provider settings",
                subtitle: "Open the plugin's complete configuration and access controls.",
                stacked: !wide
            ) {
                Button("Settings") { model.openPlugins() }
                    .ocButton()
                    .accessibilityLabel("All provider settings")
                    .accessibilityIdentifier("openclaw.websearch.setup.settings")
            }
        }
        if provider.signupUrl != nil || provider.docsUrl != nil {
            OpenClawSettingRow(title: "Provider documentation", stacked: !wide) {
                HStack(spacing: dp(8)) {
                    if let signup = provider.signupUrl {
                        Button("Get API key") { model.openExternalURL(signup) }
                            .ocButton()
                    }
                    if let docs = provider.docsUrl {
                        Button("Learn more") { model.openExternalURL(docs) }
                            .ocButton(.ghost)
                    }
                }
            }
        }
    }
}

// MARK: Advanced search settings

private struct OpenClawSearchAdvancedCard: View {
    @Bindable var model: OpenClawWebSearchModel
    var wide: Bool

    var body: some View {
        OCFold("Advanced search settings", isOpen: $model.showsAdvanced) {
            VStack(alignment: .leading, spacing: 0) {
                number("Max results", text: $model.maxResultsDraft, id: "maxresults")
                OCDivider()
                number("Timeout seconds", text: $model.timeoutSecondsDraft, id: "timeout")
                OCDivider()
                number("Cache TTL minutes", text: $model.cacheTtlMinutesDraft, id: "cachettl")
                OCDivider()
                HStack(spacing: dp(10)) {
                    Text("Blank = default").font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button(model.busy ? "Saving…" : "Save search options") { Task { await model.saveAdvancedSearchOptions() } }
                        .ocButton(.primary)
                        .disabled(model.busy)
                        .accessibilityIdentifier("openclaw.websearch.advanced.save")
                }
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(10))
            }
            .disabled(!model.isAdmin)
        }
        .accessibilityIdentifier("openclaw.websearch.advanced")
    }

    private func number(_ title: String, text: Binding<String>, id: String) -> some View {
        OpenClawSettingRow(title: title) {
            TextField("Default", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .ocField(mono: true)
                .frame(width: dp(wide ? 140 : 110))
                .accessibilityLabel(title)
                .accessibilityIdentifier("openclaw.websearch.advanced.\(id)")
        }
    }
}
