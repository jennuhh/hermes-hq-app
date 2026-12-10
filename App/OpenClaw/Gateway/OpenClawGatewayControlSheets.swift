// Supporting sheets for OpenClaw Gateway Control, drawn with the look kit (OpenClawLookKit.swift):
// 1. Pair a device (setup type as four cards, Prefer remote URL, the QR + masked code + countdown in one card, the copy
//    buttons, the main button pinned at the bottom; `device.pair.setupStatus` poll)
// 2. Device details: one sheet for a device and its matching node (Device info, Tokens with per-role Rotate and
//    Revoke and the self-rotation safety, Capabilities, Commands, `node.describe`, Edit alias, Remove…)
// 3. Update Failure Report 2-step preview/submit sheet (`update.report`), unchanged

import SwiftUI
import UIKit

struct OpenClawSetupCodeSheet: View {
    @Bindable var model: OpenClawGatewayControlModel
    @Environment(\.dismiss) private var dismiss

    @State private var now = Date()
    @State private var copied: String?

    private typealias Profile = OpenClawDevicesUpdatesSupport.SetupProfile

    private var remaining: Int? {
        model.setupExpiresAtMs.map { max(0, Int((Double($0) / 1000.0) - now.timeIntervalSince1970)) }
    }

    var body: some View {
        NavigationStack {
            OCPage(maxWidth: 620) {
                OCHint("Create a secure setup for a mobile app or node host.")
                setupType
                OCRows {
                    OCToggleRow("Prefer remote URL", isOn: $model.setupPreferRemoteUrl)
                }
                statusNotices
                if model.generatedQRImage != nil || model.generatedSetupCode != nil {
                    codeCard
                }
                if model.setupAccessDowngraded {
                    OCNotice("The Gateway lowered the requested access to match its policy.", tone: .warn, systemImage: "shield")
                }
                if let copied { OCNotice(copied, tone: .ok) }
                copyButtons
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { mainButton }
            .navigationTitle("Pair a device")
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

    // MARK: Setup type

    private var setupType: some View {
        OCSection("Setup type") {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: dp(8), alignment: .top), GridItem(.flexible(), alignment: .top)], spacing: dp(8)) {
                ForEach(Profile.allCases) { profile in
                    typeCard(profile)
                }
            }
        }
    }

    private func typeTitle(_ profile: Profile) -> String {
        switch profile {
        case .fullAdmin: "Full access (recommended)"
        case .limited: "Limited access"
        case .node: "Node host"
        case .voiceNode: "Voice node"
        }
    }

    private func typeHint(_ profile: Profile) -> String {
        switch profile {
        case .fullAdmin: "Device capabilities plus complete Gateway controls, including settings and upgrades."
        case .limited: "Device capabilities, chat, and approvals without administrative controls."
        case .node: "Connect a computer as a command and capability host."
        case .voiceNode: "Pair a voice-only companion."
        }
    }

    private func typeCard(_ profile: Profile) -> some View {
        let chosen = model.setupProfile == profile
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        return Button {
            guard model.setupProfile != profile else { return }
            Haptics.play(.selection)
            model.setupProfile = profile
        } label: {
            VStack(alignment: .leading, spacing: dp(4)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                    Text(typeTitle(profile))
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .multilineTextAlignment(.leading)
                    if profile == .voiceNode { OCChip("HQ", mono: true) }
                }
                Text(typeHint(profile))
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(dp(12))
            .frame(maxWidth: .infinity, minHeight: dp(96), alignment: .topLeading)
            .ocCardBack(.control, fill: chosen ? OCColor.accent.opacity(0.12) : nil)
            .overlay { if chosen { shape.strokeBorder(OCColor.accent, lineWidth: dp(1.5)) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("openclaw.pair.type.\(profile.rawValue)")
    }

    // MARK: Notices

    @ViewBuilder
    private var statusNotices: some View {
        if let status = model.setupStatus {
            if status.completed {
                OCNotice("Paired \(status.displayName ?? status.deviceId ?? "new device").", tone: .ok)
            } else if status.deliveryUncertain {
                OCNotice("Setup handoff status is uncertain; check Paired devices to confirm whether the device joined.", tone: .warn)
            }
        }
        if model.generatedSetupCode != nil, remaining == 0 {
            OCNotice("This setup link has expired. Create a new one.", tone: .warn)
        }
    }

    // MARK: QR, code and countdown in one card

    private var codeCard: some View {
        OCCard {
            HStack(alignment: .top, spacing: dp(14)) {
                if let image = model.generatedQRImage {
                    Image(uiImage: image)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: dp(112), height: dp(112))
                        .padding(dp(8))
                        .background(Color.white, in: RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous))
                        .accessibilityLabel("OpenClaw mobile pairing QR code")
                }
                VStack(alignment: .leading, spacing: dp(6)) {
                    OCLabel("Setup code")
                    if let code = model.generatedSetupCode {
                        Text(String(code.prefix(12)) + "••••••••" + String(code.suffix(6)))
                            .font(OCLook.mono)
                            .foregroundStyle(Color.hqLabel)
                            .fixedSize(horizontal: false, vertical: true)
                        OCHint("Masked so nobody can read it over your shoulder.")
                    } else {
                        OCHint("QR only. Scan it with the app.")
                    }
                    if let remaining {
                        Label(
                            remaining > 0 ? "Expires in \(remaining / 60):\(String(format: "%02d", remaining % 60))" : "Expired",
                            systemImage: "clock"
                        )
                        .font(Font.hq(.footnote))
                        .foregroundStyle(remaining > 0 ? Color.hqOrange : Color.hqRed)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Copy buttons

    @ViewBuilder
    private var copyButtons: some View {
        if let code = model.generatedSetupCode {
            HStack(spacing: dp(8)) {
                Button {
                    UIPasteboard.general.string = code
                    model.noticeMessage = "Copied setup code."
                    copied = "Copied setup code."
                } label: {
                    Label("Copy setup code", systemImage: "doc.on.doc")
                }
                .ocButton(fullWidth: true)

                if let join = model.generatedJoinUrl, !join.isEmpty {
                    Button {
                        UIPasteboard.general.string = join
                        model.noticeMessage = "Copied join URL."
                        copied = "Copied join URL."
                    } label: {
                        Label("Copy join URL", systemImage: "link")
                    }
                    .ocButton(fullWidth: true)
                }
            }
            if model.setupProfile == .node || model.setupProfile == .voiceNode {
                let pairArg = model.generatedJoinUrl ?? code
                Button {
                    UIPasteboard.general.string = "openclaw node run --pair \"\(pairArg)\""
                    model.noticeMessage = "Copied node pairing command."
                    copied = "Copied node pairing command."
                } label: {
                    Label("Copy node CLI command", systemImage: "terminal")
                }
                .ocButton(fullWidth: true)
            }
        }
    }

    // MARK: The main button, pinned at the bottom

    private var mainButton: some View {
        Button(model.busy ? "Creating a secure setup code…" : (model.generatedSetupCode == nil ? "Create setup code" : "New code")) {
            copied = nil
            Task { await model.generateSetupCode() }
        }
        .ocButton(.primary, fullWidth: true)
        .disabled(model.busy || !model.isAdmin)
        .accessibilityIdentifier("openclaw.pair.create")
        .frame(maxWidth: 620)
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity)
        .background(OCColor.page)
    }
}

/// One machine in full: its pairing record and its node together (either may be missing).
struct OpenClawDeviceDetailsSheet: View {
    @Bindable var model: OpenClawGatewayControlModel
    let entry: OpenClawGatewayControlModel.DeviceEntry
    @Environment(\.dismiss) private var dismiss

    @State private var confirmRotateRole: String?
    @State private var confirmRevokeRole: String?
    @State private var confirmRemove = false
    @State private var describedJSON: String?
    @State private var width: CGFloat = 0
    @State private var aliasOpen = false
    @State private var aliasDraft = ""

    /// The row as the list has it now (a rotate or a rename reloads the list under the sheet).
    private var live: OpenClawGatewayControlModel.DeviceEntry { model.entry(id: entry.id) ?? entry }
    private var device: OpenClawGatewayControlModel.PairedDevice? { live.device }
    private var node: OpenClawGatewayControlModel.NodeRow? { live.node }
    private var twoColumns: Bool { width > 700 }

    var body: some View {
        NavigationStack {
            OCPage(maxWidth: 1100) {
                OpenClawGatewayBanners(notice: nil, error: model.errorMessage)
                summary
                if twoColumns {
                    HStack(alignment: .top, spacing: dp(20)) {
                        VStack(alignment: .leading, spacing: dp(16)) { infoSection; tokensSection; removeButton }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: dp(16)) { capabilitiesSection; commandsSection; describeSection }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    infoSection
                    tokensSection
                    capabilitiesSection
                    commandsSection
                    describeSection
                    removeButton
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle(live.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.canPair {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Edit alias") { editAlias() }
                            .accessibilityIdentifier("openclaw.devices.details.alias")
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task {
                if node != nil { describedJSON = await model.describeNode(entry.id) }
            }
            // Edit alias opens over this sheet (closing this one first and presenting from the page drops the second
            // sheet on iOS while the first is still going away).
            .sheet(isPresented: $aliasOpen) {
                OpenClawAliasSheet(name: live.name, draft: $aliasDraft, busy: model.busy, error: model.errorMessage) {
                    aliasOpen = false
                } onSave: { name in
                    Task { await saveAlias(name) }
                }
            }
            .confirmationDialog(
                "Rotate \(confirmRotateRole ?? "operator") token for \(live.name)?",
                isPresented: Binding(get: { confirmRotateRole != nil }, set: { if !$0 { confirmRotateRole = nil } }),
                titleVisibility: .visible
            ) {
                if let role = confirmRotateRole, let device {
                    Button("Rotate", role: .destructive) {
                        confirmRotateRole = nil
                        Task { await model.rotateDeviceToken(device, role: role) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                if live.isSelf && confirmRotateRole == "operator" {
                    Text("The gateway will briefly disconnect this session and reconnect with the newly saved token.")
                } else {
                    Text("The previous token for this role will be invalidated immediately.")
                }
            }
            .confirmationDialog(
                "Revoke the \(confirmRevokeRole ?? "") token?",
                isPresented: Binding(get: { confirmRevokeRole != nil }, set: { if !$0 { confirmRevokeRole = nil } }),
                titleVisibility: .visible
            ) {
                if let role = confirmRevokeRole, let device {
                    Button("Revoke", role: .destructive) {
                        confirmRevokeRole = nil
                        Task { await model.revokeDeviceToken(device, role: role) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This token stops working immediately and cannot be restored.")
            }
            .confirmationDialog("Remove \(live.name)?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    let target = live
                    Task {
                        await model.removeEntry(target)
                        dismiss()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This device must pair again before it can reconnect.")
            }
        }
    }

    private func editAlias() {
        aliasDraft = live.device?.label ?? live.node?.name ?? live.name
        model.errorMessage = nil
        aliasOpen = true
    }

    /// The same calls the page's alias sheet makes (`device.pair.rename`, or `node.rename` for a node alone); the
    /// alias sheet closes once the gateway took the new name.
    private func saveAlias(_ name: String) async {
        let target = live
        if let device = target.device {
            await model.renameDevice(device, to: name)
        } else if let node = target.node {
            await model.renameNode(node, to: name)
        } else {
            return
        }
        if model.errorMessage == nil { aliasOpen = false }
    }

    // MARK: Head line

    private var summary: some View {
        OCChipFlow {
            if live.connected {
                OCChip("connected", tone: .ok, dot: true)
            } else {
                OCChip("offline", dot: true)
            }
            if live.isSelf { OCChip("This device", systemImage: "iphone.radiowaves.left.and.right") }
            let facts = ([live.platform, live.modelIdentifier].compactMap { $0 } + live.roles).joined(separator: " · ")
            if !facts.isEmpty {
                Text(facts).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            }
        }
    }

    // MARK: Device info

    private var infoSection: some View {
        OCSection("Device info") {
            OCRows {
                OCRow("Device ID", value: live.id, monoValue: true)
                if let platform = [live.platform, live.version].compactMap({ $0 }).joined(separator: " · ").nilIfEmpty {
                    OCRow("Platform", value: platform, monoValue: true)
                }
                if let ip = live.remoteIp {
                    OCRow("Remote IP", value: ip, monoValue: true)
                }
                if !live.roles.isEmpty {
                    OCRow("Approved access", value: live.roles.joined(separator: ", "))
                }
                OCRow("Status", value: live.connected ? "Connected" : "Offline")
                if let stats = node?.hostStatsSummary {
                    OCRow("Host stats", value: stats)
                }
                if let slots = node?.workerSlotsSummary {
                    OCRow("Worker slots", value: slots)
                }
            }
        }
    }

    // MARK: Tokens

    @ViewBuilder
    private var tokensSection: some View {
        if let device {
            OCSection("Tokens", count: device.tokens.count) {
                if device.tokens.isEmpty {
                    OCCard { OCHint("No device tokens reported.") }
                } else {
                    ForEach(device.tokens) { token in
                        tokenCard(token, device: device)
                    }
                }
            }
        }
    }

    private func tokenAge(_ token: OpenClawDevicesUpdatesSupport.DeviceTokenRow) -> String? {
        guard let since = token.rotatedAtMs ?? token.createdAtMs, since > 0 else { return nil }
        let seconds = Int(Date().timeIntervalSince1970 - Double(since) / 1000)
        return "age \(OpenClawGatewayText.shortSpan(seconds: seconds))"
    }

    private func tokenCard(_ token: OpenClawDevicesUpdatesSupport.DeviceTokenRow,
                           device: OpenClawGatewayControlModel.PairedDevice) -> some View {
        let ownOperator = device.isSelf && token.role == "operator"
        return OCCard(spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(token.role)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                OCChip(token.isRevoked ? "revoked" : "active", tone: token.isRevoked ? .neutral : .ok)
                if let age = tokenAge(token) {
                    Text(age).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                }
                Spacer(minLength: 0)
            }
            if !token.scopes.isEmpty {
                Text(token.scopes.joined(separator: ", "))
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.canPair && !token.isRevoked {
                HStack(spacing: dp(8)) {
                    Button("Rotate") { confirmRotateRole = token.role }
                        .ocButton()
                        .accessibilityLabel("Rotate \(token.role) token")
                    if !ownOperator {
                        Button("Revoke") { confirmRevokeRole = token.role }
                            .ocButton(.danger)
                            .accessibilityLabel("Revoke \(token.role) token")
                    }
                }
                .disabled(model.busy)
                if ownOperator {
                    OCHint("Rotating your own operator token automatically updates Keychain and reconnects. Revoking your own active operator token is disabled here to prevent lockout.")
                }
            }
        }
    }

    // MARK: Capabilities, commands, node.describe

    @ViewBuilder
    private var capabilitiesSection: some View {
        if let caps = node?.caps, !caps.isEmpty {
            OCSection("Capabilities", count: caps.count) {
                OCCard { OpenClawCapabilityChips(caps: caps, showsUnknown: true) }
            }
        }
    }

    @ViewBuilder
    private var commandsSection: some View {
        if let commands = node?.commands, !commands.isEmpty {
            OCSection("Commands", count: commands.count) {
                OCCode(commands.joined(separator: ", "))
            }
        }
    }

    @ViewBuilder
    private var describeSection: some View {
        if let describedJSON {
            OCSection("node.describe") {
                OCCode(describedJSON)
            }
        }
    }

    @ViewBuilder
    private var removeButton: some View {
        if model.canPair && !live.isSelf {
            Button {
                confirmRemove = true
            } label: {
                Label("Remove…", systemImage: "trash")
            }
            .ocButton(.danger)
            .disabled(model.busy)
            .accessibilityIdentifier("openclaw.devices.details.remove")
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
