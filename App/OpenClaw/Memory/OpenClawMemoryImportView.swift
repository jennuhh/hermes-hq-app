// Dedicated OpenClaw Memory Import & Session Backfill screen (`migrations.memory.{plan,apply}` and
// `memory.sessionBackfill.{preview,apply,rollback}`). Lazy-loaded only when opened — never runs on Memory open.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawMemoryImportScreen {
    static func make(
        client: any GatewayClient,
        account: GatewayAccount,
        bots: [Bot],
        initialAgentId: String? = nil
    ) -> UIViewController {
        let model = OpenClawMemoryImportModel(client: client, account: account, bots: bots, initialAgentId: initialAgentId)
        let page = MorePageController(
            title: "Memory Import",
            identifier: "openclaw.memory-import.page",
            OpenClawMemoryImportView(model: model)
        )
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadPlan() } }
        page.onAppear = { [weak model] in Task { await model?.loadPlan() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawMemoryImportModel {
    struct AgentChoice: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct MigrationItem: Identifiable, Hashable {
        var id: String
        var status: String // planned | migrated | skipped | warning | conflict | error
        var label: String
        var relativePath: String?
        var collectionId: String
        var collectionLabel: String
        var reason: String?
        var message: String?
    }

    struct MigrationCollection: Identifiable, Hashable {
        var id: String
        var label: String
        var items: [MigrationItem]
    }

    struct MigrationProvider: Identifiable, Hashable {
        var id: String
        var label: String
        var description: String?
        var found: Bool
        var source: String?
        var target: String?
        var confidence: String?
        var error: String?
        var warnings: [String]
        var planFingerprint: String?
        var total: Int
        var planned: Int
        var conflicts: Int
        var skipped: Int
        var errors: Int
        var items: [MigrationItem]
        var collections: [MigrationCollection]
    }

    struct ApplyItemOutcome: Identifiable, Hashable {
        var id: String
        var status: String
        var label: String
        var message: String?
        var recoveryPath: String?
        var recoveryRecordPath: String?
        var backupPath: String?
    }

    struct ApplyReport: Equatable {
        var providerLabel: String
        var migrated: Int
        var conflicts: Int
        var errors: Int
        var skipped: Int
        var reportDir: String?
        var backupPath: String?
        var warnings: [String]
        var issueItems: [ApplyItemOutcome]

        var isIncomplete: Bool { errors > 0 || conflicts > 0 }
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let bots: [Bot]

    var agentChoices: [AgentChoice]
    var selectedAgentId: String
    var replaceExisting = false

    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // External memory migrations
    var workspacePath: String?
    var providers: [MigrationProvider] = []
    /// providerId -> set of selected item IDs
    var selectedItemIdsByProvider: [String: Set<String>] = [:]
    var expandedCollectionKeys: Set<String> = []
    var confirmingProvider: MigrationProvider?
    var lastApplyReport: ApplyReport?
    /// Reuses the exact same idempotencyKey when retrying the exact same migration request.
    @ObservationIgnored private var retryIdempotency: (signature: String, key: String)?
    /// Epoch counter guarding against stale `migrations.memory.plan` responses landing out of order.
    @ObservationIgnored private var planEpoch: Int = 0

    // Session backfill (`memory.sessionBackfill.*`)
    var useFromDate = false
    var fromDate = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? Date()
    var useToDate = false
    var toDate = Date()
    var backfillPreview: OpenClawBackfillPreview?
    var backfillProgress: OpenClawBackfillProgress?
    var backfillRollbackResult: OpenClawBackfillRollbackResult?
    var confirmingRollback = false

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot], initialAgentId: String? = nil) {
        self.client = client
        self.account = account
        self.bots = bots
        let choices = bots.map { AgentChoice(id: $0.id, label: $0.name) }
        self.agentChoices = choices.isEmpty ? [AgentChoice(id: "main", label: "main")] : choices
        self.selectedAgentId = initialAgentId
            ?? bots.first(where: { $0.id == "main" || $0.id == "default" })?.id
            ?? bots.first?.id
            ?? "main"
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "migrations.memory.plan")
    }

    var supportsMigrations: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.supportsMethod("migrations.memory.plan")
    }

    var supportsSessionBackfill: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.supportsMethod("memory.sessionBackfill.preview")
    }

    private var fromDateString: String? {
        useFromDate ? Self.formatDay(fromDate) : nil
    }

    private var toDateString: String? {
        useToDate ? Self.formatDay(toDate) : nil
    }

    func resetBackfillState() {
        backfillPreview = nil
        backfillProgress = nil
        backfillRollbackResult = nil
    }

    // MARK: External Migrations (`migrations.memory.plan` & `apply`)

    func loadPlan() async {
        guard isAdmin else { return }
        planEpoch += 1
        let epoch = planEpoch
        let targetOverwrite = replaceExisting
        loading = true
        errorMessage = nil
        defer {
            if planEpoch == epoch { loading = false }
        }

        // Include any system agents from `agents.list` for explicit-ownership fleets.
        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
            guard planEpoch == epoch else { return }
            let defId = agentsRes["defaultId"]?.string
            let list: [AgentChoice] = (agentsRes["agents"]?.array ?? []).compactMap { a in
                guard let id = a["id"]?.string, !id.isEmpty else { return nil }
                let name = RosterText.trimmed(a["identity"]?["name"]) ?? RosterText.trimmed(a["name"]) ?? id
                let suffix = a["kind"]?.string == "system" ? " (System)" : ""
                return AgentChoice(id: id, label: name + suffix)
            }
            if !list.isEmpty {
                agentChoices = list
                if !list.contains(where: { $0.id == selectedAgentId }) {
                    selectedAgentId = defId ?? list[0].id
                }
            }
        }

        guard supportsMigrations else {
            if planEpoch == epoch { providers = [] }
            return
        }

        let effectiveAgent = selectedAgentId
        var params: [String: JSONValue] = ["agentId": .string(effectiveAgent)]
        if targetOverwrite {
            params["overwrite"] = .bool(true)
        }
        do {
            let plan = try await client.openClawNativeRequest("migrations.memory.plan", params: .object(params), timeout: .seconds(30))
            guard planEpoch == epoch, selectedAgentId == effectiveAgent, replaceExisting == targetOverwrite else { return }
            workspacePath = RosterText.trimmed(plan["workspace"])
            let parsed = (plan["providers"]?.array ?? []).compactMap(parseProvider)
            providers = parsed
            // Pre-select ONLY strictly selectable items (`planned`, or `conflict` when `replaceExisting == true`).
            var freshSelection: [String: Set<String>] = [:]
            for p in parsed {
                let allowed = Set(p.items.filter { OpenClawMigrationSelection.isSelectable(status: $0.status, overwrite: targetOverwrite) }.map(\.id))
                freshSelection[p.id] = allowed
            }
            selectedItemIdsByProvider = freshSelection
            retryIdempotency = nil
        } catch {
            guard planEpoch == epoch else { return }
            providers = []
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func toggleReplaceExisting(_ next: Bool) async {
        replaceExisting = next
        retryIdempotency = nil
        await loadPlan()
    }

    func selectableIds(in provider: MigrationProvider) -> [String] {
        provider.items
            .filter { OpenClawMigrationSelection.isSelectable(status: $0.status, overwrite: replaceExisting) }
            .map(\.id)
    }

    func selectedIds(in provider: MigrationProvider) -> [String] {
        let allowed = Set(selectableIds(in: provider))
        let chosen = selectedItemIdsByProvider[provider.id] ?? []
        return provider.items.map(\.id).filter { allowed.contains($0) && chosen.contains($0) }
    }

    func isCollectionFullySelected(_ collection: MigrationCollection, in provider: MigrationProvider) -> Bool {
        let selectable = collection.items.filter { OpenClawMigrationSelection.isSelectable(status: $0.status, overwrite: replaceExisting) }
        guard !selectable.isEmpty else { return false }
        let chosen = selectedItemIdsByProvider[provider.id] ?? []
        return selectable.allSatisfy { chosen.contains($0.id) }
    }

    func toggleCollection(_ collection: MigrationCollection, in provider: MigrationProvider) {
        let selectable = collection.items
            .filter { OpenClawMigrationSelection.isSelectable(status: $0.status, overwrite: replaceExisting) }
            .map(\.id)
        guard !selectable.isEmpty else { return }
        var chosen = selectedItemIdsByProvider[provider.id] ?? []
        if selectable.allSatisfy({ chosen.contains($0) }) {
            for id in selectable { chosen.remove(id) }
        } else {
            for id in selectable { chosen.insert(id) }
        }
        selectedItemIdsByProvider[provider.id] = chosen
        retryIdempotency = nil
    }

    func toggleItem(_ item: MigrationItem, in provider: MigrationProvider) {
        guard OpenClawMigrationSelection.isSelectable(status: item.status, overwrite: replaceExisting) else { return }
        var chosen = selectedItemIdsByProvider[provider.id] ?? []
        if chosen.contains(item.id) { chosen.remove(item.id) } else { chosen.insert(item.id) }
        selectedItemIdsByProvider[provider.id] = chosen
        retryIdempotency = nil
    }

    func applySelected(for provider: MigrationProvider) async {
        guard let fp = provider.planFingerprint, !fp.isEmpty else {
            errorMessage = "Missing plan fingerprint; refresh the migration plan first."
            return
        }
        let ids = selectedIds(in: provider)
        guard !ids.isEmpty else {
            errorMessage = "Select at least one eligible item to import."
            return
        }

        let sig = "\(selectedAgentId)|\(provider.id)|\(fp)|\(replaceExisting)|\(ids.sorted().joined(separator: ","))"
        let idemKey: String
        if let existing = retryIdempotency, existing.signature == sig {
            idemKey = existing.key
        } else {
            idemKey = UUID().uuidString
            retryIdempotency = (signature: sig, key: idemKey)
        }

        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }

        var params: [String: JSONValue] = [
            "idempotencyKey": .string(idemKey),
            "agentId": .string(selectedAgentId),
            "providerId": .string(provider.id),
            "planFingerprint": .string(fp),
            "itemIds": .array(ids.map(JSONValue.string)),
        ]
        if replaceExisting {
            params["overwrite"] = .bool(true)
        }

        do {
            let res = try await client.openClawNativeRequest("migrations.memory.apply", params: .object(params), timeout: .seconds(60))
            retryIdempotency = nil
            let summary = res["summary"]
            let migrated = summary?["migrated"]?.int ?? 0
            let conflicts = summary?["conflicts"]?.int ?? 0
            let errors = summary?["errors"]?.int ?? 0
            let skipped = summary?["skipped"]?.int ?? 0
            let issueItems: [ApplyItemOutcome] = (res["items"]?.array ?? []).compactMap { raw in
                let st = (raw["status"]?.string ?? "").lowercased()
                let details = raw["details"]
                let recoveryPath = RosterText.trimmed(details?["recoveryPath"])
                let recoveryRecordPath = RosterText.trimmed(details?["recoveryRecordPath"])
                let backupPath = RosterText.trimmed(details?["backupPath"])
                guard st == "error" || st == "conflict" || st == "warning" || recoveryPath != nil else { return nil }
                let id = raw["id"]?.string ?? UUID().uuidString
                let label = RosterText.trimmed(details?["relativePath"])
                    ?? RosterText.trimmed(details?["sourceLabel"])
                    ?? RosterText.trimmed(raw["source"])
                    ?? id
                return ApplyItemOutcome(
                    id: id,
                    status: st,
                    label: label,
                    message: RosterText.trimmed(raw["message"]) ?? RosterText.trimmed(raw["reason"]),
                    recoveryPath: recoveryPath,
                    recoveryRecordPath: recoveryRecordPath,
                    backupPath: backupPath
                )
            }
            lastApplyReport = ApplyReport(
                providerLabel: provider.label,
                migrated: migrated,
                conflicts: conflicts,
                errors: errors,
                skipped: skipped,
                reportDir: RosterText.trimmed(res["reportDir"]),
                backupPath: RosterText.trimmed(res["backupPath"]),
                warnings: (res["warnings"]?.array ?? []).compactMap(\.string),
                issueItems: issueItems
            )
            noticeMessage = "Imported \(migrated) item(s) from \(provider.label)."
            await loadPlan()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Session Backfill (`memory.sessionBackfill.{preview,apply,rollback}`)

    func previewBackfill() async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            backfillPreview = try await OpenClawSessionBackfillRunner.preview(
                client: client,
                agentId: selectedAgentId,
                from: fromDateString,
                to: toDateString,
                limitDays: OpenClawSessionBackfillRunner.defaultBatchDays
            )
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func applyBackfill() async {
        let targetAgent = selectedAgentId
        busy = true
        errorMessage = nil
        noticeMessage = nil
        backfillProgress = nil
        backfillRollbackResult = nil
        defer { busy = false }
        do {
            let final = try await OpenClawSessionBackfillRunner.applyAll(
                client: client,
                agentId: targetAgent,
                from: fromDateString,
                to: toDateString,
                limitDays: OpenClawSessionBackfillRunner.defaultBatchDays
            ) { [weak self] progress in
                guard let self, self.selectedAgentId == targetAgent else { return }
                self.backfillProgress = progress
            }
            guard selectedAgentId == targetAgent else { return }
            backfillProgress = final
            noticeMessage = "Staged \(final.totalStaged) item(s) across \(final.uniqueDays) day(s) in \(final.batches) batch(es)."
        } catch {
            guard selectedAgentId == targetAgent else { return }
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func rollbackBackfill() async {
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await OpenClawSessionBackfillRunner.rollback(client: client, agentId: selectedAgentId)
            backfillRollbackResult = res
            backfillPreview = nil
            backfillProgress = nil
            noticeMessage = "Rolled back \(res.removedDiaryEntries) diary entr(y/ies) and \(res.removedStagedEntries) staged item(s)."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Parsers

    private func parseProvider(_ pr: JSONValue) -> MigrationProvider? {
        guard let id = pr["providerId"]?.string, !id.isEmpty else { return nil }
        let items: [MigrationItem] = (pr["items"]?.array ?? []).compactMap { raw in
            guard let itemId = raw["id"]?.string, !itemId.isEmpty else { return nil }
            let details = raw["details"]
            let collId = RosterText.trimmed(details?["collectionId"]) ?? "default"
            let collLabel = RosterText.trimmed(details?["collectionLabel"])
                ?? RosterText.trimmed(details?["sourceLabel"])
                ?? "Files"
            let relPath = RosterText.trimmed(details?["relativePath"])
            let label = relPath
                ?? RosterText.trimmed(details?["sourceLabel"])
                ?? RosterText.trimmed(raw["source"])
                ?? itemId
            return MigrationItem(
                id: itemId,
                status: (raw["status"]?.string ?? "skipped").lowercased(),
                label: label,
                relativePath: relPath,
                collectionId: collId,
                collectionLabel: collLabel,
                reason: RosterText.trimmed(raw["reason"]),
                message: RosterText.trimmed(raw["message"])
            )
        }
        var groupedOrder: [String] = []
        var groupedLabels: [String: String] = [:]
        var groupedItems: [String: [MigrationItem]] = [:]
        for it in items {
            if groupedItems[it.collectionId] == nil {
                groupedOrder.append(it.collectionId)
                groupedLabels[it.collectionId] = it.collectionLabel
                groupedItems[it.collectionId] = []
            }
            groupedItems[it.collectionId]?.append(it)
        }
        let collections = groupedOrder.map { cid in
            MigrationCollection(id: cid, label: groupedLabels[cid] ?? cid, items: groupedItems[cid] ?? [])
        }
        let summary = pr["summary"]
        return MigrationProvider(
            id: id,
            label: RosterText.trimmed(pr["label"]) ?? id.capitalized,
            description: RosterText.trimmed(pr["description"]),
            found: pr["found"]?.bool ?? false,
            source: RosterText.trimmed(pr["source"]),
            target: RosterText.trimmed(pr["target"]),
            confidence: RosterText.trimmed(pr["confidence"]),
            error: RosterText.trimmed(pr["error"]),
            warnings: (pr["warnings"]?.array ?? []).compactMap(\.string),
            planFingerprint: RosterText.trimmed(pr["planFingerprint"]),
            total: summary?["total"]?.int ?? items.count,
            planned: summary?["planned"]?.int ?? items.filter { $0.status == "planned" }.count,
            conflicts: summary?["conflicts"]?.int ?? items.filter { $0.status == "conflict" }.count,
            skipped: summary?["skipped"]?.int ?? items.filter { $0.status == "skipped" }.count,
            errors: summary?["errors"]?.int ?? items.filter { $0.status == "error" }.count,
            items: items,
            collections: collections
        )
    }

    private static func formatDay(_ date: Date) -> String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }
}

struct OpenClawMemoryImportView: View {
    @Bindable var model: OpenClawMemoryImportModel

    var body: some View {
        Group {
            if !model.isAdmin {
                OpenClawScopeGateView(
                    symbol: "lock.shield",
                    title: "Admin Scope Required",
                    message: "Memory Import and Session Backfill require `operator.admin` scope on this OpenClaw gateway."
                )
            } else {
                contentList
            }
        }
    }

    private var contentList: some View {
        List {
            Section {
                if model.agentChoices.count > 1 {
                    Picker("Target Agent", selection: $model.selectedAgentId) {
                        ForEach(model.agentChoices) { choice in
                            Text(choice.label).tag(choice.id)
                        }
                    }
                    .font(Font.hq(.body))
                    .onChange(of: model.selectedAgentId) { _, _ in
                        model.resetBackfillState()
                        model.lastApplyReport = nil
                        Task { await model.loadPlan() }
                    }
                }
                Toggle("Replace Existing Imports", isOn: Binding(
                    get: { model.replaceExisting },
                    set: { next in Task { await model.toggleReplaceExisting(next) } }
                ))
                .disabled(model.loading || model.busy)
                if let ws = model.workspacePath {
                    Text(ws)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                }
            } footer: {
                HQSectionFooter {
                    Text("Toggling Replace Existing automatically re-runs `migrations.memory.plan` because the gateway's plan fingerprint includes `overwrite`.")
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

            if let report = model.lastApplyReport {
                Section {
                    HStack {
                        Label(
                            report.isIncomplete ? "Import Completed with Issues" : "Import Complete",
                            systemImage: report.isIncomplete ? "exclamationmark.triangle.fill" : "checkmark.seal.fill"
                        )
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .foregroundStyle(report.isIncomplete ? Color.hqOrange : Color.hqGreen)
                        Spacer()
                        Text(report.providerLabel).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                    LabeledContent("Migrated", value: "\(report.migrated)")
                    if report.conflicts > 0 { LabeledContent("Conflicts", value: "\(report.conflicts)") }
                    if report.errors > 0 { LabeledContent("Errors", value: "\(report.errors)") }
                    if let dir = report.reportDir {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Report Folder").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            Text(dir).font(Font.hqSystem(.caption2, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    if let bp = report.backupPath {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Backup Path").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            Text(bp).font(Font.hqSystem(.caption2, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    ForEach(report.issueItems) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(item.label) (\(item.status))").font(Font.hq(.caption).weight(.medium))
                            if let msg = item.message {
                                Text(msg).font(Font.hq(.caption2)).foregroundStyle(Color.hqOrange)
                            }
                            if let rec = item.recoveryPath {
                                Text("Recovery: \(rec)").font(Font.hqSystem(.caption2, design: .monospaced)).textSelection(.enabled)
                            }
                            if let recRec = item.recoveryRecordPath {
                                Text("Record: \(recRec)").font(Font.hqSystem(.caption2, design: .monospaced)).textSelection(.enabled)
                            }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Last Migration Report") }
                }
            }

            // External Providers
            if model.supportsMigrations {
                if model.loading && model.providers.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Scanning external memory providers…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        }
                    } header: {
                        HQSectionLabel { Text("External Memory Providers") }
                    }
                } else if model.providers.isEmpty {
                    Section {
                        Text("No external memory providers (Claude Code, Codex, etc.) detected on this gateway.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    } header: {
                        HQSectionLabel { Text("External Memory Providers") }
                    }
                } else {
                    ForEach(model.providers) { provider in
                        providerSection(provider)
                    }
                }
            }

            // Session Backfill
            if model.supportsSessionBackfill {
                backfillSection
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadPlan() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.loadPlan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.loading || model.busy)
            }
        }
        .alert(
            "Import from \(model.confirmingProvider?.label ?? "Provider")?",
            isPresented: Binding(
                get: { model.confirmingProvider != nil },
                set: { if !$0 { model.confirmingProvider = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.confirmingProvider = nil }
            if let p = model.confirmingProvider {
                Button(model.replaceExisting ? "Import & Replace" : "Import Selected") {
                    model.confirmingProvider = nil
                    Task { await model.applySelected(for: p) }
                }
            }
        } message: {
            if let p = model.confirmingProvider {
                let count = model.selectedIds(in: p).count
                Text(model.replaceExisting
                    ? "Import \(count) item(s) into \(model.selectedAgentId) and replace matching existing imports? OpenClaw writes a backup before overwriting."
                    : "Import \(count) planned item(s) into \(model.selectedAgentId)'s memory imports folder?")
            }
        }
        .alert("Rollback Session Backfill?", isPresented: $model.confirmingRollback) {
            Button("Cancel", role: .cancel) {}
            Button("Rollback", role: .destructive) {
                Task { await model.rollbackBackfill() }
            }
        } message: {
            Text("Remove all session-backfill diary and staged short-term entries for \(model.selectedAgentId)?")
        }
    }

    @ViewBuilder private func providerSection(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(provider.label).font(Font.hq(.headline))
                    if let desc = provider.description {
                        Text(desc).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
                Spacer()
                Text(provider.found ? "\(provider.total) file(s)" : "Not found")
                    .font(Font.hq(.caption).weight(.semibold))
                    .foregroundStyle(provider.found ? Color.hqTint : Color.hqLabel3)
            }

            if let err = provider.error {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqRed)
            }
            ForEach(provider.warnings, id: \.self) { w in
                Label(w, systemImage: "exclamationmark.circle")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqOrange)
            }
            if let src = provider.source {
                Text("Source: \(src)")
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
            }
            if let dst = provider.target {
                Text("Target: \(dst)")
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
            }

            if provider.found {
                ForEach(provider.collections) { coll in
                    let collKey = "\(provider.id)::\(coll.id)"
                    let expanded = model.expandedCollectionKeys.contains(collKey)
                    let selectableCount = coll.items.filter { OpenClawMigrationSelection.isSelectable(status: $0.status, overwrite: model.replaceExisting) }.count
                    let conflictCount = coll.items.filter { $0.status == "conflict" }.count
                    let allSelected = model.isCollectionFullySelected(coll, in: provider)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Button {
                                model.toggleCollection(coll, in: provider)
                            } label: {
                                Image(systemName: allSelected ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(selectableCount > 0 ? Color.hqTint : Color.hqLabel3)
                            }
                            .buttonStyle(.plain)
                            .disabled(selectableCount == 0 || model.busy)

                            Button {
                                if expanded { model.expandedCollectionKeys.remove(collKey) } else { model.expandedCollectionKeys.insert(collKey) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(coll.label).font(Font.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        let bits = [
                                            "\(selectableCount) ready",
                                            conflictCount > 0 ? "\(conflictCount) existing" : nil,
                                            "\(coll.items.count) total",
                                        ].compactMap { $0 }.joined(separator: " · ")
                                        Text(bits).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                                    }
                                    Spacer()
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        if expanded {
                            ForEach(coll.items) { item in
                                let canPick = OpenClawMigrationSelection.isSelectable(status: item.status, overwrite: model.replaceExisting)
                                let isPicked = canPick && (model.selectedItemIdsByProvider[provider.id]?.contains(item.id) == true)
                                Button {
                                    model.toggleItem(item, in: provider)
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: isPicked ? "checkmark.circle.fill" : (canPick ? "circle" : "minus.circle"))
                                            .font(Font.hq(.caption))
                                            .foregroundStyle(isPicked ? Color.hqTint : Color.hqLabel3)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.label)
                                                .font(Font.hqSystem(.caption, design: .monospaced))
                                                .foregroundStyle(canPick ? Color.hqLabel : Color.hqLabel2)
                                            if let note = item.reason ?? item.message {
                                                Text(note).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                            }
                                        }
                                        Spacer()
                                        Text(item.status.capitalized)
                                            .font(Font.hq(.caption2).weight(.semibold))
                                            .foregroundStyle(item.status == "planned" ? Color.hqGreen : (item.status == "conflict" ? Color.hqOrange : Color.hqLabel3))
                                    }
                                    .padding(.leading, 24)
                                }
                                .buttonStyle(.plain)
                                .disabled(!canPick || model.busy)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }

                let selectedCount = model.selectedIds(in: provider).count
                Button {
                    model.confirmingProvider = provider
                } label: {
                    Label(
                        model.busy ? "Importing…" : "Import Selected (\(selectedCount))",
                        systemImage: "square.and.arrow.down"
                    )
                }
                .disabled(selectedCount == 0 || model.busy || provider.planFingerprint == nil)
            }
        } header: {
            HQSectionLabel { Text(provider.label) }
        }
    }

    @ViewBuilder private var backfillSection: some View {
        Section {
            Toggle("Filter From Date", isOn: $model.useFromDate)
                .onChange(of: model.useFromDate) { _, _ in model.resetBackfillState() }
            if model.useFromDate {
                DatePicker("From", selection: $model.fromDate, displayedComponents: .date)
                    .onChange(of: model.fromDate) { _, _ in model.resetBackfillState() }
            }
            Toggle("Filter To Date", isOn: $model.useToDate)
                .onChange(of: model.useToDate) { _, _ in model.resetBackfillState() }
            if model.useToDate {
                DatePicker("To", selection: $model.toDate, displayedComponents: .date)
                    .onChange(of: model.toDate) { _, _ in model.resetBackfillState() }
            }

            Button {
                Task { await model.previewBackfill() }
            } label: {
                Label("Preview Session Backfill", systemImage: "eye")
            }
            .disabled(model.busy)

            Button {
                Task { await model.applyBackfill() }
            } label: {
                Label(model.busy ? "Running Cursor Backfill…" : "Apply Session Backfill", systemImage: "play.fill")
            }
            .disabled(model.busy)

            Button(role: .destructive) {
                model.confirmingRollback = true
            } label: {
                Label("Rollback Session Backfill", systemImage: "arrow.uturn.backward")
            }
            .disabled(model.busy)

            if let prog = model.backfillProgress {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Progress: Batch \(prog.batches) · \(prog.uniqueDays) day(s) · \(prog.totalStaged) staged · \(prog.totalCandidates) candidates")
                        .font(Font.hq(.footnote).weight(.medium))
                    if let warn = prog.warning {
                        Text(warn).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                    }
                }
            }

            if let rb = model.backfillRollbackResult {
                Text("Rollback removed \(rb.removedDiaryEntries) diary entr(y/ies) and \(rb.removedStagedEntries) staged item(s).")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }

            if let preview = model.backfillPreview {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(preview.candidates) candidate(s) across \(preview.days) day(s) (\(preview.staged) staged)")
                        .font(Font.hq(.footnote).weight(.medium))
                    if preview.truncated {
                        Label("More days available beyond the 14-day preview batch; Apply loops through all remaining days automatically.", systemImage: "info.circle")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqOrange)
                    }
                    ForEach(preview.perDay) { day in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(day.day).font(Font.hqSystem(.caption, design: .monospaced).weight(.semibold))
                                Spacer()
                                Text("\(day.candidateCount) candidate(s)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                            }
                            ForEach(Array(day.samples.prefix(3).enumerated()), id: \.offset) { _, snippet in
                                Text("• \(snippet)")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.vertical, 2)
            }
        } header: {
            HQSectionLabel { Text("Session Backfill") }
        } footer: {
            HQSectionFooter {
                Text("Processes past sessions in 14-day cursor batches until exhausted. Rollback removes only backfilled diary and staged entries.")
            }
        }
    }
}
