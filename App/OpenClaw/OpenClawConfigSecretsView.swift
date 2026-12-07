// OpenClaw-native Gateway Config (`config.get`/`config.apply` with `baseHash`), Secrets & Env (`secrets.store.*`),
// and Exec Approvals Policy (`exec.approvals.get`/`set` with `baseHash`).

import Observation
import SwiftUI
import UIKit

// MARK: - Gateway Config

@MainActor
enum OpenClawConfigScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawConfigModel(client: client, account: account)
        let page = MorePageController(title: "Gateway Config", identifier: "openclaw.config.page", OpenClawConfigView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawConfigModel {
    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var path = ""
    var valid = true
    var exists = false
    var baseHash: String?
    var rawText = ""
    var originalText = ""
    var issues: [String] = []
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var isDirty: Bool { rawText != originalText }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.call("config.get", .object([:]), timeout: .seconds(15))
            path = res["path"]?.string ?? ""
            valid = res["valid"]?.bool ?? true
            exists = res["exists"]?.bool ?? false
            baseHash = res["hash"]?.string ?? res["configRevisionHash"]?.string
            if let raw = res["raw"]?.string {
                rawText = raw
            } else if let cfg = res["config"] ?? res["parsed"], let data = try? cfg.encoded(),
                      let pretty = Self.prettyJSON(data) {
                rawText = pretty
            } else {
                rawText = "{}\n"
            }
            originalText = rawText
            issues = (res["issues"]?.array ?? []).compactMap { item in
                item["message"]?.string ?? item.string
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func save(apply: Bool) async {
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }
        var params: [String: JSONValue] = ["raw": .string(rawText)]
        if let baseHash, !baseHash.isEmpty { params["baseHash"] = .string(baseHash) }
        do {
            let method = apply ? "config.apply" : "config.set"
            let res = try await client.call(method, .object(params), timeout: .seconds(25))
            if let newHash = res["hash"]?.string { baseHash = newHash }
            originalText = rawText
            noticeMessage = apply ? "Configuration saved and applied." : "Configuration saved."
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func prettyJSON(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let out = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(decoding: out, as: UTF8.self)
    }
}

struct OpenClawConfigView: View {
    @Bindable var model: OpenClawConfigModel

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
                if !model.path.isEmpty {
                    LabeledContent("File") {
                        Text(model.path)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                LabeledContent("Status") {
                    Text(model.valid ? "Valid" : "Has Issues")
                        .font(Font.hq(.body))
                        .foregroundStyle(model.valid ? Color.hqGreen : Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("OpenClaw Configuration") }
            }

            if !model.issues.isEmpty {
                Section {
                    ForEach(model.issues, id: \.self) { issue in
                        Text(issue).font(Font.hq(.footnote)).foregroundStyle(Color.hqOrange)
                    }
                } header: {
                    HQSectionLabel { Text("Validation Issues") }
                }
            }

            Section {
                TextEditor(text: $model.rawText)
                    .font(Font.hqSystem(.footnote, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                    .frame(minHeight: 320)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            } header: {
                HQSectionLabel { Text("JSON5 Config") }
            } footer: {
                Text("Sensitive values are redacted by the gateway. Saving sends the current config revision hash to prevent overwriting concurrent changes.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }

            Section {
                Button(model.saving ? "Applying…" : "Save & Apply Config") {
                    Task { await model.save(apply: true) }
                }
                .disabled(!model.isDirty || model.saving || model.loading)

                if model.isDirty {
                    Button("Revert Unsaved Changes", role: .destructive) {
                        model.rawText = model.originalText
                    }
                    .disabled(model.saving)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
    }
}

// MARK: - Secrets & Environment

@MainActor
enum OpenClawSecretsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawSecretsModel(client: client, account: account)
        let page = MorePageController(title: "Secrets & Env", identifier: "openclaw.secrets.page", OpenClawSecretsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSecretsModel {
    struct Entry: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var kind: String // "secret" or "env"
        var value: String?
        var allowedHosts: [String]
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var entries: [Entry] = []
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    var showingAdd = false
    var draftName = ""
    var draftValue = ""
    var draftKind = "secret"

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.call("secrets.store.list", .object([:]), timeout: .seconds(15))
            entries = (res["entries"]?.array ?? []).compactMap { e in
                guard let name = e["name"]?.string, !name.isEmpty else { return nil }
                return Entry(
                    name: name,
                    kind: e["kind"]?.string ?? "secret",
                    value: e["value"]?.string,
                    allowedHosts: e["allowedHosts"]?.array?.compactMap(\.string) ?? []
                )
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func saveEntry() async {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !draftValue.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("secrets.store.set", .object([
                "name": .string(name),
                "value": .string(draftValue),
                "kind": .string(draftKind),
            ]), timeout: .seconds(15))
            showingAdd = false
            draftName = ""
            draftValue = ""
            noticeMessage = "Saved \(name)."
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func deleteEntry(_ entry: Entry) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("secrets.store.delete", .object(["name": .string(entry.name)]), timeout: .seconds(15))
            noticeMessage = "Deleted \(entry.name)."
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func reloadSecrets() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("secrets.reload", .object([:]), timeout: .seconds(15))
            noticeMessage = "Secrets reloaded on OpenClaw gateway."
            await load()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct OpenClawSecretsView: View {
    @Bindable var model: OpenClawSecretsModel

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
                if model.loading && model.entries.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading secrets…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else if model.entries.isEmpty {
                    Text("No secrets or environment variables stored yet.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.entries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name)
                                    .font(Font.hqSystem(.footnote, design: .monospaced).weight(.medium))
                                    .foregroundStyle(Color.hqLabel)
                                if entry.kind == "env", let val = entry.value {
                                    Text(val)
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(1)
                                } else {
                                    Text(entry.allowedHosts.isEmpty ? "Secret (redacted)" : "Secret · hosts: \(entry.allowedHosts.joined(separator: ", "))")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                            }
                            Spacer()
                            Button("Delete", role: .destructive) {
                                Task { await model.deleteEntry(entry) }
                            }
                            .font(Font.hq(.caption))
                            .disabled(model.busy)
                        }
                    }
                }
            } header: {
                HQSectionLabel { Text("Stored Secrets & Environment (\(model.entries.count))") }
            }

            Section {
                Button("Add Secret or Env Variable…") {
                    model.draftName = ""
                    model.draftValue = ""
                    model.draftKind = "secret"
                    model.showingAdd = true
                }
                Button(model.busy ? "Reloading…" : "Reload Secrets on Gateway") {
                    Task { await model.reloadSecrets() }
                }
                .disabled(model.busy)
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(isPresented: $model.showingAdd) {
            NavigationStack {
                Form {
                    Section {
                        HQSegmentedPicker("Kind", options: [("Secret", "secret"), ("Env Var", "env")], selection: $model.draftKind)
                            .labelsHidden()
                        TextField("KEY_NAME", text: $model.draftName)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.characters)
                        if model.draftKind == "secret" {
                            SecureField("Value", text: $model.draftValue)
                                .font(Font.hqSystem(.body, design: .monospaced))
                        } else {
                            TextField("Value", text: $model.draftValue)
                                .font(Font.hqSystem(.body, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                    } header: {
                        HQSectionLabel { Text("New Entry") }
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Add Secret / Env")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingAdd = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await model.saveEntry() } }
                            .disabled(model.draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.draftValue.isEmpty || model.busy)
                    }
                }
            }
        }
    }
}

// MARK: - Exec Approvals Policy

@MainActor
enum OpenClawExecApprovalsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawExecApprovalsModel(client: client, account: account)
        let page = MorePageController(title: "Exec Approvals", identifier: "openclaw.approvals.page", OpenClawExecApprovalsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawExecApprovalsModel {
    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var path = ""
    var exists = false
    var baseHash: String?
    var fileObject: [String: JSONValue] = ["version": .number(1)]
    var security = "allowlist"
    var ask = "on-miss"
    var askFallback = "deny"
    var autoAllowSkills = false
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.call("exec.approvals.get", .object([:]), timeout: .seconds(15))
            path = res["path"]?.string ?? ""
            exists = res["exists"]?.bool ?? false
            baseHash = res["hash"]?.string
            fileObject = res["file"]?.object ?? ["version": .number(1)]
            let defaults = res["resolvedDefaults"]?.object ?? fileObject["defaults"]?.object ?? [:]
            security = defaults["security"]?.string ?? "allowlist"
            ask = defaults["ask"]?.string ?? "on-miss"
            askFallback = defaults["askFallback"]?.string ?? "deny"
            autoAllowSkills = defaults["autoAllowSkills"]?.bool ?? false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func save() async {
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }
        var updatedFile = fileObject
        if updatedFile["version"] == nil { updatedFile["version"] = .number(1) }
        updatedFile["defaults"] = .object([
            "security": .string(security),
            "ask": .string(ask),
            "askFallback": .string(askFallback),
            "autoAllowSkills": .bool(autoAllowSkills),
        ])
        var params: [String: JSONValue] = ["file": .object(updatedFile)]
        if exists, let baseHash, !baseHash.isEmpty {
            params["baseHash"] = .string(baseHash)
        }
        do {
            let res = try await client.call("exec.approvals.set", .object(params), timeout: .seconds(15))
            baseHash = res["hash"]?.string ?? baseHash
            exists = true
            noticeMessage = "Exec approval policy saved."
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct OpenClawExecApprovalsView: View {
    @Bindable var model: OpenClawExecApprovalsModel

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
                Picker("Security Mode", selection: $model.security) {
                    Text("Deny").tag("deny")
                    Text("Allowlist").tag("allowlist")
                    Text("Full").tag("full")
                }
                .font(Font.hq(.body))

                Picker("Prompt Mode", selection: $model.ask) {
                    Text("Off").tag("off")
                    Text("On Miss").tag("on-miss")
                    Text("Always").tag("always")
                }
                .font(Font.hq(.body))

                Picker("Fallback When Unattended", selection: $model.askFallback) {
                    Text("Deny").tag("deny")
                    Text("Allowlist").tag("allowlist")
                    Text("Full").tag("full")
                }
                .font(Font.hq(.body))

                Toggle("Auto-Allow Skill Binaries", isOn: $model.autoAllowSkills)
                    .font(Font.hq(.body))
            } header: {
                HQSectionLabel { Text("Default Command Execution Policy") }
            } footer: {
                Text("Controls how OpenClaw prompts before running shell commands on the gateway or companion nodes.")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }

            Section {
                Button(model.saving ? "Saving…" : "Save Approval Policy") {
                    Task { await model.save() }
                }
                .disabled(model.saving || model.loading)
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
    }
}
