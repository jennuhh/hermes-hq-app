// Dedicated OpenClaw Dreaming & Memory Health screen backed by `doctor.memory.status`, `doctor.memory.dreamDiary`,
// `doctor.memory.{backfill,dedupe,repair,reset}*`, `config.schema.lookup`, and `OpenClawConfigPatcher`.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawDreamingScreen {
    static func make(
        client: any GatewayClient,
        account: GatewayAccount,
        bots: [Bot],
        initialAgentId: String? = nil
    ) -> UIViewController {
        let model = OpenClawDreamingModel(client: client, account: account, bots: bots, initialAgentId: initialAgentId)
        let page = MorePageController(title: "Dreaming", identifier: "openclaw.dreaming.page", OpenClawDreamingView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawDreamingModel {
    enum SubTab: String, CaseIterable, Identifiable {
        case scene = "Scene"
        case diary = "Diary"
        case advanced = "Advanced"
        var id: String { rawValue }
    }

    enum ShortTermSort: String, CaseIterable, Identifiable {
        case recent = "Recent"
        case signals = "Signals"
        var id: String { rawValue }
    }

    struct AgentChoice: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct PendingDoctorAction: Identifiable {
        var id: String { method }
        var method: String
        var title: String
        var message: String
        var destructive: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let bots: [Bot]

    var subTab: SubTab = .scene
    var shortTermSort: ShortTermSort = .recent
    var agentChoices: [AgentChoice]
    var selectedAgentId: String

    var loading = false
    var probing = false
    var busy = false
    var banner: String?
    var archiveDirToCopy: String?
    var errorMessage: String?

    // Parsed 4-shape status
    var status: OpenClawMemoryStatus?
    var memorySlot: OpenClawMemorySlot = .auto("memory-core")
    var dreamingSchemaSupported = true
    var configBaseHash: String?

    // Optimistic global dreaming toggle state
    var dreamingEnabled = false
    var pendingToggleTarget: Bool?
    var pendingDoctorAction: PendingDoctorAction?

    // Dream Diary (`DREAMS.md`)
    var diaryPath = "DREAMS.md"
    var diaryFound = false
    var diaryRaw = ""
    var diaryUpdatedAtMs: Double?
    var diaryEntries: [OpenClawDreamDiaryEntry] = []
    var selectedDiaryEntryId: String?
    var showRawDiary = false

    // Editable Dreaming Settings (`plugins.entries.<slot>.config.dreaming`)
    var showingSettings = false
    var draftFrequency = ""
    var draftTimezone = ""
    var draftModel = ""
    var draftVerboseLogging = false
    var draftStorageMode = "separate" // inline | separate | both
    var draftSeparateReports = false
    // Per-phase tuning drafts
    var draftLightEnabled = true
    var draftLightLookbackDays = ""
    var draftLightLimit = ""
    var draftDeepEnabled = true
    var draftDeepLimit = ""
    var draftDeepMinScore = ""
    var draftDeepMinRecallCount = ""
    var draftDeepMinUniqueQueries = ""
    var draftDeepRecencyHalfLifeDays = ""
    var draftDeepMaxAgeDays = ""
    var draftRemEnabled = true
    var draftRemLookbackDays = ""
    var draftRemLimit = ""
    var draftRemMinPatternStrength = ""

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
        return h.hasScope("operator.admin", method: "config.patch")
    }

    var canWriteDoctor: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "doctor.memory.backfillDreamDiary")
    }

    var builtIn: OpenClawMemoryStatus.BuiltIn? {
        if case .builtIn(let b) = status { return b }
        return nil
    }

    var dreaming: OpenClawDreamingPayload? { builtIn?.dreaming }

    var sortedShortTermEntries: [OpenClawDreamingEntry] {
        let base = dreaming?.shortTermEntries ?? []
        switch shortTermSort {
        case .recent: return base
        case .signals:
            let sig = dreaming?.signalEntries ?? []
            if !sig.isEmpty { return sig }
            return base.sorted { $0.totalSignalCount > $1.totalSignalCount }
        }
    }

    var stagedDailyEntries: [OpenClawDreamingEntry] {
        (dreaming?.shortTermEntries ?? []).filter { $0.groundedCount > 0 }
    }

    var heroState: (title: String, subtitle: String, tint: Color, symbol: String) {
        if memorySlot.isOff {
            return ("Memory engine off", "Memory slot is set to \"none\" in gateway config.", Color.hqLabel2, "moon.zzz")
        }
        if loading && status == nil {
            return ("Waking memory…", "Checking \(selectedAgentId)'s memory engine and dream cycle.", Color.hqLabel2, "moon.zzz")
        }
        switch status {
        case .noSearchRuntime(_, let err):
            return ("No search runtime", err ?? "No memory search runtime is registered for this agent.", Color.hqOrange, "exclamationmark.triangle.fill")
        case .probeError(_, let msg):
            return ("Memory needs attention", msg, Color.hqOrange, "exclamationmark.triangle.fill")
        case .providerRuntime(let pr):
            switch pr.healthStatus {
            case "ready":
                let sub = pr.healthMessage ?? (pr.provider.isEmpty ? "Provider-runtime memory ready." : "\(pr.provider) runtime ready.")
                return ("Memory is awake", sub, Color.hqGreen, "moon.stars.fill")
            case "degraded":
                return ("Memory degraded", pr.healthMessage ?? "\(pr.provider) reported degraded health.", Color.hqOrange, "exclamationmark.triangle.fill")
            default:
                return ("Memory unavailable", pr.healthMessage ?? "\(pr.provider) runtime unavailable.", Color.hqRed, "xmark.octagon.fill")
            }
        case .builtIn(let b):
            if b.hasEmbeddingFailure {
                return ("Memory needs attention", b.embeddingError ?? "Embedding readiness probe failed.", Color.hqOrange, "exclamationmark.triangle.fill")
            }
            if let storeErr = b.dreaming?.storeError {
                return ("Dream store warning", storeErr, Color.hqOrange, "exclamationmark.triangle.fill")
            }
            if dreamingEnabled {
                let parts = [
                    b.provider.isEmpty ? nil : b.provider,
                    b.dreaming?.sharedCron,
                    b.dreaming?.timezone,
                ].compactMap { $0 }.filter { !$0.isEmpty }
                return ("Memory is awake", parts.isEmpty ? "Dreaming cycle active." : parts.joined(separator: " · "), Color.hqGreen, "moon.stars.fill")
            }
            return ("Memory is hibernating", "Turn on Dreaming to consolidate short-term memories into long-term knowledge.", Color.hqLabel2, "moon.zzz.fill")
        case nil:
            return ("Memory status unavailable", "Pull to refresh to check this agent.", Color.hqLabel2, "moon.zzz")
        }
    }

    // MARK: Loading

    func load(probeEmbeddings: Bool = false) async {
        if probeEmbeddings { probing = true } else { loading = true }
        errorMessage = nil
        defer {
            loading = false
            probing = false
        }

        // Refresh agent roster including any system agent so explicit-ownership fleets can select it.
        if let agentsRes = try? await client.openClawNativeRequest("agents.list", params: .object([:]), timeout: .seconds(10)) {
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

        var statusParams: [String: JSONValue] = ["agentId": .string(selectedAgentId)]
        if probeEmbeddings {
            statusParams["probe"] = .bool(true)
        }
        let diaryParams: JSONValue = .object(["agentId": .string(selectedAgentId)])

        do {
            let rawStatus = try await client.openClawNativeRequest("doctor.memory.status", params: .object(statusParams), timeout: .seconds(probeEmbeddings ? 35 : 20))
            let parsed = OpenClawMemoryStatus.parse(rawStatus, fallbackAgentId: selectedAgentId)
            status = parsed
            if case .builtIn(let b) = parsed, let d = b.dreaming {
                dreamingEnabled = d.enabled
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        await loadDiary(params: diaryParams)
        await loadConfigMetadata()
    }

    func loadDiary(params: JSONValue? = nil) async {
        let p = params ?? .object(["agentId": .string(selectedAgentId)])
        do {
            let diary = try await client.openClawNativeRequest("doctor.memory.dreamDiary", params: p, timeout: .seconds(15))
            diaryPath = diary["path"]?.string ?? "DREAMS.md"
            diaryFound = diary["found"]?.bool ?? false
            diaryRaw = diary["content"]?.string ?? ""
            diaryUpdatedAtMs = diary["updatedAtMs"]?.double
            diaryEntries = OpenClawDreamDiaryParser.parse(diaryRaw)
            if selectedDiaryEntryId == nil || !diaryEntries.contains(where: { $0.id == selectedDiaryEntryId }) {
                selectedDiaryEntryId = diaryEntries.first?.id
            }
        } catch {
            // Keep diary errors non-fatal if status succeeded, unless diary tab is active.
            if subTab == .diary {
                errorMessage = OpenClawErrors.message(for: error)
            }
        }
    }

    private func loadConfigMetadata() async {
        guard let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) else { return }
        configBaseHash = snap.hash
        memorySlot = OpenClawMemorySlot.resolve(from: snap.effectiveConfig)

        guard let pluginId = memorySlot.pluginId else {
            dreamingSchemaSupported = false
            return
        }

        // Check `config.schema.lookup` (`plugins.entries.<slot>.config`) to detect plugins that disallow `dreaming`.
        if let lookup = try? await client.openClawNativeRequest(
            "config.schema.lookup",
            params: .object(["path": .string("plugins.entries.\(pluginId).config")]),
            timeout: .seconds(10)
        ) {
            let schema = lookup["schema"]
            let props = schema?["properties"]?.object
            let additional = schema?["additionalProperties"]?.bool
            let children = (lookup["children"]?.array ?? []).compactMap { $0["key"]?.string }
            if props != nil || !children.isEmpty {
                let hasDreaming = props?["dreaming"] != nil || children.contains("dreaming")
                dreamingSchemaSupported = hasDreaming || (additional != false)
            } else {
                dreamingSchemaSupported = true
            }
        } else {
            dreamingSchemaSupported = true
        }

        let entries = snap.effectiveConfig["plugins"]?["entries"]?.object ?? [:]
        let dreamCfg = entries[pluginId]?["config"]?["dreaming"]
        if let cfgEnabled = dreamCfg?["enabled"]?.bool, status == nil || status?.isProviderRuntime == true {
            dreamingEnabled = cfgEnabled
        }
        populateSettingsDrafts(from: dreamCfg)
    }

    private func populateSettingsDrafts(from dreamCfg: JSONValue?) {
        draftFrequency = dreamCfg?["frequency"]?.string ?? dreaming?.sharedCron ?? ""
        draftTimezone = dreamCfg?["timezone"]?.string ?? dreaming?.timezone ?? ""
        draftModel = dreamCfg?["model"]?.string ?? dreamCfg?["execution"]?["defaults"]?["model"]?.string ?? ""
        draftVerboseLogging = dreamCfg?["verboseLogging"]?.bool ?? dreaming?.verboseLogging ?? false
        draftStorageMode = dreamCfg?["storage"]?["mode"]?.string ?? dreaming?.storageMode ?? "separate"
        draftSeparateReports = dreamCfg?["storage"]?["separateReports"]?.bool ?? dreaming?.separateReports ?? false

        let phasesCfg = dreamCfg?["phases"]
        let light = phasesCfg?["light"]
        draftLightEnabled = light?["enabled"]?.bool ?? true
        draftLightLookbackDays = light?["lookbackDays"]?.int.map(String.init) ?? ""
        draftLightLimit = light?["limit"]?.int.map(String.init) ?? ""

        let deep = phasesCfg?["deep"]
        draftDeepEnabled = deep?["enabled"]?.bool ?? true
        draftDeepLimit = deep?["limit"]?.int.map(String.init) ?? ""
        draftDeepMinScore = deep?["minScore"]?.double.map { Self.formatDecimal($0) } ?? ""
        draftDeepMinRecallCount = deep?["minRecallCount"]?.int.map(String.init) ?? ""
        draftDeepMinUniqueQueries = deep?["minUniqueQueries"]?.int.map(String.init) ?? ""
        draftDeepRecencyHalfLifeDays = deep?["recencyHalfLifeDays"]?.int.map(String.init) ?? ""
        draftDeepMaxAgeDays = deep?["maxAgeDays"]?.int.map(String.init) ?? ""

        let rem = phasesCfg?["rem"]
        draftRemEnabled = rem?["enabled"]?.bool ?? true
        draftRemLookbackDays = rem?["lookbackDays"]?.int.map(String.init) ?? ""
        draftRemLimit = rem?["limit"]?.int.map(String.init) ?? ""
        draftRemMinPatternStrength = rem?["minPatternStrength"]?.double.map { Self.formatDecimal($0) } ?? ""
    }

    // MARK: Global Toggle (Optimistic + Rollback + Multi-Agent Confirmation)

    func confirmDreamingToggle(_ next: Bool) async {
        guard let pluginId = memorySlot.pluginId else {
            errorMessage = "Memory engine is off (`plugins.slots.memory = none`). Choose a memory engine in Memory Settings first."
            return
        }
        let previous = dreamingEnabled
        dreamingEnabled = next // optimistic update
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }

        let patchObj: JSONValue = .object([
            "plugins": .object([
                "entries": .object([
                    pluginId: .object([
                        "config": .object([
                            "dreaming": .object(["enabled": .bool(next)]),
                        ]),
                    ]),
                ]),
            ]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patchObj,
                note: next ? "dreaming: enable" : "dreaming: disable",
                baseHash: configBaseHash
            )
            banner = next ? "Dreaming enabled across all agents." : "Dreaming paused across all agents."
            await load()
        } catch {
            dreamingEnabled = previous // rollback on failure
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Settings Patch (NEVER sends `enabled`; clears blank strings via explicit `.null`)

    func saveSettings() async {
        guard let pluginId = memorySlot.pluginId else {
            errorMessage = "Memory engine is off; cannot patch dreaming config."
            return
        }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }

        // NEVER include `"enabled"` here so saving schedule/tuning can NEVER disable dreaming!
        let freq = draftFrequency.trimmingCharacters(in: .whitespacesAndNewlines)
        let tz = draftTimezone.trimmingCharacters(in: .whitespacesAndNewlines)
        let mdl = draftModel.trimmingCharacters(in: .whitespacesAndNewlines)

        var lightObj: [String: JSONValue] = ["enabled": .bool(draftLightEnabled)]
        lightObj["lookbackDays"] = Self.parseIntOrNull(draftLightLookbackDays, min: 0)
        lightObj["limit"] = Self.parseIntOrNull(draftLightLimit, min: 0)

        var deepObj: [String: JSONValue] = ["enabled": .bool(draftDeepEnabled)]
        deepObj["limit"] = Self.parseIntOrNull(draftDeepLimit, min: 0)
        deepObj["minScore"] = Self.parseUnitDoubleOrNull(draftDeepMinScore)
        deepObj["minRecallCount"] = Self.parseIntOrNull(draftDeepMinRecallCount, min: 0)
        deepObj["minUniqueQueries"] = Self.parseIntOrNull(draftDeepMinUniqueQueries, min: 0)
        deepObj["recencyHalfLifeDays"] = Self.parseIntOrNull(draftDeepRecencyHalfLifeDays, min: 0)
        deepObj["maxAgeDays"] = Self.parseIntOrNull(draftDeepMaxAgeDays, min: 1)

        var remObj: [String: JSONValue] = ["enabled": .bool(draftRemEnabled)]
        remObj["lookbackDays"] = Self.parseIntOrNull(draftRemLookbackDays, min: 0)
        remObj["limit"] = Self.parseIntOrNull(draftRemLimit, min: 0)
        remObj["minPatternStrength"] = Self.parseUnitDoubleOrNull(draftRemMinPatternStrength)

        let dreamPatch: [String: JSONValue] = [
            "frequency": freq.isEmpty ? .null : .string(freq),
            "timezone": tz.isEmpty ? .null : .string(tz),
            "model": mdl.isEmpty ? .null : .string(mdl),
            "verboseLogging": .bool(draftVerboseLogging),
            "storage": .object([
                "mode": .string(draftStorageMode),
                "separateReports": .bool(draftSeparateReports),
            ]),
            "phases": .object([
                "light": .object(lightObj),
                "deep": .object(deepObj),
                "rem": .object(remObj),
            ]),
        ]

        let patchObj: JSONValue = .object([
            "plugins": .object([
                "entries": .object([
                    pluginId: .object([
                        "config": .object([
                            "dreaming": .object(dreamPatch),
                        ]),
                    ]),
                ]),
            ]),
        ])

        do {
            _ = try await OpenClawConfigPatcher.patch(
                client: client,
                patchObject: patchObj,
                note: "dreaming: update settings",
                baseHash: configBaseHash
            )
            showingSettings = false
            banner = "Saved Dreaming settings."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Doctor Maintenance Actions (`operator.write`)

    func runDoctorAction(_ method: String, label: String) async {
        busy = true
        errorMessage = nil
        banner = nil
        archiveDirToCopy = nil
        defer { busy = false }

        do {
            let res = try await client.openClawNativeRequest(
                method,
                params: .object(["agentId": .string(selectedAgentId)]),
                timeout: .seconds(45)
            )
            switch method {
            case "doctor.memory.backfillDreamDiary":
                let scanned = res["scannedFiles"]?.int ?? 0
                let written = res["written"]?.int ?? 0
                let replaced = res["replaced"]?.int ?? 0
                banner = "\(label): scanned \(scanned) file(s), wrote \(written), replaced \(replaced)."
            case "doctor.memory.dedupeDreamDiary":
                let removed = res["removedEntries"]?.int ?? 0
                let kept = res["keptEntries"]?.int ?? 0
                banner = "\(label): removed \(removed) duplicate(s), kept \(kept) entries."
            case "doctor.memory.repairDreamingArtifacts":
                let changed = res["changed"]?.bool ?? false
                let warnings = (res["warnings"]?.array ?? []).compactMap(\.string)
                if let archive = RosterText.trimmed(res["archiveDir"]) {
                    archiveDirToCopy = archive
                }
                var parts: [String] = []
                if res["archivedDreamsDiary"]?.bool == true { parts.append("diary") }
                if res["archivedSessionCorpus"]?.bool == true { parts.append("session corpus") }
                if res["archivedSessionIngestion"]?.bool == true { parts.append("ingestion cache") }
                let detail = parts.isEmpty ? (changed ? "repaired artifacts" : "no issues found") : "archived \(parts.joined(separator: ", "))"
                let warnSuffix = warnings.isEmpty ? "" : " Warnings: \(warnings.joined(separator: "; "))"
                banner = "\(label): \(detail).\(warnSuffix)"
            case "doctor.memory.resetDreamDiary":
                let removed = res["removedEntries"]?.int ?? 0
                banner = "\(label): removed \(removed) backfilled diary entries."
            case "doctor.memory.resetGroundedShortTerm":
                let removed = res["removedShortTermEntries"]?.int ?? 0
                banner = "\(label): cleared \(removed) daily-log staged candidates."
            default:
                banner = "\(label) completed."
            }
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Formatters

    static func formatEpochRelative(_ raw: Double?) -> String? {
        guard let raw, raw > 0 else { return nil }
        let secs = raw > 10_000_000_000 ? raw / 1000.0 : raw
        let date = Date(timeIntervalSince1970: secs)
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: date, relativeTo: Date())
    }

    private static func formatDecimal(_ v: Double) -> String {
        String(format: "%.2f", v).replacingOccurrences(of: "\\.?0+$", with: "", options: .regularExpression)
    }

    private static func parseIntOrNull(_ raw: String, min: Int) -> JSONValue {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let v = Int(t), v >= min else { return .null }
        return .number(Double(v))
    }

    private static func parseUnitDoubleOrNull(_ raw: String) -> JSONValue {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let v = Double(t), v >= 0, v <= 1 else { return .null }
        return .number(v)
    }
}

struct OpenClawDreamingView: View {
    @Bindable var model: OpenClawDreamingModel

    var body: some View {
        List {
            if model.agentChoices.count > 1 {
                Section {
                    Picker("Agent", selection: $model.selectedAgentId) {
                        ForEach(model.agentChoices) { choice in
                            Text(choice.label).tag(choice.id)
                        }
                    }
                    .font(Font.hq(.body))
                    .onChange(of: model.selectedAgentId) { _, _ in
                        Task { await model.load() }
                    }
                }
            }

            Section {
                HQSegmentedPicker(
                    "Section",
                    options: OpenClawDreamingModel.SubTab.allCases.map { ($0.rawValue, $0) },
                    selection: $model.subTab
                )
                .labelsHidden()
            }

            if let banner = model.banner {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.hqGreen)
                            Text(banner).font(Font.hq(.footnote))
                        }
                        if let archive = model.archiveDirToCopy {
                            Button {
                                UIPasteboard.general.string = archive
                            } label: {
                                Label("Copy Archive Path", systemImage: "doc.on.doc")
                                    .font(Font.hq(.caption))
                            }
                        }
                    }
                }
            }

            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            switch model.subTab {
            case .scene:
                sceneSections
            case .diary:
                diarySections
            case .advanced:
                advancedSections
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["config.changed", "plugins.changed", "cron"]) { _ in
            await model.load()
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.load() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.loading)
            }
        }
        .alert(
            model.pendingToggleTarget == true ? "Enable Dreaming Globally?" : "Pause Dreaming Globally?",
            isPresented: Binding(
                get: { model.pendingToggleTarget != nil },
                set: { if !$0 { model.pendingToggleTarget = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.pendingToggleTarget = nil }
            Button(model.pendingToggleTarget == true ? "Enable for All Agents" : "Pause for All Agents") {
                if let target = model.pendingToggleTarget {
                    model.pendingToggleTarget = nil
                    Task { await model.confirmDreamingToggle(target) }
                }
            }
        } message: {
            Text("Dreaming is configured at the gateway memory-engine level. Changing it applies to every agent sharing this memory plugin.")
        }
        .alert(
            model.pendingDoctorAction?.title ?? "Confirm Action",
            isPresented: Binding(
                get: { model.pendingDoctorAction != nil },
                set: { if !$0 { model.pendingDoctorAction = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.pendingDoctorAction = nil }
            if let action = model.pendingDoctorAction {
                Button(action.title, role: action.destructive ? .destructive : nil) {
                    model.pendingDoctorAction = nil
                    Task { await model.runDoctorAction(action.method, label: action.title) }
                }
            }
        } message: {
            Text(model.pendingDoctorAction?.message ?? "")
        }
        .sheet(isPresented: $model.showingSettings) {
            OpenClawDreamingSettingsSheet(model: model)
        }
    }

    // MARK: Scene Tab

    @ViewBuilder private var sceneSections: some View {
        Section {
            let hero = model.heroState
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: hero.symbol)
                    .font(Font.hqSystem(.title2))
                    .foregroundStyle(hero.tint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(hero.title).font(Font.hq(.headline))
                    Text(hero.subtitle).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                }
            }
            .padding(.vertical, 4)

            Toggle("Enable Dreaming (All Agents)", isOn: Binding(
                get: { model.dreamingEnabled },
                set: { next in model.pendingToggleTarget = next }
            ))
            .disabled(model.busy || model.memorySlot.isOff || !model.isAdmin || !model.dreamingSchemaSupported)

            if !model.dreamingSchemaSupported && !model.memorySlot.isOff {
                Text("The active memory plugin (\(model.memorySlot.pluginId ?? "")) does not declare a `dreaming` configuration section.")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            } else if !model.isAdmin {
                Text("Requires `operator.admin` scope to toggle or configure Dreaming.")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }
        }

        if let d = model.dreaming {
            Section {
                LabeledContent("Promoted Today", value: "\(d.promotedToday)")
                LabeledContent("Promoted Total", value: "\(d.promotedTotal)")
                LabeledContent("Waiting Short-Term", value: "\(d.shortTermCount)")
                LabeledContent("Phase Signals", value: "\(d.phaseSignalCount)")
                LabeledContent("Light / REM Hits", value: "\(d.lightPhaseHitCount) / \(d.remPhaseHitCount)")
                LabeledContent("Signals (Recall · Daily · Grounded)", value: "\(d.recallSignalCount) · \(d.dailySignalCount) · \(d.groundedSignalCount)")
                if let last = d.lastPromotedAt {
                    LabeledContent("Last Promoted", value: last)
                }
                if let phaseErr = d.phaseSignalError {
                    Label(phaseErr, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqOrange)
                }
            } header: {
                HQSectionLabel { Text("Dreaming Activity") }
            }

            if !d.phases.isEmpty {
                Section {
                    if let next = OpenClawDreamingModel.formatEpochRelative(d.sharedNextRunAtMs) {
                        LabeledContent("Next Dream Sweep", value: next)
                    } else if d.enabled {
                        LabeledContent("Next Dream Sweep", value: d.sharedManagedCronPresent ? "Scheduled" : "Not scheduled")
                    }
                    if let cron = d.sharedCron {
                        LabeledContent("Schedule") {
                            Text(cron).font(Font.hqSystem(.footnote, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                    if let tz = d.timezone {
                        LabeledContent("Timezone", value: tz)
                    }
                    ForEach(d.phases) { phase in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("\(phase.title) Phase").font(Font.hq(.body).weight(.medium))
                                Spacer()
                                Text(phase.statusLabel)
                                    .font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(phase.enabled && phase.managedCronPresent ? Color.hqGreen : (phase.enabled ? Color.hqOrange : Color.hqLabel2))
                            }
                            let details = phaseParameterSummary(phase)
                            if !details.isEmpty {
                                Text(details).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HQSectionLabel { Text("Dream Schedule & Phases") }
                }
            }
        }

        Section {
            switch model.status {
            case .providerRuntime(let pr):
                LabeledContent("Backend", value: pr.provider.isEmpty ? "Provider Runtime" : pr.provider)
                LabeledContent("Health") {
                    Text(pr.healthStatus.capitalized)
                        .foregroundStyle(pr.healthStatus == "ready" ? Color.hqGreen : (pr.healthStatus == "degraded" ? Color.hqOrange : Color.hqRed))
                }
                if let msg = pr.healthMessage {
                    Text(msg).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
            case .builtIn(let b):
                LabeledContent("Engine Slot", value: model.memorySlot.pluginId ?? "Off")
                LabeledContent("Provider", value: b.provider.isEmpty ? "Unknown" : b.provider)
                LabeledContent("Embeddings") {
                    if !b.embeddingChecked {
                        Text("Not checked").foregroundStyle(Color.hqLabel2)
                    } else if b.embeddingOK == true {
                        Text(b.embeddingCached ? "Healthy (cached)" : "Healthy").foregroundStyle(Color.hqGreen)
                    } else {
                        Text("Unavailable").foregroundStyle(Color.hqOrange)
                    }
                }
                if b.hasEmbeddingFailure, let err = b.embeddingError {
                    Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                }
                if let rt = b.embeddingRuntime {
                    if !rt.summaryLine.isEmpty {
                        LabeledContent("Runtime", value: rt.summaryLine)
                    }
                    if let loadErr = rt.loadError {
                        Text(loadErr).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                    }
                }
                // Only built-in backends honor `probe: true` (`respondProviderMemoryStatus` ignores `probe`).
                Button {
                    Task { await model.load(probeEmbeddings: true) }
                } label: {
                    Label(model.probing ? "Probing Embeddings…" : "Test Embeddings", systemImage: "stethoscope")
                }
                .disabled(model.probing || model.loading)
            case .noSearchRuntime(_, let err):
                LabeledContent("Status", value: "No Search Runtime")
                if let err { Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange) }
            case .probeError(_, let msg):
                LabeledContent("Status", value: "Probe Error")
                Text(msg).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
            case nil:
                Text("Not loaded yet.").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            }
        } header: {
            HQSectionLabel { Text("Engine Health") }
        }

        if model.dreamingSchemaSupported && !model.memorySlot.isOff {
            Section {
                Button {
                    model.showingSettings = true
                } label: {
                    Label("Dreaming Schedule, Storage & Phase Tuning…", systemImage: "slider.horizontal.3")
                }
                .disabled(!model.isAdmin || model.busy)
            } header: {
                HQSectionLabel { Text("Configuration") }
            }
        }
    }

    // MARK: Diary Tab

    @ViewBuilder private var diarySections: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.diaryPath).font(Font.hqSystem(.subheadline, design: .monospaced))
                    if let updated = OpenClawDreamingModel.formatEpochRelative(model.diaryUpdatedAtMs) {
                        Text("Updated \(updated)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
                Spacer()
                Button("Reload") { Task { await model.loadDiary() } }
                    .font(Font.hq(.caption))
            }
            if !model.diaryEntries.isEmpty {
                Toggle("Show Raw Markdown", isOn: $model.showRawDiary)
                    .font(Font.hq(.subheadline))
            }
        }

        if !model.diaryFound || model.diaryRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Section {
                Text("No dream diary entries yet for \(model.selectedAgentId). Run Backfill Dream Diary in Advanced to generate entries from daily workspace notes.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else if model.showRawDiary || model.diaryEntries.isEmpty {
            Section {
                Text(model.diaryRaw)
                    .font(Font.hqSystem(.footnote, design: .monospaced))
                    .textSelection(.enabled)
            }
        } else {
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.diaryEntries) { entry in
                            let selected = entry.id == model.selectedDiaryEntryId
                            Button(entry.dateLabel) {
                                model.selectedDiaryEntryId = entry.id
                            }
                            .font(Font.hq(.caption).weight(selected ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(selected ? Color.hqTint.opacity(0.18) : Color.hqFill3)
                            .foregroundStyle(selected ? Color.hqTint : Color.hqLabel)
                            .clipShape(Capsule())
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                if let active = model.diaryEntries.first(where: { $0.id == model.selectedDiaryEntryId }) ?? model.diaryEntries.first {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(active.dateLabel)
                            .font(Font.hq(.headline))
                        if let attr = try? AttributedString(markdown: active.bodyMarkdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) {
                            Text(attr)
                                .font(Font.hq(.subheadline))
                                .textSelection(.enabled)
                        } else {
                            Text(active.bodyMarkdown)
                                .font(Font.hq(.subheadline))
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                HQSectionLabel { Text("Diary Entries (\(model.diaryEntries.count))") }
            }
        }
    }

    // MARK: Advanced Tab

    @ViewBuilder private var advancedSections: some View {
        if let d = model.dreaming {
            Section {
                Text("\(model.stagedDailyEntries.count) from daily log · \(d.shortTermCount) waiting · \(d.promotedToday) promoted today")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
            }
        }

        Section {
            if !model.canWriteDoctor {
                Text("Requires `operator.write` scope to run Dreaming maintenance actions.")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }

            Button {
                Task { await model.runDoctorAction("doctor.memory.backfillDreamDiary", label: "Backfill Dream Diary") }
            } label: {
                Label("Backfill Dream Diary", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.busy || !model.canWriteDoctor)

            Button {
                model.pendingDoctorAction = .init(
                    method: "doctor.memory.dedupeDreamDiary",
                    title: "Deduplicate Dream Diary",
                    message: "Remove duplicate entries from \(model.selectedAgentId)'s \(model.diaryPath)?",
                    destructive: false
                )
            } label: {
                Label("Deduplicate Dream Diary", systemImage: "line.3.horizontal.decrease.circle")
            }
            .disabled(model.busy || !model.canWriteDoctor)

            Button {
                model.pendingDoctorAction = .init(
                    method: "doctor.memory.repairDreamingArtifacts",
                    title: "Repair Dreaming Artifacts",
                    message: "Archive corrupted dreaming diary or cache artifacts for \(model.selectedAgentId) into a timestamped backup folder?",
                    destructive: false
                )
            } label: {
                Label("Repair Dreaming Artifacts", systemImage: "wrench.and.screwdriver")
            }
            .disabled(model.busy || !model.canWriteDoctor)

            Button(role: .destructive) {
                model.pendingDoctorAction = .init(
                    method: "doctor.memory.resetDreamDiary",
                    title: "Reset Backfill Diary Entries",
                    message: "Remove backfilled entries from \(model.selectedAgentId)'s dream diary? This cannot be undone.",
                    destructive: true
                )
            } label: {
                Label("Reset Backfill Diary Entries", systemImage: "trash")
            }
            .disabled(model.busy || !model.canWriteDoctor)

            Button(role: .destructive) {
                model.pendingDoctorAction = .init(
                    method: "doctor.memory.resetGroundedShortTerm",
                    title: "Clear Daily-Log Staged Candidates",
                    message: "Remove grounded short-term candidates staged from daily logs for \(model.selectedAgentId)?",
                    destructive: true
                )
            } label: {
                Label("Clear Grounded Short-Term", systemImage: "arrow.counterclockwise")
            }
            .disabled(model.busy || !model.canWriteDoctor)
        } header: {
            HQSectionLabel { Text("Doctor & Maintenance (\(model.selectedAgentId))") }
        }

        if !model.stagedDailyEntries.isEmpty {
            Section {
                ForEach(model.stagedDailyEntries) { entry in
                    entryRow(entry, showPromotedAt: false)
                }
            } header: {
                HQSectionLabel { Text("Staged from Daily Log (\(model.stagedDailyEntries.count))") }
            }
        }

        if let d = model.dreaming, !d.shortTermEntries.isEmpty {
            Section {
                HQSegmentedPicker(
                    "Sort",
                    options: OpenClawDreamingModel.ShortTermSort.allCases.map { ($0.rawValue, $0) },
                    selection: $model.shortTermSort
                )
                .labelsHidden()
                ForEach(model.sortedShortTermEntries) { entry in
                    entryRow(entry, showPromotedAt: false)
                }
            } header: {
                HQSectionLabel { Text("Waiting Short-Term Memories (\(d.shortTermEntries.count))") }
            }
        }

        if let d = model.dreaming, !d.promotedEntries.isEmpty {
            Section {
                ForEach(d.promotedEntries) { entry in
                    entryRow(entry, showPromotedAt: true)
                }
            } header: {
                HQSectionLabel { Text("Promoted Memories (\(d.promotedEntries.count))") }
            }
        }
    }

    private func entryRow(_ entry: OpenClawDreamingEntry, showPromotedAt: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(entry.origin.rawValue)
                    .font(Font.hq(.caption2).weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.hqTint.opacity(0.14))
                    .foregroundStyle(Color.hqTint)
                    .clipShape(Capsule())
                let loc: String = {
                    if let s = entry.startLine, let e = entry.endLine { return "\(entry.path):\(s)-\(e)" }
                    return entry.path
                }()
                if !loc.isEmpty {
                    Text(loc)
                        .font(Font.hqSystem(.caption2, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                Spacer()
                Text("\(entry.totalSignalCount) sig")
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel3)
            }
            if !entry.snippet.isEmpty {
                Text(entry.snippet)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(4)
            }
            HStack(spacing: 10) {
                Text("Recall \(entry.recallCount)")
                Text("Daily \(entry.dailyCount)")
                Text("Grounded \(entry.groundedCount)")
                if entry.phaseHitCount > 0 { Text("Phase \(entry.phaseHitCount)") }
                if showPromotedAt, let promoted = entry.promotedAt {
                    Text(promoted)
                }
            }
            .font(Font.hq(.caption2))
            .foregroundStyle(Color.hqLabel3)
        }
        .padding(.vertical, 2)
    }

    private func phaseParameterSummary(_ phase: OpenClawDreamPhaseStatus) -> String {
        var items: [String] = []
        if let lb = phase.lookbackDays { items.append("lookback \(lb)d") }
        if let lim = phase.limit { items.append("limit \(lim)") }
        if let ms = phase.minScore { items.append(String(format: "minScore %.2f", ms)) }
        if let mr = phase.minRecallCount { items.append("minRecall \(mr)") }
        if let mu = phase.minUniqueQueries { items.append("minQueries \(mu)") }
        if let hl = phase.recencyHalfLifeDays { items.append("halfLife \(hl)d") }
        if let ma = phase.maxAgeDays { items.append("maxAge \(ma)d") }
        if let mp = phase.minPatternStrength { items.append(String(format: "minPattern %.2f", mp)) }
        return items.joined(separator: " · ")
    }
}

// MARK: - Dreaming Settings Sheet

private struct OpenClawDreamingSettingsSheet: View {
    @Bindable var model: OpenClawDreamingModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Cron / Frequency (blank = default 0 3 * * *)", text: $model.draftFrequency)
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Timezone (blank = default)", text: $model.draftTimezone)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Model override (provider/model, blank = default)", text: $model.draftModel)
                        .font(Font.hqSystem(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Toggle("Verbose Logging", isOn: $model.draftVerboseLogging)
                } header: {
                    HQSectionLabel { Text("Schedule & Execution") }
                } footer: {
                    HQSectionFooter { Text("Clearing Frequency, Timezone, or Model sends `null` to reset that field to gateway default. Saving here never changes the global Dreaming on/off switch.") }
                }

                Section {
                    Picker("Storage Mode", selection: $model.draftStorageMode) {
                        Text("Separate").tag("separate")
                        Text("Inline").tag("inline")
                        Text("Both").tag("both")
                    }
                    Toggle("Separate Reports", isOn: $model.draftSeparateReports)
                } header: {
                    HQSectionLabel { Text("Storage") }
                }

                Section {
                    Toggle("Enable Light Phase", isOn: $model.draftLightEnabled)
                    TextField("Lookback Days (default 2)", text: $model.draftLightLookbackDays).keyboardType(.numberPad)
                    TextField("Limit (default 100)", text: $model.draftLightLimit).keyboardType(.numberPad)
                } header: {
                    HQSectionLabel { Text("Light Phase") }
                }

                Section {
                    Toggle("Enable Deep Phase", isOn: $model.draftDeepEnabled)
                    TextField("Limit (default 10)", text: $model.draftDeepLimit).keyboardType(.numberPad)
                    TextField("Min Score 0..1 (default 0.75)", text: $model.draftDeepMinScore).keyboardType(.decimalPad)
                    TextField("Min Recall Count (default 3)", text: $model.draftDeepMinRecallCount).keyboardType(.numberPad)
                    TextField("Min Unique Queries (default 3)", text: $model.draftDeepMinUniqueQueries).keyboardType(.numberPad)
                    TextField("Recency Half-Life Days (default 14)", text: $model.draftDeepRecencyHalfLifeDays).keyboardType(.numberPad)
                    TextField("Max Age Days >= 1 (default 30)", text: $model.draftDeepMaxAgeDays).keyboardType(.numberPad)
                } header: {
                    HQSectionLabel { Text("Deep Phase") }
                }

                Section {
                    Toggle("Enable REM Phase", isOn: $model.draftRemEnabled)
                    TextField("Lookback Days (default 7)", text: $model.draftRemLookbackDays).keyboardType(.numberPad)
                    TextField("Limit (default 10)", text: $model.draftRemLimit).keyboardType(.numberPad)
                    TextField("Min Pattern Strength 0..1 (default 0.75)", text: $model.draftRemMinPatternStrength).keyboardType(.decimalPad)
                } header: {
                    HQSectionLabel { Text("REM Phase") }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Dreaming Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Saving…" : "Save") {
                        Task { await model.saveSettings() }
                    }
                    .disabled(model.busy || !model.isAdmin)
                }
            }
        }
    }
}
