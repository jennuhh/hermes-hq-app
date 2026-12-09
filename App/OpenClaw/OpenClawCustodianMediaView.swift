// OpenClaw-native Custodian ("Ask OpenClaw" persistent sessions, sensitive-input masking, inline wizard steps,
// question cards, system-agent approvals, paginated changes ledger) and Meetings & Logbook (`transcripts.*`, `logbook.*`).

import Observation
import SwiftUI
import UIKit

// MARK: - Custodian ("Ask OpenClaw")

@MainActor
enum OpenClawCustodianScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawCustodianModel(client: client, account: account)
        let page = MorePageController(title: "Ask OpenClaw", identifier: "openclaw.custodian.page", OpenClawCustodianView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.refreshAll() } }
        page.onAppear = { [weak model] in Task { await model?.appear() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawCustodianModel {
    struct Turn: Identifiable, Hashable {
        var id: String
        var role: String // user | assistant | system
        var text: String
        var masked: Bool = false
    }

    struct QuestionOption: Identifiable, Hashable {
        var id: String { "\(label)-\(reply)" }
        var label: String
        var description: String?
        var recommended: Bool
        var reply: String
    }

    struct ChatQuestion: Identifiable, Hashable {
        var id: String
        var header: String
        var question: String
        var options: [QuestionOption]
        var allowFreeText: Bool
    }

    struct HostedStepOption: Identifiable, Hashable {
        var id: String
        var label: String
        var hint: String?
        var rawValue: JSONValue
    }

    struct HostedStep: Identifiable, Hashable {
        var id: String
        var type: String // note | select | multiselect | text | confirm | progress | action
        var title: String
        var message: String
        var placeholder: String?
        var sensitive: Bool
        var externalUrl: String?
        var deviceCode: String?
        var options: [HostedStepOption]
    }

    struct SystemApproval: Identifiable, Hashable {
        var id: String
        var title: String
        var description: String
        var decisions: [String]
    }

    struct ChangeEntry: Identifiable, Hashable {
        var id: String
        var atMs: Double?
        var kind: String
        var source: String
        var summary: String
        var changedPaths: [String]
        var invalid: Bool
        var opaqueChange: Bool
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()
    @ObservationIgnored private var hasInitializedSession = false

    var sessionIds: [String] = []
    var sessionId: String = ""
    var turns: [Turn] = []
    var sensitiveInput = false
    var activeQuestion: ChatQuestion?
    var activeStep: HostedStep?
    var stepTextDraft = ""
    var stepSelectedOptionId = ""
    var stepSelectedMultiIds: Set<String> = []
    var handoffBanner: String?
    var actionAgentId: String?

    var pendingApprovals: [SystemApproval] = []
    var changes: [ChangeEntry] = []
    var changesNextCursor: String?
    var loadingMoreChanges = false

    var draft = ""
    var sending = false
    var loading = false
    var errorMessage: String?

    private var defaultsKey: String { "openclaw.custodian.sessions.\(account.id)" }

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
        let saved = (UserDefaults.standard.stringArray(forKey: "openclaw.custodian.sessions.\(account.id)") ?? [])
            .filter { !$0.isEmpty }
        if saved.isEmpty {
            let fresh = "hq-custodian-\(UUID().uuidString.prefix(8).lowercased())"
            self.sessionIds = [fresh]
            self.sessionId = fresh
            UserDefaults.standard.set([fresh], forKey: "openclaw.custodian.sessions.\(account.id)")
        } else {
            self.sessionIds = Array(saved.prefix(8))
            self.sessionId = self.sessionIds[0]
        }
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "openclaw.chat")
    }

    var isSupported: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.supportsMethod("openclaw.chat")
    }

    var canApprove: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.approvals", method: "approval.resolve")
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    func openAgentSession(_ agentId: String) {
        NotificationHub.shared.openChat?("agent:\(agentId):main", agentId)
    }

    func appear() async {
        guard isAdmin && isSupported else { return }
        if !hasInitializedSession {
            hasInitializedSession = true
            await rejoinCurrentSession()
        }
        await loadApprovals()
        await loadChanges(append: false)
    }

    func refreshAll() async {
        guard isAdmin && isSupported else { return }
        await loadApprovals()
        await loadChanges(append: false)
    }

    func switchSession(to nextId: String) async {
        guard nextId != sessionId else { return }
        sessionId = nextId
        turns = []
        activeQuestion = nil
        activeStep = nil
        sensitiveInput = false
        handoffBanner = nil
        actionAgentId = nil
        await rejoinCurrentSession()
    }

    func createNewSession() async {
        let fresh = "hq-custodian-\(UUID().uuidString.prefix(8).lowercased())"
        var list = sessionIds.filter { $0 != fresh }
        list.insert(fresh, at: 0)
        if list.count > 8 { list = Array(list.prefix(8)) }
        sessionIds = list
        sessionId = fresh
        UserDefaults.standard.set(list, forKey: defaultsKey)
        turns = []
        activeQuestion = nil
        activeStep = nil
        sensitiveInput = false
        handoffBanner = nil
        actionAgentId = nil
        await rejoinCurrentSession()
    }

    func resetSession() async {
        sending = true
        errorMessage = nil
        defer { sending = false }
        turns = []
        activeQuestion = nil
        activeStep = nil
        sensitiveInput = false
        handoffBanner = nil
        actionAgentId = nil
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "reset": .bool(true),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadSavedHistory() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let hist = try await client.openClawNativeRequest("openclaw.chat.history", params: .object(["limit": .number(60)]), timeout: .seconds(15))
            turns = (hist["turns"]?.array ?? []).enumerated().compactMap { idx, t in
                guard let text = t["text"]?.string, !text.isEmpty else { return nil }
                return Turn(id: "\(idx)-\(t["at"]?.double ?? 0)", role: t["role"]?.string ?? "assistant", text: text)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// Calls `openclaw.chat({ sessionId })` (no `message`) to receive caretaker welcome, rejoin active wizard, or surface setup errors.
    func rejoinCurrentSession() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func send(_ overrideMessage: String? = nil) async {
        let raw = overrideMessage ?? draft
        let msg = sensitiveInput ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        let wasSensitive = sensitiveInput
        if overrideMessage == nil { draft = "" }
        // SECURITY: Never echo plaintext secret into `turns` when `sensitive == true`!
        turns.append(Turn(
            id: UUID().uuidString,
            role: "user",
            text: wasSensitive ? "•••••••• (sent securely)" : msg,
            masked: wasSensitive
        ))
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "message": .string(msg),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
            await loadApprovals()
            await loadChanges(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func submitWizardStepAnswer(value: JSONValue?) async {
        guard let step = activeStep else { return }
        sending = true
        errorMessage = nil
        defer { sending = false }
        var ans: [String: JSONValue] = ["stepId": .string(step.id)]
        if let value { ans["value"] = value }
        if !step.sensitive, let s = value?.string, !s.isEmpty {
            turns.append(Turn(id: UUID().uuidString, role: "user", text: s))
        } else if step.sensitive {
            turns.append(Turn(id: UUID().uuidString, role: "user", text: "•••••••• (submitted securely)", masked: true))
        }
        stepTextDraft = ""
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "wizardAnswer": .object(ans),
            ]), timeout: .seconds(120))
            applyChatResponse(res)
            await loadApprovals()
            await loadChanges(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func cancelWizardStep() async {
        guard let step = activeStep else { return }
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            let res = try await client.openClawNativeRequest("openclaw.chat", params: .object([
                "sessionId": .string(sessionId),
                "wizardCancel": .object(["stepId": .string(step.id)]),
            ]), timeout: .seconds(60))
            applyChatResponse(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadApprovals() async {
        guard canApprove else { return }
        do {
            let res = try await client.openClawNativeRequest("openclaw.approval.list", params: .object([:]), timeout: .seconds(12))
            let arr = res.array ?? res["approvals"]?.array ?? res["items"]?.array ?? []
            pendingApprovals = arr.compactMap { a in
                guard let id = RosterText.trimmed(a["id"]) else { return nil }
                let req = a["request"]
                let title = RosterText.trimmed(req?["title"]) ?? RosterText.trimmed(a["title"]) ?? RosterText.trimmed(req?["summary"]) ?? "System Approval"
                let desc = RosterText.trimmed(req?["description"]) ?? RosterText.trimmed(a["description"]) ?? RosterText.trimmed(req?["reason"]) ?? ""
                let decs = (req?["allowedDecisions"]?.array ?? a["allowedDecisions"]?.array ?? []).compactMap(\.string)
                return SystemApproval(id: id, title: title, description: desc, decisions: decs.isEmpty ? ["allow-once", "deny"] : decs)
            }
        } catch {}
    }

    func resolveApproval(_ approval: SystemApproval, decision: String) async {
        sending = true
        errorMessage = nil
        defer { sending = false }
        do {
            _ = try await client.openClawNativeRequest("approval.resolve", params: .object([
                "id": .string(approval.id),
                "kind": .string("system-agent"),
                "decision": .string(decision),
            ]), timeout: .seconds(20))
            await loadApprovals()
            await loadChanges(append: false)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadChanges(append: Bool) async {
        if append { loadingMoreChanges = true }
        defer { loadingMoreChanges = false }
        var params: [String: JSONValue] = ["limit": .number(30)]
        if append, let cur = changesNextCursor, !cur.isEmpty {
            params["beforeCursor"] = .string(cur)
        }
        do {
            let ch = try await client.openClawNativeRequest("openclaw.changes.list", params: .object(params), timeout: .seconds(15))
            let rows: [ChangeEntry] = (ch["entries"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string, let sum = e["summary"]?.string else { return nil }
                return ChangeEntry(
                    id: id,
                    atMs: e["at"]?.double,
                    kind: e["kind"]?.string ?? "operation",
                    source: e["source"]?.string ?? "gateway",
                    summary: sum,
                    changedPaths: (e["changedPaths"]?.array ?? []).compactMap(\.string),
                    invalid: e["invalid"]?.bool ?? false,
                    opaqueChange: e["opaqueChange"]?.bool ?? false
                )
            }
            if append {
                let seen = Set(changes.map(\.id))
                changes.append(contentsOf: rows.filter { !seen.contains($0.id) })
            } else {
                changes = rows
            }
            changesNextCursor = RosterText.trimmed(ch["nextCursor"])
        } catch {}
    }

    private func applyChatResponse(_ res: JSONValue) {
        sensitiveInput = res["sensitive"]?.bool ?? false
        if let reply = RosterText.trimmed(res["reply"]) {
            if turns.last?.role != "assistant" || turns.last?.text != reply {
                turns.append(Turn(id: UUID().uuidString, role: "assistant", text: reply))
            }
        }
        if let handoffKind = RosterText.trimmed(res["handoff"]?["kind"]) {
            handoffBanner = handoffKind == "model-accounts"
                ? "OpenClaw recommends completing model provider setup in System → Model Providers."
                : "Handoff requested: \(handoffKind)"
        } else {
            handoffBanner = nil
        }
        if res["action"]?.string == "open-agent" {
            actionAgentId = RosterText.trimmed(res["agentId"]) ?? "main"
        } else {
            actionAgentId = nil
        }

        // Structured Question Card
        if let q = res["question"], q.object != nil, let qid = RosterText.trimmed(q["id"]) {
            let opts: [QuestionOption] = (q["options"]?.array ?? []).compactMap { o in
                guard let label = RosterText.trimmed(o["label"]) else { return nil }
                return QuestionOption(
                    label: label,
                    description: RosterText.trimmed(o["description"]),
                    recommended: o["recommended"]?.bool ?? false,
                    reply: RosterText.trimmed(o["reply"]) ?? label
                )
            }
            activeQuestion = ChatQuestion(
                id: qid,
                header: RosterText.trimmed(q["header"]) ?? "Choose an Option",
                question: RosterText.trimmed(q["question"]) ?? "",
                options: opts,
                allowFreeText: q["allowFreeText"]?.bool ?? true
            )
        } else {
            activeQuestion = nil
        }

        // Inline Hosted Wizard Step
        if let st = res["step"], st.object != nil, let sid = RosterText.trimmed(st["id"]) {
            let opts: [HostedStepOption] = (st["options"]?.array ?? []).enumerated().compactMap { idx, o in
                guard let label = RosterText.trimmed(o["label"]) else { return nil }
                let val = o["value"] ?? .string(label)
                let oid = val.string ?? "opt-\(idx)"
                return HostedStepOption(id: oid, label: label, hint: RosterText.trimmed(o["hint"]), rawValue: val)
            }
            activeStep = HostedStep(
                id: sid,
                type: st["type"]?.string ?? "note",
                title: RosterText.trimmed(st["title"]) ?? "Setup Step",
                message: st["message"]?.string ?? "",
                placeholder: RosterText.trimmed(st["placeholder"]),
                sensitive: st["sensitive"]?.bool ?? sensitiveInput,
                externalUrl: RosterText.trimmed(st["externalUrl"]) ?? RosterText.trimmed(st["deviceCode"]?["verificationUri"]),
                deviceCode: RosterText.trimmed(st["deviceCode"]?["code"]),
                options: opts
            )
            stepTextDraft = ""
            stepSelectedOptionId = opts.first?.id ?? ""
            stepSelectedMultiIds.removeAll()
        } else {
            activeStep = nil
        }
    }
}

struct OpenClawCustodianView: View {
    @Bindable var model: OpenClawCustodianModel

    var body: some View {
        List {
            if !model.isSupported {
                OpenClawScopeGateView(
                    symbol: "wand.and.stars",
                    title: "Custodian Unavailable",
                    message: "This OpenClaw gateway does not advertise the `openclaw.chat` Custodian API."
                )
            } else if !model.isAdmin {
                OpenClawScopeGateView(
                    symbol: "lock.shield",
                    title: "Admin Scope Required",
                    message: "Ask OpenClaw (Custodian) requires `operator.admin` scope on this paired device."
                )
            } else {
                if let err = model.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                if let handoff = model.handoffBanner {
                    Section {
                        Label(handoff, systemImage: "arrow.triangle.turn.up.right.diamond.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqTint)
                    }
                }

                if let aid = model.actionAgentId {
                    Section {
                        Button {
                            model.openAgentSession(aid)
                        } label: {
                            Label("Open Agent \"\(aid)\" in Chat", systemImage: "bubble.left.and.text.bubble.right.fill")
                        }
                    }
                }

                if !model.pendingApprovals.isEmpty {
                    Section {
                        ForEach(model.pendingApprovals) { appr in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(appr.title).font(Font.hq(.subheadline).weight(.semibold))
                                if !appr.description.isEmpty {
                                    Text(appr.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                }
                                HStack(spacing: 12) {
                                    Button("Approve Once") {
                                        Task { await model.resolveApproval(appr, decision: "allow-once") }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(model.sending)
                                    Button("Deny", role: .destructive) {
                                        Task { await model.resolveApproval(appr, decision: "deny") }
                                    }
                                    .buttonStyle(.bordered)
                                    .disabled(model.sending)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    } header: { HQSectionLabel { Text("Pending Custodian Approvals") } }
                }

                Section {
                    if model.sessionIds.count > 1 {
                        Picker("Session", selection: Binding(
                            get: { model.sessionId },
                            set: { next in Task { await model.switchSession(to: next) } }
                        )) {
                            ForEach(model.sessionIds, id: \.self) { sid in
                                Text(sid).tag(sid)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        Button("New Session") { Task { await model.createNewSession() } }
                            .disabled(model.sending)
                        Spacer()
                        Button("Reset") { Task { await model.resetSession() } }
                            .disabled(model.sending)
                        Button("History") { Task { await model.loadSavedHistory() } }
                            .disabled(model.loading || model.sending)
                    }
                    .font(Font.hq(.caption))
                } header: { HQSectionLabel { Text("Caretaker Session") } }

                if let step = model.activeStep {
                    hostedWizardStepSection(step)
                }

                if let question = model.activeQuestion {
                    Section {
                        Text(question.question).font(Font.hq(.subheadline).weight(.medium))
                        ForEach(question.options) { opt in
                            Button {
                                Task { await model.send(opt.reply) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(opt.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        if opt.recommended {
                                            Text("Recommended").font(Font.hq(.caption2).weight(.semibold)).foregroundStyle(Color.hqTint)
                                        }
                                    }
                                    if let desc = opt.description {
                                        Text(desc).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                            }
                            .disabled(model.sending)
                        }
                    } header: { HQSectionLabel { Text(question.header) } }
                }

                Section {
                    if model.turns.isEmpty {
                        Text(model.loading ? "Connecting to Custodian…" : "Ask OpenClaw's caretaker to configure channels, diagnose health, or update gateway settings.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.turns) { turn in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(turn.role == "user" ? "You" : "OpenClaw")
                                    .font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(turn.role == "user" ? Color.hqTint : Color.hqLabel2)
                                if turn.masked {
                                    Text(turn.text).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                } else {
                                    Text(LocalizedStringKey(turn.text))
                                        .font(Font.hq(.body))
                                        .foregroundStyle(Color.hqLabel)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if model.sensitiveInput {
                        Label("Secret input requested — your entry is masked and will not be echoed in chat.", systemImage: "lock.fill")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqOrange)
                    }

                    HStack(spacing: 8) {
                        if model.sensitiveInput {
                            SecureField("Enter secret securely…", text: $model.draft)
                                .font(Font.hq(.body))
                                .submitLabel(.send)
                                .onSubmit { Task { await model.send() } }
                        } else {
                            TextField("Ask OpenClaw…", text: $model.draft)
                                .font(Font.hq(.body))
                                .submitLabel(.send)
                                .onSubmit { Task { await model.send() } }
                        }
                        Button(model.sending ? "…" : "Send") { Task { await model.send() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.sending || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: { HQSectionLabel { Text("Custodian Chat") } }

                if !model.changes.isEmpty {
                    Section {
                        ForEach(model.changes) { c in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(c.summary).font(Font.hq(.footnote).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    if let ms = c.atMs, ms > 0 {
                                        Text(Date(timeIntervalSince1970: ms / 1000.0).formatted(date: .omitted, time: .shortened))
                                            .font(Font.hq(.caption2))
                                            .foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                HStack(spacing: 6) {
                                    Text("\(c.kind) · \(c.source)").font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel2)
                                    if c.invalid {
                                        Text("INVALID").font(Font.hq(.caption2).weight(.semibold)).foregroundStyle(Color.hqRed)
                                    }
                                    if c.opaqueChange {
                                        Text("EXTERNAL").font(Font.hq(.caption2).weight(.semibold)).foregroundStyle(Color.hqOrange)
                                    }
                                }
                                if !c.changedPaths.isEmpty {
                                    Text(c.changedPaths.joined(separator: ", "))
                                        .font(Font.hqSystem(.caption2, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel3)
                                        .lineLimit(2)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        if model.changesNextCursor != nil {
                            Button(model.loadingMoreChanges ? "Loading…" : "Load Older Changes") {
                                Task { await model.loadChanges(append: true) }
                            }
                            .disabled(model.loadingMoreChanges)
                        }
                    } header: { HQSectionLabel { Text("System Changes Ledger") } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.refreshAll() }
        .onOpenClawEvents(client: model.client, matching: ["openclaw.approval.requested", "openclaw.approval.resolved", "config.changed"]) { _ in
            await model.refreshAll()
        }
    }

    @ViewBuilder
    private func hostedWizardStepSection(_ step: OpenClawCustodianModel.HostedStep) -> some View {
        Section {
            if !step.message.isEmpty {
                Text(step.message).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
            }
            if let code = step.deviceCode {
                HStack {
                    Text(code).font(Font.hqSystem(.title3, design: .monospaced).weight(.bold))
                    Spacer()
                    Button("Copy Code") { UIPasteboard.general.string = code }.font(Font.hq(.caption))
                }
            }
            if let extUrl = step.externalUrl {
                Button("Open Authorization Link") { model.openExternalURL(extUrl) }
                    .buttonStyle(.bordered)
            }

            switch step.type {
            case "text":
                if step.sensitive {
                    SecureField(step.placeholder ?? "Enter secret…", text: $model.stepTextDraft)
                } else {
                    TextField(step.placeholder ?? "Enter value…", text: $model.stepTextDraft)
                        .autocorrectionDisabled()
                }
                Button("Submit") {
                    let v = model.stepTextDraft
                    Task { await model.submitWizardStepAnswer(value: .string(v)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.sending)

            case "confirm":
                HStack(spacing: 12) {
                    Button("Confirm") { Task { await model.submitWizardStepAnswer(value: .bool(true)) } }
                        .buttonStyle(.borderedProminent).disabled(model.sending)
                    Button("Decline") { Task { await model.submitWizardStepAnswer(value: .bool(false)) } }
                        .buttonStyle(.bordered).disabled(model.sending)
                }

            case "select":
                ForEach(step.options) { opt in
                    Button {
                        Task { await model.submitWizardStepAnswer(value: opt.rawValue) }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                            if let hint = opt.hint {
                                Text(hint).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                    }
                    .disabled(model.sending)
                }

            case "multiselect":
                ForEach(step.options) { opt in
                    let picked = model.stepSelectedMultiIds.contains(opt.id)
                    Button {
                        if picked { model.stepSelectedMultiIds.remove(opt.id) }
                        else { model.stepSelectedMultiIds.insert(opt.id) }
                    } label: {
                        HStack {
                            Image(systemName: picked ? "checkmark.square.fill" : "square")
                                .foregroundStyle(picked ? Color.hqTint : Color.hqLabel3)
                            Text(opt.label).foregroundStyle(Color.hqLabel)
                        }
                    }
                }
                Button("Continue (\(model.stepSelectedMultiIds.count) selected)") {
                    let chosen = step.options.filter { model.stepSelectedMultiIds.contains($0.id) }.map(\.rawValue)
                    Task { await model.submitWizardStepAnswer(value: .array(chosen)) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.sending)

            default:
                Button("Continue") {
                    Task { await model.submitWizardStepAnswer(value: nil) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.sending)
            }

            Button("Cancel Wizard", role: .destructive) {
                Task { await model.cancelWizardStep() }
            }
            .font(Font.hq(.caption))
            .disabled(model.sending)
        } header: {
            HQSectionLabel { Text("Guided Step: \(step.title)") }
        }
    }
}

// MARK: - Meetings / Transcripts & Logbook

@MainActor
enum OpenClawMeetingsLogbookScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawMeetingsLogbookModel(client: client, account: account)
        let page = MorePageController(title: "Meetings & Logbook", identifier: "openclaw.meetings.page", OpenClawMeetingsLogbookView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawMeetingsLogbookModel {
    enum Tab: String, CaseIterable, Identifiable {
        case meetings = "Meetings"
        case logbook = "Logbook"
        var id: String { rawValue }
    }

    struct ProviderStatus: Identifiable, Hashable {
        var id: String
        var name: String
        var availability: String
    }

    struct TranscriptRow: Identifiable, Hashable {
        var id: String
        var title: String
        var provider: String
        var startedAt: String
        var active: Bool
        var utteranceCount: Int
        var participants: [String]
        var hasSummary: Bool
        var overview: String?
    }

    struct Utterance: Identifiable, Hashable {
        var id: String
        var sequence: Int
        var speaker: String
        var startedAt: String?
        var text: String
    }

    typealias LogbookDay = OpenClawLogbookSupport.DayRow
    typealias LogbookCard = OpenClawLogbookSupport.TimelineCard
    typealias LogbookStats = OpenClawLogbookSupport.TimelineStats

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .meetings

    // Meetings (`transcripts.*`)
    var transcriptProviders: [ProviderStatus] = []
    var activeCaptureCount = 0
    var transcripts: [TranscriptRow] = []
    var transcriptQuery = ""
    var transcriptsNextCursor: String?
    var transcriptsError: String?

    // Meeting Reader Sheet (`transcripts.get`, `transcripts.summarize`, `transcripts.export`)
    var readerRow: TranscriptRow?
    var readerSummaryMarkdown = ""
    var readerSummarySource = ""
    var readerDecisions: [String] = []
    var readerActionItems: [String] = []
    var readerUtterances: [Utterance] = []
    var readerUtteranceQuery = ""
    var readerUtteranceCursor: String?
    var readerLoading = false

    // Logbook (`logbook.*`)
    var logbookDiagnostic: OpenClawLogbookSupport.EmptyDiagnostic = .none
    var logbookError: String?
    var logbookCaptureEnabled = false
    var logbookCapturePaused = false
    var logbookNodeName: String?
    var logbookNodeId: String?
    var logbookVisionModel: String?
    var logbookPendingFrames = 0
    var logbookAnalysisRunning = false
    var logbookLastCaptureError: String?
    var logbookToday = ""
    var selectedDay = ""
    var logbookDays: [LogbookDay] = []
    var logbookCards: [LogbookCard] = []
    var logbookStats: LogbookStats?
    var standupText = ""
    var askDraft = ""
    var askAnswer = ""

    // Keyframe preview (`logbook.frame`)
    var previewKeyframeImage: UIImage?
    var previewKeyframeTitle = ""
    var showKeyframeSheet = false

    var busy = false
    var noticeMessage: String?
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "plugins.setEnabled")
    }

    var canWrite: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.write", method: "logbook.standup")
    }

    func load() async {
        errorMessage = nil
        await loadMeetings(append: false)
        await loadLogbook()
    }

    // MARK: Meetings (`transcripts.*`)

    func loadMeetings(append: Bool) async {
        transcriptsError = nil
        if !append, let st = try? await client.openClawNativeRequest("transcripts.status", params: .object([:]), timeout: .seconds(12)) {
            transcriptProviders = (st["providers"]?.array ?? []).compactMap { p in
                guard let pid = p["providerId"]?.string else { return nil }
                return ProviderStatus(id: pid, name: p["name"]?.string ?? pid, availability: p["availability"]?.string ?? "unknown")
            }
            activeCaptureCount = st["active"]?.array?.count ?? 0
        }

        var params: [String: JSONValue] = ["limit": .number(40)]
        let q = transcriptQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(q) }
        if append, let cur = transcriptsNextCursor, !cur.isEmpty { params["cursor"] = .string(cur) }

        do {
            let tr = try await client.openClawNativeRequest("transcripts.list", params: .object(params), timeout: .seconds(15))
            let rows: [TranscriptRow] = (tr["sessions"]?.array ?? []).compactMap { s in
                guard let sel = s["selector"]?.string else { return nil }
                return TranscriptRow(
                    id: sel,
                    title: RosterText.trimmed(s["title"]) ?? sel,
                    provider: RosterText.trimmed(s["providerName"]) ?? RosterText.trimmed(s["providerId"]) ?? "transcript",
                    startedAt: s["startedAt"]?.string ?? "",
                    active: s["active"]?.bool ?? false,
                    utteranceCount: s["utteranceCount"]?.int ?? 0,
                    participants: (s["participants"]?.array ?? []).compactMap(\.string),
                    hasSummary: s["hasSummary"]?.bool ?? false,
                    overview: RosterText.trimmed(s["overview"])
                )
            }
            if append {
                let seen = Set(transcripts.map(\.id))
                transcripts.append(contentsOf: rows.filter { !seen.contains($0.id) })
            } else {
                transcripts = rows
            }
            transcriptsNextCursor = RosterText.trimmed(tr["nextCursor"])
        } catch {
            if OpenClawErrors.isMissingScope(error) {
                transcriptsError = "Transcript archive access is restricted for this operator profile."
            } else if !OpenClawErrors.isUnknownMethod(error) {
                transcriptsError = OpenClawErrors.message(for: error)
            }
        }
    }

    func openReader(for row: TranscriptRow) {
        readerRow = row
        readerSummaryMarkdown = ""
        readerSummarySource = ""
        readerDecisions = []
        readerActionItems = []
        readerUtterances = []
        readerUtteranceQuery = ""
        readerUtteranceCursor = nil
        Task { await loadReader(appendUtterances: false) }
    }

    func loadReader(appendUtterances: Bool) async {
        guard let row = readerRow else { return }
        readerLoading = true
        defer { readerLoading = false }
        var params: [String: JSONValue] = [
            "selector": .string(row.id),
            "includeUtterances": .bool(true),
            "limit": .number(100),
        ]
        let q = readerUtteranceQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(q) }
        if appendUtterances, let cur = readerUtteranceCursor, !cur.isEmpty {
            params["cursor"] = .string(cur)
        }
        do {
            let res = try await client.openClawNativeRequest("transcripts.get", params: .object(params), timeout: .seconds(20))
            applyReaderPayload(res, appendUtterances: appendUtterances)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func summarizeReader() async {
        guard let row = readerRow else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            // Native client uses 120s timeout for LLM transcript summarization.
            let res = try await client.openClawNativeRequest("transcripts.summarize", params: .object([
                "selector": .string(row.id),
            ]), timeout: .seconds(120))
            applyReaderPayload(res, appendUtterances: false)
            noticeMessage = "Summary generated."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func exportTranscript(format: String) async {
        guard let row = readerRow else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("transcripts.export", params: .object([
                "selector": .string(row.id),
                "format": .string(format),
            ]), timeout: .seconds(30))
            guard let b64 = res["data"]?.string, let data = await OpenClawShareHelper.decodeBase64(b64) else {
                errorMessage = "Export returned empty data."
                return
            }
            let filename = RosterText.trimmed(res["filename"]) ?? "transcript.\(format == "jsonl" ? "jsonl" : "md")"
            OpenClawShareHelper.share(data: data, filename: filename)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyReaderPayload(_ res: JSONValue, appendUtterances: Bool) {
        if let sum = res["summary"], sum.object != nil {
            readerSummaryMarkdown = sum["markdown"]?.string ?? sum["overview"]?.string ?? ""
            readerSummarySource = [RosterText.trimmed(sum["source"]), RosterText.trimmed(sum["model"])].compactMap { $0 }.joined(separator: " · ")
            readerDecisions = (sum["decisions"]?.array ?? []).compactMap(\.string)
            readerActionItems = (sum["actionItems"]?.array ?? []).compactMap(\.string)
        }
        let parsedUtts: [Utterance] = (res["utterances"]?.array ?? []).map { u in
            let seq = u["sequence"]?.int ?? 0
            return Utterance(
                id: u["id"]?.string ?? "u-\(seq)",
                sequence: seq,
                speaker: RosterText.trimmed(u["speakerLabel"]) ?? RosterText.trimmed(u["speakerId"]) ?? "Speaker",
                startedAt: RosterText.trimmed(u["startedAt"]),
                text: u["text"]?.string ?? ""
            )
        }
        if appendUtterances {
            let seen = Set(readerUtterances.map(\.id))
            readerUtterances.append(contentsOf: parsedUtts.filter { !seen.contains($0.id) })
        } else if !parsedUtts.isEmpty || res["utterances"] != nil {
            readerUtterances = parsedUtts
        }
        readerUtteranceCursor = RosterText.trimmed(res["nextCursor"])
    }

    // MARK: Logbook (`logbook.*`)

    func loadLogbook() async {
        logbookError = nil
        logbookDiagnostic = .none

        var statusErr: Error?
        do {
            let lb = try await client.openClawNativeRequest("logbook.status", params: .object([:]), timeout: .seconds(15))
            logbookCaptureEnabled = lb["captureEnabled"]?.bool ?? false
            logbookCapturePaused = lb["capturePaused"]?.bool ?? false
            logbookNodeId = RosterText.trimmed(lb["nodeId"])
            logbookNodeName = RosterText.trimmed(lb["nodeName"])
            logbookVisionModel = RosterText.trimmed(lb["visionModel"])
            logbookPendingFrames = lb["pendingFrames"]?.int ?? 0
            logbookAnalysisRunning = lb["analysisRunning"]?.bool ?? false
            logbookLastCaptureError = RosterText.trimmed(lb["lastCaptureError"])
            logbookToday = RosterText.trimmed(lb["today"]) ?? logbookToday
            if selectedDay.isEmpty, !logbookToday.isEmpty { selectedDay = logbookToday }
        } catch {
            statusErr = error
            logbookError = OpenClawErrors.message(for: error)
        }

        if statusErr == nil {
            if let daysRes = try? await client.openClawNativeRequest("logbook.days", params: .object([:]), timeout: .seconds(12)) {
                logbookDays = OpenClawLogbookSupport.parseDays(daysRes["days"]?.array ?? [])
                if selectedDay.isEmpty, let first = logbookDays.first?.day { selectedDay = first }
            }
            await loadLogbookDay()
        } else {
            logbookCards = []
            logbookStats = nil
        }

        logbookDiagnostic = OpenClawLogbookSupport.classifyEmptyState(
            statusError: statusErr,
            captureEnabled: logbookCaptureEnabled,
            nodeId: logbookNodeId,
            nodeName: logbookNodeName,
            cardsCount: logbookCards.count
        )
    }

    func loadLogbookDay() async {
        var params: [String: JSONValue] = [:]
        if !selectedDay.isEmpty { params["day"] = .string(selectedDay) }
        do {
            let tl = try await client.openClawNativeRequest("logbook.timeline", params: .object(params), timeout: .seconds(15))
            logbookCards = OpenClawLogbookSupport.parseTimelineCards(tl["cards"]?.array ?? [])
            logbookStats = OpenClawLogbookSupport.parseStats(tl["stats"])
        } catch {
            logbookCards = []
            logbookStats = nil
            logbookError = OpenClawErrors.message(for: error)
        }
        // Load cached standup first (refresh: false)
        if canWrite {
            var stParams: [String: JSONValue] = ["refresh": .bool(false)]
            if !selectedDay.isEmpty { stParams["day"] = .string(selectedDay) }
            if let st = try? await client.openClawNativeRequest("logbook.standup", params: .object(stParams), timeout: .seconds(15)) {
                standupText = st["text"]?.string ?? ""
            }
        }
    }

    func enableLogbookPlugin() async {
        guard isAdmin else {
            errorMessage = "Enabling the Logbook plugin requires operator.admin scope."
            return
        }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("plugins.setEnabled", params: .object([
                "pluginId": .string("logbook"),
                "enabled": .bool(true),
            ]), timeout: .seconds(25))
            noticeMessage = "Enabled Logbook plugin. Reloading…"
            try? await Task.sleep(for: .milliseconds(800))
            await loadLogbook()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func setCapturePaused(_ paused: Bool) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("logbook.capture.set", params: .object([
                "paused": .bool(paused),
            ]), timeout: .seconds(15))
            logbookCapturePaused = res["capturePaused"]?.bool ?? paused
            noticeMessage = logbookCapturePaused ? "Screen capture paused." : "Screen capture resumed."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func analyzeNow() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("logbook.analyze.now", params: .object([:]), timeout: .seconds(20))
            let started = res["started"]?.bool ?? true
            noticeMessage = started ? "Started Logbook frame analysis." : (res["reason"]?.string ?? "Analysis did not start.")
            await loadLogbook()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func loadKeyframe(_ frameId: Int, title: String) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            let res = try await client.openClawNativeRequest("logbook.frame", params: .object([
                "frameId": .number(Double(frameId)),
            ]), timeout: .seconds(20))
            guard let b64 = res["base64"]?.string,
                  let img = await OpenClawShareHelper.decodeImage(fromBase64: b64) else {
                errorMessage = "Could not decode keyframe screenshot."
                return
            }
            previewKeyframeImage = img
            previewKeyframeTitle = title
            showKeyframeSheet = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func regenerateStandup() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = ["refresh": .bool(true)]
        if !selectedDay.isEmpty { params["day"] = .string(selectedDay) }
        do {
            let res = try await client.openClawNativeRequest("logbook.standup", params: .object(params), timeout: .seconds(45))
            standupText = res["text"]?.string ?? ""
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func askLogbook() async {
        let q = askDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = ["question": .string(q)]
        if !selectedDay.isEmpty { params["day"] = .string(selectedDay) }
        do {
            let res = try await client.openClawNativeRequest("logbook.ask", params: .object(params), timeout: .seconds(35))
            askAnswer = res["answer"]?.string ?? ""
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawMeetingsLogbookView: View {
    @Bindable var model: OpenClawMeetingsLogbookModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawMeetingsLogbookModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }
            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqRed)
                }
            }

            switch model.tab {
            case .meetings: meetingsSections
            case .logbook: logbookSections
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(item: $model.readerRow) { row in
            meetingReaderSheet(row)
        }
        .sheet(isPresented: $model.showKeyframeSheet) {
            NavigationStack {
                Group {
                    if let img = model.previewKeyframeImage {
                        ScrollView([.horizontal, .vertical]) {
                            Image(uiImage: img)
                                .resizable()
                                .scaledToFit()
                                .padding(12)
                        }
                    }
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(model.previewKeyframeTitle)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.showKeyframeSheet = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var meetingsSections: some View {
        if !model.transcriptProviders.isEmpty || model.activeCaptureCount > 0 {
            Section {
                if model.activeCaptureCount > 0 {
                    Label("\(model.activeCaptureCount) live capture(s) in progress", systemImage: "waveform.circle.fill")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqTint)
                }
                ForEach(model.transcriptProviders) { p in
                    LabeledContent(p.name, value: p.availability.capitalized)
                }
            } header: { HQSectionLabel { Text("Capture Status") } }
        }

        Section {
            HStack(spacing: 8) {
                TextField("Search transcripts…", text: $model.transcriptQuery)
                    .submitLabel(.search)
                    .onSubmit { Task { await model.loadMeetings(append: false) } }
                Button("Search") { Task { await model.loadMeetings(append: false) } }
                    .font(Font.hq(.caption))
            }
            if let err = model.transcriptsError {
                Label(err, systemImage: "lock.shield")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqOrange)
            } else if model.transcripts.isEmpty {
                Text("No meeting transcripts recorded yet.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.transcripts) { row in
                    Button {
                        model.openReader(for: row)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(row.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                if row.active {
                                    Text("LIVE").font(Font.hq(.caption2).weight(.bold)).foregroundStyle(Color.hqRed)
                                } else {
                                    Text("\(row.utteranceCount) lines").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                            }
                            HStack(spacing: 8) {
                                Text(row.provider).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                if !row.participants.isEmpty {
                                    Text(row.participants.prefix(3).joined(separator: ", "))
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(1)
                                }
                            }
                            if let ov = row.overview, !ov.isEmpty {
                                Text(ov).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
                if model.transcriptsNextCursor != nil {
                    Button("Load Older Meetings") {
                        Task { await model.loadMeetings(append: true) }
                    }
                }
            }
        } header: { HQSectionLabel { Text("Meeting Transcripts (\(model.transcripts.count))") } }
    }

    private func meetingReaderSheet(_ row: OpenClawMeetingsLogbookModel.TranscriptRow) -> some View {
        NavigationStack {
            List {
                Section("Summary") {
                    if model.readerSummaryMarkdown.isEmpty {
                        Text("No summary generated yet.")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        if !model.readerSummarySource.isEmpty {
                            Text("Source: \(model.readerSummarySource)")
                                .font(Font.hq(.caption2))
                                .foregroundStyle(Color.hqLabel3)
                        }
                        Text(LocalizedStringKey(model.readerSummaryMarkdown))
                            .font(Font.hq(.footnote))
                            .textSelection(.enabled)
                    }
                    if !model.readerDecisions.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Decisions").font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqLabel2)
                            ForEach(model.readerDecisions, id: \.self) { d in
                                Text("• \(d)").font(Font.hq(.footnote))
                            }
                        }
                    }
                    if !model.readerActionItems.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Action Items").font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqLabel2)
                            ForEach(model.readerActionItems, id: \.self) { a in
                                Text("• \(a)").font(Font.hq(.footnote))
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        Button(model.busy ? "Summarizing…" : "Generate Summary") {
                            Task { await model.summarizeReader() }
                        }
                        .disabled(model.busy || !model.canWrite)
                        Spacer()
                        Menu("Export") {
                            Button("Export Markdown") { Task { await model.exportTranscript(format: "markdown") } }
                            Button("Export JSONL") { Task { await model.exportTranscript(format: "jsonl") } }
                        }
                        .disabled(model.busy)
                    }
                }

                Section("Transcript (\(model.readerUtterances.count))") {
                    HStack(spacing: 8) {
                        TextField("Search inside transcript…", text: $model.readerUtteranceQuery)
                            .submitLabel(.search)
                            .onSubmit { Task { await model.loadReader(appendUtterances: false) } }
                        Button("Find") { Task { await model.loadReader(appendUtterances: false) } }
                            .font(Font.hq(.caption))
                    }
                    if model.readerLoading && model.readerUtterances.isEmpty {
                        ProgressView("Loading transcript…")
                    } else if model.readerUtterances.isEmpty {
                        Text("No utterances matched.")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.readerUtterances) { utt in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(utt.speaker).font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqTint)
                                    Spacer()
                                    if let ts = utt.startedAt {
                                        Text(ts).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel3)
                                    }
                                }
                                Text(utt.text).font(Font.hq(.footnote)).textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                        if model.readerUtteranceCursor != nil {
                            Button("Load More Lines") {
                                Task { await model.loadReader(appendUtterances: true) }
                            }
                            .disabled(model.readerLoading)
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(row.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { model.readerRow = nil }
                }
            }
        }
    }

    @ViewBuilder
    private var logbookSections: some View {
        switch model.logbookDiagnostic {
        case .pluginDisabled:
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Logbook Plugin Disabled").font(Font.hq(.subheadline).weight(.semibold))
                    Text("Enable the bundled Logbook plugin to record screen timeline summaries, daily standups, and activity Q&A.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                    if model.isAdmin {
                        Button(model.busy ? "Enabling…" : "Enable Logbook Plugin") {
                            Task { await model.enableLogbookPlugin() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy)
                    } else {
                        Text("Enabling plugins requires operator.admin scope.").font(Font.hq(.caption)).foregroundStyle(Color.hqOrange)
                    }
                }
                .padding(.vertical, 4)
            } header: { HQSectionLabel { Text("Logbook") } }

        case .serviceNotRunning:
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Logbook Service Is Not Running", systemImage: "pause.circle")
                        .font(Font.hq(.subheadline).weight(.semibold))
                        .foregroundStyle(Color.hqOrange)
                    Text(model.logbookError ?? "The Logbook plugin is enabled, but its background capture/analysis service is currently stopped on the gateway.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
                .padding(.vertical, 4)
            } header: { HQSectionLabel { Text("Logbook Status") } }

        case .noCaptureNode, .none:
            if model.logbookDiagnostic == .noCaptureNode {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("No macOS Capture Node Paired", systemImage: "desktopcomputer")
                            .font(Font.hq(.subheadline).weight(.semibold))
                            .foregroundStyle(Color.hqOrange)
                        Text("Logbook screen capture requires a paired macOS node with `screen.snapshot` permitted (not blocked by `gateway.nodes.commands.deny`).")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                    .padding(.vertical, 4)
                } header: { HQSectionLabel { Text("Capture Setup") } }
            }

            Section {
                if !model.logbookDays.isEmpty {
                    Picker("Day", selection: $model.selectedDay) {
                        ForEach(model.logbookDays) { d in
                            Text("\(d.day) (\(d.cards) cards)").tag(d.day)
                        }
                    }
                    .onChange(of: model.selectedDay) { _, _ in
                        Task { await model.loadLogbookDay() }
                    }
                }
                LabeledContent("Capture State") {
                    let stateText = model.logbookCaptureEnabled
                        ? (model.logbookCapturePaused ? "Paused" : "Active")
                        : "Off"
                    Text(stateText)
                        .foregroundStyle(model.logbookCaptureEnabled && !model.logbookCapturePaused ? Color.hqGreen : Color.hqLabel2)
                }
                if let node = model.logbookNodeName ?? model.logbookNodeId {
                    LabeledContent("Capture Node", value: node)
                }
                if let vm = model.logbookVisionModel {
                    LabeledContent("Vision Model", value: vm)
                }
                if model.logbookPendingFrames > 0 || model.logbookAnalysisRunning {
                    LabeledContent("Pending Frames", value: "\(model.logbookPendingFrames)\(model.logbookAnalysisRunning ? " (Analyzing…)" : "")")
                }
                if let err = model.logbookLastCaptureError {
                    Text("Last capture error: \(err)").font(Font.hq(.caption)).foregroundStyle(Color.hqRed)
                }
                if model.canWrite {
                    HStack(spacing: 12) {
                        Button(model.logbookCapturePaused ? "Resume Capture" : "Pause Capture") {
                            Task { await model.setCapturePaused(!model.logbookCapturePaused) }
                        }
                        .disabled(model.busy)
                        Spacer()
                        Button("Analyze Now") {
                            Task { await model.analyzeNow() }
                        }
                        .disabled(model.busy)
                    }
                }
            } header: { HQSectionLabel { Text("Daily Logbook") } }

            if let stats = model.logbookStats, stats.trackedMs > 0 {
                Section {
                    LabeledContent("Tracked Time", value: formatMinutes(stats.trackedMs))
                    if stats.distractionMs > 0 {
                        LabeledContent("Distractions", value: formatMinutes(stats.distractionMs))
                    }
                    ForEach(stats.categories.prefix(5), id: \.category) { cat in
                        LabeledContent(cat.category.capitalized, value: formatMinutes(cat.ms))
                    }
                } header: { HQSectionLabel { Text("Daily Stats") } }
            }

            Section {
                if model.standupText.isEmpty {
                    Text("No cached standup for this day yet.").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                } else {
                    Text(model.standupText).font(Font.hq(.footnote)).textSelection(.enabled)
                }
                if model.canWrite {
                    Button(model.busy ? "Generating…" : "Regenerate Standup") {
                        Task { await model.regenerateStandup() }
                    }
                    .disabled(model.busy)
                }
            } header: { HQSectionLabel { Text("Daily Standup") } }

            Section {
                HStack {
                    TextField("Ask about \(model.selectedDay.isEmpty ? "your day" : model.selectedDay)…", text: $model.askDraft)
                        .font(Font.hq(.body))
                    Button("Ask") { Task { await model.askLogbook() } }
                        .disabled(model.busy || !model.canWrite || model.askDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if !model.askAnswer.isEmpty {
                    Text(model.askAnswer).font(Font.hq(.footnote)).textSelection(.enabled)
                }
            } header: { HQSectionLabel { Text("Ask Logbook") } }

            Section {
                if model.logbookCards.isEmpty {
                    Text("No timeline cards for this day.").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.logbookCards) { card in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(card.title).font(Font.hq(.subheadline).weight(.medium))
                                Spacer()
                                if !card.category.isEmpty {
                                    Text(card.category).font(Font.hq(.caption2)).foregroundStyle(Color.hqTint)
                                }
                            }
                            if let s = card.startMs, let e = card.endMs {
                                Text("\(formatTime(s)) – \(formatTime(e))\(card.appPrimary.map { " · \($0)" } ?? "")")
                                    .font(Font.hq(.caption2))
                                    .foregroundStyle(Color.hqLabel3)
                            }
                            if !card.summary.isEmpty {
                                Text(card.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                            }
                            if !card.detail.isEmpty {
                                Text(card.detail).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3)
                            }
                            if let frameId = card.keyframeId, frameId > 0, model.canWrite {
                                Button("View Keyframe") {
                                    Task { await model.loadKeyframe(frameId, title: card.title) }
                                }
                                .font(Font.hq(.caption))
                                .disabled(model.busy)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: { HQSectionLabel { Text("Timeline (\(model.logbookCards.count))") } }
        }
    }

    private func formatMinutes(_ ms: Double) -> String {
        let mins = Int(round(ms / 60_000.0))
        if mins >= 60 { return "\(mins / 60)h \(mins % 60)m" }
        return "\(mins)m"
    }

    private func formatTime(_ ms: Double) -> String {
        Date(timeIntervalSince1970: ms / 1000.0).formatted(date: .omitted, time: .shortened)
    }
}
