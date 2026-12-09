// Detail, Configuration/Credentials, Bundled Skills Reader (`plugins.skills.read`), Catalog Detail,
// and Capability Consent sheets for OpenClaw Plugins Hub.

import SwiftUI

struct OpenClawPluginInspectionSheet: View {
    @Bindable var model: OpenClawPluginsModel
    let info: OpenClawPluginsModel.PluginInspection
    @Environment(\.dismiss) private var dismiss

    @State private var sheetTab = 0 // 0 Overview, 1 Config & Credentials
    @State private var configJSONText = "{}"
    @State private var configBaseHash: String?
    @State private var configStatusNote: String?
    @State private var configError: String?
    @State private var savingConfig = false
    @State private var credentialDetails: [String: String] = [:]
    @State private var readingSkillName: String?
    @State private var readingSkillFiles: [(path: String, content: String)] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Section", selection: $sheetTab) {
                        Text("Overview").tag(0)
                        Text("Configuration").tag(1)
                    }
                    .pickerStyle(.segmented)
                }

                if sheetTab == 0 {
                    Section("Overview") {
                        if let v = info.version { LabeledContent("Version", value: v) }
                        if let trust = info.trustDisposition { LabeledContent("Trust", value: trust) }
                        if !info.description.isEmpty {
                            Text(info.description).font(Font.hq(.footnote))
                        }
                        ForEach(info.trustReasons, id: \.self) { r in
                            Text("• \(r)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        if let unavail = info.unavailableSummary {
                            Label("Unavailable: \(unavail)", systemImage: "exclamationmark.triangle")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqOrange)
                        }
                    }

                    if !info.tools.isEmpty {
                        Section("Tools (\(info.tools.count))") {
                            Text(info.tools.joined(separator: ", ")).font(Font.hq(.footnote))
                        }
                    }
                    if !info.providers.isEmpty {
                        Section("Providers") {
                            Text(info.providers.joined(separator: ", ")).font(Font.hq(.footnote))
                        }
                    }
                    if !info.channels.isEmpty {
                        Section("Channels") {
                            Text(info.channels.joined(separator: ", ")).font(Font.hq(.footnote))
                        }
                    }
                    if !info.skills.isEmpty {
                        Section("Bundled Skills (\(info.skills.count))") {
                            ForEach(info.skills, id: \.self) { skillName in
                                Button {
                                    Task { await readBundledSkill(skillName) }
                                } label: {
                                    HStack {
                                        Text(skillName).font(Font.hq(.footnote))
                                        Spacer()
                                        Text("Read").font(Font.hq(.caption)).foregroundStyle(Color.hqTint)
                                    }
                                }
                            }
                        }
                    }
                    if !info.mcpServers.isEmpty || !info.mcpAuthNotes.isEmpty {
                        Section("MCP Servers") {
                            if !info.mcpServers.isEmpty {
                                Text(info.mcpServers.joined(separator: ", ")).font(Font.hq(.footnote))
                            }
                            ForEach(info.mcpAuthNotes, id: \.self) { note in
                                Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                    }
                    if let readme = info.readme, !readme.isEmpty {
                        Section("README") {
                            Text(LocalizedStringKey(readme))
                                .font(Font.hq(.footnote))
                                .textSelection(.enabled)
                        }
                    }
                } else {
                    if let note = configStatusNote {
                        Section { Label(note, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen) }
                    }
                    if let err = configError {
                        Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
                    }

                    if !info.credentials.isEmpty {
                        Section("Plugin Credentials (`plugins.credentials.inspect`)") {
                            ForEach(info.credentials) { cred in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(cred.label).font(Font.hq(.subheadline).weight(.medium))
                                        Spacer()
                                        Text(cred.status)
                                            .font(Font.hq(.caption))
                                            .foregroundStyle(cred.status == "configured" ? Color.hqGreen : Color.hqOrange)
                                    }
                                    if !cred.envVars.isEmpty {
                                        Text("Env: \(cred.envVars.joined(separator: ", "))")
                                            .font(Font.hqSystem(.caption2, design: .monospaced))
                                            .foregroundStyle(Color.hqLabel2)
                                    }
                                    if let detail = credentialDetails[cred.id] {
                                        Text(detail).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                                    }
                                    if model.isAdmin, configBaseHash != nil {
                                        Button("Inspect Credential Source") {
                                            Task { await inspectCredential(cred) }
                                        }
                                        .font(Font.hq(.caption))
                                    }
                                }
                            }
                        }
                    }

                    Section("Plugin Config (`plugins.entries.\(info.id).config`)") {
                        TextEditor(text: $configJSONText)
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .frame(minHeight: 160)
                            .disabled(!model.isAdmin)
                        if model.isAdmin {
                            Button(savingConfig ? "Saving…" : "Save Plugin Config") {
                                Task { await savePluginConfig() }
                            }
                            .disabled(savingConfig)
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(info.name)
            .navigationBarTitleDisplayMode(.inline)
            .task(id: info.id) { await loadPluginConfig() }
            .sheet(isPresented: Binding(get: { readingSkillName != nil }, set: { if !$0 { readingSkillName = nil } })) {
                NavigationStack {
                    List {
                        ForEach(readingSkillFiles, id: \.path) { f in
                            Section(f.path) {
                                Text(f.content)
                                    .font(Font.hqSystem(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .hqGroupedPage()
                    .navigationTitle(readingSkillName ?? "Bundled Skill")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { readingSkillName = nil } }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func loadPluginConfig() async {
        guard let snap = try? await OpenClawConfigPatcher.fetch(client: model.client, timeout: .seconds(12)) else { return }
        configBaseHash = snap.hash
        let cfg = snap.effectiveConfig["plugins"]?["entries"]?[info.id]?["config"] ?? .object([:])
        if let data = try? cfg.encoded(),
           let obj = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) {
            configJSONText = String(decoding: pretty, as: UTF8.self)
        }
    }

    private func savePluginConfig() async {
        guard let data = configJSONText.data(using: .utf8),
              let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
              parsed.object != nil else {
            configError = "Plugin config must be a valid JSON object."
            return
        }
        savingConfig = true
        configError = nil
        configStatusNote = nil
        defer { savingConfig = false }
        let patch: JSONValue = .object([
            "plugins": .object(["entries": .object([info.id: .object(["config": parsed])])]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: model.client, patchObject: patch, note: "plugins: update \(info.id) config", baseHash: configBaseHash)
            configStatusNote = "Saved configuration for \(info.name)."
            await loadPluginConfig()
        } catch {
            configError = OpenClawErrors.message(for: error)
        }
    }

    private func inspectCredential(_ cred: OpenClawPluginsModel.CredentialRow) async {
        guard let baseHash = configBaseHash, !baseHash.isEmpty else { return }
        do {
            let res = try await model.client.openClawNativeRequest("plugins.credentials.inspect", params: .object([
                "pluginId": .string(info.id),
                "path": .array(cred.path.map(JSONValue.string)),
                "baseHash": .string(baseHash),
                "reveal": .bool(false),
            ]), timeout: .seconds(12))
            let c = res["credential"]
            let kind = c?["kind"]?.string ?? "unknown"
            let extra = RosterText.trimmed(c?["envVar"]) ?? RosterText.trimmed(c?["ref"]?["id"]) ?? ""
            credentialDetails[cred.id] = extra.isEmpty ? "Source: \(kind)" : "Source: \(kind) (\(extra))"
        } catch {
            credentialDetails[cred.id] = OpenClawErrors.message(for: error)
        }
    }

    private func readBundledSkill(_ skillName: String) async {
        do {
            let res = try await model.client.openClawNativeRequest("plugins.skills.read", params: .object([
                "source": .string("installed"),
                "pluginId": .string(info.id),
                "skillName": .string(skillName),
            ]), timeout: .seconds(15))
            readingSkillFiles = (res["files"]?.array ?? []).compactMap { f in
                guard let path = RosterText.trimmed(f["path"]) else { return nil }
                return (path: path, content: f["content"]?.string ?? "(\(f["status"]?.string ?? "unavailable"))")
            }
            readingSkillName = skillName
        } catch {
            configError = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawPluginCatalogDetailSheet: View {
    @Bindable var model: OpenClawPluginsModel
    let detail: OpenClawPluginsModel.CatalogDetail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Catalog Plugin") {
                    if let author = detail.author { LabeledContent("Author", value: author) }
                    if let ver = detail.version { LabeledContent("Latest Version", value: "v\(ver)") }
                    if let verif = detail.verification { LabeledContent("Verification", value: verif) }
                    if let sec = detail.security { LabeledContent("Security", value: sec) }
                    if !detail.summary.isEmpty { Text(detail.summary).font(Font.hq(.footnote)) }
                }
                if !detail.skills.isEmpty {
                    Section("Included Skills") { Text(detail.skills.joined(separator: ", ")).font(Font.hq(.footnote)) }
                }
                if !detail.mcpServers.isEmpty {
                    Section("MCP Servers") { Text(detail.mcpServers.joined(separator: ", ")).font(Font.hq(.footnote)) }
                }
                if let readme = detail.readme, !readme.isEmpty {
                    Section("README") {
                        Text(LocalizedStringKey(readme)).font(Font.hq(.footnote)).textSelection(.enabled)
                    }
                }
                if !detail.item.installed && detail.item.localAction != "unavailable" && model.canMutate {
                    Section {
                        Button("Install \(detail.name)") {
                            Task { await model.installCatalogItem(detail.item) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.mutationInFlight)
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(detail.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct OpenClawPluginConsentSheet: View {
    let prompt: OpenClawPluginsModel.ConsentPrompt
    let onDismiss: () -> Void
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(
                        prompt.widened
                            ? "This plugin requests widened capabilities compared to its previously approved surface."
                            : "Review the capabilities declared by this plugin before enabling it.",
                        systemImage: "checkmark.shield"
                    )
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqOrange)
                }

                if let insp = prompt.inspection {
                    if !insp.tools.isEmpty {
                        Section("Declared Tools") { Text(insp.tools.joined(separator: ", ")).font(Font.hq(.footnote)) }
                    }
                    if !insp.providers.isEmpty {
                        Section("Declared Providers") { Text(insp.providers.joined(separator: ", ")).font(Font.hq(.footnote)) }
                    }
                    if !insp.channels.isEmpty {
                        Section("Declared Channels") { Text(insp.channels.joined(separator: ", ")).font(Font.hq(.footnote)) }
                    }
                    if !insp.mcpServers.isEmpty {
                        Section("Declared MCP Servers") { Text(insp.mcpServers.joined(separator: ", ")).font(Font.hq(.footnote)) }
                    }
                }

                Section {
                    Button(busy ? "Approving…" : "Approve & Continue") {
                        busy = true
                        Task {
                            await prompt.retryAction(prompt.reviewToken)
                            onDismiss()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy)
                }
            }
            .hqGroupedPage()
            .navigationTitle(prompt.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { onDismiss() } }
            }
        }
    }
}
