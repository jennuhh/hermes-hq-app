// [openclaw-look] Systems: pick a machine (the gateway host, a worker, a paired node), see its three figures, the
// host's backups and storage, and its desktop. One layout from the look kit; the Mac and iPad get the machine list as
// an inner column and Machine details as a side panel, the iPhone a menu and a sheet.

// solid-ok: these pages' small sheets draw the look kit's own page (OCPage), in both looks.
import SwiftUI
import UIKit

struct OCSystemsPage: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.ocFitsInspector) private var fitsInspector

    var body: some View {
        let wide = sizeClass == .regular
        let machine = model.selectedMachine
        OCPage(maxWidth: wide ? .infinity : 980) {
            OCSystemsFamilyHeader(model: model)
            if !model.firstLoad && wide {
                wideLayout(machine)
            } else if !model.firstLoad {
                compactPicker(machine)
                OCSystemsMachineBody(model: model, machine: machine, wide: false)
            }
        }
        .refreshable { await model.loadAll() }
        .sheet(isPresented: Binding(
            get: { model.showingMachineDetails && !fitsInspector },
            set: { if !$0 { model.showingMachineDetails = false } }
        )) {
            NavigationStack {
                OCPage {
                    OCSystemsMachineDetails(model: model, machine: model.selectedMachine, titled: false)
                }
                .navigationTitle("Machine details")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showingMachineDetails = false } }
                }
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: iPhone

    private func compactPicker(_ machine: OpenClawSystemsWorktreesModel.Machine) -> some View {
        HStack(spacing: dp(8)) {
            Menu {
                OCSystemsMachineMenu(model: model)
            } label: {
                HStack(spacing: dp(8)) {
                    OCDot(machine.online ? .ok : .neutral)
                    Text(machine.name).lineLimit(1)
                    Text(machine.kindWord).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(Font.hq(.caption, weight: .semibold))
                        .foregroundStyle(Color.hqLabel3)
                        .accessibilityHidden(true)
                }
                .ocField()
            }
            .accessibilityLabel("Machine, \(machine.name), \(machine.status)")
            .accessibilityIdentifier("openclaw.systems.machine")
            OCSystemsHeadButtons(model: model)
        }
    }

    // MARK: Mac and iPad

    private func wideLayout(_ machine: OpenClawSystemsWorktreesModel.Machine) -> some View {
        HStack(alignment: .top, spacing: dp(20)) {
            OCSystemsMachineColumn(model: model)
                .frame(width: dp(244))
            VStack(alignment: .leading, spacing: dp(16)) {
                OCPageHead(title: machine.name, subtitle: machine.kindWord) {
                    OCSystemsHeadButtons(model: model)
                }
                OCSystemsMachineBody(model: model, machine: machine, wide: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if model.showingMachineDetails && fitsInspector {
                OCSystemsMachineDetails(model: model, machine: machine, titled: true)
                    .frame(width: dp(270))
            }
        }
    }
}

/// The two square buttons beside the machine's name: Show / Hide statistics and Machine details.
private struct OCSystemsHeadButtons: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        Button {
            model.showStats.toggle()
        } label: {
            Image(systemName: "waveform.path.ecg")
        }
        .ocButton(.secondary, iconOnly: true)
        .accessibilityLabel(model.showStats ? "Hide statistics" : "Show statistics")
        .accessibilityIdentifier("openclaw.systems.stats")

        Button {
            model.showingMachineDetails.toggle()
        } label: {
            Image(systemName: "sidebar.right")
        }
        .ocButton(.secondary, iconOnly: true)
        .accessibilityLabel("Machine details")
        .accessibilityIdentifier("openclaw.systems.details")
    }
}

/// The machine picker's choices, grouped as on the web page: the gateway host, workers, paired nodes.
private struct OCSystemsMachineMenu: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        let all = model.machines
        group("Gateway host", all.filter { $0.kind == .host })
        group("Workers", all.filter { $0.kind == .worker })
        group("Paired nodes", all.filter { $0.kind == .node })
    }

    @ViewBuilder
    private func group(_ name: String, _ machines: [OpenClawSystemsWorktreesModel.Machine]) -> some View {
        if !machines.isEmpty {
            Section(name) {
                ForEach(machines) { machine in
                    Button {
                        model.selectedMachineId = machine.id
                    } label: {
                        if machine.id == model.selectedMachine.id {
                            Label("\(machine.name) · \(machine.status)", systemImage: "checkmark")
                        } else {
                            Text("\(machine.name) · \(machine.status)")
                        }
                    }
                }
            }
        }
    }
}

/// The inner column on the Mac and iPad: "Find a machine…", then the machines under their group names.
private struct OCSystemsMachineColumn: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    private var shown: [OpenClawSystemsWorktreesModel.Machine] {
        let query = model.machineQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return model.machines }
        return model.machines.filter { "\($0.name) \($0.platform) \($0.status)".lowercased().contains(query) }
    }

    var body: some View {
        let machines = shown
        VStack(alignment: .leading, spacing: dp(8)) {
            OCSearchField("Find a machine…", text: $model.machineQuery)
            ForEach(machines.filter { $0.kind == .host }) { row($0) }
            group("Workers", machines.filter { $0.kind == .worker })
            group("Paired nodes", machines.filter { $0.kind == .node })
            if machines.isEmpty {
                OCEmpty("No matching machines", systemImage: "magnifyingglass") {
                    Button("Clear search") { model.machineQuery = "" }.ocButton()
                }
            }
        }
    }

    @ViewBuilder
    private func group(_ name: String, _ machines: [OpenClawSystemsWorktreesModel.Machine]) -> some View {
        if !machines.isEmpty {
            OCLabel(name, count: machines.count).padding(.top, dp(8)).padding(.horizontal, dp(10))
            ForEach(machines) { row($0) }
        }
    }

    private func row(_ machine: OpenClawSystemsWorktreesModel.Machine) -> some View {
        let chosen = machine.id == model.selectedMachine.id
        return Button {
            model.selectedMachineId = machine.id
        } label: {
            HStack(spacing: dp(8)) {
                OCDot(machine.online ? (machine.status == "Starting" ? .warn : .ok) : .neutral)
                Text(machine.name).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel).lineLimit(1)
                Spacer(minLength: dp(4))
                Text(machine.kind == .host && !machine.platform.isEmpty ? machine.platform : machine.status)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
            }
            .padding(.horizontal, dp(10))
            .frame(minHeight: dp(34))
            .background(chosen ? OCColor.pressed : Color.clear,
                        in: RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(machine.name), \(machine.kindWord), \(machine.status)")
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: - The machine's page

struct OCSystemsMachineBody: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var machine: OpenClawSystemsWorktreesModel.Machine
    var wide: Bool

    var body: some View {
        if !machine.online {
            OCNotice("This machine is offline. Its last reported information is shown. Reconnect the machine to open its desktop.", tone: .warn)
        }
        if model.showStats {
            OCSystemsVitals(model: model, machine: machine)
        }
        if machine.kind == .host {
            OCSystemsBackups(model: model, wide: wide)
            OCSystemsStorage(model: model)
            if model.desktopSetupAvailable { OCSystemsHostDesktop(model: model) }
        } else if machine.hasDesktop && machine.online {
            OCCard {
                HStack(spacing: dp(8)) {
                    Text("Desktop").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    Spacer(minLength: 0)
                    OCChip("A desktop is available", tone: .ok, dot: true)
                }
                OCHint("Open Live Workspace to connect to this desktop.")
            }
        } else {
            OCEmpty("No desktop available",
                    message: "This machine has not reported a desktop. Its other capabilities remain available.") {
                Button("Refresh machines") { Task { await model.loadAll() } }
                    .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                    .disabled(model.loading)
            }
        }
    }
}

/// Load (1 min), Memory used, Disk available: three tiles that fit the width, each with its small history line.
private struct OCSystemsVitals: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var machine: OpenClawSystemsWorktreesModel.Machine

    var body: some View {
        if let stats = machine.stats {
            let history = model.statHistory[machine.id] ?? []
            let stale = !machine.online
            VStack(alignment: .leading, spacing: dp(6)) {
                HStack(alignment: .top, spacing: dp(8)) {
                    OCSystemsVital(label: "Load (1 min)",
                                   value: stats.load1.map { String(format: "%.2f", $0) } ?? "–",
                                   note: stats.cores.map { "\($0) cores" },
                                   samples: history.compactMap(\.load), stale: stale)
                    OCSystemsVital(label: "Memory used",
                                   value: stats.memUsed.map { OCSystemsText.bytes($0, style: .memory) } ?? "–",
                                   note: stats.memTotal.map { "/ \(OCSystemsText.bytes($0, style: .memory))" },
                                   samples: history.compactMap(\.memUsed), stale: stale)
                    OCSystemsVital(label: "Disk available",
                                   value: stats.diskAvailable.map { OCSystemsText.bytes($0) } ?? "–",
                                   note: stats.diskTotal.map { "/ \(OCSystemsText.bytes($0))" },
                                   samples: history.compactMap(\.diskAvailable), stale: stale)
                }
                HStack(spacing: dp(8)) {
                    if !stale && history.count < 2 { OCHint("Collecting history…") }
                    Spacer(minLength: 0)
                    if let when = OCSystemsText.ago(model.sampledAt(machine)) {
                        OCHint(stale ? "Last reported \(when)" : "Sampled \(when)")
                    }
                }
            }
        } else {
            OCHint("This machine has not reported resource statistics.")
        }
    }
}

/// One figure tile with its history line. It follows `OCStat`'s type (small caps and the code face in the look).
private struct OCSystemsVital: View {
    var label: String
    var value: String
    var note: String?
    var samples: [Double]
    var stale: Bool

    var body: some View {
        let look = OCLook.on
        VStack(alignment: .leading, spacing: dp(4)) {
            Text(look ? label.uppercased() : label)
                .font(look ? Font.hqSystem(.caption2, design: .monospaced) : Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(value)
                .font(look ? Font.hqSystem(.title3, design: .monospaced) : Font.hq(.title3, weight: .semibold))
                .foregroundStyle(stale ? Color.hqLabel2 : Color.hqLabel)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            if let note {
                // The code face for figures in the look; the system font for counts with it off.
                Text(note)
                    .font(look ? Font.hqSystem(.caption2, design: .monospaced) : Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            if samples.count >= 2 {
                OCSystemsSparkline(values: samples)
                    .stroke(stale ? Color.hqLabel3 : OCColor.accent, lineWidth: dp(1))
                    .frame(height: dp(24))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, dp(10))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.control, fill: look ? OCColor.inset : OCColor.card)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label), \(value)\(note.map { " \($0)" } ?? "")")
    }
}

private nonisolated struct OCSystemsSparkline: Shape {
    var values: [Double]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count >= 2, let low = values.min(), let high = values.max() else { return path }
        let range = high - low
        for (index, value) in values.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1)
            let level = range > 0 ? CGFloat((value - low) / range) : 0.5
            let y = rect.maxY - 1 - (rect.height - 2) * level
            if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
        }
        return path
    }
}

// MARK: - Backups, storage, desktop

/// Backups as plain lines: the path, its kind and last success, the schedule, and OK or "Push failed" at the right.
private struct OCSystemsBackups: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCSystemsHeading("Backups")
            if model.backups.isEmpty {
                OCHint("No backup targets configured.")
            } else if wide {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(24), alignment: .top), GridItem(.flexible(), alignment: .top)],
                          alignment: .leading, spacing: dp(12)) {
                    ForEach(model.backups) { line($0) }
                }
            } else {
                VStack(alignment: .leading, spacing: dp(10)) {
                    ForEach(Array(model.backups.enumerated()), id: \.element.id) { index, backup in
                        if index > 0 { OCDivider() }
                        line(backup)
                    }
                }
            }
        }
    }

    private func line(_ backup: OpenClawSystemsSupport.BackupTarget) -> some View {
        HStack(alignment: .top, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(backup.target)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(facts(backup)).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
                if let schedule = scheduleLine(backup) {
                    Text(schedule).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = backup.error, !error.isEmpty {
                    Text(error).font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            status(backup)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func status(_ backup: OpenClawSystemsSupport.BackupTarget) -> some View {
        if backup.pushFailed {
            Text("Push failed").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqOrange)
        } else if backup.status == "ok" {
            Text("OK").font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqGreen)
        } else {
            Text(backup.status.capitalized).font(Font.hq(.caption, weight: .semibold)).foregroundStyle(Color.hqRed)
        }
    }

    private func kind(_ raw: String) -> String {
        switch raw {
        case "git": "Git"
        case "archive": "Archive"
        case "sqlite-snapshot": "SQLite snapshot"
        case "external": "External"
        default: raw.capitalized
        }
    }

    private func facts(_ backup: OpenClawSystemsSupport.BackupTarget) -> String {
        var parts = [kind(backup.kind)]
        if let namespace = backup.namespace { parts.append(namespace) }
        let lastOk = backup.latestOkAtMs ?? (backup.status == "ok" ? backup.createdAtMs : nil)
        if let when = OCSystemsText.shortAgo(lastOk.map { Double($0) }) {
            parts.append("Last success \(when)")
        } else if let when = OCSystemsText.shortAgo(backup.createdAtMs.map { Double($0) }) {
            parts.append("Latest \(when)")
        }
        if let stored = backup.storedBytes { parts.append(OCSystemsText.bytes(Double(stored))) }
        return parts.joined(separator: " · ")
    }

    /// The schedule that feeds this backup, folded into its row.
    private func scheduleLine(_ backup: OpenClawSystemsSupport.BackupTarget) -> String? {
        guard let schedule = model.backupSchedules.first(where: { $0.target == backup.target && $0.namespace == backup.namespace })
            ?? model.backupSchedules.first(where: { $0.target == backup.target }) else { return nil }
        guard schedule.enabled else { return "Schedule: \(schedule.mode) · paused" }
        if let next = OCSystemsText.shortAgo(schedule.nextRunAtMs.map { Double($0) }) {
            return "Schedule: \(schedule.mode) · next run \(next)"
        }
        return "Schedule: \(schedule.mode)"
    }
}

private struct OCSystemsStorage: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        // Shown whenever the gateway can list storage, so an empty list says so instead of leaving a hole.
        if !model.storageLocations.isEmpty || model.supports("storage.locations.list") {
            VStack(alignment: .leading, spacing: dp(8)) {
                OCSystemsHeading("Storage locations")
                if model.storageLocations.isEmpty {
                    OCHint("No storage locations configured.")
                } else {
                    OCRows {
                        ForEach(model.storageLocations) { location in
                            OCRow(location.name, subtitle: facts(location), trailing: {
                                Button("Check") { Task { await model.probeStorageLocation(location.name) } }
                                    .ocButton()
                                    .disabled(model.busy)
                                    .accessibilityLabel("Check \(location.name)")
                            })
                        }
                    }
                }
            }
        }
    }

    private func facts(_ location: OpenClawSystemsSupport.StorageLocation) -> String {
        var parts = [location.provider]
        if location.encrypted { parts.append("encrypted") }
        if let target = location.displayTarget { parts.append(target) }
        if let result = model.probeResults[location.name] { parts.append(result) }
        return parts.joined(separator: " · ")
    }
}

/// A section's name on this page, as the web draws it: a bold sentence-case line at the page's edge, in both looks
/// (the lines and cards under it start at the same edge).
private struct OCSystemsHeading: View {
    var text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(Font.hq(.subheadline, weight: .semibold))
            .foregroundStyle(Color.hqLabel)
            .padding(.top, dp(4))
            .accessibilityAddTraits(.isHeader)
    }
}

/// The gateway host's desktop: whether screen sharing is ready, and the button that turns desktop access on.
private struct OCSystemsHostDesktop: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    private var chip: (text: String, tone: OCTone) {
        guard model.desktopSetupEnabled else { return ("Desktop access is off", .neutral) }
        switch model.desktopSetupState {
        case "ready": return ("Screen Sharing is available", .ok)
        case "managed": return ("A managed desktop is configured", .ok)
        case .some: return ("Turn on Screen Sharing", .warn)
        case .none: return ("Desktop access is on", .ok)
        }
    }

    var body: some View {
        let state = chip
        OCCard {
            HStack(spacing: dp(8)) {
                Text("Desktop").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                Spacer(minLength: 0)
                OCChip(state.text, tone: state.tone, dot: true)
            }
            if model.desktopSetupEnabled {
                OCHint("Sign in with a macOS account allowed in System Settings → General → Sharing. Open Live Workspace to connect.")
            } else {
                OCHint("Turn on desktop access to open this Mac's screen from HQ.")
                if model.isAdmin {
                    Button("Enable Host Desktop") { Task { await model.enableHostDesktop() } }
                        .ocButton(.outline, fullWidth: true)
                        .disabled(model.busy)
                        .accessibilityIdentifier("openclaw.systems.enableDesktop")
                }
            }
        }
    }
}

// MARK: - Machine details

/// Status, Platform, Identifier, Capabilities; for the gateway host also HQ's extra facts, the disks and the backup
/// schedules. A sheet on the iPhone, a side panel on the Mac.
struct OCSystemsMachineDetails: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var machine: OpenClawSystemsWorktreesModel.Machine
    var titled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            if titled {
                Text("Machine details").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    .accessibilityAddTraits(.isHeader)
            }
            facts
            if machine.kind == .host, !model.disks.isEmpty { disks }
            OCSection("Related sessions",
                      hint: "Bindings from the loaded session list. A binding is not proof that a turn executed here.") {
                OCCard {
                    OCHint(machine.attachedCount > 0
                        ? "Attached sessions: \(machine.attachedCount)"
                        : "No related sessions in the loaded list.")
                }
            }
            if machine.kind == .host, !model.backupSchedules.isEmpty { schedules }
        }
    }

    /// A paired node's CPU and memory line ("CPU 12% · RAM 40%"), as HQ's Companion Nodes list showed it.
    private var nodeStatsText: String? {
        model.companionNodes.first { "node:\($0.id)" == machine.id }?.statsText
    }

    private var facts: some View {
        OCRows {
            OCRow("Status", value: machine.status)
            if !machine.platform.isEmpty { OCRow("Platform", value: machine.platform) }
            OCRow("Identifier", value: machine.identifier, monoValue: true)
            if !machine.capabilities.isEmpty {
                OCRow("Capabilities", value: machine.capabilities.map(\.capitalized).joined(separator: " · "))
            }
            if machine.kind == .node, let stats = nodeStatsText {
                OCRow("Usage", value: stats, monoValue: true)
            }
            if machine.kind == .host {
                if model.cpuCount > 0 { OCRow("CPUs", value: "\(model.cpuCount)") }
                if !model.loadAvgText.isEmpty { OCRow("Load avg (1/5/15m)", value: model.loadAvgText, monoValue: true) }
                if !model.memUsedText.isEmpty { OCRow("Memory", value: model.memUsedText) }
                if !model.uptimeText.isEmpty { OCRow("Uptime", value: model.uptimeText) }
                if let lan = model.lanAddress { OCRow("LAN address", value: lan, monoValue: true) }
                if !model.nodeVersion.isEmpty { OCRow("Runtime", value: model.nodeVersion) }
                if model.desktopSetupAvailable {
                    OCRow("Host desktop", value: model.desktopSetupEnabled ? "Enabled" : "Disabled")
                }
            }
        }
    }

    private var disks: some View {
        OCSection("Disks") {
            OCCard(spacing: 12) {
                ForEach(model.disks) { disk in
                    let full = disk.usedPercent > 90
                    VStack(alignment: .leading, spacing: dp(4)) {
                        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                            Text(disk.mount).font(OCLook.mono).foregroundStyle(Color.hqLabel).lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(String(format: "%.0f%% used", disk.usedPercent))
                                .font(Font.hq(.caption))
                                .foregroundStyle(full ? Color.hqRed : Color.hqLabel2)
                        }
                        ProgressView(value: min(100, max(0, disk.usedPercent)), total: 100)
                            .tint(full ? Color.hqRed : OCColor.accent)
                        Text(disk.summary).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private var schedules: some View {
        OCSection("Backup schedules") {
            OCRows {
                ForEach(model.backupSchedules) { schedule in
                    OCRow("\(schedule.target) (\(schedule.mode))",
                          subtitle: OCSystemsText.ago(schedule.nextRunAtMs.map { Double($0) }).map { "Next run \($0)" },
                          trailing: {
                              OCChip(schedule.enabled ? "Enabled" : "Paused", tone: schedule.enabled ? .ok : .neutral)
                          })
                }
            }
        }
    }
}
