// [openclaw-look] Devices & Status › Gateway: the health view, laid out as OpenClaw's own Gateway page is (ping
// figures with their chart, activity tiles, the host card), with HQ's warnings, usage windows and channels under it.
// Two columns in a wide pane, one on a phone.

import SwiftUI
import UIKit

struct OpenClawGatewayStatusTab: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var detailsOpen = false

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(20)) {
                VStack(alignment: .leading, spacing: dp(16)) {
                    connectionSection
                    warningsSection
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: dp(16)) {
                    activitySection
                    hostSection
                    usageSection
                    channelSection
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            connectionSection
            activitySection
            hostSection
            warningsSection
            usageSection
            channelSection
        }
    }

    // MARK: Connection

    private var hostName: String { model.account.baseURL.host ?? model.account.baseURL.absoluteString }

    private var connectionSection: some View {
        OpenClawGatewaySection("Connection", hint: hostName) {
            HStack(spacing: dp(6)) {
                OCDot(model.healthOk ? .ok : .warn)
                Text(model.healthOk ? "Connected" : (model.loading ? "Checking…" : "Unavailable"))
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel)
            }
        } content: {
            OCRows {
                OpenClawPingBlock(model: model)
                connectionDetails
                healthRow
                versionRows
            }
        }
    }

    @ViewBuilder
    private var connectionDetails: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                if HQMotion.reduced { detailsOpen.toggle() } else { withAnimation(.easeOut(duration: HQMotion.fade)) { detailsOpen.toggle() } }
            } label: {
                OCRow("Connection details", subtitle: "Protocol, sign-in and permissions", leading: {
                    Image(systemName: "arrowtriangle.right.fill")
                        .font(Font.hq(.caption2))
                        .foregroundStyle(Color.hqLabel2)
                        .rotationEffect(.degrees(detailsOpen ? 90 : 0))
                        .accessibilityHidden(true)
                })
            }
            .ocPress()
            .accessibilityValue(detailsOpen ? "Open" : "Closed")
            .accessibilityIdentifier("openclaw.status.connection.details")
            if detailsOpen {
                OCRow("Protocol", value: "v\(OpenClawFrame.protocolVersion)", monoValue: true)
                if let handshake = model.handshake {
                    if !handshake.serverVersion.isEmpty {
                        OCRow("Server version", value: handshake.serverVersion, monoValue: true)
                    }
                    if !handshake.authMethod.isEmpty {
                        OCRow("Sign-in method", value: handshake.authMethod, monoValue: true)
                    }
                    OCRow("Role", value: handshake.authRole, monoValue: true)
                    if let tick = handshake.tickIntervalMs {
                        OCRow("Tick interval", value: "\(tick) ms", monoValue: true)
                    }
                    if !handshake.grantedScopes.isEmpty {
                        VStack(alignment: .leading, spacing: dp(6)) {
                            Text("Granted scopes").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                            OCChipFlow {
                                ForEach(handshake.grantedScopes.sorted(), id: \.self) { scope in
                                    OCChip(scope, mono: true)
                                }
                            }
                        }
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(10))
                    }
                }
            }
        }
    }

    private var healthRow: some View {
        OCRow("Health", trailing: {
            OCChip(
                model.healthOk ? "Healthy" : (model.loading ? "Checking…" : "Unavailable"),
                tone: model.healthOk ? .ok : .warn,
                dot: true
            )
            Button("Probe") {
                Task { await model.loadAll(probeHealth: true) }
            }
            .ocButton()
            .disabled(model.loading)
            .accessibilityIdentifier("openclaw.status.probe")
        })
    }

    @ViewBuilder
    private var versionRows: some View {
        if let server = model.handshake?.serverVersion, !server.isEmpty {
            OCRow("Gateway version", value: server, monoValue: true)
        }
        if !model.runtimeVersion.isEmpty {
            OCRow("Runtime version", value: model.runtimeVersion, monoValue: true)
        }
        if let auth = model.handshake?.authMethod, !auth.isEmpty {
            OCRow("Auth method", value: auth, monoValue: true)
        }
        OCRow("Sessions", value: model.sessionCount.map { $0.formatted() } ?? "—", monoValue: true)
        if let chosen = model.defaultModel, !chosen.isEmpty {
            OCRow("Default model", value: chosen, monoValue: true)
        }
        if let loop = model.eventLoopSummary {
            OCRow("Event loop", value: loop, monoValue: true)
        }
        if let memory = model.processMemorySummary {
            OCRow("Process memory", value: memory, monoValue: true)
        }
    }

    // MARK: Gateway activity

    @ViewBuilder
    private var activitySection: some View {
        if model.gatewayCpuRatio != nil || model.heapBytes != nil || model.delayP99Ms != nil {
            OpenClawGatewaySection("Gateway activity", hint: "Process CPU, memory, and event-loop delay · every 5 s while visible") {
                OCCard {
                    HStack(alignment: .top, spacing: dp(8)) {
                        if let cpu = model.gatewayCpuRatio {
                            activityCell(
                                "CPU gateway",
                                value: "\(SafeInt.clamped((cpu * 100).rounded(), min: 0))%",
                                note: model.hostCpuUtilization.map { "Host \(SafeInt.clamped(($0 * 100).rounded(), min: 0))%" },
                                samples: model.cpuHistory,
                                floorMax: 1
                            )
                        }
                        if let heap = model.heapBytes {
                            activityCell(
                                "Memory heap",
                                value: OpenClawGatewayText.bytes(heap),
                                note: model.rssBytes.map { "RSS \(OpenClawGatewayText.bytes($0))" },
                                samples: model.heapHistory,
                                floorMax: 0
                            )
                        }
                        if let delay = model.delayP99Ms {
                            activityCell(
                                "Delay p99",
                                value: String(format: "%.0f ms", delay),
                                note: model.delayMaxMs.map { String(format: "max %.0f ms", $0) },
                                samples: model.delayHistory,
                                floorMax: 20
                            )
                        }
                    }
                }
            }
        }
    }

    private func activityCell(_ label: String, value: String, note: String?, samples: [Double], floorMax: Double) -> some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            OCStat(label, value: value, note: note, inCard: true)
            OpenClawGatewaySparkline(samples: samples, floorMax: floorMax)
                .frame(height: dp(22))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Gateway host

    @ViewBuilder
    private var hostSection: some View {
        if let host = model.gatewayHost {
            OCSection("Gateway host") {
                if let uptime = host.uptimeMs {
                    HStack(spacing: dp(6)) {
                        OCDot(.ok)
                        Text("Up \(OpenClawGatewayText.span(seconds: uptime / 1000))")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel)
                    }
                }
            } content: {
                OCCard(spacing: 12) {
                    if wide {
                        HStack(alignment: .top, spacing: dp(16)) {
                            hostIdentity(host)
                            hostFigures(host)
                        }
                    } else {
                        hostIdentity(host)
                        hostFigures(host)
                    }
                }
            }
        }
    }

    private func hostIdentity(_ host: OpenClawGatewayControlModel.GatewayHost) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(host.machineName ?? host.hostname ?? hostName)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            if let line = [host.osLabel, host.arch].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                Text(line).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }
            if let node = host.nodeVersion {
                Text("Node \(node)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            }
            if let name = host.hostname, name != host.machineName {
                Text(name).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
            }
            if let address = host.lanAddress {
                Text(address).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
            }
        }
        .frame(maxWidth: wide ? dp(170) : .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func hostFigures(_ host: OpenClawGatewayControlModel.GatewayHost) -> some View {
        HStack(alignment: .top, spacing: dp(12)) {
            if let stats = host.stats {
                if let load = stats.load {
                    hostFigure("CPU", value: String(format: "%.1f", load), unit: "load", fraction: stats.loadFraction,
                               detail: stats.cpuCount > 0 ? (stats.cpuCount == 1 ? "1 core" : "\(stats.cpuCount) cores") : nil)
                } else if stats.cpuCount > 0 {
                    hostFigure("CPU", value: "\(stats.cpuCount)", unit: stats.cpuCount == 1 ? "core" : "cores", fraction: nil, detail: nil)
                }
                if let share = stats.memoryFraction {
                    hostFigure(
                        "Memory", value: "\(SafeInt.clamped((share * 100).rounded(), min: 0, max: 100))%", unit: "used", fraction: share,
                        detail: "\(OpenClawGatewayText.bytes(stats.memoryFree)) of \(OpenClawGatewayText.bytes(stats.memoryTotal)) free"
                    )
                }
            }
            ForEach(Array(host.disks.prefix(2).enumerated()), id: \.offset) { _, disk in
                let share = disk.total > 0 && disk.total.isFinite && disk.available.isFinite
                    ? max(0, min(1, 1 - disk.available / disk.total))
                    : 0
                hostFigure(
                    disk.path.map { "Disk \($0)" } ?? "Disk", value: "\(SafeInt.clamped((share * 100).rounded(), min: 0, max: 100))%", unit: "used", fraction: share,
                    detail: "\(OpenClawGatewayText.bytes(disk.available)) of \(OpenClawGatewayText.bytes(disk.total)) free"
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hostFigure(_ label: String, value: String, unit: String, fraction: Double?, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCLabel(label)
            HStack(alignment: .firstTextBaseline, spacing: dp(2)) {
                Text(value).font(Font.hq(.headline)).monospacedDigit().foregroundStyle(Color.hqLabel)
                Text(unit).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
            }
            if let fraction {
                OpenClawGatewayBar(fraction: fraction, tone: fraction >= 0.92 ? .bad : (fraction >= 0.75 ? .warn : .ok))
            }
            if let detail {
                Text(detail).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Warnings

    @ViewBuilder
    private var warningsSection: some View {
        if !model.statusWarnings.isEmpty || !model.degradedPlugins.isEmpty {
            OpenClawGatewaySection("Warnings", hint: "Startup and runtime warnings, degraded plugins") {
                OCRows {
                    ForEach(model.statusWarnings, id: \.self) { warning in
                        OCRow(warning, subtitle: "Startup warning", leading: {
                            OCRowIcon(systemName: "exclamationmark.triangle", tone: .warn)
                        })
                    }
                    ForEach(model.degradedPlugins, id: \.self) { item in
                        OCRow(item, subtitle: "Degraded plugin", leading: {
                            OCRowIcon(systemName: "powerplug", tone: .warn)
                        })
                    }
                }
            }
        }
    }

    // MARK: Provider usage windows

    @ViewBuilder
    private var usageSection: some View {
        if model.usageRefreshing || !model.providerWindows.isEmpty {
            OCSection("Provider usage windows") {
                OCRows {
                    if model.usageRefreshing {
                        HStack(spacing: dp(8)) {
                            ProgressView().controlSize(.small)
                            Text("Refreshing provider quota windows…").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(10))
                    }
                    ForEach(model.providerWindows) { provider in
                        if provider.windows.isEmpty || provider.error != nil {
                            OCRow(providerTitle(provider), subtitle: provider.error ?? "No usage windows reported.",
                                  titleTone: provider.error == nil ? nil : .bad)
                        }
                        ForEach(provider.windows) { window in
                            usageWindow(provider, window)
                        }
                    }
                }
            }
        }
    }

    private func providerTitle(_ provider: OpenClawProviderQuota) -> String {
        provider.plan.map { "\(provider.displayName) · \($0)" } ?? provider.displayName
    }

    private func usageWindow(_ provider: OpenClawProviderQuota,
                             _ window: OpenClawProviderQuotaWindow) -> some View {
        let used = min(100, max(0, window.usedPercent))
        return VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline) {
                Text(providerTitle(provider)).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                Spacer(minLength: dp(8))
                Text(String(format: "%.0f%%", window.usedPercent))
                    .font(OCLook.mono)
                    .foregroundStyle(window.usedPercent >= 90 ? Color.hqRed : Color.hqLabel)
            }
            OpenClawGatewayBar(fraction: used / 100, tone: used >= 90 ? .bad : (used >= 75 ? .warn : .neutral))
            Text(window.resetAt.map { "\(window.label) · Resets \($0.formatted(date: .abbreviated, time: .shortened))" } ?? window.label)
                .font(Font.hq(.caption))
                .foregroundStyle(Color.hqLabel2)
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .accessibilityElement(children: .combine)
    }

    // MARK: Channel summary

    @ViewBuilder
    private var channelSection: some View {
        if !model.channelSummary.isEmpty {
            OCSection("Channel summary") {
                OCRows {
                    ForEach(model.channelSummary, id: \.self) { line in
                        OCRow(line, leading: { OCDot(.neutral) })
                    }
                }
            }
        }
    }
}

/// The four ping figures, the latest ping with its line chart, and the Live switch.
private struct OpenClawPingBlock: View {
    @Bindable var model: OpenClawGatewayControlModel

    var body: some View {
        let stats = model.latencyStats
        VStack(alignment: .leading, spacing: dp(10)) {
            if let stats {
                HStack(alignment: .top, spacing: dp(8)) {
                    figure("Avg ping", stats.avgMs)
                    figure("p50", stats.p50Ms)
                    figure("p95", stats.p95Ms)
                    figure("p99", stats.p99Ms)
                }
                if model.latencySamplesMs.count > 1 {
                    OpenClawGatewaySparkline(samples: model.latencySamplesMs, floorMax: 100)
                        .frame(height: dp(44))
                }
                OCHint(String(format: "Latest ping %.1f ms", stats.latestMs) + " · \(model.latencySamplesMs.count)/\(OpenClawGatewayControlModel.pingSampleLimit) samples")
            } else {
                Text("Latency").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                OCHint("Check once or turn on Live to measure every 2 seconds while this page is open.")
            }
            if let error = model.pingError { OCNotice(error, tone: .bad) }
            HStack(spacing: dp(8)) {
                Button {
                    Task { await model.pingLatencyOnce() }
                } label: {
                    Label(model.pingInProgress ? "Pinging…" : "Ping once", systemImage: "waveform.path.ecg")
                }
                .ocButton()
                .disabled(model.pingInProgress)
                .accessibilityIdentifier("openclaw.status.ping")
                Spacer(minLength: 0)
                Toggle("Live", isOn: $model.pingMonitorActive)
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel)
                    .fixedSize()
                    .ocSwitch()
                    .accessibilityLabel("Live latency monitoring")
                    .accessibilityIdentifier("openclaw.status.ping.live")
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(14))
    }

    private func figure(_ label: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(label).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: dp(2)) {
                Text(value.map { String(format: "%.1f", $0) } ?? "—")
                    .font(Font.hq(.headline))
                    .monospacedDigit()
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if value != nil {
                    Text("ms").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
