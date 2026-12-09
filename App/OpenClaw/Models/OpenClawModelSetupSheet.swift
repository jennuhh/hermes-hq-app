// Guided OpenClaw Model Setup (`openclaw.setup.{detect,auth.start,prepare.start,activate.start,activate,verify}`),
// Add / Connect Provider (`providerCapabilities[].loginOptions` -> `models.authLogin`),
// and Default Models / Fallbacks editor (`agents.defaults.model.{primary,fallbacks}` with `replacePaths`).

import Observation
import SwiftUI

@MainActor @Observable
final class OpenClawGuidedSetupModel {
    struct Candidate: Identifiable, Hashable {
        var id: String { "\(kind)::\(modelRef)" }
        var kind: String
        var label: String
        var detail: String
        var modelRef: String
        var modelTarget: String?
        var recommended: Bool
        var credentials: Bool?
    }

    struct UnavailableCandidate: Identifiable, Hashable {
        var id: String
        var label: String
        var detail: String
        var reason: String
        var authOptionId: String?
    }

    struct AuthOption: Identifiable, Hashable {
        var id: String
        var label: String
        var hint: String?
        var modelTarget: String?
    }

    @ObservationIgnored let client: any GatewayClient
    let agentId: String?

    var candidates: [Candidate] = []
    var unavailableCandidates: [UnavailableCandidate] = []
    var authOptions: [AuthOption] = []
    var prepareOptions: [AuthOption] = []
    var configuredModel: String?
    var setupComplete = false
    var verifySummary: String?
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, agentId: String?) {
        self.client = client
        self.agentId = agentId
    }

    func detect() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        var params: [String: JSONValue] = [:]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            let res = try await client.openClawNativeRequest("openclaw.setup.detect", params: .object(params), timeout: .seconds(25))
            configuredModel = RosterText.trimmed(res["configuredModel"]) ?? RosterText.trimmed(res["setupModel"])
            setupComplete = res["setupComplete"]?.bool ?? false
            candidates = (res["candidates"]?.array ?? []).compactMap { c in
                guard let kind = c["kind"]?.string, let modelRef = c["modelRef"]?.string else { return nil }
                return Candidate(
                    kind: kind,
                    label: RosterText.trimmed(c["label"]) ?? modelRef,
                    detail: c["detail"]?.string ?? "",
                    modelRef: modelRef,
                    modelTarget: RosterText.trimmed(c["modelTarget"]),
                    recommended: c["recommended"]?.bool ?? false,
                    credentials: c["credentials"]?.bool
                )
            }
            unavailableCandidates = (res["unavailableCandidates"]?.array ?? []).compactMap { u in
                guard let id = u["id"]?.string else { return nil }
                return UnavailableCandidate(
                    id: id,
                    label: RosterText.trimmed(u["label"]) ?? id,
                    detail: u["detail"]?.string ?? "",
                    reason: u["reason"]?.string ?? "",
                    authOptionId: RosterText.trimmed(u["authOptionId"])
                )
            }
            authOptions = (res["authOptions"]?.array ?? []).compactMap { o in
                guard let id = RosterText.trimmed(o["authChoice"] ?? o["id"]) else { return nil }
                return AuthOption(
                    id: id,
                    label: RosterText.trimmed(o["label"]) ?? id,
                    hint: RosterText.trimmed(o["hint"] ?? o["detail"]),
                    modelTarget: RosterText.trimmed(o["modelTarget"])
                )
            }
            prepareOptions = (res["prepareOptions"]?.array ?? res["recommendedInstalls"]?.array ?? []).compactMap { o in
                guard let id = RosterText.trimmed(o["authChoice"] ?? o["id"]) else { return nil }
                return AuthOption(
                    id: id,
                    label: RosterText.trimmed(o["label"]) ?? id,
                    hint: RosterText.trimmed(o["hint"] ?? o["detail"]),
                    modelTarget: RosterText.trimmed(o["modelTarget"])
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func verify() async {
        busy = true
        errorMessage = nil
        verifySummary = nil
        defer { busy = false }
        var params: [String: JSONValue] = [:]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            let res = try await client.openClawNativeRequest("openclaw.setup.verify", params: .object(params), timeout: .seconds(30))
            if res["ok"]?.bool == true {
                let modelRef = res["modelRef"]?.string ?? configuredModel ?? "active model"
                let ms = res["latencyMs"]?.int.map { " (\($0) ms)" } ?? ""
                verifySummary = "Verified \(modelRef)\(ms)."
                noticeMessage = verifySummary
            } else {
                errorMessage = res["error"]?.string ?? "Setup verification failed."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func makeActivateWizard(for candidate: Candidate) -> OpenClawWizardModel {
        let sid = UUID().uuidString
        var params: [String: JSONValue] = [
            "sessionId": .string(sid),
            "kind": .string(candidate.kind),
            "modelRef": .string(candidate.modelRef),
        ]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        if candidate.modelTarget == "utility" { params["modelTarget"] = .string("utility") }
        let wm = OpenClawWizardModel(
            client: client,
            flow: "setup",
            title: "Activate \(candidate.label)",
            startMethod: "openclaw.setup.activate.start",
            startParams: .object(params)
        )
        wm.sessionId = sid
        return wm
    }

    func makeAuthWizard(method: String, authChoice: String, title: String, modelTarget: String? = nil) -> OpenClawWizardModel {
        let sid = UUID().uuidString
        var params: [String: JSONValue] = [
            "sessionId": .string(sid),
            "authChoice": .string(authChoice),
        ]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        if modelTarget == "utility" { params["modelTarget"] = .string("utility") }
        let wm = OpenClawWizardModel(
            client: client,
            flow: "setup",
            title: title,
            startMethod: method,
            startParams: .object(params)
        )
        wm.sessionId = sid
        return wm
    }
}

struct OpenClawGuidedSetupSheet: View {
    @Bindable var setup: OpenClawGuidedSetupModel
    let onLaunchWizard: (OpenClawWizardModel) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let notice = setup.noticeMessage {
                    Section {
                        Label(notice, systemImage: "checkmark.circle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqGreen)
                    }
                }
                if let err = setup.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                Section {
                    LabeledContent("Active Model", value: setup.configuredModel ?? "None configured")
                    LabeledContent("Setup Status", value: setup.setupComplete ? "Complete" : "Needs Setup")
                    Button {
                        Task { await setup.verify() }
                    } label: {
                        Label(setup.busy ? "Verifying…" : "Verify Active Inference Route", systemImage: "checkmark.seal")
                    }
                    .disabled(setup.busy || setup.loading)
                } header: {
                    HQSectionLabel { Text("Inference Route") }
                }

                if setup.loading && setup.candidates.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Detecting local & cloud providers…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                }

                if !setup.candidates.isEmpty {
                    Section {
                        ForEach(setup.candidates) { c in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(c.label).font(Font.hq(.body).weight(.medium))
                                        if c.recommended {
                                            Text("Recommended")
                                                .font(Font.hq(.caption2).weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(Color.hqGreen.opacity(0.18))
                                                .foregroundStyle(Color.hqGreen)
                                                .clipShape(Capsule())
                                        }
                                    }
                                    Text(c.modelRef).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                                    if !c.detail.isEmpty {
                                        Text(c.detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                Spacer()
                                Button("Activate") {
                                    let wm = setup.makeActivateWizard(for: c)
                                    dismiss()
                                    onLaunchWizard(wm)
                                }
                                .buttonStyle(.borderedProminent)
                                .font(Font.hq(.caption))
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        HQSectionLabel { Text("Ready Candidates (\(setup.candidates.count))") }
                    }
                }

                if !setup.authOptions.isEmpty {
                    Section {
                        ForEach(setup.authOptions) { opt in
                            Button {
                                let wm = setup.makeAuthWizard(
                                    method: "openclaw.setup.auth.start",
                                    authChoice: opt.id,
                                    title: opt.label,
                                    modelTarget: opt.modelTarget
                                )
                                dismiss()
                                onLaunchWizard(wm)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    if let hint = opt.hint, !hint.isEmpty {
                                        Text(hint).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                            }
                        }
                    } header: {
                        HQSectionLabel { Text("Sign In / Connect Provider") }
                    }
                }

                if !setup.prepareOptions.isEmpty {
                    Section {
                        ForEach(setup.prepareOptions) { opt in
                            Button {
                                let wm = setup.makeAuthWizard(
                                    method: "openclaw.setup.prepare.start",
                                    authChoice: opt.id,
                                    title: "Prepare \(opt.label)",
                                    modelTarget: opt.modelTarget
                                )
                                dismiss()
                                onLaunchWizard(wm)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    if let hint = opt.hint, !hint.isEmpty {
                                        Text(hint).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                            }
                        }
                    } header: {
                        HQSectionLabel { Text("Prepare Runtime / CLI") }
                    }
                }

                if !setup.unavailableCandidates.isEmpty {
                    Section {
                        ForEach(setup.unavailableCandidates) { u in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(u.label).font(Font.hq(.subheadline).weight(.medium))
                                Text(u.reason).font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                                if let authId = u.authOptionId {
                                    Button("Sign In…") {
                                        let wm = setup.makeAuthWizard(method: "openclaw.setup.auth.start", authChoice: authId, title: u.label)
                                        dismiss()
                                        onLaunchWizard(wm)
                                    }
                                    .font(Font.hq(.caption).weight(.semibold))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: {
                        HQSectionLabel { Text("Unavailable Candidates") }
                    }
                }

                Section {
                    Button("Run Full CLI Onboarding Wizard…") {
                        let wm = OpenClawWizardModel(client: setup.client, flow: "setup", title: "OpenClaw Onboarding")
                        dismiss()
                        onLaunchWizard(wm)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle("Guided Model Setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .task { await setup.detect() }
        }
    }
}
