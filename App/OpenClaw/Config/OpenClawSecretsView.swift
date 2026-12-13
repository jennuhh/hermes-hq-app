// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift): the web Secrets table in a wide
// pane, three short lines per secret on a phone. On screen the kinds are "Protected secret" (secret) and
// "Agent-readable environment" (env); the gateway values do not change.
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
        let page = MorePageController(title: OpenClawPageTitle.secrets, identifier: "openclaw.secrets.page", OpenClawSecretsView(model: model))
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

    /// Names that look like keys, tokens or passwords import as protected secrets.
    var bulkAutoProtect = true
    /// A line's access as the person picked it in the preview, by name.
    var bulkKindOverrides: [String: String] = [:]

    // Delete confirmation
    var pendingDelete: Entry?
    /// A protected secret the person asked to make agent-readable: asked about first.
    var pendingReadable: Entry?

    static let protectedHint = "Hidden after save and inert unless referenced by a SecretRef or used through enabled destination-bound Gateway egress. It is never directly readable."
    static let readableHint = "Visible to admins and plaintext to Gateway-hosted agent commands. The agent can print, transmit, or persist it. Applies from the next run."

    /// The kind as the page names it.
    static func accessName(_ kind: String) -> String {
        kind == "secret" ? "Protected secret" : "Agent-readable environment"
    }

    static func accessSymbol(_ kind: String) -> String { kind == "secret" ? "lock" : "eye" }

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
                || Self.accessName(e.kind).lowercased().contains(q)
                || e.allowedHosts.contains { $0.lowercased().contains(q) }
        }
    }

    var parsedBulkPreview: OpenClawSecretsValidator.DotEnvParseResult {
        OpenClawSecretsValidator.parseDotEnv(bulkEnvText)
    }

    /// The pasted lines as they will be saved: the person's pick first, then the automatic guess (or plain
    /// environment when that is off).
    var bulkEntries: [OpenClawSecretsValidator.ParsedDotEnvEntry] {
        parsedBulkPreview.entries.map { item in
            var out = item
            out.kind = bulkKindOverrides[item.name] ?? (bulkAutoProtect ? item.kind : "env")
            return out
        }
    }

    /// The Access menu on a row. To protected saves at once (the value is known); to agent-readable asks first.
    func requestAccess(_ entry: Entry, kind: String) {
        guard entry.kind != kind, !busy else { return }
        if kind == "env" {
            pendingReadable = entry
        } else {
            Task { await makeProtected(entry) }
        }
    }

    /// A protected value is never sent back, so the new agent-readable value has to be typed: the editor opens on it.
    func confirmReadable(_ entry: Entry) {
        openEdit(entry)
        draftKind = "env"
        draftValue = ""
        userPinnedKind = true
    }

    private func makeProtected(_ entry: Entry) async {
        let built = OpenClawSecretsValidator.buildSetParams(
            name: entry.name,
            value: entry.value ?? "",
            kind: "secret",
            allowedHostsRaw: "",
            includeAllowedHosts: false
        )
        guard case .success(let params) = built else {
            // An empty or masked value cannot be a secret: the editor asks for a real one.
            openEdit(entry)
            draftKind = "secret"
            draftValue = ""
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("secrets.store.set", params: params, timeout: .seconds(20))
            noticeMessage = Self.savedNotice(name: entry.name, kind: "secret", warnings: res["warningCount"]?.int ?? 0,
                                             reloaded: res["reloaded"]?.bool ?? true)
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            await load()
        }
    }

    static func savedNotice(name: String, kind: String, warnings: Int, reloaded: Bool = true) -> String {
        var text = kind == "secret"
            ? "Saved \(name) as Protected secret. Add a SecretRef or enable destination-bound Gateway egress to use it."
            : "Saved \(name) as Agent-readable environment. It applies from the next run."
        if warnings > 0 {
            text += warnings == 1 ? " 1 reload warning." : " \(warnings) reload warnings."
        } else if !reloaded {
            text += " No active config refers to it yet, so nothing was reloaded."
        }
        return text
    }

    func load() async {
        guard isAdmin else { return }
        loading = true
        // A write can fail after persistence. Refresh the list without erasing the action's error.
        if !busy { errorMessage = nil }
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
            let failure = OpenClawErrors.message(for: error)
            errorMessage = errorMessage.map { "\($0) Couldn’t refresh the list. \(failure)" } ?? failure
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
        guard !busy else { return }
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
                let savedKind = params["kind"]?.string ?? draftKind
                noticeMessage = Self.savedNotice(name: savedName, kind: savedKind, warnings: res["warningCount"]?.int ?? 0,
                                                 reloaded: res["reloaded"]?.bool ?? true)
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
        guard !busy else { return }
        let parsed = parsedBulkPreview
        let items = bulkEntries
        guard !items.isEmpty else {
            errorMessage = "No valid KEY=VALUE lines found to import."
            return
        }
        busy = true
        errorMessage = nil
        noticeMessage = nil
        bulkStatus = nil
        defer { busy = false }

        var succeeded = 0
        var protected = 0
        var failedLines: [String] = parsed.invalidLines
        var lastErr: String?
        for item in items {
            do {
                _ = try await client.openClawNativeRequest("secrets.store.set", params: .object([
                    "name": .string(item.name),
                    "value": .string(item.value),
                    "kind": .string(item.kind),
                ]), timeout: .seconds(20))
                succeeded += 1
                if item.kind == "secret" { protected += 1 }
            } catch {
                failedLines.append(item.rawLine)
                lastErr = "\(item.name): \(OpenClawErrors.message(for: error))"
            }
        }

        if failedLines.isEmpty {
            bulkEnvText = ""
            bulkKindOverrides = [:]
            showingBulkImport = false
            let noun = succeeded == 1 ? "1 entry" : "\(succeeded) entries"
            noticeMessage = "Saved \(noun) (\(protected) protected, \(succeeded - protected) agent-readable)."
        } else {
            bulkEnvText = failedLines.joined(separator: "\n")
            bulkStatus = "Saved \(succeeded). \(failedLines.count == 1 ? "1 line" : "\(failedLines.count) lines") failed and stayed here to try again."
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
    @Environment(\.horizontalSizeClass) private var sizeClass

    @Environment(\.dynamicTypeSize) private var typeSize

    private var wide: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }
    private typealias Entry = OpenClawSecretsModel.Entry

    var body: some View {
        Group {
            if !model.isAdmin {
                OpenClawScopeGateView(
                    symbol: "lock.shield",
                    title: "Admin Scope Required",
                    message: "Managing OpenClaw team secrets and environment variables requires `operator.admin` scope."
                )
            } else {
                secretsPage
            }
        }
    }

    private var secretsPage: some View {
        OCPage(subtitle: "Protected secrets stay hidden. Agents can read environment values.") {
            if wide { reloadButton }
        } content: {
            if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
            if let err = model.errorMessage, !model.entries.isEmpty, !model.showingEditor, !model.showingBulkImport {
                OCNotice(err, tone: .bad)
            }
            countRow
            if !wide { filterField }
            tableCard
            if wide { explanations }
        }
        .refreshable { await model.load() }
        .toolbar {
            if !wide {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await model.reloadSecrets() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(model.busy)
                    .accessibilityLabel("Reload secrets on gateway")
                    .ocBarGlyph()
                }
                .ocBarItem()
            }
        }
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
        .alert(
            "Make \(model.pendingReadable?.name ?? "this secret") agent-readable?",
            isPresented: Binding(
                get: { model.pendingReadable != nil },
                set: { if !$0 { model.pendingReadable = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.pendingReadable = nil }
            if let entry = model.pendingReadable {
                Button("Continue") {
                    model.pendingReadable = nil
                    model.confirmReadable(entry)
                }
            }
        } message: {
            Text("\(OpenClawSecretsModel.readableHint) The stored value is never shown, so you type the value again on the next screen.")
        }
        .sheet(isPresented: $model.showingEditor, onDismiss: { model.draftValue = "" }) {
            OpenClawSecretEditorSheet(model: model)
        }
        .sheet(isPresented: $model.showingBulkImport, onDismiss: {
            model.bulkEnvText = ""
            model.bulkKindOverrides = [:]
            model.bulkStatus = nil
        }) {
            OpenClawSecretsBulkSheet(model: model)
                .presentationSizing(.page)
        }
    }

    // MARK: Head

    private var reloadButton: some View {
        Button {
            Task { await model.reloadSecrets() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .ocButton(.secondary, iconOnly: true)
        .disabled(model.busy)
        .accessibilityLabel("Reload secrets on gateway")
        .accessibilityIdentifier("openclaw.secrets.reload")
    }

    private var filterField: some View {
        OCSearchField("Filter by name, access, or host…", text: $model.searchQuery)
            .accessibilityIdentifier("openclaw.secrets.filter")
    }

    /// "Secrets" with how many in a small filled badge (the kit's label draws its count as plain grey words).
    private var countLabel: some View {
        let count = model.filteredEntries.count
        return HStack(alignment: .center, spacing: dp(6)) {
            OCLabel("Secrets")
            Text(count.formatted())
                .font(Font.hq(.caption2, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.hqLabel2)
                .padding(.horizontal, dp(6))
                .padding(.vertical, dp(1))
                .background(OCColor.inset, in: Capsule())
                .overlay {
                    if OCLook.on { Capsule().strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) }
                }
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityLabel("Secrets, \(count)")
    }

    private var countRow: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: dp(8)))
            : AnyLayout(HStackLayout(alignment: .center, spacing: dp(8)))
        return layout {
            countLabel
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            if wide { filterField.frame(width: dp(280)) }
            Button("Bulk Add") {
                model.errorMessage = nil
                model.bulkStatus = nil
                model.showingBulkImport = true
            }
            .ocButton()
            .disabled(model.busy)
            .accessibilityIdentifier("openclaw.secrets.bulkAdd")
            Button {
                model.openAdd()
            } label: {
                Label("Add", systemImage: "plus")
            }
            .ocButton(.primary)
            .disabled(model.busy)
            .accessibilityIdentifier("openclaw.secrets.add")
        }
    }

    // MARK: Table

    @ViewBuilder private var tableCard: some View {
        if model.loading && model.entries.isEmpty {
            OCCard {
                VStack(spacing: dp(8)) {
                    ProgressView()
                    Text("Loading secrets…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, dp(32))
                .accessibilityElement(children: .combine)
            }
        } else if model.filteredEntries.isEmpty {
            OCCard {
                if model.entries.isEmpty, let error = model.errorMessage {
                    OCEmpty("Secrets unavailable", message: error, systemImage: "exclamationmark.triangle") {
                        Button("Try Again") { Task { await model.load() } }.ocButton().disabled(model.busy)
                    }
                } else if model.entries.isEmpty {
                    OCEmpty("No secrets yet", message: "Use Add for one value or Bulk Add to import a .env file.", systemImage: "key")
                } else {
                    OCEmpty("No matching entries", systemImage: "magnifyingglass") {
                        Button("Clear Search") { model.searchQuery = "" }.ocButton()
                    }
                }
            }
        } else if wide {
            wideTable
        } else {
            compactList
        }
    }

    private static func valueText(_ entry: Entry) -> String {
        guard entry.kind == "env" else { return "••••••••" }
        if let value = entry.value, !value.isEmpty { return value }
        return "Empty"
    }

    private static func hostsText(_ entry: Entry) -> String {
        entry.kind == "secret" && !entry.allowedHosts.isEmpty ? entry.allowedHosts.joined(separator: ", ") : "None"
    }

    private static func updatedText(_ entry: Entry) -> String {
        [
            OpenClawSecretsModel.formatRelativeMs(entry.updatedAtMs),
            entry.updatedBy.map { "by \($0)" },
        ].compactMap { $0 }.joined(separator: " ")
    }

    private func accessMenu(_ entry: Entry) -> some View {
        let name = OpenClawSecretsModel.accessName(entry.kind)
        return Menu {
            ForEach(["secret", "env"], id: \.self) { kind in
                Button {
                    model.requestAccess(entry, kind: kind)
                } label: {
                    if entry.kind == kind {
                        Label(OpenClawSecretsModel.accessName(kind), systemImage: "checkmark")
                    } else {
                        Text(OpenClawSecretsModel.accessName(kind))
                    }
                }
            }
        } label: {
            if wide {
                OCMenuLabel(text: name, systemImage: OpenClawSecretsModel.accessSymbol(entry.kind))
            } else {
                accessChip(entry, name: name)
            }
        }
        .disabled(model.busy)
        .accessibilityLabel("Access for \(entry.name)")
        .accessibilityValue(name)
    }

    /// The phone row's access pill, with the mark that says it opens a menu: a down chevron in the look, iOS's
    /// up-down one with it off. Drawn as the kit's chip is, which has no place for a trailing mark.
    private func accessChip(_ entry: Entry, name: String) -> some View {
        let look = OCLook.on
        let warn = entry.kind == "env"
        let ink = warn ? OCTone.warn.color : Color.hqLabel
        return HStack(spacing: dp(6)) {
            Image(systemName: OpenClawSecretsModel.accessSymbol(entry.kind)).accessibilityHidden(true)
            Text(name).lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
            Image(systemName: look ? "chevron.down" : "chevron.up.chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(warn ? ink.opacity(0.68) : Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .font(Font.hq(.caption))
        .foregroundStyle(ink)
        .padding(.horizontal, dp(10))
        .padding(.vertical, dp(4))
        .background(warn ? OCTone.warn.color.opacity(look ? 0.08 : 0.14) : (look ? Color.clear : OCColor.inset), in: Capsule())
        .overlay {
            if look {
                Capsule().strokeBorder(warn ? OCTone.warn.color.opacity(0.32) : OCColor.strongEdge, lineWidth: HQShape.hairline)
            }
        }
        .contentShape(Capsule())
    }

    @ViewBuilder private func rowActions(_ entry: Entry) -> some View {
        Button("Edit", systemImage: "pencil") { model.openEdit(entry) }
        Button("Delete", systemImage: "trash", role: .destructive) { model.pendingDelete = entry }
            .disabled(model.busy)
    }

    private func actionsMenu(_ entry: Entry) -> some View {
        Menu {
            rowActions(entry)
        } label: {
            Image(systemName: "ellipsis")
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .frame(width: dp(44), height: dp(36))
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Actions for \(entry.name)")
    }

    private var compactList: some View {
        OCRows {
            ForEach(model.filteredEntries) { entry in
                compactRow(entry)
            }
        }
    }

    private func compactRow(_ entry: Entry) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .center, spacing: dp(8)) {
                Text(entry.name)
                    .font(OCLook.mono.weight(.semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                actionsMenu(entry)
            }
            let value = Text(Self.valueText(entry))
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .truncationMode(.tail)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(8)) {
                    accessMenu(entry).fixedSize()
                    value.fixedSize()
                }
                VStack(alignment: .leading, spacing: dp(6)) {
                    accessMenu(entry)
                    value
                }
            }
            compactFoot(entry)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { model.openEdit(entry) }
        .contextMenu { rowActions(entry) }
        .accessibilityAction(named: "Edit") { model.openEdit(entry) }
        .accessibilityIdentifier("openclaw.secrets.row.\(entry.name)")
    }

    /// "Hosts: api.example.com · 2 hr. ago by otto": the hosts in the code face in the look, as OpenClaw writes them.
    private func compactFoot(_ entry: Entry) -> some View {
        let hasHosts = entry.kind == "secret" && !entry.allowedHosts.isEmpty
        let updated = Self.updatedText(entry)
        var hosts = AttributedString(Self.hostsText(entry))
        if hasHosts && OCLook.on { hosts.font = Font.hqSystem(.caption, design: .monospaced) }
        var line = hasHosts ? AttributedString("Hosts: ") + hosts : AttributedString()
        if !updated.isEmpty { line += AttributedString((hasHosts ? " · " : "") + updated) }
        return Text(line)
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var wideTable: some View {
        Grid(alignment: .leading, horizontalSpacing: dp(16), verticalSpacing: 0) {
            GridRow(alignment: .center) {
                OCLabel("Name").padding(.vertical, dp(10))
                OCLabel("Access")
                OCLabel("Value")
                OCLabel("Allowed hosts")
                OCLabel("Last updated")
                Color.clear.frame(width: dp(32), height: dp(1)).accessibilityHidden(true)
            }
            ForEach(model.filteredEntries) { entry in
                OCDivider().gridCellUnsizedAxes(.horizontal)
                wideRow(entry)
            }
        }
        .padding(.horizontal, dp(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
    }

    private func wideRow(_ entry: Entry) -> some View {
        GridRow(alignment: .center) {
            Button {
                model.openEdit(entry)
            } label: {
                Text(entry.name)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .ocPress()
            .padding(.vertical, dp(10))
            .contextMenu { rowActions(entry) }
            .accessibilityHint("Opens the editor")
            .accessibilityIdentifier("openclaw.secrets.row.\(entry.name)")
            accessMenu(entry)
            Text(Self.valueText(entry))
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu { rowActions(entry) }
            Text(Self.hostsText(entry))
                .font(entry.kind == "secret" && !entry.allowedHosts.isEmpty ? OCLook.mono : Font.hq(.subheadline))
                .foregroundStyle(entry.kind == "secret" && !entry.allowedHosts.isEmpty ? Color.hqLabel : Color.hqLabel2)
                .lineLimit(2)
                .contextMenu { rowActions(entry) }
            Text(Self.updatedText(entry))
                .font(Font.hq(.subheadline))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .contextMenu { rowActions(entry) }
            actionsMenu(entry)
        }
        // A modifier on the GridRow itself would turn it into one spanning cell, so each cell carries the menu.
    }

    private var explanations: some View {
        OCGrid(minimum: 280) {
            OpenClawSecretAccessNote(kind: "secret")
            OpenClawSecretAccessNote(kind: "env")
        }
    }
}

/// What one access mode means, in the web page's words.
private struct OpenClawSecretAccessNote: View {
    var kind: String

    var body: some View {
        OCCard(spacing: 6) {
            HStack(spacing: dp(8)) {
                Image(systemName: OpenClawSecretsModel.accessSymbol(kind))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityHidden(true)
                Text(OpenClawSecretsModel.accessName(kind))
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                if kind == "env" { OCChip("High risk", tone: .warn) }
            }
            OCHint(kind == "secret" ? OpenClawSecretsModel.protectedHint : OpenClawSecretsModel.readableHint)
        }
    }
}

// MARK: - Add / edit

struct OpenClawSecretEditorSheet: View {
    @Bindable var model: OpenClawSecretsModel
    @State private var revealValue = false
    @State private var confirmingDelete = false
    @State private var confirmingDiscard = false

    private var hasChanges: Bool {
        guard let editing else { return !model.draftName.isEmpty || !model.draftValue.isEmpty || !model.draftAllowedHosts.isEmpty }
        return model.draftKind != editing.kind
            || model.draftValue != (editing.kind == "env" ? editing.value ?? "" : "")
            || model.draftAllowedHosts != editing.allowedHosts.joined(separator: "\n")
    }

    private var editing: OpenClawSecretsModel.Entry? {
        guard let name = model.editingExistingName else { return nil }
        return model.entries.first { $0.name == name }
    }

    var body: some View {
        NavigationStack {
            OCPage(maxWidth: 640) {
                if let err = model.errorMessage { OCNotice(err, tone: .bad) }
                accessModes
                nameField
                valueField
                if model.draftKind == "secret" { hostsField }
                foot
            }
            .disabled(model.busy)
            .interactiveDismissDisabled(model.busy || hasChanges)
            .navigationTitle(model.editingExistingName != nil ? "Edit Secret" : "Add Secret")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges { confirmingDiscard = true } else { model.showingEditor = false }
                    }
                    .disabled(model.busy)
                    .alert("Discard unsaved changes?", isPresented: $confirmingDiscard) {
                        Button("Discard Changes", role: .destructive) { model.showingEditor = false }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Saving…" : "Save") {
                        Task { await model.saveEntry() }
                    }
                    .disabled(model.busy)
                }
            }
            .alert("Delete \(model.editingExistingName ?? "Entry")?", isPresented: $confirmingDelete) {
                Button("Cancel", role: .cancel) {}
                if let entry = editing {
                    Button("Delete", role: .destructive) {
                        model.draftValue = ""
                        model.showingEditor = false
                        Task { await model.confirmDelete(entry) }
                    }
                }
            } message: {
                Text("Permanently remove \(model.editingExistingName ?? "this variable") from OpenClaw's team secret store?")
            }
        }
    }

    private var accessModes: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Text("Access mode").font(Font.hq(.footnote, weight: .medium)).foregroundStyle(Color.hqLabel)
            modeCard("secret", hint: "Hidden after save and inert unless referenced by a SecretRef or used through destination-bound Gateway egress. Never directly readable.")
            modeCard("env", hint: "Visible to admins and plaintext to Gateway-hosted agent commands. Applies from the next run.")
        }
    }

    private func modeCard(_ kind: String, hint: String) -> some View {
        let chosen = model.draftKind == kind
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        return Button {
            model.draftKind = kind
            model.userPinnedKind = true
        } label: {
            HStack(alignment: .top, spacing: dp(10)) {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                    .font(Font.hq(.body))
                    .foregroundStyle(chosen ? OCColor.accentText : Color.hqLabel3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(spacing: dp(8)) {
                        Text(OpenClawSecretsModel.accessName(kind))
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                        if kind == "env" { OCChip("High risk", tone: .warn) }
                    }
                    OCHint(hint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(12))
            .ocCardBack(.control, fill: chosen ? OCColor.pressed : nil)
            .overlay { if chosen { shape.strokeBorder(OCColor.accent, lineWidth: dp(1)) } }
            .contentShape(shape)
        }
        .ocPress()
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("openclaw.secrets.mode.\(kind)")
    }

    private var nameField: some View {
        OCFieldGroup("Name", hint: "Use SERVICE_API_KEY style: capitals, numbers and underscores.") {
            if let locked = model.editingExistingName {
                HStack(spacing: dp(8)) {
                    Text(locked).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "lock").foregroundStyle(Color.hqLabel3).accessibilityHidden(true)
                }
                .ocField(mono: true)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Name, \(locked), locked")
            } else {
                TextField("KEY_NAME", text: Binding(
                    get: { model.draftName },
                    set: { model.updateDraftName($0) }
                ))
                .autocorrectionDisabled()
                .textInputAutocapitalization(.characters)
                .ocField(mono: true)
                .accessibilityIdentifier("openclaw.secrets.name")
            }
        }
    }

    private var valueField: some View {
        let secret = model.draftKind == "secret"
        return OCFieldGroup(
            "Value",
            hint: secret ? "Max 64 KiB. The stored value is never shown again." : "Max 64 KiB. An empty value is allowed."
        ) {
            HStack(spacing: dp(8)) {
                Group {
                    if secret && !revealValue {
                        SecureField(model.editingExistingName != nil ? "Enter new secret value" : "Secret value", text: $model.draftValue)
                    } else {
                        TextField(secret ? (model.editingExistingName != nil ? "Enter new secret value" : "Secret value") : "Value (empty string allowed)",
                                  text: $model.draftValue)
                    }
                }
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                if secret {
                    Button {
                        revealValue.toggle()
                    } label: {
                        Image(systemName: revealValue ? "eye.slash" : "eye").foregroundStyle(Color.hqLabel2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealValue ? "Hide value" : "Show value")
                }
            }
            .ocField(mono: true)
            .accessibilityIdentifier("openclaw.secrets.value")
        }
    }

    private var hostsField: some View {
        OCFieldGroup(
            "Allowed hosts",
            hint: "Exact hostnames only, one per line or comma-separated. No wildcards or ports."
                + (model.editingExistingName != nil ? " Leave blank to keep the existing hosts." : " Leave blank to allow any host.")
        ) {
            TextEditor(text: $model.draftAllowedHosts)
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, dp(6))
                .padding(.vertical, dp(4))
                .frame(minHeight: dp(80))
                .ocFieldBack()
                .accessibilityLabel("Allowed hosts")
        }
    }

    @ViewBuilder private var foot: some View {
        if let entry = editing {
            let updated = [
                OpenClawSecretsModel.formatRelativeMs(entry.updatedAtMs),
                entry.updatedBy.map { "by \($0)" },
            ].compactMap { $0 }.joined(separator: " ")
            if !updated.isEmpty { OCHint("Last updated \(updated)") }
            Button {
                confirmingDelete = true
            } label: {
                Label("Delete \(entry.name)", systemImage: "trash")
            }
            .ocButton(.danger)
            .disabled(model.busy)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

// MARK: - Bulk Add

struct OpenClawSecretsBulkSheet: View {
    @Bindable var model: OpenClawSecretsModel
    @State private var confirmingDiscard = false
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let entries = model.bulkEntries
        NavigationStack {
            OCPage(maxWidth: 860) {
                if let status = model.bulkStatus { OCNotice(status, tone: .warn) }
                if let err = model.errorMessage { OCNotice(err, tone: .bad) }
                if sizeClass == .regular {
                    HStack(alignment: .top, spacing: dp(16)) {
                        pasteColumn.frame(maxWidth: .infinity, alignment: .topLeading)
                        previewColumn(entries).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    pasteColumn
                    previewColumn(entries)
                }
            }
            .disabled(model.busy)
            .interactiveDismissDisabled(model.busy || !model.bulkEnvText.isEmpty)
            .navigationTitle("Bulk Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if model.bulkEnvText.isEmpty { model.showingBulkImport = false } else { confirmingDiscard = true }
                    }
                    .disabled(model.busy)
                    .alert("Discard unimported lines?", isPresented: $confirmingDiscard) {
                        Button("Discard Lines", role: .destructive) { model.showingBulkImport = false }
                        Button("Keep Editing", role: .cancel) {}
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Importing…" : "Import (\(entries.count))") {
                        Task { await model.runBulkImport() }
                    }
                    .disabled(model.busy || entries.isEmpty)
                }
            }
        }
    }

    private var pasteColumn: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            OCFieldGroup("Paste .env lines", hint: "Reads # comments, export KEY=VALUE and quoted values.") {
                TextEditor(text: $model.bulkEnvText)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel)
                    .scrollContentBackground(.hidden)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, dp(6))
                    .padding(.vertical, dp(4))
                    .frame(minHeight: dp(200))
                    .ocFieldBack()
                    .accessibilityLabel("Paste .env lines")
                    .accessibilityIdentifier("openclaw.secrets.bulkText")
            }
            Toggle(isOn: $model.bulkAutoProtect) {
                Text("Protect credential-like names automatically")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
            }
            .ocSwitch()
            OCHint("Names that look like keys, tokens or passwords are saved as Protected secret. You can change each one in the list.")
        }
    }

    private func previewColumn(_ entries: [OpenClawSecretsValidator.ParsedDotEnvEntry]) -> some View {
        let protected = entries.filter { $0.kind == "secret" }.count
        let skipped = model.parsedBulkPreview.invalidLines.count
        return VStack(alignment: .leading, spacing: dp(10)) {
            HStack(alignment: .center, spacing: dp(8)) {
                Text(entries.count == 1 ? "1 entry" : "\(entries.count) entries")
                    .font(Font.hq(.footnote, weight: .medium))
                    .foregroundStyle(Color.hqLabel)
                Spacer(minLength: 0)
                if protected > 0 {
                    OCChip(protected == 1 ? "1 protected secret detected" : "\(protected) protected secrets detected", tone: .ok)
                }
            }
            if entries.isEmpty {
                OCCard { OCEmpty("No entries yet", message: "Paste KEY=VALUE lines to see them here.") }
            } else {
                OCRows {
                    ForEach(entries) { item in
                        previewRow(item)
                    }
                }
            }
            if skipped > 0 {
                OCNotice(skipped == 1 ? "1 line is not KEY=VALUE and will be skipped." : "\(skipped) lines are not KEY=VALUE and will be skipped.",
                         tone: .warn)
            }
        }
    }

    private func previewRow(_ item: OpenClawSecretsValidator.ParsedDotEnvEntry) -> some View {
        HStack(alignment: .center, spacing: dp(8)) {
            Text(item.name)
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                ForEach(["secret", "env"], id: \.self) { kind in
                    Button {
                        model.bulkKindOverrides[item.name] = kind
                    } label: {
                        if item.kind == kind {
                            Label(OpenClawSecretsModel.accessName(kind), systemImage: "checkmark")
                        } else {
                            Text(OpenClawSecretsModel.accessName(kind))
                        }
                    }
                }
            } label: {
                OCMenuLabel(text: OpenClawSecretsModel.accessName(item.kind), systemImage: OpenClawSecretsModel.accessSymbol(item.kind))
            }
            .accessibilityLabel("Access for \(item.name)")
            .accessibilityValue(OpenClawSecretsModel.accessName(item.kind))
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(8))
    }
}
