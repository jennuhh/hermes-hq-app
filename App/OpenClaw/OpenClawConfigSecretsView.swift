// OpenClaw-native Gateway Config screen (`config.get`, `config.schema`, `config.schema.lookup`,
// `config.patch` with `replacePaths`, `config.set`, `config.apply`, live `config.changed` sync).
// Companion Secrets & Exec Approvals screens live under `App/OpenClaw/Config/`.

import Observation
import SwiftUI
import UIKit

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
    enum Mode: String, CaseIterable, Identifiable {
        case form = "Settings"
        case raw = "JSON5"
        var id: String { rawValue }
    }

    struct ValidationIssue: Identifiable, Hashable {
        var id: String
        var path: String
        var message: String
        var allowedValues: [String]
    }

    struct TopSection: Identifiable, Hashable {
        var id: String // top-level schema key
        var title: String
        var help: String
        var groupTitle: String
        var advanced: Bool
        var order: Int
        var valuePreview: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var mode: Mode = .form
    var searchQuery = ""
    var showAdvanced = false

    // Authoritative `config.get` snapshot
    var path = ""
    var valid = true
    var exists = false
    /// Strictly `res["hash"]?.string` — NEVER falls back to `configRevisionHash`.
    var baseHash: String?
    var configRevisionHash: String?
    var appliedConfigHash: String?
    var writeError: String?
    var effectiveConfig: JSONValue = .object([:])
    var rawText = ""
    var originalText = ""
    var issues: [ValidationIssue] = []
    var warnings: [ValidationIssue] = []
    var legacyIssues: [String] = []

    // Schema & UI hints
    var rootSchema: JSONValue = .object([:])
    var uiHints: [String: JSONValue] = [:]
    var schemaError: String?
    var sections: [TopSection] = []
    var activeSectionKey: String?

    // Lifecycle & live conflict
    var loading = false
    var saving = false
    var remoteChangedWhileDirty = false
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

    var isDirty: Bool { rawText != originalText }

    var hasUnappliedChanges: Bool {
        guard let rev = configRevisionHash, !rev.isEmpty,
              let applied = appliedConfigHash, !applied.isEmpty else { return false }
        return rev != applied
    }

    var groupedSections: [(title: String, items: [TopSection])] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sections.filter { sec in
            if !showAdvanced && sec.advanced && q.isEmpty { return false }
            guard !q.isEmpty else { return true }
            return sec.id.lowercased().contains(q)
                || sec.title.lowercased().contains(q)
                || sec.help.lowercased().contains(q)
                || sec.groupTitle.lowercased().contains(q)
        }
        var order: [String] = OpenClawConfigSchemaSupport.sectionGroups.map(\.title)
        if !order.contains("Advanced") { order.append("Advanced") }
        var buckets: [String: [TopSection]] = [:]
        for sec in filtered {
            buckets[sec.groupTitle, default: []].append(sec)
        }
        return order.compactMap { title in
            guard let items = buckets[title], !items.isEmpty else { return nil }
            return (title, items.sorted { ($0.order, $0.title) < ($1.order, $1.title) })
        }
    }

    // MARK: Loading

    func load() async {
        loading = true
        errorMessage = nil
        schemaError = nil
        defer { loading = false }

        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(15))
            let res = snap.rawResponse
            path = res["path"]?.string ?? ""
            valid = snap.valid
            exists = res["exists"]?.bool ?? false
            // Exact `hash` ONLY (never fallback to `configRevisionHash`).
            baseHash = snap.hash
            configRevisionHash = RosterText.trimmed(res["configRevisionHash"])
            appliedConfigHash = RosterText.trimmed(res["appliedConfigHash"])
            writeError = RosterText.trimmed(res["writeError"])
            effectiveConfig = snap.effectiveConfig

            if let raw = snap.rawText {
                rawText = raw
            } else if let data = try? snap.effectiveConfig.encoded(), let pretty = Self.prettyJSON(data) {
                rawText = pretty
            } else {
                rawText = "{}\n"
            }
            originalText = rawText
            remoteChangedWhileDirty = false

            issues = Self.parseIssues(res["issues"])
            warnings = Self.parseIssues(res["warnings"])
            legacyIssues = (res["legacyIssues"]?.array ?? []).compactMap { item in
                let path = RosterText.trimmed(item["path"])
                let msg = RosterText.trimmed(item["message"]) ?? item.string
                if let path, let msg { return "\(path): \(msg)" }
                return msg
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            return
        }

        do {
            let schemaRes = try await client.openClawNativeRequest("config.schema", params: .object([:]), timeout: .seconds(15))
            rootSchema = schemaRes["schema"] ?? .object([:])
            uiHints = schemaRes["uiHints"]?.object ?? [:]
            rebuildSections()
        } catch {
            schemaError = OpenClawErrors.message(for: error)
        }
    }

    func handleRemoteConfigChanged() async {
        if isDirty {
            remoteChangedWhileDirty = true
        } else {
            await load()
        }
    }

    private func rebuildSections() {
        let props = rootSchema["properties"]?.object ?? [:]
        var keyToGroup: [String: String] = [:]
        for group in OpenClawConfigSchemaSupport.sectionGroups {
            for k in group.keys { keyToGroup[k] = group.title }
        }
        sections = props.keys.sorted().map { key in
            let prop = props[key]?.object ?? [:]
            let hint = OpenClawConfigSchemaSupport.hint(for: key, in: uiHints)
            let val = effectiveConfig[key]
            let preview: String = {
                guard let val, !val.isNull else { return "Default" }
                if let obj = val.object { return obj.isEmpty ? "Default" : "\(obj.count) setting(s)" }
                if let arr = val.array { return "\(arr.count) item(s)" }
                if let b = val.bool { return b ? "On" : "Off" }
                if let s = val.string { return s == OpenClawConfigSchemaSupport.redactedSentinel ? "••••••••" : s }
                if let n = val.double { return String(n) }
                return "Configured"
            }()
            return TopSection(
                id: key,
                title: hint.label ?? RosterText.trimmed(prop["title"]) ?? key.capitalized,
                help: hint.help ?? RosterText.trimmed(prop["description"]) ?? "",
                groupTitle: keyToGroup[key] ?? "Advanced",
                advanced: hint.advanced || keyToGroup[key] == nil,
                order: hint.order ?? 999,
                valuePreview: preview
            )
        }
    }

    // MARK: Saving (Form Patch + Raw JSON5 `config.set` / `config.apply`)

    func patchPath(
        _ segments: [String],
        value: JSONValue,
        replacePaths: [String] = [],
        note: String
    ) async -> Bool {
        guard valid else {
            errorMessage = "Gateway config currently has validation issues; switch to JSON5 mode to repair and save."
            return false
        }
        guard let hash = baseHash, !hash.isEmpty else {
            errorMessage = "Gateway config hash unavailable; refresh before saving."
            return false
        }
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }

        let patchObj = OpenClawWebSearchSupport.nestedPatch(segments: segments, value: value)
        do {
            let res = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patchObj,
                note: note,
                baseHash: hash,
                replacePaths: replacePaths
            )
            if let newHash = res["hash"]?.string { baseHash = newHash }
            noticeMessage = res["restarted"]?.bool == true ? "Saved & gateway reloaded." : "Saved \(segments.joined(separator: "."))."
            await load()
            return true
        } catch {
            if (error as? RPCError)?.data?["persistedConfig"]?.bool == true {
                noticeMessage = "Saved to disk, but the gateway could not apply immediately: \(OpenClawErrors.message(for: error))"
                await load()
                return true
            }
            errorMessage = OpenClawErrors.message(for: error)
            return false
        }
    }

    /// Saves Raw JSON5 via `config.set` (disk only, no restart) or `config.apply` (save + restart/reload).
    func saveRaw(apply: Bool) async {
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }

        let prevHash = baseHash
        var params: [String: JSONValue] = ["raw": .string(rawText)]
        if exists, let prevHash, !prevHash.isEmpty {
            params["baseHash"] = .string(prevHash)
        }
        let method = apply ? "config.apply" : "config.set"
        do {
            let res = try await client.openClawNativeRequest(method, params: .object(params), timeout: .seconds(30))
            if let newHash = res["hash"]?.string { baseHash = newHash }
            originalText = rawText
            remoteChangedWhileDirty = false
            noticeMessage = apply ? "Configuration saved and applied." : "Configuration saved to disk."
            await load()
        } catch let err as RPCError where apply && err.isConnectionLost {
            // `config.apply` restarts the gateway; wait and verify the new hash landed instead of blindly retrying!
            if await waitForApplyReconnect(previousHash: prevHash) {
                originalText = rawText
                remoteChangedWhileDirty = false
                noticeMessage = "Configuration applied (gateway restarted)."
                await load()
            } else {
                errorMessage = "Gateway disconnected during apply; refresh to verify whether changes were applied."
            }
        } catch {
            if (error as? RPCError)?.data?["persistedConfig"]?.bool == true {
                originalText = rawText
                remoteChangedWhileDirty = false
                noticeMessage = "Saved to disk, but live reload did not finish: \(OpenClawErrors.message(for: error))"
                await load()
                return
            }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func waitForApplyReconnect(previousHash: String?) async -> Bool {
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(600))
            if Task.isCancelled { return false }
            if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(6)),
               let newHash = snap.hash, !newHash.isEmpty, newHash != previousHash {
                return true
            }
        }
        return false
    }

    private static func parseIssues(_ raw: JSONValue?) -> [ValidationIssue] {
        (raw?.array ?? []).enumerated().compactMap { idx, item in
            let msg = RosterText.trimmed(item["message"]) ?? item.string ?? ""
            guard !msg.isEmpty else { return nil }
            let path = RosterText.trimmed(item["path"]) ?? ""
            let allowed = (item["allowedValues"]?.array ?? []).compactMap(\.string)
            return ValidationIssue(id: "\(idx):\(path):\(msg)", path: path, message: msg, allowedValues: allowed)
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
            if !model.isAdmin {
                Section {
                    Label("Read-only: editing gateway config requires `operator.admin` scope.", systemImage: "lock")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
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
            if let writeErr = model.writeError {
                Section {
                    Label("Config Write Error: \(writeErr)", systemImage: "exclamationmark.octagon.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }
            if model.remoteChangedWhileDirty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Gateway config changed elsewhere while you have unsaved JSON5 edits.", systemImage: "arrow.triangle.2.circlepath")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqOrange)
                        Button("Reload Latest from Gateway") {
                            Task { await model.load() }
                        }
                        .font(Font.hq(.caption).weight(.semibold))
                    }
                }
            }
            if model.hasUnappliedChanges && model.isAdmin {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Pending Unapplied Changes").font(Font.hq(.subheadline).weight(.semibold)).foregroundStyle(Color.hqOrange)
                            Text("Config on disk differs from the running gateway revision.").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        Spacer()
                        Button("Apply Now") {
                            Task { await model.saveRaw(apply: true) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.saving)
                    }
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
                LabeledContent("Validation") {
                    Text(model.valid ? "Valid" : "Invalid (Repair in JSON5)")
                        .font(Font.hq(.body))
                        .foregroundStyle(model.valid ? Color.hqGreen : Color.hqRed)
                }
            } header: {
                HQSectionLabel { Text("OpenClaw Configuration") }
            }

            Section {
                HQSegmentedPicker(
                    "Editor",
                    options: OpenClawConfigModel.Mode.allCases.map { ($0.rawValue, $0) },
                    selection: $model.mode
                )
                .labelsHidden()
            }

            if !model.issues.isEmpty {
                Section {
                    ForEach(model.issues) { issue in
                        VStack(alignment: .leading, spacing: 2) {
                            if !issue.path.isEmpty {
                                Text(issue.path).font(Font.hqSystem(.caption, design: .monospaced).weight(.semibold)).foregroundStyle(Color.hqRed)
                            }
                            Text(issue.message).font(Font.hq(.footnote)).foregroundStyle(Color.hqOrange)
                            if !issue.allowedValues.isEmpty {
                                Text("Allowed: \(issue.allowedValues.joined(separator: ", "))")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Validation Issues (\(model.issues.count))") }
                }
            }

            if !model.warnings.isEmpty || !model.legacyIssues.isEmpty {
                Section {
                    ForEach(model.warnings) { w in
                        Text(w.path.isEmpty ? w.message : "\(w.path): \(w.message)")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqOrange)
                    }
                    ForEach(model.legacyIssues, id: \.self) { l in
                        Text("Legacy: \(l)")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqLabel2)
                    }
                } header: {
                    HQSectionLabel { Text("Warnings & Legacy Diagnostics") }
                }
            }

            if model.mode == .form {
                Section {
                    TextField("Search sections…", text: $model.searchQuery)
                        .font(Font.hq(.body))
                    Toggle("Show Advanced Sections", isOn: $model.showAdvanced)
                        .font(Font.hq(.subheadline))
                }

                if let sErr = model.schemaError {
                    Section {
                        Label("Could not load config schema: \(sErr)", systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqOrange)
                    }
                }

                if !model.valid {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Structured patching is paused while the config file has validation errors.")
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqOrange)
                            Button("Open JSON5 Recovery Editor") {
                                model.mode = .raw
                            }
                            .font(Font.hq(.caption).weight(.semibold))
                        }
                    }
                }

                ForEach(model.groupedSections, id: \.title) { group in
                    Section {
                        ForEach(group.items) { sec in
                            Button {
                                model.activeSectionKey = sec.id
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(sec.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        if !sec.help.isEmpty {
                                            Text(sec.help).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                        }
                                    }
                                    Spacer()
                                    Text(sec.valuePreview).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                                    Image(systemName: "chevron.right").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        HQSectionLabel { Text(group.title) }
                    }
                }
            } else {
                Section {
                    TextEditor(text: $model.rawText)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .foregroundStyle(Color.hqLabel)
                        .frame(minHeight: 340)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    HQSectionLabel { Text("Raw JSON5 Configuration") }
                } footer: {
                    Text("Redacted secrets appear as `\(OpenClawConfigSchemaSupport.redactedSentinel)`; leaving that sentinel intact preserves the gateway's stored secret.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }

                Section {
                    Button(model.saving ? "Applying…" : "Save & Apply (Reload Gateway)") {
                        Task { await model.saveRaw(apply: true) }
                    }
                    .disabled(!model.isDirty || model.saving || model.loading || !model.isAdmin)

                    Button(model.saving ? "Saving…" : "Save to Disk Only (`config.set`)") {
                        Task { await model.saveRaw(apply: false) }
                    }
                    .disabled(!model.isDirty || model.saving || model.loading || !model.isAdmin)

                    if model.isDirty {
                        Button("Revert Unsaved Changes", role: .destructive) {
                            model.rawText = model.originalText
                            model.remoteChangedWhileDirty = false
                        }
                        .disabled(model.saving)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed"]) { _ in
            await model.handleRemoteConfigChanged()
        }
        .sheet(isPresented: Binding(
            get: { model.activeSectionKey != nil },
            set: { if !$0 { model.activeSectionKey = nil } }
        )) {
            if let key = model.activeSectionKey {
                OpenClawConfigSectionSheet(model: model, path: [key])
            }
        }
    }
}
