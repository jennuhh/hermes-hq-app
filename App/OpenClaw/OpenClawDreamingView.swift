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
        let page = MorePageController(title: OpenClawPageTitle.dreaming, identifier: "openclaw.dreaming.page", OpenClawDreamingView(model: model))
        model.host = page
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
    /// The page's controller, to push Memory Wiki from the "Schedule, activity, engine health" row.
    @ObservationIgnored weak var host: UIViewController?
    let bots: [Bot]

    var subTab: SubTab = .scene
    var shortTermSort: ShortTermSort = .recent
    var agentChoices: [AgentChoice]
    var selectedAgentId: String

    var loading = false
    var diaryLoading = false
    var diaryError: String?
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

    /// The picked agent's name as the picker shows it.
    var selectedAgentLabel: String {
        agentChoices.first(where: { $0.id == selectedAgentId })?.label ?? selectedAgentId
    }

    /// The picked agent's bot, for its face in the night scene (a system agent has none).
    var selectedBot: Bot? { bots.first(where: { $0.id == selectedAgentId }) }

    /// Dreaming runs: the switch is on and a memory engine is set.
    var dreamingActive: Bool { dreamingEnabled && !memorySlot.isOff }

    /// The one grey line under the scene's state: what was promoted and when the next sweep runs.
    func sceneLine(wide: Bool) -> String {
        if memorySlot.isOff { return "Memory engine is off" }
        guard let d = dreaming else {
            if loading && status == nil { return "Checking \(selectedAgentLabel)'s dream cycle…" }
            return dreamingEnabled ? "Waiting for the first sweep" : "Turn dreaming on to tidy memory overnight"
        }
        var parts = ["\(d.promotedToday) promoted"]
        if d.enabled {
            if let next = Self.formatEpochTime(d.sharedNextRunAtMs) {
                parts.append("next sweep \(next)")
            } else {
                parts.append(d.sharedManagedCronPresent ? "sweep scheduled" : "no sweep scheduled")
            }
            if wide { parts.append(d.timezone ?? "Gateway local timezone") }
        }
        return parts.joined(separator: " · ")
    }

    /// What the Next dream sweep row shows at its right.
    var nextSweepValue: String {
        guard let d = dreaming else { return dreamingEnabled ? "Not loaded" : "Off" }
        if let next = Self.formatEpochTime(d.sharedNextRunAtMs) { return next }
        if !d.enabled { return "Off" }
        return d.sharedManagedCronPresent ? "Scheduled" : "Not scheduled"
    }

    /// The schedule and its timezone, under the Next dream sweep row's name.
    var nextSweepNote: String {
        let zone = dreaming?.timezone ?? "Gateway local timezone"
        if let cron = dreaming?.sharedCron, !cron.isEmpty { return "\(cron) · \(zone)" }
        return zone
    }

    /// A problem with the memory engine or the dream store, shown as a strip under the tabs. The full engine facts
    /// are on Memory Wiki › Overview.
    var healthNotice: (text: String, tone: OCTone)? {
        if memorySlot.isOff { return nil }
        switch status {
        case .noSearchRuntime(_, let err):
            return ("No search runtime. " + (err ?? "No memory search runtime is registered for this agent."), .warn)
        case .probeError(_, let msg):
            return ("Memory needs attention. \(msg)", .warn)
        case .providerRuntime(let pr):
            switch pr.healthStatus {
            case "ready": return nil
            case "degraded": return ("Memory degraded. " + (pr.healthMessage ?? "\(pr.provider) reported degraded health."), .warn)
            default: return ("Memory unavailable. " + (pr.healthMessage ?? "\(pr.provider) runtime unavailable."), .bad)
            }
        case .builtIn(let b):
            if b.hasEmbeddingFailure {
                return ("Memory needs attention. " + (b.embeddingError ?? "Embedding readiness probe failed."), .warn)
            }
            if let storeErr = b.dreaming?.storeError { return ("Dream store warning. \(storeErr)", .warn) }
            if let phaseErr = b.dreaming?.phaseSignalError { return (phaseErr, .warn) }
            return nil
        case nil:
            return nil
        }
    }

    /// Opens Memory Wiki (its Overview holds the schedule, activity and engine health cards) for the picked agent.
    func openMemoryOverview() {
        let vc = OpenClawMemoryWikiScreen.make(client: client, account: account, bots: bots, initialAgentId: selectedAgentId)
        host?.navigationController?.pushViewController(vc, animated: true)
    }

    // MARK: Settings drafts

    /// Every draft in one line, to tell whether the sheet holds a change.
    var draftSignature: String {
        [
            draftFrequency, draftTimezone, draftModel, String(draftVerboseLogging), draftStorageMode, String(draftSeparateReports),
            String(draftLightEnabled), draftLightLookbackDays, draftLightLimit,
            String(draftDeepEnabled), draftDeepLimit, draftDeepMinScore, draftDeepMinRecallCount, draftDeepMinUniqueQueries,
            draftDeepRecencyHalfLifeDays, draftDeepMaxAgeDays,
            String(draftRemEnabled), draftRemLookbackDays, draftRemLimit, draftRemMinPatternStrength,
        ].joined(separator: "\u{1F}")
    }

    /// The drafts as the gateway last gave them.
    var loadedDraftSignature = ""

    var settingsChanged: Bool { draftSignature != loadedDraftSignature }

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
            guard statusParams["agentId"]?.string == selectedAgentId, !Task.isCancelled else { return }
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
        guard p["agentId"]?.string == selectedAgentId else { return }
        diaryLoading = true
        diaryError = nil
        defer { if p["agentId"]?.string == selectedAgentId { diaryLoading = false } }
        do {
            let diary = try await client.openClawNativeRequest("doctor.memory.dreamDiary", params: p, timeout: .seconds(15))
            guard p["agentId"]?.string == selectedAgentId, !Task.isCancelled else { return }
            diaryPath = diary["path"]?.string ?? "DREAMS.md"
            diaryFound = diary["found"]?.bool ?? false
            diaryRaw = diary["content"]?.string ?? ""
            diaryUpdatedAtMs = diary["updatedAtMs"]?.double
            diaryEntries = OpenClawDreamDiaryParser.parse(diaryRaw)
            if selectedDiaryEntryId == nil || !diaryEntries.contains(where: { $0.id == selectedDiaryEntryId }) {
                selectedDiaryEntryId = diaryEntries.first?.id
            }
        } catch {
            guard p["agentId"]?.string == selectedAgentId, !Task.isCancelled else { return }
            diaryError = OpenClawErrors.message(for: error)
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
        lastDreamConfig = dreamCfg
        // An open sheet keeps what the person typed; a reload under it (a live config event) must not wipe it.
        if !showingSettings { populateSettingsDrafts(from: dreamCfg) }
    }

    /// The `dreaming` config as last loaded, so a cancelled sheet can drop its edits.
    @ObservationIgnored private var lastDreamConfig: JSONValue?

    /// Drops unsaved edits when the settings sheet closes without saving.
    func discardSettingsDrafts() {
        guard settingsChanged else { return }
        populateSettingsDrafts(from: lastDreamConfig)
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
        loadedDraftSignature = draftSignature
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

    /// A sweep's time of day ("3:00 AM"), from seconds or milliseconds.
    static func formatEpochTime(_ raw: Double?) -> String? {
        guard let raw, raw > 0 else { return nil }
        let secs = raw > 10_000_000_000 ? raw / 1000.0 : raw
        return Date(timeIntervalSince1970: secs).formatted(date: .omitted, time: .shortened)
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

// MARK: - Page

/// [openclaw-look] The Dreaming page, laid out once from the look kit: the agent and the on/off pill, then Scene |
/// Diary | Advanced. The schedule, activity and engine health cards live once, on Memory Wiki › Overview.
struct OpenClawDreamingView: View {
    @Bindable var model: OpenClawDreamingModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage(
            subtitle: wide ? "How the bots tidy their memory overnight." : nil,
            actions: { if wide { headControls } },
            content: { pageContent }
        )
        .refreshable { await model.load() }
        .onChange(of: model.selectedAgentId) { _, _ in
            model.status = nil
            model.diaryEntries = []
            model.diaryRaw = ""
            model.diaryFound = false
            model.diaryUpdatedAtMs = nil
            model.selectedDiaryEntryId = nil
            model.diaryError = nil
            Task { await model.load() }
        }
        .onOpenClawEvents(client: model.client, matching: ["config.changed", "plugins.changed", "cron"]) { _ in
            await model.load()
        }
        .toolbar {
            if !wide {
                ToolbarItem(placement: .primaryAction) { refreshButton.ocBarGlyph() }
                    .ocBarItem()
            }
        }
        .alert(
            model.pendingToggleTarget == true ? "Turn On Dreaming for All Agents" : "Turn Off Dreaming for All Agents",
            isPresented: Binding(
                get: { model.pendingToggleTarget != nil },
                set: { if !$0 { model.pendingToggleTarget = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { model.pendingToggleTarget = nil }
            Button(model.pendingToggleTarget == true ? "Turn On" : "Turn Off") {
                if let target = model.pendingToggleTarget {
                    model.pendingToggleTarget = nil
                    Task { await model.confirmDreamingToggle(target) }
                }
            }
        } message: {
            Text("This change applies to every agent that uses the gateway’s memory engine.")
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

    @ViewBuilder private var pageContent: some View {
        if !wide {
            HStack(spacing: dp(8)) {
                // The picker fills the room beside the pill (the mockup's left half).
                if model.agentChoices.count > 1 { agentMenu(fills: true) } else { Spacer(minLength: 0) }
                dreamingPill
            }
        }
        OCTabs(OpenClawDreamingModel.SubTab.allCases, selection: $model.subTab, identifier: "openclaw.dreaming.tabs") {
            $0.rawValue
        }
        notices
        switch model.subTab {
        case .scene: sceneTab
        case .diary: diaryTab
        case .advanced: advancedTab
        }
    }

    // MARK: Head

    @ViewBuilder private var headControls: some View {
        if model.agentChoices.count > 1 { agentMenu(fills: false) }
        dreamingPill
        refreshButton.ocButton(.secondary, iconOnly: true)
    }

    private var refreshButton: some View {
        Button {
            Task { await model.load() }
        } label: {
            Image(systemName: "arrow.clockwise")
        }
        .disabled(model.loading)
        .accessibilityLabel("Refresh")
        .accessibilityIdentifier("openclaw.dreaming.refresh")
    }

    private func agentMenu(fills: Bool) -> some View {
        Menu {
            Picker("Agent", selection: $model.selectedAgentId) {
                ForEach(model.agentChoices) { choice in
                    Text(choice.label).tag(choice.id)
                }
            }
        } label: {
            DreamAgentPickerLabel(bot: model.selectedBot, name: model.selectedAgentLabel, fills: fills)
        }
        .accessibilityLabel("Agent")
        .accessibilityValue(model.selectedAgentLabel)
        .accessibilityIdentifier("openclaw.dreaming.agent")
    }

    /// The on/off switch as the head's pill: it asks before it changes anything, since the setting is global.
    private var dreamingPill: some View {
        Button {
            model.pendingToggleTarget = !model.dreamingEnabled
        } label: {
            DreamStatePill(on: model.dreamingActive)
        }
        .buttonStyle(.plain)
        .disabled(model.busy || model.memorySlot.isOff || !model.isAdmin || !model.dreamingSchemaSupported)
        .accessibilityLabel("Dreaming")
        .accessibilityValue(model.dreamingActive ? "On" : "Off")
        .accessibilityHint("Turns dreaming on or off for all agents")
        .accessibilityIdentifier("openclaw.dreaming.toggle")
    }

    // MARK: Notices

    @ViewBuilder private var notices: some View {
        if let banner = model.banner {
            OCNotice(banner, tone: .ok) {
                if let archive = model.archiveDirToCopy {
                    Button {
                        UIPasteboard.general.string = archive
                    } label: {
                        Label("Copy archive path", systemImage: "doc.on.doc")
                    }
                    .ocButton(.ghost)
                }
            }
        }
        if let err = model.errorMessage {
            OCNotice(err, tone: .bad)
        }
        if model.memorySlot.isOff {
            OCNotice("Memory engine is Off. Choose an engine in Settings to enable dreaming.")
        } else if !model.dreamingSchemaSupported {
            OCNotice("The active memory plugin (\(model.memorySlot.pluginId ?? "")) has no dreaming settings.", tone: .warn)
        } else if !model.isAdmin {
            OCNotice("Turning dreaming on or off, and changing its settings, needs admin access (operator.admin).", tone: .warn)
        }
        if let health = model.healthNotice {
            OCNotice(health.text, tone: health.tone)
        }
    }

    // MARK: Scene tab

    @ViewBuilder private var sceneTab: some View {
        DreamSceneView(
            active: model.dreamingActive,
            bot: model.selectedBot,
            agentLabel: model.selectedAgentLabel,
            line: model.sceneLine(wide: wide),
            phases: scenePhases,
            wide: wide
        )
        OCSection("Dreaming status") {
            if wide {
                // Three cards of one height side by side, as on the Mac sheet.
                HStack(alignment: .top, spacing: dp(12)) {
                    OCRows { nextSweepRow.frame(maxHeight: .infinity) }
                    OCRows { memoryOverviewRow.frame(maxHeight: .infinity) }
                    if showsSettingsRow { OCRows { settingsRow.frame(maxHeight: .infinity) } }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                OCRows {
                    nextSweepRow
                    memoryOverviewRow
                    if showsSettingsRow { settingsRow }
                }
            }
        }
    }

    private var scenePhases: [DreamScenePhase] {
        (model.dreaming?.phases ?? []).map { phase in
            let on = phase.enabled && model.dreamingActive
            let time = OpenClawDreamingModel.formatEpochTime(phase.nextRunAtMs)
            let word = on ? (time ?? (phase.managedCronPresent ? "scheduled" : "not scheduled")) : "off"
            return DreamScenePhase(id: phase.id, title: phase.title, value: word, on: on, scheduled: phase.managedCronPresent)
        }
    }

    private var showsSettingsRow: Bool { model.dreamingSchemaSupported && !model.memorySlot.isOff }

    private var nextSweepRow: some View {
        OCRow("Next dream sweep", subtitle: model.nextSweepNote, value: model.nextSweepValue, leading: {
            OCRowIcon(systemName: "clock")
        })
        .accessibilityElement(children: .combine)
    }

    private var memoryOverviewRow: some View {
        Button {
            model.openMemoryOverview()
        } label: {
            OCRow("Memory overview", subtitle: "Schedule, activity and engine health", chevron: true, leading: {
                OCRowIcon(systemName: "book.closed")
            })
        }
        .ocPress()
        .accessibilityIdentifier("openclaw.dreaming.memory-overview")
    }

    private var settingsRow: some View {
        Button {
            model.showingSettings = true
        } label: {
            OCRow("Dreaming settings", subtitle: "Schedule, storage and phase tuning", chevron: true, leading: {
                OCRowIcon(systemName: "slider.horizontal.3")
            })
        }
        .ocPress()
        .disabled(model.busy)
        .accessibilityIdentifier("openclaw.dreaming.settings")
    }

    // MARK: Diary tab

    private var diaryIsEmpty: Bool {
        !model.diaryFound || model.diaryRaw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var activeDiaryEntry: OpenClawDreamDiaryEntry? {
        model.diaryEntries.first(where: { $0.id == model.selectedDiaryEntryId }) ?? model.diaryEntries.first
    }

    @ViewBuilder private var diaryTab: some View {
        diaryHead
        if let error = model.diaryError {
            OCNotice(error, tone: .bad) {
                Button("Try again") { Task { await model.loadDiary() } }.ocButton()
            }
        }
        if diaryIsEmpty {
            if model.diaryLoading || model.loading {
                HQDelayedProgressView(label: "Loading dream diary…")
            } else if model.diaryError == nil {
                diaryEmpty
            }
        } else if model.diaryEntries.isEmpty {
            OCCode(model.diaryRaw)
        } else if wide {
            HStack(alignment: .top, spacing: dp(16)) {
                VStack(alignment: .leading, spacing: dp(8)) {
                    OCLabel("Entries", count: model.diaryEntries.count)
                    diaryDayList
                    rawToggle
                }
                .frame(width: dp(230))
                diaryReading
            }
        } else {
            diaryDayChips
            rawToggle
            diaryReading
        }
    }

    private var diaryHead: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text("Dream Diary")
                    .font(Font.hq(.headline))
                    .foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Text(diaryMeta)
                    .font(Font.hqSystem(.caption2, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            OCHint("Review the patterns OpenClaw noticed while consolidating this agent’s memories.")
        }
    }

    private var diaryMeta: String {
        if let updated = OpenClawDreamingModel.formatEpochRelative(model.diaryUpdatedAtMs) {
            return "\(model.diaryPath) · updated \(updated)"
        }
        return model.diaryPath
    }

    private var diaryEmpty: some View {
        OCCard {
            OCEmpty(
                model.diaryFound ? "The diary is waiting" : "No dreams yet",
                message: "Dreams will appear here after the first dreaming cycle runs. Backfill writes entries for \(model.selectedAgentLabel) from the daily workspace notes.",
                systemImage: "moon.zzz"
            ) {
                Button("Backfill") { model.pendingDoctorAction = DreamMaintenance.backfill.pending(model) }
                    .ocButton()
                    .disabled(model.busy || !model.canWriteDoctor)
            }
        }
    }

    private var diaryDayChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: dp(6)) {
                ForEach(model.diaryEntries) { entry in
                    let chosen = entry.id == activeDiaryEntry?.id
                    Button {
                        model.selectedDiaryEntryId = entry.id
                    } label: {
                        OCChip(entry.dateLabel, tone: chosen ? .accent : .neutral)
                            .padding(.vertical, dp(4))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
            .padding(.horizontal, dp(1))
        }
        .accessibilityIdentifier("openclaw.dreaming.diary.days")
    }

    private var diaryDayList: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            ForEach(model.diaryEntries) { entry in
                let chosen = entry.id == activeDiaryEntry?.id
                Button {
                    model.selectedDiaryEntryId = entry.id
                } label: {
                    DreamDiaryDayRow(title: entry.dateLabel, chosen: chosen)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .accessibilityIdentifier("openclaw.dreaming.diary.days")
    }

    private var rawToggle: some View {
        OCRows {
            OCToggleRow("Show raw Markdown", isOn: $model.showRawDiary)
        }
    }

    @ViewBuilder private var diaryReading: some View {
        if model.showRawDiary {
            OCCode(model.diaryRaw)
        } else if let entry = activeDiaryEntry {
            DreamDiaryEntryCard(entry: entry)
        }
    }

    // MARK: Advanced tab

    @ViewBuilder private var advancedTab: some View {
        advancedHead
        if !model.canWriteDoctor {
            OCNotice("Maintenance actions need write access (operator.write).", tone: .warn)
        }
        maintenance
        if wide {
            HStack(alignment: .top, spacing: dp(14)) {
                dailyLogList.frame(maxWidth: .infinity, alignment: .topLeading)
                waitingList.frame(maxWidth: .infinity, alignment: .topLeading)
                promotedList.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            // Waiting first on a phone: it is the list people act on.
            waitingList
            dailyLogList
            promotedList
        }
    }

    private var advancedHead: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            DreamEyebrow(text: "Review")
            Text("Daily Log Review")
                .font(Font.hq(.headline))
                .foregroundStyle(Color.hqLabel)
                .accessibilityAddTraits(.isHeader)
            OCHint("Review what came from the daily log, what is waiting for promotion, and what was promoted recently.")
            if let d = model.dreaming {
                Text("\(model.stagedDailyEntries.count) from daily log · \(d.shortTermCount) waiting · \(d.promotedToday) promoted today")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .padding(.top, dp(4))
            }
        }
    }

    @ViewBuilder private var maintenance: some View {
        if wide {
            OCCard {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: dp(12)) {
                        maintenanceWords
                        Spacer(minLength: dp(8))
                        HStack(spacing: dp(6)) { maintenanceButtons }
                    }
                    VStack(alignment: .leading, spacing: dp(10)) {
                        maintenanceWords
                        OCChipFlow { maintenanceButtons }
                    }
                }
            }
        } else {
            OCChipFlow { maintenanceButtons }
        }
    }

    private var maintenanceWords: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text("Maintenance for \(model.selectedAgentLabel)")
                .font(OCLook.rowTitle)
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
            Text("Needs write access. Each action asks before it runs.")
                .font(OCLook.rowNote)
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
        }
    }

    private var maintenanceButtons: some View {
        ForEach(DreamMaintenance.allCases) { action in
            Button(action.short) { model.pendingDoctorAction = action.pending(model) }
                .ocButton(action.kind)
                .disabled(model.busy || !model.canWriteDoctor)
                .accessibilityLabel(action.title)
                .accessibilityIdentifier("openclaw.dreaming.maintenance.\(action.rawValue)")
        }
    }

    private var sortSeg: some View {
        OCSeg(
            "Sort",
            options: [("Most recent", OpenClawDreamingModel.ShortTermSort.recent), ("Strongest support", .signals)],
            selection: $model.shortTermSort
        )
    }

    private var waitingList: some View {
        DreamEntryList(
            title: "Waiting for Promotion",
            hint: "Current short-term candidates waiting to graduate into real memory.",
            empty: "Nothing is waiting.",
            entries: model.sortedShortTermEntries,
            showPromotedAt: false
        ) { sortSeg }
    }

    private var dailyLogList: some View {
        DreamEntryList(
            title: "From the Daily Log",
            hint: "Replay candidates pulled from older daily log entries.",
            empty: "Nothing from the daily log.",
            entries: model.stagedDailyEntries,
            showPromotedAt: false
        ) { EmptyView() }
    }

    private var promotedList: some View {
        DreamEntryList(
            title: "Recent Promotions",
            hint: "Items that already made it through promotion.",
            empty: "Nothing promoted yet.",
            entries: model.dreaming?.promotedEntries ?? [],
            showPromotedAt: true
        ) { EmptyView() }
    }
}

// MARK: - Maintenance actions

/// The five doctor actions, in the web's order with its short names. Each asks before it runs.
private enum DreamMaintenance: String, CaseIterable, Identifiable {
    case dedupe, repair, backfill, reset, clearReplayed

    var id: String { rawValue }

    var short: String {
        switch self {
        case .dedupe: "Dedupe Diary"
        case .repair: "Repair Dream Cache"
        case .backfill: "Backfill"
        case .reset: "Reset"
        case .clearReplayed: "Clear Replayed"
        }
    }

    var title: String {
        switch self {
        case .dedupe: "Deduplicate Dream Diary"
        case .repair: "Repair Dreaming Artifacts"
        case .backfill: "Backfill Dream Diary"
        case .reset: "Reset Backfill Diary Entries"
        case .clearReplayed: "Clear Daily-Log Staged Candidates"
        }
    }

    var method: String {
        switch self {
        case .dedupe: "doctor.memory.dedupeDreamDiary"
        case .repair: "doctor.memory.repairDreamingArtifacts"
        case .backfill: "doctor.memory.backfillDreamDiary"
        case .reset: "doctor.memory.resetDreamDiary"
        case .clearReplayed: "doctor.memory.resetGroundedShortTerm"
        }
    }

    var destructive: Bool { self == .reset || self == .clearReplayed }

    var kind: OCButtonKind {
        if destructive { return .danger }
        return .secondary
    }

    @MainActor func pending(_ model: OpenClawDreamingModel) -> OpenClawDreamingModel.PendingDoctorAction {
        let agent = model.selectedAgentLabel
        let message: String
        switch self {
        case .dedupe:
            message = "Remove duplicate entries from \(agent)'s \(model.diaryPath)?"
        case .repair:
            message = "Archive corrupted dreaming diary or cache artifacts for \(agent) into a timestamped backup folder?"
        case .backfill:
            message = "Write dream diary entries for \(agent) from the daily workspace notes?"
        case .reset:
            message = "Remove backfilled entries from \(agent)'s dream diary? This cannot be undone."
        case .clearReplayed:
            message = "Remove grounded short-term candidates staged from daily logs for \(agent)?"
        }
        return .init(method: method, title: title, message: message, destructive: destructive)
    }
}

// MARK: - Page pieces

/// The head's on/off pill: small caps in a green outline in the look, a tinted capsule with it off.
private struct DreamStatePill: View {
    var on: Bool
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let look = OCLook.on
        let words = on ? "Dreaming on" : "Dreaming off"
        HStack(spacing: dp(8)) {
            OCDot(on ? .ok : .neutral)
            Text(look ? words.uppercased() : words)
                .tracking(look ? 0.9 : 0)
                .lineLimit(1)
        }
        .font(Font.hq(look ? .caption : .subheadline, weight: .semibold))
        .foregroundStyle(ink(look))
        .padding(.horizontal, dp(14))
        .frame(minHeight: dp(DeviceWord.isMac ? 28 : 34))
        .background(look ? Color.clear : (on ? Color.hqGreen.opacity(0.12) : OCColor.inset), in: Capsule())
        .overlay {
            if look { Capsule().strokeBorder(on ? Color.hqGreen.opacity(0.4) : OCColor.strongEdge, lineWidth: HQShape.hairline) }
        }
        .contentShape(Capsule())
        .opacity(enabled ? 1 : 0.6)
        .fixedSize()
    }

    private func ink(_ look: Bool) -> Color {
        guard on else { return Color.hqLabel2 }
        return look ? Color.hqLabel : Color.hqGreen
    }
}

/// The small accent word above a tab's title ("Review").
private struct DreamEyebrow: View {
    var text: String

    var body: some View {
        let look = OCLook.on
        Text(look ? text.uppercased() : text)
            .font(Font.hq(look ? .caption2 : .footnote, weight: .semibold))
            .tracking(look ? 0.9 : 0)
            .foregroundStyle(OCColor.accentText)
    }
}

private struct DreamScenePhase: Identifiable {
    var id: String
    var title: String
    var value: String
    var on: Bool
    var scheduled: Bool
}

/// The night scene: stars, a moon, the bot asleep with its thought above it, the state and one pill per phase.
private struct DreamSceneView: View {
    var active: Bool
    var bot: Bot?
    var agentLabel: String
    var line: String
    var phases: [DreamScenePhase]
    var wide: Bool
    @State private var twinkle = false
    @Environment(\.colorScheme) private var scheme

    /// The scene's own colour for the thought, the z's and the sleeper's glow: the theme's accent in the look, iOS's
    /// blue with it off (the Native sheet: "the bubble, the z's and the glow turn blue and indigo").
    private var sceneInk: Color { OCLook.on ? OCColor.accentText : Color(uiColor: .systemBlue) }
    private var sceneTint: Color { OCLook.on ? OCColor.accent : Color(uiColor: .systemBlue) }
    /// The glow from the card's foot.
    private var sceneGlow: Color { OCLook.on ? OCColor.accent : Color(uiColor: .systemIndigo) }

    private static let thoughts = ["connecting distant dots…", "sorting the day's notes…", "keeping what matters…"]

    /// Twenty fixed stars, as parts of the card's width and height.
    private static let stars: [CGPoint] = (0..<20).map { (index: Int) -> CGPoint in
        let across: Int = (index * 37 + 37) % 100
        let down: Int = (index * 82 + 53) % 72 + 6
        return CGPoint(x: CGFloat(across) / 100, y: CGFloat(down) / 100)
    }

    private var thought: String {
        Self.thoughts[Calendar.current.component(.day, from: Date()) % Self.thoughts.count]
    }

    var body: some View {
        let look = OCLook.on
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
        VStack(spacing: dp(10)) {
            if active {
                Text(thought)
                    .font(Font.hq(.footnote).italic())
                    .foregroundStyle(sceneInk)
                    .padding(.horizontal, dp(14))
                    .padding(.vertical, dp(8))
                    .background(sceneTint.opacity(look ? 0.08 : 0.14), in: Capsule())
                    .overlay { if look { Capsule().strokeBorder(sceneTint.opacity(0.32), lineWidth: HQShape.hairline) } }
                    .accessibilityHidden(true)
            }
            sleeper
            Text(look ? stateWords.uppercased() : stateWords)
                .font(look ? Font.hq(.caption) : Font.hq(.headline))
                .tracking(look ? 1.6 : 0)
                .foregroundStyle(Color.hqLabel)
                .padding(.top, dp(6))
            HStack(spacing: dp(6)) {
                OCDot(active ? .ok : .neutral)
                Text(line)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.center)
            }
            if !phases.isEmpty { phasePills.padding(.top, dp(8)) }
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(24))
        .frame(maxWidth: .infinity, minHeight: dp(wide ? 410 : 372))
        .background { sky }
        .clipShape(shape)
        .overlay { if look { shape.strokeBorder(OCColor.edge, lineWidth: HQShape.hairline) } }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("openclaw.dreaming.scene")
        .onAppear { twinkle = !HQMotion.reduced }
    }

    private var stateWords: String { active ? "Dreaming active" : "Dreaming idle" }

    /// The sleeper's colour: the bot's own face colour (a system agent takes the scene's).
    private var sleeperFill: Color {
        guard let bot else { return sceneTint }
        let rgb = HeadTones.accent(Head.resolve(bot.head, profile: bot.id).color)
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    /// The closed eyes' colour: white on every face colour but paper, which is pale.
    private var sleeperEyes: Color {
        guard let bot, Head.resolve(bot.head, profile: bot.id).color == .paper else { return Color.white }
        return Color(red: HeadTones.ink.red, green: HeadTones.ink.green, blue: HeadTones.ink.blue)
    }

    /// The bot asleep: a round face in its colour with two closed eyes (its everyday face is awake, so it is not drawn
    /// here), centred, the z's rising at its right.
    private var sleeper: some View {
        let size = dp(78)
        return Circle()
            .fill(sleeperFill)
            .frame(width: size, height: size)
            .overlay {
                DreamClosedEyes()
                    .stroke(sleeperEyes, style: StrokeStyle(lineWidth: size * 0.045, lineCap: .round))
            }
            .shadow(color: sceneTint.opacity(0.24), radius: dp(24))
            .overlay(alignment: .topTrailing) {
                if active {
                    Text("z  Z")
                        .font(Font.hq(.subheadline, weight: .bold))
                        .foregroundStyle(sceneInk)
                        .fixedSize()
                        .offset(x: dp(30), y: -dp(12))
                }
            }
            .accessibilityHidden(true)
    }

    private var phasePills: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: dp(8)) {
                ForEach(phases) { DreamPhasePill(phase: $0) }
            }
            VStack(spacing: dp(8)) {
                HStack(spacing: dp(8)) {
                    ForEach(phases.prefix(2)) { DreamPhasePill(phase: $0) }
                }
                HStack(spacing: dp(8)) {
                    ForEach(phases.dropFirst(2)) { DreamPhasePill(phase: $0) }
                }
            }
            VStack(spacing: dp(8)) {
                ForEach(phases) { DreamPhasePill(phase: $0) }
            }
        }
    }

    /// The card's back: a glow from the foot, the stars and the moon. With the look off it is a sky card: a pale blue
    /// wash that deepens to indigo at the foot.
    private var sky: some View {
        let look = OCLook.on
        let light = scheme == .light
        let moon = Color(uiColor: .systemYellow)
        return ZStack {
            OCColor.card
            if !look {
                LinearGradient(
                    colors: [Color(uiColor: .systemBlue).opacity(light ? 0.04 : 0.02), sceneGlow.opacity(light ? 0.16 : 0.1)],
                    startPoint: .top, endPoint: .bottom
                )
            }
            RadialGradient(
                colors: [sceneGlow.opacity(0.24), sceneGlow.opacity(0)],
                center: .bottom, startRadius: 0, endRadius: dp(wide ? 520 : 340)
            )
            GeometryReader { geo in
                ForEach(Array(Self.stars.enumerated()), id: \.offset) { index, star in
                    // Grey dots read as dirt on a light card: there the stars take the sky's own colour, fainter.
                    Circle()
                        .fill(light ? sceneGlow : Color.hqLabel2)
                        .frame(width: dp(2), height: dp(2))
                        .opacity((twinkle && index % 3 == 0 ? 0.2 : 0.7) * (light ? 0.6 : 1))
                        .position(x: star.x * geo.size.width, y: star.y * geo.size.height)
                }
                // A slow twinkle only; still under Reduce Motion.
                .animation(HQMotion.reduced ? nil : .easeInOut(duration: HQMotion.move * 8).repeatForever(autoreverses: true), value: twinkle)
            }
            // A pale yellow moon: the highlight (top left) is lighter than the rim, never darker.
            Circle()
                .fill(moon)
                .overlay {
                    Circle().fill(RadialGradient(
                        colors: [Color.white.opacity(0.68), Color.white.opacity(light ? 0 : 0.2)],
                        center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: dp(24)
                    ))
                }
                .frame(width: dp(38), height: dp(38))
                .shadow(color: moon.opacity(0.32), radius: dp(16))
                .padding(.top, dp(20))
                .padding(.trailing, dp(28))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .accessibilityHidden(true)
    }
}

/// Two closed eyes on the sleeper's round face: a small downward arc each, either side of the middle.
private struct DreamClosedEyes: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        var path = Path()
        let half = rect.width * 0.085
        let top = rect.minY + rect.height * 0.45
        let dip = rect.height * 0.085
        for centre in [rect.minX + rect.width * 0.36, rect.minX + rect.width * 0.64] {
            path.move(to: CGPoint(x: centre - half, y: top))
            path.addQuadCurve(to: CGPoint(x: centre + half, y: top), control: CGPoint(x: centre, y: top + dip * 2))
        }
        return path
    }
}

/// The agent picker's label: the bot's round face (a system agent has none), its name as stored and a down chevron,
/// in a field's box.
private struct DreamAgentPickerLabel: View {
    var bot: Bot?
    var name: String
    /// Takes all the room it is given (beside the pill on a phone) instead of hugging its words.
    var fills: Bool

    var body: some View {
        HStack(spacing: dp(8)) {
            if let bot {
                HeadImage(raw: bot.head, profile: bot.id, size: dp(20))
                    .clipShape(Circle())
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "person.crop.circle").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
            }
            Text(name).lineLimit(1)
            if fills { Spacer(minLength: 0) }
            Image(systemName: "chevron.down")
                .font(Font.hq(.caption2, weight: .semibold))
                .foregroundStyle(Color.hqLabel2)
                .accessibilityHidden(true)
        }
        .font(Font.hq(.subheadline))
        .foregroundStyle(Color.hqLabel)
        .padding(.horizontal, dp(12))
        .frame(maxWidth: fills ? .infinity : nil, minHeight: dp(DeviceWord.isMac ? 28 : 34), alignment: .leading)
        .ocFieldBack()
        .contentShape(Rectangle())
    }
}

/// One phase in the scene: its name and its next time, or "off".
private struct DreamPhasePill: View {
    var phase: DreamScenePhase

    var body: some View {
        let look = OCLook.on
        HStack(spacing: dp(8)) {
            OCDot(phase.on ? (phase.scheduled ? .ok : .warn) : .neutral)
            Text(look ? phase.title.uppercased() : phase.title)
                .font(Font.hq(.caption, weight: .semibold))
                .tracking(look ? 0.9 : 0)
                .foregroundStyle(Color.hqLabel)
            Text(phase.value)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
        }
        .lineLimit(1)
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(6))
        .background(OCColor.inset.opacity(look ? 0.5 : 1), in: Capsule())
        .overlay { if look { Capsule().strokeBorder(OCColor.strongEdge, lineWidth: HQShape.hairline) } }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(phase.title) phase, \(phase.value)")
    }
}

// MARK: - Diary pieces

/// One day in the Mac's column of diary entries.
private struct DreamDiaryDayRow: View {
    var title: String
    var chosen: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        Text(title)
            .font(Font.hq(.subheadline, weight: chosen ? .semibold : .regular))
            .foregroundStyle(chosen ? Color.hqLabel : Color.hqLabel2)
            .lineLimit(2)
            .padding(.horizontal, dp(12))
            .padding(.vertical, dp(10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(chosen ? OCColor.accent.opacity(0.12) : Color.clear, in: shape)
            .overlay { if chosen && OCLook.on { shape.strokeBorder(OCColor.accent.opacity(0.32), lineWidth: HQShape.hairline) } }
            .contentShape(shape)
    }
}

/// One diary entry as a reading card: its date, then the Markdown with headings as section names.
private struct DreamDiaryEntryCard: View {
    var entry: OpenClawDreamDiaryEntry

    private enum Block {
        case heading(String)
        case bullet(String)
        case text(String)
    }

    private var blocks: [Block] {
        var out: [Block] = []
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { out.append(.text(paragraph.joined(separator: " "))) }
            paragraph.removeAll()
        }
        for raw in entry.bodyMarkdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                flush()
            } else if line.hasPrefix("#") {
                flush()
                let name = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { out.append(.heading(name)) }
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                flush()
                out.append(.bullet(String(line.dropFirst(2))))
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return out
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    var body: some View {
        OCCard(spacing: 10) {
            OCLabel(entry.dateLabel)
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let name):
                    OCLabel(name).padding(.top, dp(6))
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                        Text("•").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
                        Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                    }
                case .text(let text):
                    Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(Font.hq(.subheadline))
            .foregroundStyle(Color.hqLabel)
            .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Review pieces

/// One of the Advanced tab's three lists: its name and count, a help line, a control (the sort), then the entries.
private struct DreamEntryList<Control: View>: View {
    var title: String
    var hint: String
    var empty: String
    var entries: [OpenClawDreamingEntry]
    var showPromotedAt: Bool
    @ViewBuilder var control: Control

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCLabel(title, count: entries.count)
            OCHint(hint)
            if !entries.isEmpty { control }
            if entries.isEmpty {
                OCCard { OCHint(empty) }
            } else {
                OCRows {
                    ForEach(entries) { entry in
                        DreamEntryRow(entry: entry, showPromotedAt: showPromotedAt)
                    }
                }
            }
        }
    }
}

/// One remembered line: the text and its signals chip, the file and lines with the origin word, then the counts.
private struct DreamEntryRow: View {
    var entry: OpenClawDreamingEntry
    var showPromotedAt: Bool

    private var place: String {
        var loc = entry.path
        if let start = entry.startLine, let end = entry.endLine { loc = "\(entry.path):\(start)-\(end)" }
        let origin: String
        switch entry.origin {
        case .dailyLog: origin = "replayed"
        case .live: origin = "live"
        case .mixed: origin = "mixed"
        }
        var parts = [loc, origin].filter { !$0.isEmpty }
        if showPromotedAt, let promoted = entry.promotedAt, !promoted.isEmpty { parts.append("promoted \(promoted)") }
        return parts.joined(separator: " · ")
    }

    private var counts: String {
        var parts = ["Recall \(entry.recallCount)", "Daily \(entry.dailyCount)", "Grounded \(entry.groundedCount)"]
        if entry.phaseHitCount > 0 { parts.append("Phase \(entry.phaseHitCount)") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .top, spacing: dp(8)) {
                Text(entry.snippet.isEmpty ? entry.path : entry.snippet)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                OCChip("\(entry.totalSignalCount) signals")
            }
            Text(place)
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(2)
            Text(counts)
                .font(Font.hqSystem(.caption2, design: .monospaced))
                .foregroundStyle(Color.hqLabel3)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Dreaming settings sheet

/// The schedule, storage and phase tuning sheet, in the web's groups and words. Blank means the gateway's default;
/// saving never touches the on/off switch. Without admin access it opens read-only.
private struct OpenClawDreamingSettingsSheet: View {
    @Bindable var model: OpenClawDreamingModel
    @Environment(\.dismiss) private var dismiss
    @State private var width: CGFloat = 0

    /// Two columns once the sheet is wide enough for them (the Mac's sheet), one on a phone.
    private var wide: Bool { width >= dp(720) }

    var body: some View {
        NavigationStack {
            OCPage(maxWidth: 940) {
                OCHint("Dreaming runs as one managed automation across every agent workspace, so these settings are global. They are owned by the \(model.memorySlot.pluginId ?? "memory") plugin.")
                if !model.isAdmin {
                    OCNotice("Read only. Changing these settings needs admin access (operator.admin).", tone: .warn)
                }
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                groups.disabled(!model.isAdmin)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle("Dreaming settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? "Saving…" : "Save") {
                        Task { await model.saveSettings() }
                    }
                    .disabled(model.busy || !model.isAdmin || !model.settingsChanged)
                }
            }
        }
        .presentationSizing(.page)
        // Cancel or a swipe down: the next open starts from the saved settings, not the abandoned edits.
        .onDisappear { model.discardSettingsDrafts() }
    }

    @ViewBuilder private var groups: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(16)) {
                VStack(alignment: .leading, spacing: dp(16)) {
                    scheduleGroup
                    storageGroup
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: dp(16)) {
                    lightGroup
                    deepGroup
                    remGroup
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            scheduleGroup
            storageGroup
            lightGroup
            deepGroup
            remGroup
        }
    }

    private func group<Card: View>(_ title: String, _ hint: String, @ViewBuilder card: () -> Card) -> some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCLabel(title)
            OCHint(hint)
            card()
        }
    }

    // MARK: Schedule, storage

    private var scheduleGroup: some View {
        group("Schedule", "When the full sweep runs and which model narrates it.") {
            OCRows {
                DreamSettingRow(
                    title: "Dreaming frequency",
                    help: "Cron cadence for the full dreaming sweep (light, REM, then deep). Leave empty for the plugin default."
                ) {
                    TextField("0 3 * * *", text: $model.draftFrequency)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField(mono: true)
                        .accessibilityLabel("Dreaming frequency")
                }
                DreamSettingRow(title: "Timezone", help: "IANA timezone used to interpret the cron cadence.") {
                    TextField("Gateway local timezone", text: $model.draftTimezone)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField()
                        .accessibilityLabel("Timezone")
                }
                DreamSettingRow(title: "Dreaming model", help: "Provider/model override for dream diary narration.") {
                    TextField("Agent model", text: $model.draftModel)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .ocField(mono: true)
                        .accessibilityLabel("Dreaming model")
                }
                OCToggleRow(
                    "Verbose logging",
                    subtitle: "Log each dreaming phase in detail. Useful when tuning thresholds.",
                    isOn: $model.draftVerboseLogging
                )
            }
        }
    }

    private var storageGroup: some View {
        group("Storage", "Where promoted memories and dreaming reports are written.") {
            OCRows {
                VStack(alignment: .leading, spacing: dp(10)) {
                    DreamSettingWords(title: "Storage mode", help: "Inline writes into the memory file; separate keeps a dedicated report file.")
                    OCSeg(
                        "Storage mode",
                        options: [("Inline", "inline"), ("Separate", "separate"), ("Both", "both")],
                        selection: $model.draftStorageMode
                    )
                }
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(12))
                OCToggleRow(
                    "Separate reports",
                    subtitle: "Keep dreaming reports out of the main memory file.",
                    isOn: $model.draftSeparateReports
                )
            }
        }
    }

    // MARK: Phases

    private var lightGroup: some View {
        group("Light phase", "Cheap recent-activity pass that stages replay candidates.") {
            OCRows {
                enabledRow("Light phase enabled", isOn: $model.draftLightEnabled)
                fieldGrid {
                    numberField("Lookback days", "2", $model.draftLightLookbackDays)
                    numberField("Limit", "100", $model.draftLightLimit)
                }
            }
        }
    }

    private var deepGroup: some View {
        group("Deep phase", "Scored promotion pass that graduates short-term entries into memory.") {
            OCRows {
                enabledRow("Deep phase enabled", isOn: $model.draftDeepEnabled)
                fieldGrid {
                    numberField("Limit", "10", $model.draftDeepLimit)
                    numberField("Minimum score", "0.75", $model.draftDeepMinScore, decimal: true)
                    numberField("Minimum recalls", "3", $model.draftDeepMinRecallCount)
                    numberField("Minimum unique queries", "3", $model.draftDeepMinUniqueQueries)
                    numberField("Recency half-life (days)", "14", $model.draftDeepRecencyHalfLifeDays)
                    numberField("Maximum age (days)", "30", $model.draftDeepMaxAgeDays)
                }
            }
        }
    }

    private var remGroup: some View {
        group("REM phase", "Pattern pass that looks for recurring themes across the lookback window.") {
            OCRows {
                enabledRow("REM phase enabled", isOn: $model.draftRemEnabled)
                fieldGrid {
                    numberField("Lookback days", "7", $model.draftRemLookbackDays)
                    numberField("Limit", "10", $model.draftRemLimit)
                    numberField("Minimum pattern strength", "0.75", $model.draftRemMinPatternStrength, decimal: true)
                }
            }
        }
    }

    private func enabledRow(_ spoken: String, isOn: Binding<Bool>) -> some View {
        OCToggleRow("Enabled", subtitle: "Run this phase during the sweep.", isOn: isOn)
            .accessibilityLabel(spoken)
    }

    /// A phase's number fields: two across on a phone, three in the wide sheet.
    private func fieldGrid<Fields: View>(@ViewBuilder fields: () -> Fields) -> some View {
        let column = GridItem(.flexible(), spacing: dp(10), alignment: .bottom)
        return LazyVGrid(columns: Array(repeating: column, count: wide ? 3 : 2), alignment: .leading, spacing: dp(10)) {
            fields()
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }

    /// A number field under its name; the grey placeholder is the gateway's default.
    private func numberField(_ label: String, _ placeholder: String, _ text: Binding<String>, decimal: Bool = false) -> some View {
        OCFieldGroup(label) {
            TextField(placeholder, text: text)
                .keyboardType(decimal ? .decimalPad : .numberPad)
                .ocField(mono: true)
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A setting's name with its grey help line under it.
private struct DreamSettingWords: View {
    var title: String
    var help: String

    var body: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
            Text(help).font(OCLook.rowNote).foregroundStyle(Color.hqLabel2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A setting row: the name and help at the left, the value's control at the right.
private struct DreamSettingRow<Control: View>: View {
    var title: String
    var help: String
    @ViewBuilder var control: Control

    var body: some View {
        HStack(alignment: .center, spacing: dp(12)) {
            DreamSettingWords(title: title, help: help)
                .frame(maxWidth: .infinity, alignment: .leading)
            control.frame(width: dp(150))
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
    }
}
