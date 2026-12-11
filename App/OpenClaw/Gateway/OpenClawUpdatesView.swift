// [openclaw-look] The Updates view, shared by Devices & Status and About & Updates: the current build, the update
// status with its three buttons, the latest update attempt (phases, steps, the four checks), the update policy and
// the recent runs. It draws sections only; the page around it owns the scroll view, the head and the notices.

import SwiftUI
import UIKit

struct OpenClawUpdatesView: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var commitsOpen = false
    @State private var stepsOpen = false
    @State private var detailsOpen = false

    private typealias Run = OpenClawGatewayControlModel.UpdateRunDetail
    private var wide: Bool { sizeClass == .regular }

    /// The web page's phase order.
    private static let phases = ["requested", "staging", "validating", "repairing", "activating", "restarting", "verifying", "finished"]
    private static let channels: [(title: String, value: String)] = [
        ("Stable", "stable"), ("Extended stable", "extended-stable"), ("Beta", "beta"), ("Dev", "dev"),
    ]

    var body: some View {
        // One container, so the sheet and the dialog below are attached once (a Group would attach them to every section).
        VStack(alignment: .leading, spacing: dp(16)) {
            if !model.isAdmin {
                OCNotice("Gateway updates require operator.admin scope.", systemImage: "lock.shield")
            } else if wide {
                HStack(alignment: .top, spacing: dp(20)) {
                    VStack(alignment: .leading, spacing: dp(16)) { buildSection; statusSection; policySection; troubleshoot }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: dp(16)) { attemptSection; runsSection }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                buildSection
                statusSection
                attemptSection
                policySection
                runsSection
                troubleshoot
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(item: $model.updateReportPreview) { _ in
            OpenClawUpdateReportSheet(model: model)
        }
        .confirmationDialog("Install OpenClaw update now?", isPresented: $model.confirmRunUpdate, titleVisibility: .visible) {
            Button("Install & Restart Gateway", role: .destructive) {
                Task { await model.runUpdate() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The gateway will restart briefly during installation and reconnect automatically.")
        }
    }

    // MARK: Current build

    private var buildSection: some View {
        OCSection("Current build") {
            OCRows {
                OCRow("Gateway version", value: model.currentVersion.nilIfEmpty ?? model.runtimeVersion.nilIfEmpty ?? "—", monoValue: true)
                if let kind = model.installKind {
                    OCRow("Install type", value: kind == "git" ? "Git checkout" : kind)
                }
            }
        }
    }

    // MARK: Update status

    private var statusSection: some View {
        OCSection("Update status") {
            OCRows {
                OCRow("Status", trailing: {
                    if model.updateAvailable {
                        OCChip(["Update available", model.latestVersion].compactMap { $0 }.joined(separator: " "), tone: .warn, dot: true)
                    } else {
                        OCChip("Up to date", tone: .ok, dot: true)
                    }
                })
                if model.campaignState != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        OCRow("Automatic update", value: campaignLine(now: context.date))
                    }
                }
                if let behind = model.commitsBehind, behind > 0 {
                    commitsRow(behind: behind)
                }
                if let git = model.gitStatusSummary {
                    OCRow("Checkout", value: git, monoValue: true)
                }
                actionsRow
            }
        }
    }

    private func campaignLine(now: Date) -> String {
        let left = model.campaignApplyAtMs.map { max(0, Int(Double($0) / 1000 - now.timeIntervalSince1970)) }
        let time = left.map { OpenClawGatewayText.span(seconds: $0) }
        switch model.campaignState {
        case "countdown": return time.map { "Updating in \($0)" } ?? "Update scheduled"
        case "waiting-for-idle": return time.map { "Waiting for active work · forced update in \($0)" } ?? "Waiting for active work"
        case "held": return time.map { "Update held · resumes in \($0)" } ?? "Update held"
        case "applying": return "Applying update…"
        default: return model.campaignState ?? "—"
        }
    }

    private func commitsRow(behind: Int) -> some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text("Commits").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                Spacer(minLength: dp(8))
                Text([model.gitUpstreamRef, "\(behind) behind tracked upstream"].compactMap { $0 }.joined(separator: " · "))
                    .font(OCLook.rowNote)
                    .foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.trailing)
            }
            if !model.updateCommits.isEmpty {
                OpenClawGatewayDisclosure(title: commitsOpen ? "Hide commits" : "Show commits", isOpen: $commitsOpen)
                if commitsOpen {
                    ForEach(model.updateCommits.prefix(8)) { commit in
                        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                            Text(String(commit.sha.prefix(7)))
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .foregroundStyle(OCColor.accentText)
                            Text(commit.subject)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actionsRow: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text("Update now").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                Text("Install the available update and restart the Gateway.")
                    .font(OCLook.rowNote)
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if wide {
                HStack(spacing: dp(8)) { actionButtons(fullWidth: false) }
            } else {
                VStack(spacing: dp(8)) { actionButtons(fullWidth: true) }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func actionButtons(fullWidth: Bool) -> some View {
        if model.updateAvailable {
            Button(model.busy ? "Updating…" : "Update now") { model.confirmRunUpdate = true }
                .ocButton(.primary, fullWidth: fullWidth)
                .disabled(model.busy)
                .accessibilityIdentifier("openclaw.updates.run")
        }
        Button("Hold 1 h") { Task { await model.holdUpdate() } }
            .ocButton(fullWidth: fullWidth)
            .disabled(model.busy || !model.hasDeferrableCampaign)
            .accessibilityIdentifier("openclaw.updates.hold")
        Button("Check for updates") { Task { await model.loadUpdates(refreshCheckout: true) } }
            .ocButton(fullWidth: fullWidth)
            .disabled(model.busy)
            .accessibilityIdentifier("openclaw.updates.check")
    }

    // MARK: Latest update attempt

    private static func failed(_ status: String) -> Bool { status == "failed" || status == "error" }

    private func tone(_ status: String) -> OCTone {
        switch status {
        case "succeeded", "ok", "completed": .ok
        case "failed", "error": .bad
        case "running", "in_progress": .accent
        default: .neutral
        }
    }

    private func headline(_ run: Run) -> String {
        switch run.status {
        case "succeeded", "ok": "Update installed"
        case "failed", "error": run.reason.map { "OpenClaw update failed: \($0)" } ?? "OpenClaw update failed"
        case "running": "Update in progress"
        case "skipped": "Update skipped"
        default: "Update \(run.status)"
        }
    }

    private func attemptLine(_ run: Run, done: Int) -> String {
        var parts = ["\(done) of \(Self.phases.count) phases complete"]
        if let version = run.targetVersion { parts.append(version) }
        if let started = run.startedAtMs { parts.append(OpenClawGatewayText.ago(ms: started)) }
        return parts.joined(separator: " · ")
    }

    /// How many of the phases are behind the run.
    private func phasesDone(_ run: Run) -> Int {
        if run.status == "succeeded" || run.status == "ok" { return Self.phases.count }
        guard let phase = run.phase, let index = Self.phases.firstIndex(of: phase) else { return 0 }
        return index
    }

    @ViewBuilder
    private var attemptSection: some View {
        if let run = model.latestRun {
            let done = phasesDone(run)
            OCSection("Latest update attempt") {
                OCCard(spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                        OCDot(tone(run.status))
                        Text(headline(run))
                            .font(Font.hq(.subheadline, weight: .semibold))
                            .foregroundStyle(Color.hqLabel)
                        Spacer(minLength: 0)
                    }
                    Text(attemptLine(run, done: done))
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                    phaseGrid(run, done: done)
                    checks(run)
                    if Self.failed(run.status) { failureBox(run, done: done) }
                    recovery(run)
                }
                if !run.steps.isEmpty {
                    OCFold("Installation steps", summary: "\(run.steps.count)", isOpen: $stepsOpen) {
                        OCRows {
                            ForEach(run.steps) { step in
                                OCRow(step.name, trailing: {
                                    OCChip(Self.stepLabel(step.status), tone: tone(step.status))
                                })
                            }
                        }
                    }
                    let detailed = run.steps.filter { $0.detail != nil }
                    if !detailed.isEmpty {
                        OCFold("Step details", summary: "\(detailed.count)", isOpen: $detailsOpen) {
                            VStack(alignment: .leading, spacing: dp(8)) {
                                ForEach(detailed) { step in
                                    OCLabel(step.name)
                                    OCCode(step.detail ?? "")
                                }
                            }
                            .padding(dp(12))
                        }
                    }
                }
            }
        }
    }

    private static func stepLabel(_ status: String) -> String {
        switch status {
        case "completed": "Complete"
        case "in_progress": "In progress"
        case "pending": "Pending"
        case "failed": "Failed"
        case "skipped": "Skipped"
        default: status
        }
    }

    private func phaseGrid(_ run: Run, done: Int) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(12), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                  alignment: .leading, spacing: dp(6)) {
            ForEach(Array(Self.phases.enumerated()), id: \.offset) { index, phase in
                let current = index == done && done < Self.phases.count
                let phaseTone: OCTone = index < done ? .ok : (current ? (Self.failed(run.status) ? .bad : .accent) : .neutral)
                HStack(spacing: dp(6)) {
                    OCDot(phaseTone)
                    Text(phase.prefix(1).uppercased() + phase.dropFirst())
                        .font(Font.hq(.caption))
                        .foregroundStyle(index <= done ? Color.hqLabel : Color.hqLabel2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(index < done ? "Complete" : (current ? (Self.failed(run.status) ? "Failed" : "In progress") : "Pending"))
            }
        }
    }

    /// The web page's four checks: Service, Version, Plugins, Channels.
    private func checkStates(_ run: Run) -> [(name: String, state: Bool?)] {
        let finished = run.status == "succeeded" || run.status == "ok"
        let version: Bool? = finished ? true : (Self.failed(run.status) ? false : nil)
        return [("Service", run.serviceRunning), ("Version", version), ("Plugins", run.pluginsOk), ("Channels", run.channelsReady)]
    }

    private func checks(_ run: Run) -> some View {
        OCChipFlow {
            ForEach(checkStates(run), id: \.name) { check in
                let word = check.state.map { $0 ? "Passed" : "Failed" } ?? (run.status == "running" ? "Pending" : "Not verified")
                let checkTone: OCTone = check.state == true ? .ok : (check.state == false ? .bad : .neutral)
                OCChip("\(check.name): \(word)", tone: checkTone)
            }
        }
    }

    private func failureBox(_ run: Run, done: Int) -> some View {
        let failedSteps = run.steps.filter { $0.status == "failed" }.map(\.name)
        let failingCheck = checkStates(run).first { $0.state == false }?.name
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        return VStack(alignment: .leading, spacing: dp(4)) {
            failureLine("Phases", "\(done) of \(Self.phases.count) complete")
            if !failedSteps.isEmpty { failureLine("Failed", failedSteps.joined(separator: ", ")) }
            if let failingCheck { failureLine("Failing check", failingCheck) }
            if let reason = run.reason {
                Text(reason)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.hqRed.opacity(0.08), in: shape)
        .overlay { shape.strokeBorder(Color.hqRed.opacity(0.56), lineWidth: HQShape.hairline) }
    }

    private func failureLine(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
            Text(name).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            Text(value)
                .font(Font.hq(.caption, weight: .medium))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func recovery(_ run: Run) -> some View {
        HStack(spacing: dp(8)) {
            Button("Check status") { Task { await model.loadUpdates(refreshCheckout: false) } }
                .ocButton()
                .disabled(model.busy)
            // `update.report` takes the run id as its attempt id and only accepts the newest failed run.
            if Self.failed(run.status) {
                Button("Report update failure…") { Task { await model.previewUpdateReport(attemptId: run.id) } }
                    .ocButton(.outline)
                    .disabled(model.busy)
                    .accessibilityIdentifier("openclaw.updates.report")
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: Update policy

    private var policySection: some View {
        OCSection("Update policy", trailing: {
            Button("Save") { Task { await model.saveUpdatePolicy() } }
                .ocButton(.primary)
                .disabled(model.busy)
                .accessibilityIdentifier("openclaw.updates.policy.save")
        }, content: {
            OCRows {
                VStack(alignment: .leading, spacing: dp(8)) {
                    Text("Release channel").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    ViewThatFits(in: .horizontal) {
                        OCSeg("Release channel", options: Self.channels, selection: $model.updateChannel)
                        Menu {
                            ForEach(Self.channels, id: \.value) { channel in
                                Button {
                                    model.updateChannel = channel.value
                                } label: {
                                    if model.updateChannel == channel.value {
                                        Label(channel.title, systemImage: "checkmark")
                                    } else {
                                        Text(channel.title)
                                    }
                                }
                            }
                        } label: {
                            OCMenuLabel(text: Self.channels.first { $0.value == model.updateChannel }?.title ?? model.updateChannel)
                        }
                        .accessibilityLabel("Release channel")
                    }
                    if model.updateChannel == "extended-stable" {
                        OCHint("Extended stable reports available releases but never installs them automatically.")
                    }
                }
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(12))
                .frame(maxWidth: .infinity, alignment: .leading)
                OCToggleRow("Check for updates",
                            subtitle: "Periodically check for new versions and show update notices.",
                            isOn: $model.updateCheckOnStart)
                OCToggleRow("Automatic updates",
                            subtitle: "Schedule available updates automatically. Dev auto-updates apply to git checkouts.",
                            isOn: $model.updateAutoEnabled)
            }
        })
    }

    // MARK: Recent update runs

    @ViewBuilder
    private var runsSection: some View {
        if !model.updateRuns.isEmpty {
            OCSection("Recent update runs", count: model.updateRuns.count) {
                OCRows {
                    ForEach(Array(model.updateRuns.enumerated()), id: \.element.id) { index, run in
                        let note = [run.startedAtMs.map { OpenClawGatewayText.stamp(ms: $0) }, run.mode, run.summary]
                            .compactMap { $0 }.joined(separator: " · ")
                        OCRow("\(run.targetVersion ?? OpenClawGatewayText.shortId(run.id)) · \(run.status)",
                              subtitle: note.nilIfEmpty,
                              leading: { OCDot(tone(run.status)) },
                              trailing: {
                                  // Only the newest failed run can be reported.
                                  if index == 0 && Self.failed(run.status) {
                                      Button("Report…") { Task { await model.previewUpdateReport(attemptId: run.id) } }
                                          .ocButton(.ghost)
                                          .disabled(model.busy)
                                  }
                              })
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var troubleshoot: some View {
        if let url = URL(string: "https://docs.openclaw.ai/install/update-troubleshooting") {
            Link(destination: url) {
                Label("Troubleshoot updates", systemImage: "arrow.up.right.square")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(OCColor.accentText)
            }
        }
    }
}
