// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift): Form | Raw, the web page's
// eight folding groups, and a section beside them in a wide pane (a sheet on a phone).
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
        let page = MorePageController(title: OpenClawPageTitle.config, identifier: "openclaw.config.page", OpenClawConfigView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.requestReload() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawConfigModel {
    enum Mode: String, CaseIterable, Identifiable {
        case form = "Form"
        case raw = "Raw"
        var id: String { rawValue }
    }

    struct ValidationIssue: Identifiable, Hashable {
        var id: String
        var path: String
        var message: String
        var allowedValues: [String]
    }

    /// One of the web page's folding groups with the sections that are in it now.
    struct SectionGroup: Identifiable {
        var id: String
        var title: String
        var symbol: String
        var items: [TopSection]
    }

    /// One changed path between the loaded file and the raw draft.
    struct PendingChange: Identifiable, Hashable {
        var id: String { path }
        var path: String
        var old: String?
        var new: String?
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
    var hasSnapshot = false
    var confirmReload = false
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
    var busy: Bool { loading || saving }
    var canWriteForm: Bool { isAdmin && valid && !isDirty && !busy && baseHash?.isEmpty == false }
    var canWriteRaw: Bool { isAdmin && !busy && hasSnapshot && (!exists || baseHash?.isEmpty == false) }

    var hasUnappliedChanges: Bool {
        guard let rev = configRevisionHash, !rev.isEmpty,
              let applied = appliedConfigHash, !applied.isEmpty else { return false }
        return rev != applied
    }

    var groupedSections: [SectionGroup] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = sections.filter { sec in
            if !showAdvanced && sec.advanced && q.isEmpty { return false }
            guard !q.isEmpty else { return true }
            return sec.id.lowercased().contains(q)
                || sec.title.lowercased().contains(q)
                || sec.help.lowercased().contains(q)
                || sec.groupTitle.lowercased().contains(q)
        }
        var buckets: [String: [TopSection]] = [:]
        for sec in filtered {
            buckets[sec.groupTitle, default: []].append(sec)
        }
        // All eight groups always show, an empty one with "0" (this page is the one place to edit every section).
        // A search keeps only the groups that hold a match.
        return OpenClawConfigWebLayout.allGroups.compactMap { group in
            let items = buckets[group.title] ?? []
            if items.isEmpty && !q.isEmpty { return nil }
            return SectionGroup(
                id: group.id,
                title: group.title,
                symbol: group.symbol,
                items: items.sorted { ($0.order, $0.title) < ($1.order, $1.title) }
            )
        }
    }

    /// How many redacted secrets the raw text holds.
    var redactedCount: Int {
        max(0, rawText.components(separatedBy: OpenClawConfigSchemaSupport.redactedSentinel).count - 1)
    }

    /// Sections that hold values but have no declared fields, so only the raw editor can change them.
    var rawOnlySections: [String] {
        let props = rootSchema["properties"]?.object ?? [:]
        return props.keys.sorted().filter { key in
            guard let value = effectiveConfig[key]?.object, !value.isEmpty else { return false }
            let schema = props[key]
            if schema?["properties"]?.object != nil { return false }
            return true
        }
    }

    /// The raw draft against the loaded file, path by path. `nil` when either text cannot be read as JSON5.
    var pendingChanges: [PendingChange]? {
        guard isDirty else { return [] }
        guard let old = Self.flattened(json5: originalText), let new = Self.flattened(json5: rawText) else { return nil }
        return Set(old.keys).union(new.keys).sorted().compactMap { path in
            let before = old[path], after = new[path]
            return before == after ? nil : PendingChange(path: path, old: before, new: after)
        }
    }

    // MARK: Loading

    /// Appearance and live updates must never replace a draft. Only a user-initiated reload can discard it.
    func load() async {
        guard !busy, !isDirty else { return }
        await refreshSnapshot()
    }

    func requestReload(discardDraft: Bool = false) async {
        guard !busy else { return }
        if isDirty && !discardDraft {
            confirmReload = true
            return
        }
        noticeMessage = nil
        await refreshSnapshot()
    }

    private func refreshSnapshot() async {
        let draftBeforeFetch = rawText
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let snap = try await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(15))
            // A delayed text-input callback can arrive while the request is in flight.
            guard draftBeforeFetch == rawText else {
                remoteChangedWhileDirty = true
                return
            }
            let res = snap.rawResponse
            hasSnapshot = true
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
            schemaError = nil
            rootSchema = schemaRes["schema"] ?? .object([:])
            uiHints = schemaRes["uiHints"]?.object ?? [:]
            rebuildSections()
        } catch {
            schemaError = OpenClawErrors.message(for: error)
            // Keep cached section labels and refresh their previews from the new config.
            rebuildSections()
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
        sections = props.keys.sorted().map { key in
            let prop = props[key]?.object ?? [:]
            let hint = OpenClawConfigSchemaSupport.hint(for: key, in: uiHints)
            let place = OpenClawConfigWebLayout.place(of: key)
            let val = effectiveConfig[key]
            let preview: String = {
                guard let val, !val.isNull else { return "Default" }
                if let obj = val.object {
                    return obj.isEmpty ? "Default" : (obj.count == 1 ? "1 setting" : "\(obj.count) settings")
                }
                if let arr = val.array { return arr.count == 1 ? "1 item" : "\(arr.count) items" }
                if let b = val.bool { return b ? "On" : "Off" }
                if let s = val.string { return s == OpenClawConfigSchemaSupport.redactedSentinel ? "••••••••" : s }
                if let n = val.double { return String(n) }
                return "Configured"
            }()
            return TopSection(
                id: key,
                title: OpenClawConfigWebLayout.labels[key] ?? hint.label ?? RosterText.trimmed(prop["title"]) ?? key.capitalized,
                help: hint.help ?? RosterText.trimmed(prop["description"]) ?? "",
                groupTitle: place?.title ?? OpenClawConfigWebLayout.other.title,
                advanced: hint.advanced || OpenClawConfigWebLayout.advancedKeys.contains(key),
                order: place?.index ?? hint.order ?? 999,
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
        guard !busy, !isDirty, isAdmin else { return false }
        guard valid else {
            errorMessage = "Gateway config currently has validation issues; switch to Raw to repair and save."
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
            await refreshSnapshot()
            return true
        } catch {
            if (error as? RPCError)?.data?["persistedConfig"]?.bool == true {
                noticeMessage = "Saved to disk, but the gateway could not apply immediately: \(OpenClawErrors.message(for: error))"
                await refreshSnapshot()
                return true
            }
            errorMessage = OpenClawErrors.message(for: error)
            return false
        }
    }

    /// Saves Raw JSON5 via `config.set` (disk only, no restart) or `config.apply` (save + restart/reload).
    func saveRaw(apply: Bool) async {
        guard canWriteRaw else { return }
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }

        let prevHash = baseHash
        let submitted = rawText
        var params: [String: JSONValue] = ["raw": .string(submitted)]
        if exists, let prevHash, !prevHash.isEmpty {
            params["baseHash"] = .string(prevHash)
        }
        let method = apply ? "config.apply" : "config.set"
        do {
            let res = try await client.openClawNativeRequest(method, params: .object(params), timeout: .seconds(30))
            if let newHash = res["hash"]?.string { baseHash = newHash }
            originalText = submitted
            remoteChangedWhileDirty = false
            noticeMessage = apply ? "Configuration saved and applied." : "Configuration saved to disk."
            if !isDirty { await refreshSnapshot() }
        } catch let err as RPCError where apply && err.isConnectionLost {
            // `config.apply` restarts the gateway; wait and verify the new hash landed instead of blindly retrying!
            if await waitForApplyReconnect(previousHash: prevHash) {
                originalText = submitted
                remoteChangedWhileDirty = false
                noticeMessage = "Configuration applied (gateway restarted)."
                if !isDirty { await refreshSnapshot() }
            } else {
                errorMessage = "Gateway disconnected during apply; refresh to verify whether changes were applied."
            }
        } catch {
            if (error as? RPCError)?.data?["persistedConfig"]?.bool == true {
                originalText = submitted
                remoteChangedWhileDirty = false
                noticeMessage = "Saved to disk, but live reload did not finish: \(OpenClawErrors.message(for: error))"
                if !isDirty { await refreshSnapshot() }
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

    /// Every leaf of a JSON5 text by its dotted path. A list of plain values is one leaf; a list of objects is walked
    /// by index.
    private static func flattened(json5 text: String) -> [String: String]? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed, .fragmentsAllowed]) else {
            return nil
        }
        var out: [String: String] = [:]
        walk(root, path: "", into: &out)
        return out
    }

    private static func walk(_ node: Any, path: String, into out: inout [String: String]) {
        if let dict = node as? [String: Any], !dict.isEmpty {
            for (key, value) in dict { walk(value, path: path.isEmpty ? key : "\(path).\(key)", into: &out) }
            return
        }
        if let list = node as? [Any], !list.isEmpty, list.contains(where: { $0 is [String: Any] || $0 is [Any] }) {
            for (index, value) in list.enumerated() { walk(value, path: path.isEmpty ? "\(index)" : "\(path).\(index)", into: &out) }
            return
        }
        let text = (try? JSONSerialization.data(withJSONObject: node, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "\(node)"
        out[path.isEmpty ? "(root)" : path] = text
    }
}

/// The web settings page's folding groups: same names, order and places. A key no group names goes to Other.
nonisolated enum OpenClawConfigWebLayout {
    struct Group: Sendable {
        var id: String
        var title: String
        var symbol: String
        var keys: [String]
    }

    static let groups: [Group] = [
        Group(id: "core", title: "Core", symbol: "gearshape",
              keys: ["env", "auth", "update", "meta", "logging", "diagnostics", "cli", "secrets", "wizard"]),
        Group(id: "ai", title: "Agent Defaults", symbol: "cube",
              keys: ["agents", "models", "skills", "tools", "memory", "session"]),
        Group(id: "communication", title: "Communication", symbol: "bubble.left",
              keys: ["channels", "messages", "broadcast", "talk", "tts", "transcripts"]),
        Group(id: "security", title: "Privacy & Security", symbol: "shield", keys: ["security", "approvals"]),
        Group(id: "automation", title: "Automation", symbol: "terminal",
              keys: ["commands", "hooks", "bindings", "cron", "plugins"]),
        Group(id: "infrastructure", title: "Infrastructure", symbol: "globe",
              keys: ["gateway", "browser", "nodeHost", "discovery", "acp", "mcp"]),
        Group(id: "appearance", title: "Appearance", symbol: "sun.max", keys: ["ui"]),
    ]

    static let other = Group(id: "other", title: "Other", symbol: "doc", keys: [])
    static let allGroups: [Group] = groups + [other]

    /// Sections Show Advanced adds to Core.
    static let advancedKeys: Set<String> = ["meta", "wizard"]

    /// Section names that differ from their keys.
    static let labels: [String: String] = [
        "auth": "Authentication", "update": "Updates", "env": "Environment", "tts": "Voice", "cron": "Automations",
        "wizard": "Setup", "cli": "CLI", "acp": "ACP", "mcp": "MCP", "ui": "Interface", "nodeHost": "Node host",
    ]

    static func place(of key: String) -> (title: String, index: Int)? {
        for group in groups {
            if let index = group.keys.firstIndex(of: key) { return (group.title, index) }
        }
        return nil
    }
}

// MARK: - Page

struct OpenClawConfigView: View {
    @Bindable var model: OpenClawConfigModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var openGroups: Set<String> = ["core"]
    @State private var showSearch = false
    @State private var validityDismissed = false
    @State private var pendingOpen = false
    @State private var confirmDiscard = false

    private var wide: Bool { sizeClass == .regular }
    private var canSaveRaw: Bool { model.isDirty && model.canWriteRaw }

    var body: some View {
        OCPage(subtitle: wide ? "Browse settings or edit the JSON5 file." : nil) {
            if wide && model.hasSnapshot { headActions }
        } content: {
            if model.hasSnapshot {
                if wide { statTiles } else { compactModeRow }
                banners
                if model.mode == .form { formBody } else { rawBody }
            } else if let error = model.errorMessage {
                OCEmpty("Couldn’t load configuration", message: error, systemImage: "exclamationmark.triangle") {
                    Button("Try Again") { Task { await model.requestReload() } }.ocButton(.primary)
                }
            } else {
                MoreSkeleton(rows: 5, label: "Loading configuration…")
            }
        }
        .refreshable { await model.requestReload() }
        .alert("Discard raw edits and reload?", isPresented: $model.confirmReload) {
            Button("Discard and Reload", role: .destructive) { Task { await model.requestReload(discardDraft: true) } }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("This replaces your unsaved changes with the latest configuration from the gateway.")
        }
        .toolbar { if !wide && model.hasSnapshot { compactToolbar } }
        .onOpenClawEvents(client: model.client, matching: ["config.changed"]) { _ in
            await model.handleRemoteConfigChanged()
        }
        .sheet(isPresented: Binding(
            get: { !wide && model.activeSectionKey != nil },
            set: { if !$0 { model.activeSectionKey = nil } }
        )) {
            if let key = model.activeSectionKey {
                OpenClawConfigSectionSheet(model: model, path: [key])
            }
        }
    }

    // MARK: Head

    private var modeSwitch: some View {
        OCSeg("Editor", options: OpenClawConfigModel.Mode.allCases.map { (title: $0.rawValue, value: $0) }, selection: $model.mode)
            .accessibilityIdentifier("openclaw.config.mode")
    }

    private var reloadButton: some View {
        Button {
            Task { await model.requestReload() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .ocButton(.secondary, iconOnly: true)
        .disabled(model.busy)
        .accessibilityLabel("Reload latest from gateway")
        .accessibilityIdentifier("openclaw.config.reload")
    }

    @ViewBuilder private var headActions: some View {
        if model.mode == .form {
            OCSearchField("Search sections…", text: $model.searchQuery)
                .frame(width: dp(220))
        }
        modeSwitch
        reloadButton
    }

    private func toggleSearch() {
        showSearch.toggle()
        if !showSearch { model.searchQuery = "" }
    }

    @ToolbarContentBuilder private var compactToolbar: some ToolbarContent {
        if model.mode == .form && !typeSize.isAccessibilitySize {
            ToolbarItem(placement: .primaryAction) {
                Button(action: toggleSearch) {
                    Image(systemName: showSearch ? "xmark" : "magnifyingglass")
                }
                .accessibilityLabel(showSearch ? "Close search" : "Search sections")
                .ocBarGlyph()
            }
            .ocBarItem()
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if model.mode == .form {
                    if typeSize.isAccessibilitySize {
                        Button(action: toggleSearch) {
                            Label(showSearch ? "Close search" : "Search sections", systemImage: showSearch ? "xmark" : "magnifyingglass")
                        }
                    }
                    Toggle("Show advanced sections", isOn: $model.showAdvanced)
                }
                Button {
                    Task { await model.requestReload() }
                } label: {
                    Label("Reload latest from gateway", systemImage: "arrow.clockwise")
                }
                .disabled(model.busy)
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More")
            .ocBarGlyph()
        }
        .ocBarItem()
    }

    private var fileName: String {
        model.path.split(separator: "/").last.map(String.init) ?? ""
    }

    private var validityChip: some View {
        OCChip(model.valid ? "Valid" : "Invalid", tone: model.valid ? .ok : .bad, dot: true)
    }

    private var compactModeRow: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(6)) {
                    modeSwitch
                    Spacer(minLength: dp(6))
                    validityChip
                    if !fileName.isEmpty { OCChip(fileName, mono: true) }
                }
                VStack(alignment: .leading, spacing: dp(8)) {
                    modeSwitch
                    HStack(spacing: dp(6)) {
                        validityChip
                        if !fileName.isEmpty { OCChip(fileName, mono: true) }
                    }
                }
            }
            if (showSearch || !model.searchQuery.isEmpty) && model.mode == .form {
                OCSearchField("Search sections…", text: $model.searchQuery)
            }
        }
    }

    private static func shortHash(_ hash: String?) -> String {
        guard let hash, !hash.isEmpty else { return "Unknown" }
        guard hash.count > 10 else { return hash }
        return "\(hash.prefix(4))…\(hash.suffix(4))"
    }

    private var statTiles: some View {
        OCGrid(minimum: 150) {
            OCStat("File", value: model.path.isEmpty ? "Unknown" : model.path)
            OCStat("Validation", value: model.valid ? "Valid" : "Invalid", tone: model.valid ? .ok : .bad)
            OCStat("On disk", value: Self.shortHash(model.configRevisionHash))
            OCStat("Running", value: Self.shortHash(model.appliedConfigHash), tone: model.hasUnappliedChanges ? .warn : .neutral)
        }
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        if !model.isAdmin {
            OCNotice("Read-only: editing gateway config needs the operator.admin scope.", systemImage: "lock")
        }
        if model.exists && model.baseHash == nil && model.isAdmin {
            OCNotice("The gateway didn’t return a configuration hash. Reload before saving.", tone: .warn)
        }
        if model.mode == .form && model.isDirty {
            OpenClawConfigBanner(text: "Save or discard your raw edits before changing settings here.", tone: .warn) {
                Button("Review edits") { model.mode = .raw }.ocButton()
            }
        }
        if let notice = model.noticeMessage {
            OCNotice(notice, tone: .ok)
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        }
        if let writeErr = model.writeError {
            OCNotice("Config write error: \(writeErr)", tone: .bad)
        }
        if let schemaErr = model.schemaError {
            OpenClawConfigBanner(text: "Could not load config schema: \(schemaErr)", tone: .bad) {
                if model.mode == .form {
                    Button("Open Raw editor") { model.mode = .raw }.ocButton()
                }
            }
        }
        if !model.valid && !validityDismissed {
            invalidBanner
        }
        if model.remoteChangedWhileDirty && !(wide && model.mode == .raw) {
            changedElsewhereBanner
        }
        if model.hasUnappliedChanges && model.isAdmin && !model.isDirty {
            OpenClawConfigBanner(
                text: "Pending unapplied changes. Config on disk differs from the running gateway.",
                tone: .warn, systemImage: "arrow.triangle.2.circlepath"
            ) {
                Button("View pending changes") {
                    model.mode = .raw
                    pendingOpen = true
                }
                .ocButton(.ghost)
                Button(model.saving ? "Applying…" : "Apply changes") {
                    Task { await model.saveRaw(apply: true) }
                }
                .ocButton(.outline)
                .disabled(!model.canWriteRaw)
                .accessibilityIdentifier("openclaw.config.apply")
            }
        }
    }

    private var invalidBanner: some View {
        let text = "Your configuration is invalid. Some settings may not work as expected. "
            + (model.mode == .form ? "Form editing is paused until this is fixed in Raw." : "Form editing is paused until this is fixed here in Raw.")
        return OpenClawConfigBanner(text: text, tone: .bad) {
            if !model.issues.isEmpty {
                OCChip(model.issues.count == 1 ? "1 issue" : "\(model.issues.count) issues", tone: .bad)
            }
            if model.mode == .form {
                Button("Open Raw editor") { model.mode = .raw }.ocButton()
            }
            Button("Don't remind again") { validityDismissed = true }.ocButton()
        }
    }

    private var changedElsewhereBanner: some View {
        OpenClawConfigBanner(
            text: "Settings changed elsewhere. You have unsaved raw edits.",
            tone: .warn, systemImage: "arrow.triangle.2.circlepath"
        ) {
            Button("Reload latest from gateway") {
                Task { await model.requestReload() }
            }
            .ocButton()
            .disabled(model.busy)
        }
    }

    // MARK: Form

    @ViewBuilder private var formBody: some View {
        if model.schemaError != nil && model.sections.isEmpty {
            EmptyView()
        } else if model.sections.isEmpty {
            if model.loading {
                OCEmpty("Loading schema…") { ProgressView() }
            } else {
                OCEmpty("No sections", message: "The gateway sent no config schema. Raw still works.", systemImage: "doc")
            }
        } else {
            if !model.rawOnlySections.isEmpty { rawOnlyNotice }
            if wide {
                HStack(alignment: .top, spacing: dp(16)) {
                    VStack(alignment: .leading, spacing: dp(10)) {
                        groupCards
                        advancedRow
                    }
                    .frame(width: dp(300))
                    sectionColumn
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                groupCards
            }
        }
    }

    private var rawOnlyNotice: some View {
        let names = model.rawOnlySections
        let count = names.count == 1 ? "1 section" : "\(names.count) sections"
        return OpenClawConfigBanner(
            text: "Form view can't safely edit some fields. \(count) in this config can only be edited as text: \(names.joined(separator: ", "))",
            tone: .accent
        ) {
            Button("Open Raw editor") { model.mode = .raw }.ocButton()
        }
    }

    @ViewBuilder private var groupCards: some View {
        let groups = model.groupedSections
        if groups.isEmpty {
            OCCard {
                OCEmpty("No matching sections", message: "Try a different section name or setting.", systemImage: "magnifyingglass") {
                    Button("Clear Search") { model.searchQuery = "" }.ocButton()
                }
            }
        } else {
            ForEach(groups) { group in
                groupCard(group)
            }
        }
    }

    private func isOpen(_ id: String) -> Binding<Bool> {
        let searching = !model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Binding(
            get: { searching || openGroups.contains(id) },
            set: { open in
                if open { openGroups.insert(id) } else { openGroups.remove(id) }
            }
        )
    }

    private func groupCard(_ group: OpenClawConfigModel.SectionGroup) -> some View {
        OCFold(group.title, systemImage: group.symbol, summary: group.items.count.formatted(), isOpen: isOpen(group.id)) {
            if group.items.isEmpty {
                OCRow("No sections on this gateway", titleTone: .neutral, leading: {
                    Color.clear.frame(width: dp(24), height: dp(1))
                })
                .accessibilityIdentifier("openclaw.config.group.\(group.id).empty")
            }
            ForEach(Array(group.items.enumerated()), id: \.element.id) { index, sec in
                if index > 0 { OCDivider().padding(.leading, dp(16)) }
                sectionRow(sec)
            }
        }
        .accessibilityIdentifier("openclaw.config.group.\(group.id)")
    }

    private func sectionRow(_ sec: OpenClawConfigModel.TopSection) -> some View {
        Button {
            model.activeSectionKey = sec.id
        } label: {
            OCRow(sec.title, value: sec.valuePreview, chevron: true, leading: {
                Color.clear.frame(width: dp(24), height: dp(1))
            })
        }
        .ocPress()
        .background(wide && model.activeSectionKey == sec.id ? OCColor.pressed : Color.clear)
        .accessibilityIdentifier("openclaw.config.section.\(sec.id)")
    }

    private var advancedRow: some View {
        Toggle(isOn: $model.showAdvanced) {
            OCHint("Show advanced (adds Meta and Setup)")
        }
        .ocSwitch()
        .padding(.horizontal, dp(4))
    }

    @ViewBuilder private var sectionColumn: some View {
        if let key = model.activeSectionKey {
            OpenClawConfigNodeEditor(model: model, path: [key], showsErrors: false)
                .id(key)
        } else {
            OCCard { OCEmpty("Pick a section", message: "Its settings open here.", systemImage: "slider.horizontal.3") }
        }
    }

    // MARK: Raw

    @ViewBuilder private var rawBody: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(16)) {
                rawEditorColumn.frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: dp(14)) {
                    diagnostics
                    if model.remoteChangedWhileDirty { changedElsewhereBanner }
                    saveHint
                }
                .frame(width: dp(290))
            }
        } else {
            diagnostics
            rawEditorColumn
            saveHint
        }
    }

    private var saveHint: some View {
        OCHint("Save & apply reloads the gateway (config.apply). Save to disk only writes the file (config.set).")
    }

    @ViewBuilder private var diagnostics: some View {
        if !model.issues.isEmpty {
            OCSection("Validation issues", count: model.issues.count) {
                OCCard {
                    ForEach(Array(model.issues.enumerated()), id: \.element.id) { index, issue in
                        if index > 0 { OCDivider() }
                        issueBlock(issue)
                    }
                }
            }
        }
        if !model.warnings.isEmpty || !model.legacyIssues.isEmpty {
            OCSection("Warnings & legacy", count: model.warnings.count + model.legacyIssues.count) {
                OCCard {
                    ForEach(model.warnings) { warning in
                        VStack(alignment: .leading, spacing: dp(2)) {
                            if !warning.path.isEmpty {
                                Text(warning.path).font(OCLook.mono).foregroundStyle(Color.hqOrange)
                            }
                            OCHint(warning.message)
                        }
                    }
                    ForEach(model.legacyIssues, id: \.self) { legacy in
                        OCHint("Legacy: \(legacy)")
                    }
                }
            }
        }
    }

    private func issueBlock(_ issue: OpenClawConfigModel.ValidationIssue) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            if !issue.path.isEmpty {
                Text(issue.path).font(OCLook.mono).foregroundStyle(Color.hqRed).textSelection(.enabled)
            }
            Text(issue.message)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
            if !issue.allowedValues.isEmpty {
                OCHint("Allowed: \(issue.allowedValues.joined(separator: ", "))")
            }
        }
    }

    private var rawEditorColumn: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            HStack(spacing: dp(8)) {
                OCLabel("Raw config (JSON/JSON5)")
                Spacer(minLength: 0)
                if model.redactedCount > 0 {
                    OCChip(model.redactedCount == 1 ? "1 secret · redacted" : "\(model.redactedCount) secrets · redacted")
                }
            }
            TextEditor(text: $model.rawText)
                .font(Font.hqSystem(.footnote, design: .monospaced))
                .foregroundStyle(Color.hqLabel)
                .scrollContentBackground(.hidden)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, dp(8))
                .padding(.vertical, dp(6))
                .frame(minHeight: dp(wide ? 420 : 340))
                .ocCardBack(.control, fill: OCColor.inset)
                .disabled(!model.isAdmin || model.busy)
                .accessibilityIdentifier("openclaw.config.raw")
            OCHint("Redacted secrets appear as \(OpenClawConfigSchemaSupport.redactedSentinel). Leave that text as it is to keep the stored secret.")
            pendingChangesFold
            rawButtons
        }
    }

    private var pendingChangesFold: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            Button {
                if HQMotion.reduced { pendingOpen.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { pendingOpen.toggle() } }
            } label: {
                HStack(spacing: dp(6)) {
                    Image(systemName: "chevron.right")
                        .font(Font.hq(.caption2, weight: .semibold))
                        .foregroundStyle(Color.hqLabel3)
                        .rotationEffect(.degrees(pendingOpen ? 90 : 0))
                        .accessibilityHidden(true)
                    OCLabel("View pending changes")
                }
                .contentShape(Rectangle())
            }
            .ocPress()
            .accessibilityValue(pendingOpen ? "Open" : "Closed")
            if pendingOpen { pendingChangesList }
        }
    }

    @ViewBuilder private var pendingChangesList: some View {
        if !model.isDirty {
            if model.hasUnappliedChanges {
                OCHint("No unsaved raw edits. The file on disk (\(Self.shortHash(model.configRevisionHash))) differs from the running gateway (\(Self.shortHash(model.appliedConfigHash))). Apply changes to reload it.")
            } else {
                OCHint("No unsaved raw edits.")
            }
        } else if let changes = model.pendingChanges {
            if changes.isEmpty {
                OCHint("Only spacing or comments changed.")
            } else {
                VStack(alignment: .leading, spacing: dp(8)) {
                    ForEach(changes.prefix(100)) { change in
                        VStack(alignment: .leading, spacing: dp(2)) {
                            Text(change.path).foregroundStyle(Color.hqLabel2)
                            Text("\(Text(change.old ?? "not set").foregroundStyle(Color.hqRed)) → \(Text(change.new ?? "removed").foregroundStyle(Color.hqGreen))")
                                .foregroundStyle(Color.hqLabel2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .accessibilityElement(children: .combine)
                    }
                    if changes.count > 100 { OCHint("And \(changes.count - 100) more.") }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(10))
                .ocCardBack(.control, fill: OCColor.inset)
            }
        } else {
            OCHint("Changes detected (JSON diff not available)")
        }
    }

    private var rawButtons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: dp(8)) {
                Spacer(minLength: 0)
                discardButton
                diskButton(fullWidth: false)
                applyButton(fullWidth: false)
            }
            VStack(spacing: dp(8)) {
                applyButton(fullWidth: true)
                diskButton(fullWidth: true)
                discardButton
            }
        }
    }

    @ViewBuilder private var discardButton: some View {
        if model.isDirty {
            Button("Discard") { confirmDiscard = true }
            .ocButton(.ghost)
            .disabled(model.busy)
            .alert("Discard unsaved edits?", isPresented: $confirmDiscard) {
                Button("Discard Edits", role: .destructive) {
                    model.rawText = model.originalText
                    if model.remoteChangedWhileDirty { Task { await model.load() } }
                }
                Button("Keep Editing", role: .cancel) {}
            }
            .accessibilityIdentifier("openclaw.config.discard")
        }
    }

    private func diskButton(fullWidth: Bool) -> some View {
        Button(model.saving ? "Saving…" : "Save to disk only") {
            Task { await model.saveRaw(apply: false) }
        }
        .ocButton(.secondary, fullWidth: fullWidth)
        .disabled(!canSaveRaw)
        .accessibilityIdentifier("openclaw.config.saveDisk")
    }

    private func applyButton(fullWidth: Bool) -> some View {
        Button(model.saving ? "Applying…" : "Save & apply") {
            Task { await model.saveRaw(apply: true) }
        }
        .ocButton(.primary, fullWidth: fullWidth)
        .disabled(!canSaveRaw)
        .accessibilityIdentifier("openclaw.config.saveApply")
    }
}

/// A notice with actions: beside the words in a wide pane, on their own line under them on a phone.
struct OpenClawConfigBanner<Actions: View>: View {
    var text: String
    var tone: OCTone = .neutral
    var systemImage: String?
    @ViewBuilder var actions: Actions
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if sizeClass == .regular {
            HStack(alignment: .center, spacing: dp(8)) {
                OCNotice(text, tone: tone, systemImage: systemImage)
                actions
            }
        } else {
            VStack(alignment: .trailing, spacing: dp(8)) {
                OCNotice(text, tone: tone, systemImage: systemImage)
                OCChipFlow { actions }
            }
        }
    }
}
