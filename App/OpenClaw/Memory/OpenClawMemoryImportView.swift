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
            title: OpenClawPageTitle.memoryImport,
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
        /// Where the file is copied from and to, as the plan names them.
        var source: String?
        var target: String?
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
                source: RosterText.trimmed(raw["source"]),
                target: RosterText.trimmed(raw["target"]),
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

// [openclaw-look] One column in the web's order, laid out once from the look kit's pieces: "Import assistant memory"
// (the destination agent, Replace existing imports), "From past sessions" (the date range, Backfill), one card per
// assistant with its files, then the result of the last import.
struct OpenClawMemoryImportView: View {
    @Bindable var model: OpenClawMemoryImportModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Assistant cards the person folded shut (a card with files starts open).
    @State private var foldedProviders: Set<String> = []

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        Group {
            if !model.isAdmin {
                OpenClawScopeGateView(
                    symbol: "lock.shield",
                    title: "Admin Scope Required",
                    message: "Memory import requires operator.admin access."
                )
                // The bar's refresh stays in every state (sheet 3).
                .toolbar {
                    ToolbarItem(placement: .primaryAction) { refreshButton.ocBarGlyph() }
                        .ocBarItem()
                }
            } else {
                page
            }
        }
    }

    private var page: some View {
        OCPage {
            OCPageHead(subtitle: "Bring Codex and Claude Code memory into an agent workspace.",
                       learnMore: URL(string: "https://docs.openclaw.ai/install/migrating")) {
                if wide { refreshButton.ocButton(iconOnly: true) }
            }
            assistantSection
            notices
            backfillSection
            providerCards
            if let report = model.lastApplyReport {
                reportCard(report)
            }
        }
        .refreshable { await model.loadPlan() }
        .toolbar {
            if !wide {
                ToolbarItem(placement: .primaryAction) { refreshButton.ocBarGlyph() }
                    .ocBarItem()
            }
        }
        .onChange(of: model.selectedAgentId) { _, _ in
            model.resetBackfillState()
            model.lastApplyReport = nil
            Task { await model.loadPlan() }
        }
        .onChange(of: model.useFromDate) { _, _ in model.resetBackfillState() }
        .onChange(of: model.fromDate) { _, _ in model.resetBackfillState() }
        .onChange(of: model.useToDate) { _, _ in model.resetBackfillState() }
        .onChange(of: model.toDate) { _, _ in model.resetBackfillState() }
        .alert(
            "Import from \(model.confirmingProvider?.label ?? "this assistant")?",
            isPresented: Binding(
                get: { !wide && model.confirmingProvider != nil },
                set: { if !$0 { model.confirmingProvider = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.confirmingProvider = nil }
            if let provider = model.confirmingProvider {
                Button(confirmButtonTitle) { confirmImport(provider) }
            }
        } message: {
            if let provider = model.confirmingProvider {
                Text(confirmLines(provider).joined(separator: " "))
            }
        }
        .sheet(isPresented: Binding(
            get: { wide && model.confirmingProvider != nil },
            set: { if !$0 { model.confirmingProvider = nil } }
        )) {
            if let provider = model.confirmingProvider {
                confirmSheet(provider)
                    .presentationSizing(.form) // the small centred dialog of sheet 2
            }
        }
        .alert("Rollback session backfill?", isPresented: $model.confirmingRollback) {
            Button("Cancel", role: .cancel) {}
            Button("Rollback", role: .destructive) {
                Task { await model.rollbackBackfill() }
            }
        } message: {
            Text("Remove diary entries and staged memories created by session backfill for this agent. Session backfill cursors are rewound, so the same candidates can be staged again.")
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await model.loadPlan() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .disabled(model.loading || model.busy)
        .accessibilityLabel("Refresh")
    }

    @ViewBuilder private var notices: some View {
        if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
        if let error = model.errorMessage {
            OCNotice(error, tone: .bad) {
                if model.providers.isEmpty && model.supportsMigrations {
                    Button("Refresh") { Task { await model.loadPlan() } }
                        .ocButton()
                        .disabled(model.loading || model.busy)
                }
            }
        }
    }

    private var agentLabel: String {
        model.agentChoices.first(where: { $0.id == model.selectedAgentId })?.label ?? model.selectedAgentId
    }

    private func rowTitles(_ title: String, _ subtitle: String?) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
            if let subtitle {
                Text(subtitle).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func greyRow(_ text: String, tone: OCTone = .neutral) -> some View {
        Text(text)
            .font(Font.hq(.caption))
            .foregroundStyle(tone.color)
            .fixedSize(horizontal: false, vertical: true)
            .ocMemoryRowRoom()
    }

    // MARK: Import assistant memory

    private var assistantSection: some View {
        OCMemorySection("Import assistant memory",
                        help: "Review Codex consolidated memory and Claude Code auto-memory before copying it into OpenClaw.") {
            if model.agentChoices.count > 1 {
                Menu {
                    Picker("Destination agent", selection: $model.selectedAgentId) {
                        ForEach(model.agentChoices) { choice in
                            Text(choice.label).tag(choice.id)
                        }
                    }
                } label: {
                    // The web's field: the grey label, the bot's round face, its name as stored and a down chevron.
                    HStack(spacing: dp(8)) {
                        Text("Destination agent").foregroundStyle(Color.hqLabel2)
                        if let bot = model.bots.first(where: { $0.id == model.selectedAgentId }) {
                            HeadImage(raw: bot.head, profile: bot.id, size: dp(20))
                                .clipShape(Circle())
                                .accessibilityHidden(true)
                        }
                        Text(agentLabel).lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down")
                            .font(Font.hq(.caption2, weight: .semibold))
                            .foregroundStyle(Color.hqLabel2)
                            .accessibilityHidden(true)
                    }
                    .ocField()
                }
                .accessibilityLabel("Destination agent")
                .accessibilityValue(agentLabel)
            }
            OCRows {
                OCToggleRow("Replace existing imports",
                            subtitle: "Preview conflicts again and preserve item backups before replacement.",
                            isOn: Binding(
                                get: { model.replaceExisting },
                                set: { next in Task { await model.toggleReplaceExisting(next) } }
                            ))
                    .disabled(model.loading || model.busy)
                if let workspace = model.workspacePath {
                    Text(workspace)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .foregroundStyle(Color.hqLabel3)
                        .textSelection(.enabled)
                        .ocMemoryRowRoom()
                }
            }
        }
    }

    // MARK: From past sessions (`memory.sessionBackfill.*`)

    private var backfillSection: some View {
        OCMemorySection("From past sessions",
                        help: "Stage trusted memories from earlier agent sessions. Dreaming promotes the useful ones into long-term memory.") {
            if model.supportsSessionBackfill {
                OCRows {
                    dateRangeRow
                    backfillButtonsRow
                    backfillResultRows
                    backfillPreviewRows
                    greyRow("Past chats are processed in 14-day batches until done. Rollback removes only what Backfill added.")
                }
            } else {
                OCCard { OCHint("Session backfill is unavailable on this Gateway.") }
            }
        }
    }

    private var dateRangeRow: some View {
        let titles = rowTitles("Session date range", "Leave either date blank to scan the full available range.")
        let fields = ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: dp(12)) {
                dateFields
            }
            VStack(alignment: .leading, spacing: dp(8)) {
                dateFields
            }
        }
        return Group {
            if wide {
                HStack(alignment: .center, spacing: dp(12)) {
                    titles
                    Spacer(minLength: 0)
                    fields
                }
            } else {
                VStack(alignment: .leading, spacing: dp(10)) {
                    titles
                    fields
                }
            }
        }
        .ocMemoryRowRoom()
    }

    @ViewBuilder private var dateFields: some View {
        dateField("From", isSet: $model.useFromDate, date: $model.fromDate)
        dateField("To", isSet: $model.useToDate, date: $model.toDate)
    }

    /// The selected date uses the system locale and can be cleared independently.
    private func dateField(_ name: String, isSet: Binding<Bool>, date: Binding<Date>) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCHint(name)
            if isSet.wrappedValue {
                HStack(spacing: dp(6)) {
                    DatePicker(name, selection: date, displayedComponents: .date)
                        .labelsHidden()
                    Button {
                        isSet.wrappedValue = false
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.hqLabel3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear the \(name.lowercased()) date")
                }
            } else {
                Button {
                    isSet.wrappedValue = true
                } label: {
                    HStack(spacing: dp(8)) {
                        Text("Set date").foregroundStyle(Color.hqLabel2)
                        Image(systemName: "calendar").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
                    }
                    .ocField()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Set the \(name.lowercased()) date")
            }
        }
    }

    /// Preview, Apply and Rollback. `tight` closes them up and drops Preview's eye so the three fit beside "Backfill" on
    /// a phone (the mockup keeps them on the row, at its right) before the row gives up and stacks them under it.
    private func backfillButtons(tight: Bool = false) -> some View {
        HStack(spacing: dp(tight ? 6 : 8)) {
            Button {
                Task { await model.previewBackfill() }
            } label: {
                if tight { Text("Preview") } else { Label("Preview", systemImage: "eye") }
            }
            .ocButton()
            Button(model.busy && model.backfillProgress != nil ? "Applying…" : "Apply") {
                Task { await model.applyBackfill() }
            }
            .ocButton(.primary)
            Button("Rollback") {
                model.confirmingRollback = true
            }
            .ocButton(.danger)
            // The web's Rollback is red-tinted, not a bare outline: the look's danger button gets the tint behind it.
            .background {
                if OCLook.on {
                    RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
                        .fill(Color.hqRed.opacity(0.12))
                }
            }
        }
        .disabled(model.busy)
    }

    private var backfillButtonsRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: dp(12)) {
                rowTitles("Backfill", nil)
                Spacer(minLength: 0)
                backfillButtons()
            }
            HStack(spacing: dp(8)) {
                rowTitles("Backfill", nil)
                Spacer(minLength: 0)
                backfillButtons(tight: true)
            }
            VStack(alignment: .leading, spacing: dp(10)) {
                rowTitles("Backfill", nil)
                backfillButtons()
            }
        }
        .ocMemoryRowRoom()
    }

    /// Live progress, the finished line and the rollback line, as grey rows in the card.
    @ViewBuilder private var backfillResultRows: some View {
        if let progress = model.backfillProgress {
            greyRow("Processed \(OCMemoryText.count(progress.uniqueDays, "day", "days")) · \(progress.totalStaged.formatted()) staged")
            if let warning = progress.warning {
                greyRow(warning, tone: .warn)
            }
            if progress.exhausted || !model.busy {
                greyRow("\(progress.totalStaged.formatted()) staged; promotion happens via dreaming")
            }
        }
        if let rollback = model.backfillRollbackResult {
            greyRow("Session backfill rolled back · \(OCMemoryText.count(rollback.removedDiaryEntries, "diary entry", "diary entries")) and \(OCMemoryText.count(rollback.removedStagedEntries, "staged entry", "staged entries")) removed")
        }
    }

    @ViewBuilder private var backfillPreviewRows: some View {
        if let preview = model.backfillPreview {
            if preview.candidates == 0 {
                greyRow("No new trusted session candidates were found.")
            } else {
                VStack(alignment: .leading, spacing: dp(8)) {
                    rowTitles("\(OCMemoryText.count(preview.candidates, "candidate", "candidates")) across \(OCMemoryText.count(preview.days, "day", "days"))",
                              preview.truncated
                                ? "This preview shows the first bounded batch. Apply continues through the remaining candidates."
                                : nil)
                    ForEach(preview.perDay) { day in
                        VStack(alignment: .leading, spacing: dp(2)) {
                            HStack {
                                Text(day.day)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel)
                                Spacer(minLength: 0)
                                Text(OCMemoryText.count(day.candidateCount, "candidate", "candidates"))
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                            ForEach(Array(day.samples.prefix(3).enumerated()), id: \.offset) { _, sample in
                                Text("• \(sample)")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
                .ocMemoryRowRoom()
            }
        }
    }

    // MARK: Assistants (`migrations.memory.plan` & `apply`)

    @ViewBuilder private var providerCards: some View {
        if !model.supportsMigrations {
            EmptyView()
        } else if model.loading && model.providers.isEmpty {
            HQDelayedProgressView(label: "Looking for memory from other assistants…")
        } else if model.providers.isEmpty {
            if model.errorMessage == nil {
                OCCard { OCHint("No importable memory found on the gateway computer.") }
            }
        } else {
            ForEach(model.providers) { provider in
                providerCard(provider)
            }
        }
    }

    private func initials(_ name: String) -> String {
        let words = name.split(separator: " ")
        if words.count >= 2 { return words.prefix(2).compactMap { word in word.first.map { String($0) } }.joined().uppercased() }
        return String(name.prefix(2)).uppercased()
    }

    private func tile(_ name: String) -> some View {
        Text(initials(name))
            .font(Font.hq(.caption, weight: .bold))
            .foregroundStyle(Color.hqOnTint)
            .frame(width: dp(36), height: dp(36))
            .background(OCColor.accent, in: RoundedRectangle(cornerRadius: OCLook.radius(.small), style: .continuous))
            .accessibilityHidden(true)
    }

    private func filesChip(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> String {
        guard provider.found else { return "Not found" }
        var text = OCMemoryText.count(provider.total, "file", "files")
        if provider.conflicts > 0 { text += " · \(provider.conflicts.formatted()) existing" }
        return text
    }

    private func isOpen(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> Bool {
        provider.found && !foldedProviders.contains(provider.id)
    }

    private func providerCard(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        OCRows {
            providerHead(provider)
            providerFacts(provider)
            if isOpen(provider) {
                OCLabel("Review files").ocMemoryRowRoom()
                providerFiles(provider)
                providerFoot(provider)
            }
        }
    }

    private func providerHead(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        let open = isOpen(provider)
        return Button {
            OCMemoryMotion.fold { if foldedProviders.contains(provider.id) { foldedProviders.remove(provider.id) } else { foldedProviders.insert(provider.id) } }
        } label: {
            HStack(alignment: .center, spacing: dp(12)) {
                tile(provider.label)
                rowTitles(provider.label, provider.description ?? "Import assistant memory into this agent workspace.")
                Spacer(minLength: 0)
                OCChip(filesChip(provider))
                if provider.found {
                    Image(systemName: "chevron.right")
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(Color.hqLabel3)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
            }
            .ocMemoryRowRoom()
        }
        .ocPress()
        .disabled(!provider.found)
        .accessibilityValue(provider.found ? (open ? "Open" : "Closed") : "")
    }

    /// What the plan says about the assistant beyond its files: an error, warnings, where it reads and writes.
    @ViewBuilder private func providerFacts(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        if let error = provider.error {
            greyRow(error, tone: .bad)
        }
        ForEach(Array(provider.warnings.enumerated()), id: \.offset) { _, warning in
            greyRow(warning, tone: .warn)
        }
        if isOpen(provider), provider.source != nil || provider.target != nil {
            VStack(alignment: .leading, spacing: dp(2)) {
                if let source = provider.source { pathLine("Source", source) }
                if let target = provider.target { pathLine("Destination", target) }
            }
            .ocMemoryRowRoom()
        }
    }

    private func pathLine(_ name: String, _ path: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
            Text(name).foregroundStyle(Color.hqLabel3)
            Text(path).foregroundStyle(Color.hqLabel2).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
        .font(Font.hqSystem(.caption, design: .monospaced))
    }

    /// The files: straight under "Review files" when the assistant has one group, under a folding group row
    /// (with its own tick for the whole group) when it has several.
    @ViewBuilder private func providerFiles(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        ForEach(provider.collections) { collection in
            let key = "\(provider.id)::\(collection.id)"
            let single = provider.collections.count == 1
            if !single {
                collectionRow(collection, in: provider, key: key)
            }
            if single || model.expandedCollectionKeys.contains(key) {
                ForEach(collection.items) { item in
                    fileRow(item, in: provider, indented: !single)
                }
            }
        }
    }

    private func collectionRow(_ collection: OpenClawMemoryImportModel.MigrationCollection,
                               in provider: OpenClawMemoryImportModel.MigrationProvider, key: String) -> some View {
        let open = model.expandedCollectionKeys.contains(key)
        let ready = collection.items.filter { OpenClawMigrationSelection.isSelectable(status: $0.status, overwrite: model.replaceExisting) }.count
        let existing = collection.items.filter { $0.status == "conflict" }.count
        let all = model.isCollectionFullySelected(collection, in: provider)
        let facts = [
            "\(ready.formatted()) ready",
            existing > 0 ? "\(existing.formatted()) existing" : nil,
            "\(collection.items.count.formatted()) total",
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .center, spacing: dp(10)) {
            Button {
                model.toggleCollection(collection, in: provider)
            } label: {
                Image(systemName: all ? "checkmark.square.fill" : "square")
                    .font(Font.hq(.body))
                    .foregroundStyle(ready > 0 ? OCColor.accentText : Color.hqLabel3)
            }
            .buttonStyle(.plain)
            .disabled(ready == 0 || model.busy)
            .accessibilityLabel("Select all files in \(collection.label)")
            .accessibilityValue(all ? "Selected" : "Not selected")

            Button {
                OCMemoryMotion.fold { if open { model.expandedCollectionKeys.remove(key) } else { model.expandedCollectionKeys.insert(key) } }
            } label: {
                HStack(spacing: dp(8)) {
                    rowTitles(collection.label, facts)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(Font.hq(.footnote, weight: .semibold))
                        .foregroundStyle(Color.hqLabel3)
                        .rotationEffect(.degrees(open ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityValue(open ? "Open" : "Closed")
        }
        .ocMemoryRowRoom()
    }

    /// The web's two words (Ready, Existing), and plain words for the states only HQ shows.
    private func statusChip(_ status: String) -> (text: String, tone: OCTone) {
        switch status {
        case "planned": return ("Ready", .ok)
        case "conflict": return ("Existing", .neutral)
        case "migrated": return ("Imported", .ok)
        case "error": return ("Error", .bad)
        case "warning": return ("Warning", .warn)
        default: return (status.capitalized, .neutral)
        }
    }

    private func fileRow(_ item: OpenClawMemoryImportModel.MigrationItem,
                         in provider: OpenClawMemoryImportModel.MigrationProvider, indented: Bool) -> some View {
        let canPick = OpenClawMigrationSelection.isSelectable(status: item.status, overwrite: model.replaceExisting)
        let picked = canPick && (model.selectedItemIdsByProvider[provider.id]?.contains(item.id) == true)
        let chip = statusChip(item.status)
        return Button {
            model.toggleItem(item, in: provider)
        } label: {
            HStack(alignment: .top, spacing: dp(10)) {
                Image(systemName: picked ? "checkmark.square.fill" : (canPick ? "square" : "minus.square"))
                    .font(Font.hq(.body))
                    .foregroundStyle(picked ? OCColor.accentText : Color.hqLabel3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                        Text(item.label)
                            .font(OCLook.mono)
                            .foregroundStyle(canPick ? Color.hqLabel : Color.hqLabel2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        OCChip(chip.text, tone: chip.tone)
                    }
                    if let source = item.source { pathLine("Source", source) }
                    if let target = item.target { pathLine("Destination", target) }
                    if let note = item.reason ?? item.message {
                        Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
            .padding(.leading, indented ? dp(24) : 0)
            .ocMemoryRowRoom()
        }
        .ocPress()
        .disabled(!canPick || model.busy)
        .accessibilityValue(picked ? "Selected" : "Not selected")
    }

    private func providerFoot(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        let selected = model.selectedIds(in: provider).count
        return HStack(spacing: dp(10)) {
            OCHint(selected == 0 ? "Select at least one file" : "\(selected.formatted()) selected")
            Spacer(minLength: 0)
            Button {
                model.confirmingProvider = provider
            } label: {
                Label(model.busy ? "Importing…" : "Import selected", systemImage: "square.and.arrow.down")
            }
            .ocButton(.primary)
            .disabled(selected == 0 || model.busy || provider.planFingerprint == nil)
        }
        .ocMemoryRowRoom()
    }

    // MARK: Confirm

    private var confirmButtonTitle: String { model.replaceExisting ? "Import & Replace" : "Import memory" }

    private func confirmImport(_ provider: OpenClawMemoryImportModel.MigrationProvider) {
        model.confirmingProvider = nil
        Task { await model.applySelected(for: provider) }
    }

    private func confirmLines(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> [String] {
        let count = model.selectedIds(in: provider).count
        var lines = [
            count == 1
                ? "Copy 1 selected memory file into this agent workspace."
                : "Copy \(count.formatted()) selected memory files into this agent workspace.",
            "OpenClaw creates a verified pre-import backup before copying memory.",
        ]
        if model.replaceExisting {
            lines.append("Existing destination files will be backed up in the migration report before replacement.")
        }
        return lines
    }

    /// The confirm as a small sheet in a wide pane: the facts in a card, the backup line as a callout.
    private func confirmSheet(_ provider: OpenClawMemoryImportModel.MigrationProvider) -> some View {
        let lines = confirmLines(provider)
        let chosen = Set(model.selectedIds(in: provider))
        let items = provider.items.filter { chosen.contains($0.id) }
        return ScrollView {
            VStack(alignment: .leading, spacing: dp(14)) {
                HStack(spacing: dp(12)) {
                    tile(provider.label)
                    Text("Import from \(provider.label)?")
                        .font(Font.hq(.title3, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                }
                OCHint(lines[0])
                OCRows {
                    OCRow("Destination agent", value: agentLabel)
                    ForEach(Array(items.prefix(8))) { item in
                        OCRow(item.label, value: statusChip(item.status).text)
                    }
                    if items.count > 8 {
                        OCRow("And \(OCMemoryText.count(items.count - 8, "more file", "more files"))")
                    }
                }
                OCNotice(lines[1])
                if lines.count > 2 {
                    OCNotice(lines[2], tone: .warn)
                }
                HStack(spacing: dp(8)) {
                    Spacer(minLength: 0)
                    Button("Cancel") { model.confirmingProvider = nil }
                        .ocButton(.ghost)
                    Button(confirmButtonTitle) { confirmImport(provider) }
                        .ocButton(.primary)
                }
            }
            .padding(dp(20))
        }
        .background(OCColor.page.ignoresSafeArea())
        .tint(OCColor.accentText)
    }

    // MARK: Result of the last import

    private func reportCard(_ report: OpenClawMemoryImportModel.ApplyReport) -> some View {
        let line: String = {
            if report.isIncomplete {
                return "\(report.migrated.formatted()) imported · \(report.errors.formatted()) failed · \(OCMemoryText.count(report.conflicts, "conflict", "conflicts"))"
            }
            let imported = "\(OCMemoryText.count(report.migrated, "file", "files")) imported"
            return report.reportDir.map { "\(imported) · report saved: \($0)" } ?? imported
        }()
        return OCRows {
            HStack(alignment: .top, spacing: dp(10)) {
                Image(systemName: report.isIncomplete ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(Font.hq(.body))
                    .foregroundStyle(report.isIncomplete ? Color.hqOrange : Color.hqGreen)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(report.isIncomplete ? "Import incomplete" : "Import complete")
                        .font(OCLook.rowTitle.weight(.semibold))
                        .foregroundStyle(Color.hqLabel)
                    Text(line)
                        .font(OCLook.rowNote)
                        .foregroundStyle(Color.hqLabel2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(report.providerLabel)
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel3)
                }
            }
            .ocMemoryRowRoom()
            if report.isIncomplete, let folder = report.reportDir {
                reportPath("Report", "Report folder", folder)
            }
            if let backup = report.backupPath {
                reportPath("Backup", "Pre-import backup", backup)
            }
            ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, warning in
                greyRow(warning, tone: .warn)
            }
            ForEach(report.issueItems) { item in
                reportItemRows(item)
            }
        }
    }

    /// One row per path a file has to show, and its message when it has one.
    @ViewBuilder private func reportItemRows(_ item: OpenClawMemoryImportModel.ApplyItemOutcome) -> some View {
        if let message = item.message {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text("\(item.label) (\(item.status))")
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                Text(message).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .ocMemoryRowRoom()
        }
        if let path = item.recoveryPath { reportPath(item.label, "Recovery file", path) }
        if let path = item.recoveryRecordPath { reportPath(item.label, "Recovery journal", path) }
        if let path = item.backupPath { reportPath(item.label, "Item backup", path) }
    }

    private func reportPath(_ name: String, _ kind: String, _ path: String) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(name)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel)
                OCHint(kind)
            }
            Text(path)
                .font(Font.hqSystem(.caption, design: .monospaced))
                .foregroundStyle(Color.hqLabel2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .ocMemoryRowRoom()
    }
}
