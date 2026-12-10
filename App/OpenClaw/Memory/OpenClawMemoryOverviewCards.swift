// [openclaw-look] The Memory page's Overview tab, after the web's first Memory tab: the status hero, then Sleep
// schedule, Activity, Engine health and Explore memory. Everything is read from the one `doctor.memory.status`
// answer the page already loads.

import SwiftUI

struct OpenClawMemoryOverviewCards: View {
    @Bindable var model: OpenClawMemoryWikiModel
    /// A wide pane: the timezone sits beside the next sweep, the phases get their long descriptions.
    var wide: Bool
    /// Room for two columns under the hero.
    var twoColumns: Bool
    @Environment(\.openURL) private var openURL

    private static let dreamingGuide = "https://docs.openclaw.ai/concepts/dreaming"

    var body: some View {
        heroCard
        ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
            OCNotice(warning, tone: .warn)
        }
        if twoColumns {
            HStack(alignment: .top, spacing: dp(16)) {
                VStack(alignment: .leading, spacing: dp(16)) {
                    scheduleSection
                    exploreSection
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: dp(16)) {
                    activitySection
                    healthSection
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            scheduleSection
            activitySection
            healthSection
            exploreSection
        }
    }

    private var dreaming: OpenClawDreamingPayload? {
        if case .builtIn(let builtIn) = model.memoryStatus { return builtIn.dreaming }
        return nil
    }

    // MARK: Hero

    private struct Hero {
        var title: String
        var line: String
        var tone: OCTone
    }

    private var engineName: String { model.memorySlot.pluginId ?? "memory" }

    private var hero: Hero {
        if model.memorySlot.isOff {
            return Hero(title: "Memory is hibernating", line: "Choose a memory engine in Settings to wake it up.", tone: .neutral)
        }
        if let owner = model.slotOwnerPlugin, !owner.enabled {
            return Hero(title: "Memory is hibernating",
                        line: "The selected memory engine is disabled. Re-enable it in Settings.", tone: .neutral)
        }
        guard let status = model.memoryStatus else {
            return model.loading
                ? Hero(title: "Waking memory…", line: "Checking this agent's memory engine and dream cycle.", tone: .neutral)
                : Hero(title: "Memory status unavailable", line: "Pull to refresh to check this agent.", tone: .neutral)
        }
        switch status {
        case .noSearchRuntime(_, let error):
            return Hero(title: "Host memory search is unavailable",
                        line: error ?? "\(engineName) does not provide a host memory search runtime.", tone: .warn)
        case .probeError(_, let message):
            return Hero(title: "Memory needs attention", line: message, tone: .warn)
        case .providerRuntime(let runtime):
            let name = runtime.provider.isEmpty ? engineName : runtime.provider
            switch runtime.healthStatus {
            case "ready":
                return Hero(title: "Memory is awake", line: runtime.healthMessage ?? "\(name) · provider runtime", tone: .accent)
            case "degraded":
                return Hero(title: "Memory needs attention", line: runtime.healthMessage ?? "\(name) reported degraded health.", tone: .warn)
            default:
                return Hero(title: "Memory needs attention", line: runtime.healthMessage ?? "\(name) runtime is unavailable.", tone: .bad)
            }
        case .builtIn(let builtIn):
            if builtIn.hasEmbeddingFailure {
                return Hero(title: "Memory needs attention",
                            line: builtIn.embeddingError ?? "\(engineName) · keyword search (no embeddings)", tone: .warn)
            }
            if let storeError = builtIn.dreaming?.storeError {
                return Hero(title: "Memory needs attention", line: storeError, tone: .warn)
            }
            return Hero(title: "Memory is awake", line: "\(engineName) · hybrid search", tone: .accent)
        }
    }

    private var heroCard: some View {
        let hero = self.hero
        let fill: Color = hero.tone == .accent ? OCColor.accent : (hero.tone == .neutral ? Color.hqLabel3 : hero.tone.color)
        return HStack(alignment: .center, spacing: dp(14)) {
            // White on the coloured disc in both looks (hqOnTint turned black on the coral in dark).
            Image(systemName: "book.closed")
                .font(Font.hq(.title2))
                .foregroundStyle(Color.white)
                .frame(width: dp(56), height: dp(56))
                .background(fill, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(hero.title)
                    .font(Font.hq(.title3, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                Text(hero.line)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                Button(model.loading ? "Refreshing…" : "Refresh status") {
                    Task { await model.loadStatus() }
                }
                .ocButton()
                .disabled(model.loading)
                .padding(.top, dp(4))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        // In the look the hero carries a soft glow of its state's colour from the disc's side (the mockup's coral wash).
        .background {
            if OCLook.on, hero.tone != .neutral {
                LinearGradient(colors: [fill.opacity(0.18), fill.opacity(0.04), fill.opacity(0)],
                               startPoint: .leading, endPoint: .trailing)
            }
        }
        .ocCardBack()
        .accessibilityIdentifier("openclaw.memory.hero")
    }

    /// The stale-index and partial-runtime warnings, and what the status itself warns about.
    private var warnings: [String] {
        var out: [String] = []
        if model.searchStale || model.searchWarning != nil {
            out.append(model.searchWarning ?? "Memory index may be stale.")
        }
        if model.searchMode == "partial" {
            out.append("The last search covered only part of this agent's memory.")
        }
        if let error = dreaming?.phaseSignalError { out.append(error) }
        if case .builtIn(let builtIn) = model.memoryStatus, let error = builtIn.embeddingRuntime?.loadError {
            out.append(error)
        }
        return out
    }

    // MARK: Sleep schedule

    private func seconds(_ raw: Double) -> Double { raw > 10_000_000_000 ? raw / 1000 : raw }

    private func nextIn(_ raw: Double?) -> String? {
        guard let raw, raw > 0 else { return nil }
        let delta = seconds(raw) - Date().timeIntervalSince1970
        guard delta > 0 else { return nil }
        if delta < 3600 { return "next in \(max(1, Int(delta / 60)))m" }
        if delta < 86_400 { return "next in \(Int((delta / 3600).rounded()))h" }
        return "next in \(Int((delta / 86_400).rounded()))d"
    }

    private var sweepLine: String? {
        guard let dreaming, !dreaming.phases.isEmpty else { return nil }
        var parts: [String] = []
        if let raw = dreaming.sharedNextRunAtMs, raw > 0 {
            let time = Date(timeIntervalSince1970: seconds(raw)).formatted(date: .omitted, time: .shortened)
            parts.append("Next sweep \(time)")
        } else if dreaming.enabled {
            parts.append(dreaming.sharedManagedCronPresent ? "Scheduled" : "Not scheduled")
        }
        if wide, !parts.isEmpty { parts.append(dreaming.timezone ?? "Gateway local timezone") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func phaseDescription(_ id: String) -> String {
        switch id {
        case "light":
            return wide
                ? "Sorts fresh short-term notes and stages promising candidates without changing long-term memory."
                : "Sorts fresh short-term notes and stages promising candidates."
        case "rem":
            return wide
                ? "Reflects on themes and recurring ideas across recent activity to strengthen ranking without changing long-term memory."
                : "Reflects on themes and recurring ideas across recent activity."
        default:
            return wide
                ? "Scores staged candidates, promotes the keepers into long-term memory (MEMORY.md), and writes the dream diary."
                : "Promotes the keepers into long-term memory and writes the dream diary."
        }
    }

    private var orderedPhases: [OpenClawDreamPhaseStatus] {
        let order = ["light", "rem", "deep"]
        return (dreaming?.phases ?? []).sorted { (order.firstIndex(of: $0.id) ?? 9) < (order.firstIndex(of: $1.id) ?? 9) }
    }

    private var scheduleSection: some View {
        OCMemorySection("Sleep schedule") {
            if let line = sweepLine { OCHint(line) }
        } content: {
            OCRows {
                if orderedPhases.isEmpty {
                    Text("This memory engine does not report a dream schedule.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .ocMemoryRowRoom()
                }
                ForEach(orderedPhases) { phase in
                    phaseRow(phase)
                }
                OCRow("How dreaming works", trailing: {
                    Button("Open dreaming guide") {
                        if let url = URL(string: Self.dreamingGuide) { openURL(url) }
                    }
                    .buttonStyle(.plain)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(OCColor.accentText)
                })
            }
        }
    }

    private func phaseRow(_ phase: OpenClawDreamPhaseStatus) -> some View {
        let cron = phase.cron ?? dreaming?.sharedCron
        let scheduled = phase.enabled && (cron != nil || phase.managedCronPresent)
        let schedule = [cron, nextIn(phase.nextRunAtMs)].compactMap { $0 }.joined(separator: " · ")
        return HStack(alignment: .center, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text("\(phase.title) phase")
                    .font(OCLook.rowTitle)
                    .foregroundStyle(Color.hqLabel)
                Text(phaseDescription(phase.id))
                    .font(OCLook.rowNote)
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if scheduled, !schedule.isEmpty {
                    Text(schedule)
                        .font(Font.hqSystem(.caption, design: .monospaced))
                        .foregroundStyle(Color.hqLabel2)
                } else {
                    Text("Not scheduled")
                        .font(OCLook.rowNote)
                        .foregroundStyle(Color.hqLabel2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: dp(6)) {
                OCDot(phase.enabled ? .ok : .neutral)
                Text(phase.enabled ? "Enabled" : "Off")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .ocMemoryRowRoom()
        .accessibilityElement(children: .combine)
    }

    // MARK: Activity

    private var signalsLine: String? {
        guard let dreaming else { return nil }
        var line = "Signals: Recall \(dreaming.recallSignalCount.formatted()) · Daily \(dreaming.dailySignalCount.formatted()) · Grounded \(dreaming.groundedSignalCount.formatted())"
        if let last = dreaming.lastPromotedAt { line += " · Last promoted \(OCMemoryText.ago(last))" }
        return line
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCMemorySection("Activity") {
                if let dreaming {
                    OCRows {
                        OCRow("Promoted today", value: dreaming.promotedToday.formatted(), monoValue: true)
                        OCRow("Promoted total", value: dreaming.promotedTotal.formatted(), monoValue: true)
                        OCRow("Pending short-term entries", value: dreaming.shortTermCount.formatted(), monoValue: true)
                        OCRow("Phase signals", value: dreaming.phaseSignalCount.formatted(), monoValue: true)
                        OCRow("Light-phase hits", value: dreaming.lightPhaseHitCount.formatted(), monoValue: true)
                        OCRow("REM-phase hits", value: dreaming.remPhaseHitCount.formatted(), monoValue: true)
                    }
                } else {
                    OCCard { OCHint("This memory engine does not report dreaming activity.") }
                }
            }
            if let line = signalsLine {
                OCHint(line).padding(.horizontal, dp(2))
            }
        }
    }

    // MARK: Engine health

    private var healthSection: some View {
        OCMemorySection("Engine health") {
            OCRows {
                switch model.memoryStatus {
                case .builtIn(let builtIn):
                    OCRow("Provider", subtitle: healthFacts(builtIn),
                          value: builtIn.provider.isEmpty ? "Unknown" : builtIn.provider, monoValue: true)
                    embeddingsRow(builtIn)
                case .providerRuntime(let runtime):
                    OCRow("Provider", value: runtime.provider.isEmpty ? "Provider runtime" : runtime.provider, monoValue: true)
                    OCRow("Health", subtitle: runtime.healthMessage, trailing: {
                        stateMark(runtime.healthStatus.capitalized,
                                  tone: runtime.healthStatus == "ready" ? .ok : (runtime.healthStatus == "degraded" ? .warn : .bad))
                    })
                case .noSearchRuntime(_, let error):
                    OCRow("Status", subtitle: error, value: "No search runtime")
                case .probeError(_, let message):
                    OCRow("Status", subtitle: message, value: "Probe error")
                case nil:
                    OCRow(model.loading ? "Checking…" : "Not loaded yet")
                }
            }
        }
    }

    /// HQ's extra facts under Provider: the engine slot and the embedding runtime's line.
    private func healthFacts(_ builtIn: OpenClawMemoryStatus.BuiltIn) -> String? {
        var lines = ["Engine slot: \(model.memorySlot.pluginId ?? "off")"]
        if let runtime = builtIn.embeddingRuntime, !runtime.summaryLine.isEmpty {
            lines.append("Embedding runtime: \(runtime.summaryLine)")
        }
        return lines.joined(separator: "\n")
    }

    private func stateMark(_ text: String, tone: OCTone) -> some View {
        HStack(spacing: dp(6)) {
            OCDot(tone)
            Text(text)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .fixedSize()
        }
    }

    private func embeddingsRow(_ builtIn: OpenClawMemoryStatus.BuiltIn) -> some View {
        let state: (text: String, note: String?, tone: OCTone) = {
            if !builtIn.embeddingChecked { return ("Not checked", "Embedding readiness has not been checked yet.", .neutral) }
            if builtIn.embeddingOK == true { return ("Ready", builtIn.embeddingCached ? "Cached result." : nil, .ok) }
            return ("Unavailable", builtIn.embeddingError, .warn)
        }()
        // Only built-in engines honour the probe; a provider runtime ignores it.
        return OCRow("Embeddings", subtitle: state.note, trailing: {
            stateMark(state.text, tone: state.tone)
            Button(model.probing ? "Testing…" : "Test") {
                Task { await model.probeEmbeddings() }
            }
            .ocButton()
            .disabled(model.probing || model.loading)
            .accessibilityLabel("Test embeddings")
        })
    }

    // MARK: Explore memory

    private func exploreRow(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            OCRow(title, chevron: true, leading: { OCRowIcon(systemName: symbol) })
        }
        .ocPress()
    }

    private var exploreSection: some View {
        OCMemorySection("Explore memory") {
            OCRows {
                exploreRow("Search memories", "magnifyingglass") { model.tab = .search }
                exploreRow("Read the dream diary", "moon.stars") { model.openDreaming() }
                exploreRow("Configure memory", "slider.horizontal.3") { model.tab = .settings }
                exploreRow("Import memory", "square.and.arrow.down") { model.openMemoryImport() }
            }
        }
    }
}
