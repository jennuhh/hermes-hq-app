// Dedicated OpenClaw Dreaming & Memory Health screen backed by `doctor.memory.status`, `doctor.memory.dreamDiary`,
// `doctor.memory.{backfill,dedupe,repair,reset}*`, and `config.patch` (`plugins.entries.memory-core.config.dreaming`).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawDreamingScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawDreamingModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Dreaming", identifier: "openclaw.dreaming.page", OpenClawDreamingView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawDreamingModel {
    struct PhaseStatus: Identifiable, Hashable {
        var id: String
        var title: String
        var enabled: Bool
        var schedule: String
        var nextRun: String
        var lastRun: String
    }

    let client: any GatewayClient
    let account: GatewayAccount
    let bots: [Bot]

    var selectedAgentId = ""
    var resolvedAgentId = "main"
    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    // Hero & Engine health
    var provider = ""
    var embeddingOK: Bool?
    var embeddingDetail = ""
    var embeddingModel = ""
    var runtimeSummary = ""

    // Dreaming state & metrics
    var dreamingEnabled = false
    var frequency = ""
    var timezone = ""
    var promotedToday = 0
    var promotedTotal = 0
    var shortTermCount = 0
    var phaseHitCount = 0
    var lightPhaseHitCount = 0
    var remPhaseHitCount = 0
    var phases: [PhaseStatus] = []

    // Editable schedule config
    var draftFrequency = ""
    var draftTimezone = ""
    var configBaseHash = ""
    var memoryPluginKey = "memory-core"

    // Dream diary
    var diaryPath = "DREAMS.md"
    var diaryFound = false
    var diaryContent = ""

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.bots = bots
    }

    var heroState: (title: String, subtitle: String, tint: Color, symbol: String) {
        if loading && provider.isEmpty {
            return ("Waking memory…", "Checking this agent's memory engine and dream cycle.", Color.hqLabel2, "moon.zzz")
        }
        if embeddingOK == false {
            return ("Memory needs attention", embeddingDetail.isEmpty ? "Embedding probe failed." : embeddingDetail, Color.hqOrange, "exclamationmark.triangle.fill")
        }
        if dreamingEnabled {
            let sub = [provider.isEmpty ? nil : provider, frequency.isEmpty ? nil : frequency].compactMap { $0 }.joined(separator: " · ")
            return ("Memory is awake", sub.isEmpty ? "Dreaming cycle active." : sub, Color.hqGreen, "moon.stars.fill")
        }
        return ("Memory is hibernating", "Turn on Dreaming below to promote short-term memories into long-term knowledge.", Color.hqLabel2, "moon.zzz.fill")
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        var params: [String: JSONValue] = [:]
        if !selectedAgentId.isEmpty {
            params["agentId"] = .string(selectedAgentId)
        }

        do {
            let status = try await client.call("doctor.memory.status", .object(params), timeout: .seconds(20))
            applyStatus(status)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let diary = try? await client.call("doctor.memory.dreamDiary", .object(params), timeout: .seconds(15)) {
            diaryPath = diary["path"]?.string ?? "DREAMS.md"
            diaryFound = diary["found"]?.bool ?? false
            diaryContent = diary["content"]?.string ?? ""
        }

        if let cfg = try? await client.call("config.get", .object([:]), timeout: .seconds(12)) {
            configBaseHash = cfg["hash"]?.string ?? ""
            let entries = cfg["config"]?["plugins"]?["entries"]?.object ?? cfg["parsed"]?["plugins"]?["entries"]?.object ?? [:]
            if entries["memory-core"] != nil {
                memoryPluginKey = "memory-core"
            } else if let slot = cfg["config"]?["plugins"]?["slots"]?["memory"]?.string, !slot.isEmpty {
                memoryPluginKey = slot
            }
            let dreamCfg = entries[memoryPluginKey]?["config"]?["dreaming"]
            if let f = dreamCfg?["frequency"]?.string, !f.isEmpty {
                draftFrequency = f
            } else if draftFrequency.isEmpty {
                draftFrequency = frequency
            }
            if let tz = dreamCfg?["timezone"]?.string, !tz.isEmpty {
                draftTimezone = tz
            } else if draftTimezone.isEmpty {
                draftTimezone = timezone
            }
        }
    }

    func setDreamingEnabled(_ enabled: Bool) async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            let cfg = try await client.call("config.get", .object([:]), timeout: .seconds(12))
            let hash = cfg["hash"]?.string ?? configBaseHash
            let patchObj: JSONValue = .object([
                "plugins": .object([
                    "entries": .object([
                        memoryPluginKey: .object([
                            "config": .object([
                                "dreaming": .object(["enabled": .bool(enabled)]),
                            ]),
                        ]),
                    ]),
                ]),
            ])
            let rawData = try patchObj.encoded()
            let rawString = String(data: rawData, encoding: .utf8) ?? "{}"
            var patchParams: [String: JSONValue] = [
                "raw": .string(rawString),
                "note": .string(enabled ? "dreaming: enable" : "dreaming: disable"),
            ]
            if !hash.isEmpty { patchParams["baseHash"] = .string(hash) }
            _ = try await client.call("config.patch", .object(patchParams), timeout: .seconds(20))
            dreamingEnabled = enabled
            banner = enabled ? "Dreaming enabled." : "Dreaming paused."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveSchedule() async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            let cfg = try await client.call("config.get", .object([:]), timeout: .seconds(12))
            let hash = cfg["hash"]?.string ?? configBaseHash
            var dreamPatch: [String: JSONValue] = ["enabled": .bool(dreamingEnabled)]
            let freq = draftFrequency.trimmingCharacters(in: .whitespacesAndNewlines)
            if !freq.isEmpty { dreamPatch["frequency"] = .string(freq) }
            let tz = draftTimezone.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tz.isEmpty { dreamPatch["timezone"] = .string(tz) }
            let patchObj: JSONValue = .object([
                "plugins": .object([
                    "entries": .object([
                        memoryPluginKey: .object([
                            "config": .object([
                                "dreaming": .object(dreamPatch),
                            ]),
                        ]),
                    ]),
                ]),
            ])
            let rawData = try patchObj.encoded()
            let rawString = String(data: rawData, encoding: .utf8) ?? "{}"
            var patchParams: [String: JSONValue] = [
                "raw": .string(rawString),
                "note": .string("dreaming: update schedule"),
            ]
            if !hash.isEmpty { patchParams["baseHash"] = .string(hash) }
            _ = try await client.call("config.patch", .object(patchParams), timeout: .seconds(20))
            banner = "Saved Dreaming schedule."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runDoctorAction(_ method: String, label: String) async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        var params: [String: JSONValue] = [:]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            let res = try await client.call(method, .object(params), timeout: .seconds(30))
            if let written = res["written"]?.int {
                banner = "\(label): wrote \(written) entries."
            } else if let removed = res["removedEntries"]?.int ?? res["removedShortTermEntries"]?.int ?? res["removed"]?.int {
                banner = "\(label): removed \(removed) entries."
            } else if let changed = res["changed"]?.bool {
                banner = changed ? "\(label): repaired artifacts." : "\(label): no issues found."
            } else {
                banner = "\(label) completed."
            }
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyStatus(_ status: JSONValue) {
        resolvedAgentId = status["agentId"]?.string ?? (selectedAgentId.isEmpty ? "main" : selectedAgentId)
        provider = status["provider"]?.string ?? ""
        if let emb = status["embedding"] {
            embeddingOK = emb["ok"]?.bool
            embeddingDetail = emb["error"]?.string ?? emb["detail"]?.string ?? (embeddingOK == true ? "Ready" : "")
            embeddingModel = emb["model"]?.string ?? ""
        } else {
            embeddingOK = nil
            embeddingDetail = ""
            embeddingModel = ""
        }
        if let rt = status["embeddingRuntime"] {
            let eng = rt["engine"]?.string ?? ""
            let st = rt["status"]?.string ?? (rt["ready"]?.bool == true ? "ready" : "")
            runtimeSummary = [eng, st].filter { !$0.isEmpty }.joined(separator: " · ")
        } else {
            runtimeSummary = ""
        }

        let dream = status["dreaming"]
        dreamingEnabled = dream?["enabled"]?.bool ?? false
        frequency = dream?["frequency"]?.string ?? dream?["cron"]?.string ?? ""
        timezone = dream?["timezone"]?.string ?? ""
        promotedToday = dream?["promotedToday"]?.int ?? 0
        promotedTotal = dream?["promotedTotal"]?.int ?? 0
        shortTermCount = dream?["shortTermCount"]?.int ?? 0
        phaseHitCount = dream?["phaseHitCount"]?.int ?? 0
        lightPhaseHitCount = dream?["lightPhaseHitCount"]?.int ?? 0
        remPhaseHitCount = dream?["remPhaseHitCount"]?.int ?? 0

        if let rawPhases = dream?["phases"]?.object {
            let order: [(String, String)] = [("light", "Light Phase"), ("deep", "Deep Phase"), ("rem", "REM Phase")]
            phases = order.compactMap { key, title in
                guard let p = rawPhases[key] else { return nil }
                let en = p["enabled"]?.bool ?? dreamingEnabled
                let sched = p["cron"]?.string ?? p["schedule"]?.string ?? p["frequency"]?.string ?? frequency
                let next = Self.formatEpoch(p["nextRunAtMs"]?.double ?? p["nextRunAt"]?.double) ?? (p["nextRun"]?.string ?? "Not scheduled")
                let last = Self.formatEpoch(p["lastRunAtMs"]?.double ?? p["lastRunAt"]?.double) ?? (p["lastRun"]?.string ?? "Never")
                return PhaseStatus(id: key, title: title, enabled: en, schedule: sched, nextRun: next, lastRun: last)
            }
        } else {
            phases = []
        }
    }

    private static func formatEpoch(_ raw: Double?) -> String? {
        guard let raw, raw > 0 else { return nil }
        let secs = raw > 10_000_000_000 ? raw / 1000.0 : raw
        let date = Date(timeIntervalSince1970: secs)
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt.localizedString(for: date, relativeTo: Date())
    }
}

struct OpenClawDreamingView: View {
    @Bindable var model: OpenClawDreamingModel

    var body: some View {
        List {
            if let banner = model.banner {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(banner)
                            .font(Font.hqSystem(.footnote))
                    }
                }
            }

            if let err = model.errorMessage {
                Section {
                    Text(err)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(.red)
                }
            }

            Section {
                let hero = model.heroState
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: hero.symbol)
                        .font(Font.hqSystem(.title2))
                        .foregroundStyle(hero.tint)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(hero.title)
                            .font(Font.hqSystem(.headline))
                        Text(hero.subtitle)
                            .font(Font.hqSystem(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                .padding(.vertical, 4)

                if !model.bots.isEmpty {
                    Picker("Agent Scope", selection: $model.selectedAgentId) {
                        Text("All / Default (\(model.resolvedAgentId))").tag("")
                        ForEach(model.bots) { bot in
                            Text(bot.name).tag(bot.id)
                        }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in
                        Task { await model.load() }
                    }
                }

                Toggle("Enable Dreaming", isOn: Binding(
                    get: { model.dreamingEnabled },
                    set: { next in Task { await model.setDreamingEnabled(next) } }
                ))
                .disabled(model.busy)
            }

            Section("Activity") {
                LabeledContent("Promoted Today", value: "\(model.promotedToday)")
                LabeledContent("Promoted Total", value: "\(model.promotedTotal)")
                LabeledContent("Pending Short-Term", value: "\(model.shortTermCount)")
                LabeledContent("Phase Signals", value: "\(model.phaseHitCount)")
                LabeledContent("Light-Phase Hits", value: "\(model.lightPhaseHitCount)")
                LabeledContent("REM-Phase Hits", value: "\(model.remPhaseHitCount)")
            }

            if !model.phases.isEmpty {
                Section("Dream Phases") {
                    ForEach(model.phases) { phase in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(phase.title)
                                    .font(Font.hqSystem(.body, weight: .medium))
                                Spacer()
                                Text(phase.enabled ? "Active" : "Off")
                                    .font(Font.hqSystem(.caption, weight: .semibold))
                                    .foregroundStyle(phase.enabled ? Color.hqGreen : Color.hqLabel2)
                            }
                            HStack(spacing: 12) {
                                Text("Next: \(phase.nextRun)")
                                Text("Last: \(phase.lastRun)")
                            }
                            .font(Font.hqSystem(.caption))
                            .foregroundStyle(Color.hqLabel2)
                            if !phase.schedule.isEmpty {
                                Text(phase.schedule)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }

            Section("Engine Health") {
                LabeledContent("Provider", value: model.provider.isEmpty ? "Unknown" : model.provider)
                if !model.embeddingModel.isEmpty {
                    LabeledContent("Embedding Model", value: model.embeddingModel)
                }
                LabeledContent("Embeddings", value: model.embeddingOK == true ? "Ready" : (model.embeddingOK == false ? "Unavailable" : "Not checked"))
                if !model.runtimeSummary.isEmpty {
                    LabeledContent("Runtime", value: model.runtimeSummary)
                }
                Button {
                    Task { await model.load() }
                } label: {
                    Label(model.loading ? "Checking…" : "Test & Refresh Health", systemImage: "stethoscope")
                }
                .disabled(model.loading)
            }

            Section("Schedule Configuration") {
                TextField("Cron / Frequency (e.g. 0 3 * * *)", text: $model.draftFrequency)
                    .font(Font.hqSystem(.body, design: .monospaced))
                    .autocorrectionDisabled()
                TextField("Timezone (e.g. America/Chicago)", text: $model.draftTimezone)
                    .autocorrectionDisabled()
                Button("Save Schedule") {
                    Task { await model.saveSchedule() }
                }
                .disabled(model.busy)
            }

            Section("Dream Diary (\(model.diaryPath))") {
                if !model.diaryFound || model.diaryContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("No dream diary entries yet. Run Backfill Dream Diary to generate entries from daily workspace notes.")
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    ScrollView {
                        Text(model.diaryContent)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 260)
                }
            }

            Section("Doctor & Maintenance") {
                Button {
                    Task { await model.runDoctorAction("doctor.memory.backfillDreamDiary", label: "Backfill Dream Diary") }
                } label: {
                    Label("Backfill Dream Diary", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(model.busy)

                Button {
                    Task { await model.runDoctorAction("doctor.memory.dedupeDreamDiary", label: "Dedupe Dream Diary") }
                } label: {
                    Label("Dedupe Dream Diary", systemImage: "line.3.horizontal.decrease.circle")
                }
                .disabled(model.busy)

                Button {
                    Task { await model.runDoctorAction("doctor.memory.repairDreamingArtifacts", label: "Repair Dreaming Artifacts") }
                } label: {
                    Label("Repair Dreaming Artifacts", systemImage: "wrench.and.screwdriver")
                }
                .disabled(model.busy)

                Button(role: .destructive) {
                    Task { await model.runDoctorAction("doctor.memory.resetDreamDiary", label: "Reset Backfill Entries") }
                } label: {
                    Label("Reset Backfill Diary Entries", systemImage: "trash")
                }
                .disabled(model.busy)

                Button(role: .destructive) {
                    Task { await model.runDoctorAction("doctor.memory.resetGroundedShortTerm", label: "Reset Short-Term Candidates") }
                } label: {
                    Label("Reset Short-Term Candidates", systemImage: "arrow.counterclockwise")
                }
                .disabled(model.busy)
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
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
    }
}
