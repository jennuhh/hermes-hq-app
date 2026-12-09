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

/// A section's name with its grey line under it and a control at the right (the Models and Web Search pages put
/// the line above the card, as OpenClaw's own pages do).
struct OpenClawModelsSectionHead<Trailing: View>: View {
    var title: String
    var count: Int?
    var hint: String?
    @ViewBuilder var trailing: Trailing

    init(_ title: String, count: Int? = nil, hint: String? = nil, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.count = count
        self.hint = hint
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                OCLabel(title, count: count)
                if let hint { OCHint(hint) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, dp(OCLook.on ? 2 : 16))
        .padding(.top, dp(4))
    }
}

extension OpenClawModelsSectionHead where Trailing == EmptyView {
    init(_ title: String, count: Int? = nil, hint: String? = nil) {
        self.init(title, count: count, hint: hint, trailing: { EmptyView() })
    }
}

/// One line of the guided setup: a name (and a small mark beside it), an id in the code face, a grey line, and the
/// way forward at the right.
private struct OpenClawSetupRow<Trailing: View>: View {
    var title: String
    var mark: String?
    var code: String?
    var detail: String?
    var detailTone: OCTone = .neutral
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                HStack(spacing: dp(8)) {
                    Text(title).font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                    if let mark { OCChip(mark, tone: .accent) }
                }
                if let code, !code.isEmpty {
                    Text(code).font(OCLook.mono).foregroundStyle(Color.hqLabel2).textSelection(.enabled)
                }
                if let detail, !detail.isEmpty {
                    Text(detail).font(OCLook.rowNote)
                        .foregroundStyle(detailTone == .neutral ? Color.hqLabel2 : detailTone.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 36 : 44), alignment: .leading)
    }
}

/// What the gateway found, as cards: the active model and setup state, the models ready to use, the sign-ins and
/// runtimes that would add one, and the ones it cannot use. The sheet shows it, and so does the Models page while no
/// model works yet. `launch` gets the wizard a row starts.
struct OpenClawGuidedSetupContent: View {
    @Bindable var setup: OpenClawGuidedSetupModel
    var launch: (OpenClawWizardModel) -> Void
    @State private var showsUnavailable = false

    var body: some View {
        OpenClawModelsSectionHead("On this gateway",
                                  hint: "What HQ found on this gateway. Activate a ready model, or sign in to finish one.") {
            Button {
                Task { await setup.detect() }
            } label: {
                Label(setup.loading ? "Detecting…" : "Detect again", systemImage: "arrow.clockwise")
            }
            .ocButton()
            .disabled(setup.loading || setup.busy)
            .accessibilityIdentifier("openclaw.models.setup.detect")
        }
        if let notice = setup.noticeMessage { OCNotice(notice, tone: .ok) }
        if let err = setup.errorMessage { OCNotice(err, tone: .bad) }
        route
        if setup.loading && setup.candidates.isEmpty {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Detecting local and cloud providers…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        }
        if !setup.candidates.isEmpty { ready }
        if !setup.authOptions.isEmpty { signIns }
        if !setup.prepareOptions.isEmpty { prepares }
        if !setup.unavailableCandidates.isEmpty { unavailable }
        HStack {
            Spacer(minLength: 0)
            Button("Run full CLI onboarding wizard…") {
                launch(OpenClawWizardModel(client: setup.client, flow: "setup", title: "OpenClaw Onboarding"))
            }
            .ocButton(.ghost)
            .accessibilityIdentifier("openclaw.models.setup.onboarding")
        }
    }

    private var route: some View {
        OCRows {
            OCRow("Active model", value: setup.configuredModel ?? "None configured", monoValue: setup.configuredModel != nil)
            OCRow("Setup status", trailing: {
                OCChip(setup.setupComplete ? "Complete" : "Needs setup", tone: setup.setupComplete ? .ok : .warn, dot: true)
            })
            Button {
                Task { await setup.verify() }
            } label: {
                OCRow(setup.busy ? "Verifying…" : "Verify active inference route", subtitle: setup.verifySummary, leading: {
                    OCRowIcon(systemName: "checkmark.seal")
                })
            }
            .ocPress()
            .disabled(setup.busy || setup.loading)
            .accessibilityIdentifier("openclaw.models.setup.verify")
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead("Ready candidates", count: setup.candidates.count)
            OCRows {
                ForEach(setup.candidates) { c in
                    OpenClawSetupRow(title: c.label, mark: c.recommended ? "Recommended" : nil,
                                     code: c.modelRef == c.label ? nil : c.modelRef, detail: c.detail) {
                        Button("Activate") { launch(setup.makeActivateWizard(for: c)) }
                            .ocButton(c.recommended ? OCButtonKind.primary : OCButtonKind.secondary, iconOnly: false)
                            .accessibilityLabel("Activate \(c.label)")
                    }
                }
            }
        }
    }

    private var signIns: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead("Sign in / connect provider")
            OCRows {
                ForEach(setup.authOptions) { opt in
                    OpenClawSetupRow(title: opt.label, detail: opt.hint) {
                        Button("Sign In…") {
                            launch(setup.makeAuthWizard(method: "openclaw.setup.auth.start", authChoice: opt.id,
                                                        title: opt.label, modelTarget: opt.modelTarget))
                        }
                        .ocButton()
                        .accessibilityLabel("Sign in to \(opt.label)")
                    }
                }
            }
        }
    }

    private var prepares: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OpenClawModelsSectionHead("Prepare runtime / CLI")
            OCRows {
                ForEach(setup.prepareOptions) { opt in
                    OpenClawSetupRow(title: opt.label, detail: opt.hint) {
                        Button("Prepare…") {
                            launch(setup.makeAuthWizard(method: "openclaw.setup.prepare.start", authChoice: opt.id,
                                                        title: "Prepare \(opt.label)", modelTarget: opt.modelTarget))
                        }
                        .ocButton()
                        .accessibilityLabel("Prepare \(opt.label)")
                    }
                }
            }
        }
    }

    private var unavailable: some View {
        OCFold("Unavailable candidates", summary: setup.unavailableCandidates.count.formatted(), isOpen: $showsUnavailable) {
            ForEach(Array(setup.unavailableCandidates.enumerated()), id: \.element.id) { index, u in
                if index > 0 { OCDivider().padding(.leading, dp(16)) }
                OpenClawSetupRow(title: u.label, code: nil, detail: u.reason.isEmpty ? u.detail : u.reason, detailTone: .warn) {
                    if let authId = u.authOptionId {
                        Button("Sign In…") {
                            launch(setup.makeAuthWizard(method: "openclaw.setup.auth.start", authChoice: authId, title: u.label))
                        }
                        .ocButton()
                        .accessibilityLabel("Sign in to \(u.label)")
                    }
                }
            }
        }
    }
}

struct OpenClawGuidedSetupSheet: View {
    @Bindable var setup: OpenClawGuidedSetupModel
    let onLaunchWizard: (OpenClawWizardModel) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OCPage {
                OpenClawGuidedSetupContent(setup: setup) { wizard in
                    dismiss()
                    onLaunchWizard(wizard)
                }
            }
            .refreshable { await setup.detect() }
            .navigationTitle("Guided model setup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .task { await setup.detect() }
        }
    }
}
