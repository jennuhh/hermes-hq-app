// Supporting sheets for OpenClaw Gateway Control:
// 1. Pair Another Device QR Setup sheet (access-level bootstrapProfile picker, joinUrl, live countdown, setupStatus poll)
// 2. Device Tokens & Details sheet (per-role Rotate with self-rotation A4 safety, Revoke, Rename)
// 3. Node Detail sheet (`node.describe`, `node.rename`, hostStats, caps & commands)
// 4. Update Run Detail & Failure Report 2-step preview/submit sheet (`update.runs.get`, `update.report`)

import SwiftUI
import UIKit

struct OpenClawSetupCodeSheet: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.dismiss) private var dismiss

    @State private var now = Date()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Access Level", selection: $model.setupProfile) {
                        ForEach(OpenClawDevicesUpdatesSupport.SetupProfile.allCases) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    if let warning = model.setupProfile.warning {
                        Text(warning)
                            .font(Font.hq(.caption))
                            .foregroundStyle(model.setupProfile == .fullAdmin ? Color.hqOrange : Color.hqLabel2)
                    }
                    Toggle("Prefer Remote URL", isOn: $model.setupPreferRemoteUrl)
                    Button(model.busy ? "Generating…" : (model.generatedSetupCode == nil ? "Generate Setup Code" : "Regenerate Setup Code")) {
                        Task { await model.generateSetupCode() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy || !model.isAdmin)
                } header: {
                    HQSectionLabel { Text("Bootstrap Access Profile") }
                }

                if let status = model.setupStatus {
                    if status.completed {
                        Section {
                            Label(
                                "Paired \(status.displayName ?? status.deviceId ?? "new device")!",
                                systemImage: "checkmark.circle.fill"
                            )
                            .font(Font.hq(.subheadline).weight(.semibold))
                            .foregroundStyle(Color.hqGreen)
                        }
                    } else if status.deliveryUncertain {
                        Section {
                            Label(
                                "Setup handoff status is uncertain; check Paired Devices to confirm whether the device joined.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqOrange)
                        }
                    }
                }

                if model.setupAccessDowngraded {
                    Section {
                        Label("Gateway downgraded requested access profile based on server policy.", systemImage: "info.circle")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqOrange)
                    }
                }

                if model.generatedQRImage != nil || model.generatedSetupCode != nil {
                    Section {
                        if let img = model.generatedQRImage {
                            HStack {
                                Spacer()
                                Image(uiImage: img)
                                    .interpolation(.none)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 220, height: 220)
                                    .padding(12)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                                Spacer()
                            }
                        }
                        if let exp = model.setupExpiresAtMs {
                            let rem = max(0, Int((Double(exp) / 1000.0) - now.timeIntervalSince1970))
                            LabeledContent("Expires In", value: rem > 0 ? "\(rem / 60)m \(rem % 60)s" : "Expired")
                        }
                        if let code = model.generatedSetupCode {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Setup Code (masked for shoulder-surfing safety)")
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                                Text(String(code.prefix(12)) + "••••••••" + String(code.suffix(6)))
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel)
                                HStack(spacing: 10) {
                                    Button("Copy Setup Code") {
                                        UIPasteboard.general.string = code
                                        model.noticeMessage = "Copied setup code."
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .font(Font.hq(.caption))

                                    if let join = model.generatedJoinUrl, !join.isEmpty {
                                        Button("Copy Join URL") {
                                            UIPasteboard.general.string = join
                                            model.noticeMessage = "Copied join URL."
                                        }
                                        .buttonStyle(.bordered)
                                        .font(Font.hq(.caption))
                                    }
                                }
                            }
                            if model.setupProfile == .node || model.setupProfile == .voiceNode {
                                let pairArg = model.generatedJoinUrl ?? code
                                Button("Copy Node CLI Command") {
                                    UIPasteboard.general.string = "openclaw node run --pair \"\(pairArg)\""
                                    model.noticeMessage = "Copied node pairing command."
                                }
                                .font(Font.hq(.caption))
                            }
                        }
                    } header: {
                        HQSectionLabel { Text("Pair Device") }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle("Pair Another Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                // Tick countdown & poll `device.pair.setupStatus` while a setupId is active.
                var tick = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { break }
                    now = Date()
                    tick += 1
                    if tick % 3 == 0, model.generatedSetupId != nil, model.setupStatus?.completed != true {
                        await model.pollSetupStatus()
                    }
                }
            }
        }
    }
}

struct OpenClawDeviceDetailSheet: View {
    @Bindable var model: OpenClawGatewayControlModel
    let device: OpenClawGatewayControlModel.PairedDevice
    @Environment(\.dismiss) private var dismiss

    @State private var confirmRotateRole: String?
    @State private var confirmRevokeRole: String?
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Label", value: device.label)
                    if device.isSelf {
                        Label("This Device (current HQ session)", systemImage: "iphone.radiowaves.left.and.right")
                            .font(Font.hq(.caption).weight(.semibold))
                            .foregroundStyle(Color.hqTint)
                    }
                    LabeledContent("Device ID") {
                        Text(device.id)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let platform = device.platform { LabeledContent("Platform", value: platform) }
                    if let ip = device.remoteIp { LabeledContent("Remote IP", value: ip) }
                    LabeledContent("Status", value: device.connected ? "Connected" : "Offline")
                    if model.canPair {
                        Button("Rename Device…") {
                            dismiss()
                            model.renameDraft = device.label
                            model.renamingDevice = device
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Device Info") }
                }

                Section {
                    if device.tokens.isEmpty {
                        Text("No device tokens reported.")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(device.tokens) { tok in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(tok.role)
                                        .font(Font.hq(.subheadline).weight(.semibold))
                                        .foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    Text(tok.isRevoked ? "Revoked" : "Active")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(tok.isRevoked ? Color.hqRed : Color.hqGreen)
                                }
                                if !tok.scopes.isEmpty {
                                    Text("Scopes: \(tok.scopes.joined(separator: ", "))")
                                        .font(Font.hqSystem(.caption2, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                if model.canPair && !tok.isRevoked {
                                    HStack(spacing: 10) {
                                        Button("Rotate Token") { confirmRotateRole = tok.role }
                                            .buttonStyle(.bordered)
                                            .font(Font.hq(.caption))
                                            .disabled(model.busy)

                                        if !(device.isSelf && tok.role == "operator") {
                                            Button("Revoke", role: .destructive) { confirmRevokeRole = tok.role }
                                                .buttonStyle(.bordered)
                                                .font(Font.hq(.caption))
                                                .disabled(model.busy)
                                        }
                                    }
                                    if device.isSelf && tok.role == "operator" {
                                        Text("Rotating your own operator token automatically updates Keychain and reconnects. Revoking your own active operator token is disabled here to prevent lockout.")
                                            .font(Font.hq(.caption2))
                                            .foregroundStyle(Color.hqLabel3)
                                    }
                                }
                            }
                            .padding(.vertical, 3)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Device Tokens (\(device.tokens.count))") }
                }

                if model.canPair && !device.isSelf {
                    Section {
                        Button("Remove Paired Device", role: .destructive) {
                            confirmRemove = true
                        }
                        .disabled(model.busy)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle(device.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog(
                "Rotate \(confirmRotateRole ?? "operator") token for \(device.label)?",
                isPresented: Binding(get: { confirmRotateRole != nil }, set: { if !$0 { confirmRotateRole = nil } }),
                titleVisibility: .visible
            ) {
                if let role = confirmRotateRole {
                    Button("Rotate Token", role: .destructive) {
                        confirmRotateRole = nil
                        Task { await model.rotateDeviceToken(device, role: role) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if device.isSelf && confirmRotateRole == "operator" {
                    Text("The gateway will briefly disconnect this session and reconnect with the newly saved token.")
                } else {
                    Text("The previous token for this role will be invalidated immediately.")
                }
            }
            .confirmationDialog(
                "Revoke \(confirmRevokeRole ?? "") token for \(device.label)?",
                isPresented: Binding(get: { confirmRevokeRole != nil }, set: { if !$0 { confirmRevokeRole = nil } }),
                titleVisibility: .visible
            ) {
                if let role = confirmRevokeRole {
                    Button("Revoke Token", role: .destructive) {
                        confirmRevokeRole = nil
                        Task { await model.revokeDeviceToken(device, role: role) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Remove paired device \(device.label)?",
                isPresented: $confirmRemove,
                titleVisibility: .visible
            ) {
                Button("Remove Device", role: .destructive) {
                    Task {
                        await model.removeDevice(device)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct OpenClawNodeDetailSheet: View {
    @Bindable var model: OpenClawGatewayControlModel
    let node: OpenClawGatewayControlModel.NodeRow
    @Environment(\.dismiss) private var dismiss

    @State private var describedJSON: String?
    @State private var renameDraft = ""
    @State private var confirmRemove = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Name", value: node.name)
                    LabeledContent("Node ID", value: node.id)
                    LabeledContent("Platform", value: node.platform)
                    if let v = node.version { LabeledContent("Version", value: v) }
                    LabeledContent("Status", value: node.connected ? "Connected" : "Offline")
                    if let stats = node.hostStatsSummary {
                        LabeledContent("Host Stats", value: stats)
                    }
                    if let slots = node.workerSlotsSummary {
                        LabeledContent("Worker Slots", value: slots)
                    }
                } header: {
                    HQSectionLabel { Text("Node Info") }
                }

                if model.canPair {
                    Section {
                        TextField("Display Name", text: $renameDraft)
                        Button("Save Node Name") {
                            let next = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !next.isEmpty else { return }
                            Task { await model.renameNode(node, to: next) }
                        }
                        .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                    } header: {
                        HQSectionLabel { Text("Rename Node") }
                    }
                }

                if !node.caps.isEmpty {
                    Section {
                        Text(node.caps.joined(separator: ", "))
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                    } header: {
                        HQSectionLabel { Text("Capabilities (\(node.caps.count))") }
                    }
                }

                if !node.commands.isEmpty {
                    Section {
                        Text(node.commands.joined(separator: ", "))
                            .font(Font.hqSystem(.caption, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                    } header: {
                        HQSectionLabel { Text("Commands (\(node.commands.count))") }
                    }
                }

                if let desc = describedJSON {
                    Section {
                        Text(desc)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .foregroundStyle(Color.hqLabel2)
                            .textSelection(.enabled)
                    } header: {
                        HQSectionLabel { Text("node.describe") }
                    }
                }

                if model.canPair {
                    Section {
                        Button("Remove Node", role: .destructive) { confirmRemove = true }
                            .disabled(model.busy)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle(node.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                renameDraft = node.name
                describedJSON = await model.describeNode(node.id)
            }
            .confirmationDialog("Remove node \(node.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove Node", role: .destructive) {
                    Task {
                        await model.removeNode(node)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
}

struct OpenClawUpdateReportSheet: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let preview = model.updateReportPreview {
                    Section {
                        LabeledContent("Attempt ID", value: preview.attemptId)
                        LabeledContent("Title", value: preview.title)
                    } header: {
                        HQSectionLabel { Text("Sanitized Report Preview") }
                    }
                    Section {
                        Text(preview.body)
                            .font(Font.hqSystem(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    } header: {
                        HQSectionLabel { Text("Report Body") }
                    }
                    Section {
                        Button(model.busy ? "Submitting…" : "Submit Failure Report") {
                            Task {
                                await model.submitUpdateReport(preview)
                                dismiss()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle("Report Update Failure")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }
}
