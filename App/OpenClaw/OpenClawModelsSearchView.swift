// OpenClaw-native Model Providers & Setup (`models.authStatus`, `models.authSetApiKey`, `models.authLogout`,
// `models.probe`, `wizard.*`) and Web Search Settings (`webSearch.status`, `webSearch.test`, `config.patch`).
// Shared `OpenClawWizardModel` & `OpenClawWizardSheet` live in `App/OpenClaw/Shared/OpenClawWizard.swift`.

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
        var apiKeySupported: Bool
        var plan: String?
        var usageSummary: String?
        var windows: [UsageWindow]
        var profiles: [ProfileRow]
    }

    struct ProbeOutcome: Hashable {
        var status: String
        var latencyMs: Int?
        var error: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var providers: [ProviderRow] = []
    var probeByProvider: [String: ProbeOutcome] = [:]
    var loading = false
    var busyProvider: String?
    var errorMessage: String?
    var noticeMessage: String?

    // API key sheet
    var editingProvider: ProviderRow?
    var apiKeyDraft = ""
    // Setup wizard
    var wizardModel: OpenClawWizardModel?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load(refresh: Bool) async {
        loading = true; errorMessage = nil; defer { loading = false }
        do {
            let res = try await client.call("models.authStatus", .object(["refresh": .bool(refresh)]), timeout: .seconds(20))
            let capMap: [String: Bool] = Dictionary(
                (res["providerCapabilities"]?.array ?? []).compactMap { c -> (String, Bool)? in
                    guard let p = c["provider"]?.string else { return nil }
                    return (p, c["apiKeySupported"]?.bool ?? true)
                },
                uniquingKeysWith: { first, _ in first }
            )
            providers = (res["providers"]?.array ?? []).compactMap { p in
                guard let id = p["provider"]?.string, !id.isEmpty else { return nil }
                let profs: [ProfileRow] = (p["profiles"]?.array ?? []).compactMap { pr in
                    guard let pid = pr["profileId"]?.string else { return nil }
                    return ProfileRow(
                        id: pid,
                        type: pr["type"]?.string ?? "api_key",
                        status: pr["status"]?.string ?? "ok",
                        source: pr["source"]?.string ?? "config",
                        email: pr["email"]?.string,
                        displayName: pr["displayName"]?.string,
                        expiryLabel: pr["expiry"]?["label"]?.string,
                        logoutSupported: pr["logoutSupported"]?.bool ?? false
                    )
                }
                let wins: [UsageWindow] = (p["usage"]?["windows"]?.array ?? []).enumerated().compactMap { idx, w in
                    guard let label = w["label"]?.string, let pct = w["usedPercent"]?.double else { return nil }
                    return UsageWindow(id: "\(idx)-\(label)", label: label, usedPercent: pct)
                }
                let keySrc = p["apiKey"]?["envVar"]?.string ?? p["apiKey"]?["source"]?.string
                return ProviderRow(
                    id: id,
                    displayName: p["displayName"]?.string ?? id.capitalized,
                    status: p["status"]?.string ?? "missing",
                    expiryLabel: p["expiry"]?["label"]?.string,
                    apiKeySource: keySrc,
                    apiKeySupported: capMap[id] ?? true,
                    plan: p["usage"]?["plan"]?.string,
                    usageSummary: p["usage"]?["summary"]?.string,
                    windows: wins,
                    profiles: profs
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func probe(_ provider: ProviderRow) async {
        busyProvider = provider.id; errorMessage = nil; noticeMessage = nil; defer { busyProvider = nil }
        do {
            let res = try await client.call("models.probe", .object([
                "provider": .string(provider.id),
                "timeoutMs": .number(15000),
            ]), timeout: .seconds(25))
            probeByProvider[provider.id] = ProbeOutcome(
                status: res["status"]?.string ?? "unknown",
                latencyMs: res["latencyMs"]?.int,
                error: res["error"]?.string
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveApiKey(for provider: ProviderRow, key: String) async {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busyProvider = provider.id; errorMessage = nil; noticeMessage = nil; defer { busyProvider = nil }
        do {
            _ = try await client.call("models.authSetApiKey", .object([
                "provider": .string(provider.id),
                "apiKey": .string(trimmed),
            ]), timeout: .seconds(20))
            editingProvider = nil
            apiKeyDraft = ""
            noticeMessage = "Saved API key for \(provider.displayName)."
            await load(refresh: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func logout(provider: ProviderRow, profileId: String? = nil) async {
        busyProvider = provider.id; errorMessage = nil; noticeMessage = nil; defer { busyProvider = nil }
        var params: [String: JSONValue] = ["provider": .string(provider.id)]
        if let profileId {
            params["profileIds"] = .array([.string(profileId)])
        } else {
            params["credentialType"] = .string("api_key")
        }
        do {
            _ = try await client.call("models.authLogout", .object(params), timeout: .seconds(20))
            noticeMessage = "Signed out of \(provider.displayName)."
            await load(refresh: true)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawModelsView: View {
    @Bindable var model: OpenClawModelsModel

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
                Button {
                    model.wizardModel = OpenClawWizardModel(client: model.client, flow: "setup")
                } label: {
                    Label("Run Guided Model Setup Wizard…", systemImage: "wand.and.stars")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqTint)
                }
            } header: {
                HQSectionLabel { Text("Quick Setup") }
            }

            Section {
                if model.loading && model.providers.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading model providers…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else if model.providers.isEmpty {
                    Text("No model providers reported by this OpenClaw gateway.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.providers) { p in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.displayName)
                                        .font(Font.hq(.body).weight(.medium))
                                        .foregroundStyle(Color.hqLabel)
                                    if let plan = p.plan, !plan.isEmpty {
                                        Text(plan).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                Spacer()
                                statusLabel(p.status)
                            }

                            if let keySrc = p.apiKeySource, !keySrc.isEmpty {
                                Text("Key source: \(keySrc)")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            if let summary = p.usageSummary, !summary.isEmpty {
                                Text(summary).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                            ForEach(p.windows) { w in
                                HStack {
                                    Text(w.label).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    Spacer()
                                    Text("\(Int(w.usedPercent.rounded()))% used")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(w.usedPercent >= 90 ? Color.hqOrange : Color.hqLabel2)
                                }
                            }
                            ForEach(p.profiles) { prof in
                                HStack(spacing: 8) {
                                    Text(prof.email ?? prof.displayName ?? prof.id)
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(prof.type)
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel3)
                                    if prof.logoutSupported {
                                        Button("Sign Out", role: .destructive) {
                                            Task { await model.logout(provider: p, profileId: prof.id) }
                                        }
                                        .font(Font.hq(.caption))
                                        .disabled(model.busyProvider != nil)
                                    }
                                }
                            }
                            if let probe = model.probeByProvider[p.id] {
                                let ms = probe.latencyMs.map { " (\($0) ms)" } ?? ""
                                Text("Probe: \(probe.status)\(ms)" + (probe.error.map { " — \($0)" } ?? ""))
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(probe.status == "ok" ? Color.hqGreen : Color.hqRed)
                            }

                            HStack(spacing: 12) {
                                if p.apiKeySupported {
                                    Button("Set API Key…") {
                                        model.apiKeyDraft = ""
                                        model.editingProvider = p
                                    }
                                    .font(Font.hq(.caption))
                                    .disabled(model.busyProvider != nil)
                                }
                                Button(model.busyProvider == p.id ? "Probing…" : "Test Probe") {
                                    Task { await model.probe(p) }
                                }
                                .font(Font.hq(.caption))
                                .disabled(model.busyProvider != nil)
                                if p.apiKeySource != nil {
                                    Button("Remove Key", role: .destructive) {
                                        Task { await model.logout(provider: p) }
                                    }
                                    .font(Font.hq(.caption))
                                    .disabled(model.busyProvider != nil)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            } header: {
                HQSectionLabel { Text("Providers (\(model.providers.count))") }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load(refresh: true) }
        .sheet(item: $model.editingProvider) { provider in
            NavigationStack {
                Form {
                    Section {
                        SecureField("API Key", text: $model.apiKeyDraft)
                            .font(Font.hq(.body))
                    } header: {
                        HQSectionLabel { Text("\(provider.displayName) API Key") }
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Set API Key")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.editingProvider = nil } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task { await model.saveApiKey(for: provider, key: model.apiKeyDraft) }
                        }
                        .disabled(model.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyProvider != nil)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { model.wizardModel != nil }, set: { if !$0 { model.wizardModel = nil } })) {
            if let wm = model.wizardModel {
                OpenClawWizardSheet(model: wm) {
                    model.wizardModel = nil
                    Task { await model.load(refresh: true) }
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
        var label: String
        var hint: String
        var configured: Bool
        var available: Bool
        var credentialSource: String
    }

    struct SearchHit: Identifiable, Hashable {
        var id: String
        var title: String
        var url: String
        var snippet: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var enabled = true
    var activeProvider: String?
    var routeLabel = ""
    var routeKind = ""
    var routeReason: String?
    var providers: [ProviderItem] = []
    var testQuery = "OpenClaw gateway latest release"
    var testLatencyMs: Int?
    var testResults: [SearchHit] = []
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

    func load() async {
        loading = true; errorMessage = nil; defer { loading = false }
        do {
            let res = try await client.call("webSearch.status", .object([:]), timeout: .seconds(15))
            enabled = res["enabled"]?.bool ?? true
            activeProvider = res["provider"]?.string
            routeKind = res["route"]?["kind"]?.string ?? ""
            routeLabel = res["route"]?["label"]?.string ?? ""
            routeReason = res["route"]?["reason"]?.string
            providers = (res["providers"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return ProviderItem(
                    id: id,
                    label: p["label"]?.string ?? id.capitalized,
                    hint: p["hint"]?.string ?? "",
                    configured: p["configured"]?.bool ?? false,
                    available: p["available"]?.bool ?? false,
                    credentialSource: p["credentialSource"]?.string ?? "none"
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func selectProvider(_ providerId: String?) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let cfg = try await client.call("config.get", .object([:]), timeout: .seconds(15))
            let baseHash = cfg["hash"]?.string
            let patchObj: [String: JSONValue] = [
                "tools": .object([
                    "web": .object([
                        "search": .object([
                            "provider": providerId.map { .string($0) } ?? .null,
                        ]),
                    ]),
                ]),
            ]
            let raw = String(decoding: try JSONValue.object(patchObj).encoded(), as: UTF8.self)
            var params: [String: JSONValue] = ["raw": .string(raw)]
            if let baseHash, !baseHash.isEmpty { params["baseHash"] = .string(baseHash) }
            _ = try await client.call("config.patch", .object(params), timeout: .seconds(20))
            noticeMessage = "Updated search provider to \(providerId ?? "Automatic")."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runTest() async {
        let q = testQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        testing = true; errorMessage = nil; testResults = []; testContent = nil; defer { testing = false }
        var params: [String: JSONValue] = ["query": .string(q)]
        if let activeProvider, !activeProvider.isEmpty { params["providerId"] = .string(activeProvider) }
        do {
            let res = try await client.call("webSearch.test", .object(params), timeout: .seconds(25))
            testLatencyMs = res["latencyMs"]?.int
            if res["status"]?.string == "error" {
                errorMessage = res["error"]?.string ?? "Web search test failed."
                return
            }
            testContent = res["content"]?.string
            testResults = (res["results"]?.array ?? []).enumerated().compactMap { idx, r in
                guard let title = r["title"]?.string, let url = r["url"]?.string else { return nil }
                return SearchHit(id: "\(idx)-\(url)", title: title, url: url, snippet: r["snippet"]?.string ?? "")
            }
            noticeMessage = "Search test succeeded" + (testLatencyMs.map { " (\($0) ms)." } ?? ".")
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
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
                LabeledContent("Active Route") {
                    Text(model.routeLabel.isEmpty ? (model.enabled ? "Automatic" : "Disabled") : model.routeLabel)
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqLabel2)
                }
                if let reason = model.routeReason, !reason.isEmpty {
                    Text(reason).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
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
                .disabled(model.busy)

                ForEach(model.providers) { p in
                    Button {
                        Task { await model.selectProvider(p.id) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                Text(p.configured ? "Configured (\(p.credentialSource))" : "Not configured")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(p.configured ? Color.hqGreen : Color.hqLabel3)
                            }
                            Spacer()
                            if model.activeProvider == p.id {
                                Image(systemName: "checkmark").foregroundStyle(Color.hqTint)
                            }
                        }
                    }
                    .disabled(model.busy)
                }
            } header: {
                HQSectionLabel { Text("Search Providers") }
            }

            Section {
                TextField("Test query", text: $model.testQuery)
                    .font(Font.hq(.body))
                Button(model.testing ? "Testing…" : "Run Live Search Test") {
                    Task { await model.runTest() }
                }
                .disabled(model.testing || model.testQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let content = model.testContent, !content.isEmpty {
                    Text(content).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                }
                ForEach(model.testResults) { hit in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(hit.title).font(Font.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqLabel)
                        Text(hit.url).font(Font.hq(.caption)).foregroundStyle(Color.hqTint).lineLimit(1)
                        if !hit.snippet.isEmpty {
                            Text(hit.snippet).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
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
    }
}
