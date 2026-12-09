// OpenClaw-native Secrets & Environment screen (`secrets.store.{list,set,delete}`, `secrets.reload`).
// Supports Add & Edit flows, `allowedHosts` strictly for `secret` kind (never sent on `env`), regex & byte-cap validation,
// placeholder rejection (`***`), auto-kind classification, Bulk `.env` import, delete confirmation, and honest reload notices.

import Observation
import SwiftUI
import UIKit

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
        var kind: String // "secret" | "env"
        var value: String?
        var allowedHosts: [String]
        var createdAtMs: Double?
        var updatedAtMs: Double?
        var updatedBy: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var entries: [Entry] = []
    var searchQuery = ""
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Add / Edit modal state
    var showingEditor = false
    var editingExistingName: String? // nil = Add new; non-nil = Edit locked name
    var draftName = ""
    var draftValue = ""
    var draftKind = "secret"
    var userPinnedKind = false
    var draftAllowedHosts = ""

    // Bulk `.env` import modal state
    var showingBulkImport = false
    var bulkEnvText = ""
    var bulkStatus: String?

    // Delete confirmation
    var pendingDelete: Entry?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "secrets.store.list")
    }

    var filteredEntries: [Entry] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return entries }
        return entries.filter { e in
            e.name.lowercased().contains(q)
                || e.kind.lowercased().contains(q)
                || e.allowedHosts.contains { $0.lowercased().contains(q) }
        }
    }

    var parsedBulkPreview: OpenClawSecretsValidator.DotEnvParseResult {
        OpenClawSecretsValidator.parseDotEnv(bulkEnvText)
    }

    func load() async {
        guard isAdmin else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("secrets.store.list", params: .object([:]), timeout: .seconds(15))
            entries = (res["entries"]?.array ?? []).compactMap { e in
                guard let name = e["name"]?.string, !name.isEmpty else { return nil }
                return Entry(
                    name: name,
                    kind: e["kind"]?.string ?? "secret",
                    value: e["value"]?.string,
                    allowedHosts: e["allowedHosts"]?.array?.compactMap(\.string) ?? [],
                    createdAtMs: e["createdAtMs"]?.double,
                    updatedAtMs: e["updatedAtMs"]?.double,
                    updatedBy: RosterText.trimmed(e["updatedBy"])
                )
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openAdd() {
        editingExistingName = nil
        draftName = ""
        draftValue = ""
        draftKind = "secret"
        userPinnedKind = false
        draftAllowedHosts = ""
        errorMessage = nil
        showingEditor = true
    }

    func openEdit(_ entry: Entry) {
        editingExistingName = entry.name
        draftName = entry.name
        draftValue = entry.kind == "env" ? (entry.value ?? "") : ""
        draftKind = entry.kind
        userPinnedKind = true
        draftAllowedHosts = entry.allowedHosts.joined(separator: "\n")
        errorMessage = nil
        showingEditor = true
    }

    func updateDraftName(_ newName: String) {
        draftName = newName
        if editingExistingName == nil && !userPinnedKind {
            let norm = OpenClawSecretsValidator.normalizeName(newName)
            if !norm.isEmpty {
                draftKind = OpenClawSecretsValidator.isSensitiveEnvName(norm) ? "secret" : "env"
            }
        }
    }

    func saveEntry() async {
        let targetName = editingExistingName ?? draftName
        let built = OpenClawSecretsValidator.buildSetParams(
            name: targetName,
            value: draftValue,
            kind: draftKind,
            allowedHostsRaw: draftAllowedHosts,
            includeAllowedHosts: draftKind == "secret"
        )
        switch built {
        case .failure(let err):
            errorMessage = err.message
            return
        case .success(let params):
            busy = true
            errorMessage = nil
            noticeMessage = nil
            defer { busy = false }
            do {
                let res = try await client.openClawNativeRequest("secrets.store.set", params: params, timeout: .seconds(20))
                let savedName = params["name"]?.string ?? targetName
                showingEditor = false
                draftValue = ""
                let reloaded = res["reloaded"]?.bool ?? true
                let warnCount = res["warningCount"]?.int ?? 0
                if warnCount > 0 {
                    noticeMessage = "Saved \(savedName) (\(warnCount) reload warning(s))."
                } else if !reloaded {
                    noticeMessage = "Saved \(savedName) (no active config currently references it)."
                } else {
                    noticeMessage = "Saved \(savedName) and reloaded runtime secrets."
                }
                await load()
            } catch {
                errorMessage = OpenClawErrors.message(for: error)
                // Reload list because a post-save reload error may still have persisted the entry on disk.
                await load()
            }
        }
    }

    func confirmDelete(_ entry: Entry) async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("secrets.store.delete", params: .object([
                "name": .string(entry.name),
            ]), timeout: .seconds(20))
            let warnCount = res["warningCount"]?.int ?? 0
            noticeMessage = warnCount > 0
                ? "Deleted \(entry.name) (\(warnCount) reload warning(s))."
                : "Deleted \(entry.name)."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            await load()
        }
    }

    func reloadSecrets() async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("secrets.reload", params: .object([:]), timeout: .seconds(20))
            let warnings = res["warningCount"]?.int ?? 0
            noticeMessage = warnings > 0
                ? "Secrets reloaded with \(warnings) warning(s)."
                : "Secrets reloaded on OpenClaw gateway."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runBulkImport() async {
        let parsed = parsedBulkPreview
        guard !parsed.entries.isEmpty else {
            errorMessage = "No valid KEY=VALUE lines found to import."
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        bulkStatus = nil
        defer { busy = false }

        var succeeded = 0
        var failedLines: [String] = parsed.invalidLines
        var lastErr: String?
        for item in parsed.entries {
            do {
                _ = try await client.openClawNativeRequest("secrets.store.set", params: .object([
                    "name": .string(item.name),
                    "value": .string(item.value),
                    "kind": .string(item.kind),
                ]), timeout: .seconds(20))
                succeeded += 1
            } catch {
                failedLines.append(item.rawLine)
                lastErr = "\(item.name): \(OpenClawErrors.message(for: error))"
            }
        }

        if failedLines.isEmpty {
            bulkEnvText = ""
            showingBulkImport = false
            noticeMessage = "Imported \(succeeded) secret/env entr(y/ies)."
        } else {
            bulkEnvText = failedLines.joined(separator: "\n")
            bulkStatus = "Imported \(succeeded); \(failedLines.count) line(s) failed and were kept for retry."
            if let lastErr { errorMessage = lastErr }
        }
        await load()
    }

    static func formatRelativeMs(_ ms: Double?) -> String? {
        guard let ms, ms > 0 else { return nil }
        let secs = ms > 10_000_000_000 ? ms / 1000.0 : ms
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: Date(timeIntervalSince1970: secs), relativeTo: Date())
    }
}

struct OpenClawSecretsView: View {
    @Bindable var model: OpenClawSecretsModel

    var body: some View {
        Group {
            if !model.isAdmin {
                OpenClawScopeGateView(
                    symbol: "lock.shield",
                    title: "Admin Scope Required",
                    message: "Managing OpenClaw team secrets and environment variables requires `operator.admin` scope."
                )
            } else {
                secretsList
            }
        }
    }

    private var secretsList: some View {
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
                TextField("Filter by name, kind, or host…", text: $model.searchQuery)
                    .font(Font.hq(.body))
            }

            Section {
                if model.loading && model.entries.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading secrets…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                } else if model.filteredEntries.isEmpty {
                    Text(model.entries.isEmpty ? "No secrets or environment variables stored yet." : "No matching entries.")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.filteredEntries) { entry in
                        HStack(spacing: 10) {
                            Button {
                                model.openEdit(entry)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(entry.name)
                                            .font(Font.hqSystem(.footnote, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(Color.hqLabel)
                                        Text(entry.kind == "secret" ? "Secret" : "Env")
                                            .font(Font.hq(.caption2).weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background((entry.kind == "secret" ? Color.hqOrange : Color.hqTint).opacity(0.18))
                                            .foregroundStyle(entry.kind == "secret" ? Color.hqOrange : Color.hqTint)
                                            .clipShape(Capsule())
                                    }
                                    if entry.kind == "env" {
                                        Text(entry.value?.isEmpty == false ? entry.value! : "(empty string)")
                                            .font(Font.hqSystem(.caption, design: .monospaced))
                                            .foregroundStyle(Color.hqLabel2)
                                            .lineLimit(1)
                                    } else {
                                        Text(entry.allowedHosts.isEmpty ? "Protected secret (redacted)" : "Hosts: \(entry.allowedHosts.joined(separator: ", "))")
                                            .font(Font.hq(.caption))
                                            .foregroundStyle(Color.hqLabel2)
                                            .lineLimit(2)
                                    }
                                    let meta = [
                                        OpenClawSecretsModel.formatRelativeMs(entry.updatedAtMs).map { "Updated \($0)" },
                                        entry.updatedBy.map { "by \($0)" },
                                    ].compactMap { $0 }.joined(separator: " ")
                                    if !meta.isEmpty {
                                        Text(meta).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button(role: .destructive) {
                                model.pendingDelete = entry
                            } label: {
                                Image(systemName: "trash").foregroundStyle(Color.hqRed)
                            }
                            .buttonStyle(.plain)
                            .disabled(model.busy)
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                HQSectionLabel { Text("Team Secrets & Environment (\(model.filteredEntries.count))") }
            } footer: {
                HQSectionFooter {
                    Text("Tap any row to rotate its secret, update its env value, or edit allowed hosts.")
                }
            }

            Section {
                Button {
                    model.openAdd()
                } label: {
                    Label("Add Secret or Env Variable…", systemImage: "plus.circle")
                }
                .disabled(model.busy)

                Button {
                    model.bulkStatus = nil
                    model.showingBulkImport = true
                } label: {
                    Label("Bulk Import .env…", systemImage: "doc.badge.plus")
                }
                .disabled(model.busy)

                Button {
                    Task { await model.reloadSecrets() }
                } label: {
                    Label(model.busy ? "Reloading…" : "Reload Secrets on Gateway", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.busy)
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .alert(
            "Delete \(model.pendingDelete?.name ?? "Entry")?",
            isPresented: Binding(
                get: { model.pendingDelete != nil },
                set: { if !$0 { model.pendingDelete = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.pendingDelete = nil }
            if let entry = model.pendingDelete {
                Button("Delete", role: .destructive) {
                    model.pendingDelete = nil
                    Task { await model.confirmDelete(entry) }
                }
            }
        } message: {
            Text("Permanently remove \(model.pendingDelete?.name ?? "this variable") from OpenClaw's team secret store?")
        }
        .sheet(isPresented: $model.showingEditor) {
            editorSheet
        }
        .sheet(isPresented: $model.showingBulkImport) {
            bulkImportSheet
        }
    }

    private var editorSheet: some View {
        NavigationStack {
            Form {
                if let err = model.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                Section {
                    HQSegmentedPicker("Kind", options: [("Secret", "secret"), ("Env Var", "env")], selection: Binding(
                        get: { model.draftKind },
                        set: { next in
                            model.draftKind = next
                            model.userPinnedKind = true
                        }
                    ))
                    .labelsHidden()

                    if let locked = model.editingExistingName {
                        LabeledContent("Name") {
                            Text(locked).font(Font.hqSystem(.body, design: .monospaced))
                        }
                    } else {
                        TextField("KEY_NAME", text: Binding(
                            get: { model.draftName },
                            set: { model.updateDraftName($0) }
                        ))
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.characters)
                    }

                    if model.draftKind == "secret" {
                        SecureField(model.editingExistingName != nil ? "Enter new secret value" : "Secret value", text: $model.draftValue)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } else {
                        TextField("Value (empty string allowed)", text: $model.draftValue)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                } header: {
                    HQSectionLabel { Text(model.editingExistingName != nil ? "Edit Entry" : "New Entry") }
                } footer: {
                    HQSectionFooter {
                        Text("Keys must match ^[A-Z][A-Z0-9_]{0,127}$ (max 64 KB UTF-8 value). Secret values cannot be empty or masked placeholders like `***`.")
                    }
                }

                if model.draftKind == "secret" {
                    Section {
                        TextEditor(text: $model.draftAllowedHosts)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .frame(minHeight: 80)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    } header: {
                        HQSectionLabel { Text("Allowed Hosts (Optional)") }
                    } footer: {
                        HQSectionFooter {
                            Text("Restrict outbound HTTP secret injection to these hostnames (comma or newline separated, max 128). Leave blank to keep existing hosts or allow any host.")
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(model.editingExistingName != nil ? "Edit Secret / Env" : "Add Secret / Env")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        model.draftValue = ""
                        model.showingEditor = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Saving…" : "Save") {
                        Task { await model.saveEntry() }
                    }
                    .disabled(model.busy)
                }
            }
        }
    }

    private var bulkImportSheet: some View {
        let preview = model.parsedBulkPreview
        let secretCount = preview.entries.filter { $0.kind == "secret" }.count
        let envCount = preview.entries.count - secretCount

        return NavigationStack {
            Form {
                if let status = model.bulkStatus {
                    Section {
                        Text(status).font(Font.hq(.footnote)).foregroundStyle(Color.hqOrange)
                    }
                }
                Section {
                    TextEditor(text: $model.bulkEnvText)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .frame(minHeight: 200)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                } header: {
                    HQSectionLabel { Text("Paste .env Lines") }
                } footer: {
                    HQSectionFooter {
                        Text("Supports `#` comments, `export KEY=VALUE`, and quoted values. Detected: \(secretCount) secret(s), \(envCount) env var(s), \(preview.invalidLines.count) invalid line(s).")
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Bulk Import .env")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.showingBulkImport = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Importing…" : "Import (\(preview.entries.count))") {
                        Task { await model.runBulkImport() }
                    }
                    .disabled(model.busy || preview.entries.isEmpty)
                }
            }
        }
    }
}
