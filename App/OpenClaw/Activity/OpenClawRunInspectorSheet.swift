// Structured Run Inspector (`audit.run.inspect` with `runId` OR `executionId`, `ambiguous` candidate selection,
// `decisionDisplays`, `coverage`, and cursor pagination) plus shared Artifact/Transcript Share Sheet helper.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawShareHelper {
    /// Writes `data` to a temporary file named `filename` and presents the native iOS / Mac Catalyst share sheet.
    static func share(data: Data, filename: String) {
        let safe = filename.replacingOccurrences(of: "/", with: "_")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe.isEmpty ? "export.bin" : safe)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        guard let host = FailureAlert.topmost(MainTabController.current) else { return }
        if let pop = sheet.popoverPresentationController {
            pop.sourceView = host.view
            pop.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        host.present(sheet, animated: true)
    }

    @concurrent
    static func decodeBase64(_ b64: String) async -> Data? {
        Data(base64Encoded: b64, options: .ignoreUnknownCharacters)
    }

    @concurrent
    static func decodeImage(fromBase64 b64: String) async -> UIImage? {
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }
}

@MainActor @Observable
final class OpenClawRunInspectorModel {
    struct CandidateExecution: Identifiable, Hashable {
        var id: String { executionId }
        var executionId: String
        var label: String
    }

    struct DecisionDisplay: Identifiable, Hashable {
        var id: String
        var title: String
        var outcome: String
        var summary: String
        var detail: String
    }

    struct IdentityFact: Identifiable, Hashable {
        var id: String { label }
        var label: String
        var value: String
    }

    @ObservationIgnored let client: any GatewayClient

    var queryRunId: String
    var queryExecutionId: String
    var runStatus = ""
    var identityState = ""
    var coverageSummary = ""
    /// `coverage.state` as the gateway sent it: enforced, attribution-only, unattributed, unknown, unsupported.
    var coverageState = ""
    var runToolName = ""
    var runSession = ""
    var runRecordedAtMs: Double?
    /// The identity context's facts that came with a readable value, in the web inspector's order.
    var identityFacts: [IdentityFact] = []
    var candidates: [CandidateExecution] = []
    var decisions: [DecisionDisplay] = []
    var nextDecisionCursor: String?
    var nextExecutionCursor: String?
    var rawJSON = ""
    var showRawJSON = false
    var loading = false
    var errorMessage: String?
    private var inspectedRun = ""
    private var inspectedExecution = ""
    private var run: String { queryRunId.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var execution: String { queryExecutionId.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canInspect: Bool { !loading && (run.isEmpty != execution.isEmpty) }
    var showsResult: Bool { !runStatus.isEmpty && run == inspectedRun && execution == inspectedExecution }

    init(client: any GatewayClient, runId: String = "", executionId: String = "") {
        self.client = client
        self.queryRunId = runId
        self.queryExecutionId = executionId
    }

    func inspect(appendDecisions: Bool = false, appendExecutions: Bool = false) async {
        guard !loading else { return }
        let rid = run
        let eid = execution
        guard !rid.isEmpty || !eid.isEmpty else {
            errorMessage = "Enter a Run ID or Execution ID."
            return
        }
        loading = true
        errorMessage = nil
        defer { loading = false }

        // OpenClaw `AuditRunInspectParamsSchema` takes EITHER `runId` XOR `executionId`!
        var params: [String: JSONValue] = ["decisionLimit": .number(30)]
        if !eid.isEmpty {
            params["executionId"] = .string(eid)
        } else {
            params["runId"] = .string(rid)
            params["executionLimit"] = .number(25)
            if appendExecutions, let ec = nextExecutionCursor, !ec.isEmpty {
                params["executionCursor"] = .string(ec)
            }
        }
        if appendDecisions, let dc = nextDecisionCursor, !dc.isEmpty {
            params["decisionCursor"] = .string(dc)
        }

        do {
            let res = try await client.openClawNativeRequest("audit.run.inspect", params: .object(params), timeout: .seconds(15))
            guard self.run == rid, execution == eid, !Task.isCancelled else { return }
            inspectedRun = rid
            inspectedExecution = eid
            coverageSummary = ""
            runStatus = res["run"]?["status"]?.string ?? "unknown"
            identityState = res["identity"]?["state"]?.string ?? ""

            let run = res["run"]
            runToolName = RosterText.trimmed(run?["toolName"]) ?? RosterText.trimmed(run?["tool"]) ?? ""
            runSession = RosterText.trimmed(run?["sessionLabel"]) ?? RosterText.trimmed(run?["sessionKey"]) ?? ""
            runRecordedAtMs = run?["recordedAt"]?.double ?? run?["occurredAt"]?.double ?? run?["startedAt"]?.double
            coverageState = RosterText.trimmed(res["coverage"]?["state"]) ?? ""
            identityFacts = Self.parseIdentityFacts(res["identity"]?["context"])

            if let cov = res["coverage"] {
                if let s = cov.string {
                    coverageSummary = s
                } else if let obj = cov.object {
                    coverageSummary = obj.keys.sorted().compactMap { k in
                        guard let v = obj[k] else { return nil }
                        return "\(k): \(v.string ?? v.bool.map(String.init) ?? v.int.map(String.init) ?? "")"
                    }.joined(separator: " · ")
                }
            }

            let rawCandidates = res["identity"]?["candidates"]?.array ?? res["executions"]?.array ?? []
            let parsedCands: [CandidateExecution] = rawCandidates.compactMap { c in
                guard let exId = RosterText.trimmed(c["executionId"]) ?? RosterText.trimmed(c["id"]) else { return nil }
                let label = [RosterText.trimmed(c["agentId"]), RosterText.trimmed(c["status"]), exId]
                    .compactMap { $0 }.joined(separator: " · ")
                return CandidateExecution(executionId: exId, label: label)
            }
            if appendExecutions {
                let seen = Set(candidates.map(\.executionId))
                candidates.append(contentsOf: parsedCands.filter { !seen.contains($0.executionId) })
            } else if !appendDecisions {
                candidates = parsedCands
            }

            let rawDecisions = res["decisionDisplays"]?.array ?? []
            let parsedDecs: [DecisionDisplay] = rawDecisions.enumerated().map { idx, d in
                let id = RosterText.trimmed(d["id"]) ?? RosterText.trimmed(d["decisionId"]) ?? "dec-\(decisions.count + idx)"
                let title = RosterText.trimmed(d["title"]) ?? RosterText.trimmed(d["kind"]) ?? RosterText.trimmed(d["action"]) ?? "Decision"
                let outcome = RosterText.trimmed(d["outcome"]) ?? RosterText.trimmed(d["status"]) ?? ""
                let summary = RosterText.trimmed(d["summary"]) ?? RosterText.trimmed(d["reason"]) ?? ""
                let detail = RosterText.trimmed(d["detail"]) ?? RosterText.trimmed(d["evidence"]) ?? ""
                return DecisionDisplay(id: id, title: title, outcome: outcome, summary: summary, detail: detail)
            }
            if appendDecisions {
                let seen = Set(decisions.map(\.id))
                decisions.append(contentsOf: parsedDecs.filter { !seen.contains($0.id) })
            } else if !appendExecutions {
                decisions = parsedDecs
            }

            if !appendExecutions { nextDecisionCursor = RosterText.trimmed(res["nextDecisionCursor"]) }
            if !appendDecisions { nextExecutionCursor = RosterText.trimmed(res["nextExecutionCursor"]) }

            if let data = try? res.encoded(),
               let obj = try? JSONSerialization.jsonObject(with: data),
               let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
               let str = String(data: pretty, encoding: .utf8) {
                rawJSON = str
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// The facts the web inspector lists under "Identity and authority", each with the first readable value it has.
    private static func parseIdentityFacts(_ context: JSONValue?) -> [IdentityFact] {
        guard let context, context.object != nil else { return [] }
        let order: [(key: String, label: String)] = [
            ("invoker", "Invoker"), ("representedSubject", "Represented subject"), ("sponsor", "Sponsor"),
            ("agentPrincipal", "Agent principal"), ("agentDefinition", "Agent definition"),
            ("runtimeInstance", "Runtime instance"), ("trustDomain", "Trust domain"), ("ingress", "Ingress"),
        ]
        let fields = ["label", "principalReference", "domainReference", "runtimeReference", "definitionReference",
                      "sourceReference", "kind", "value"]
        return order.compactMap { item in
            guard let raw = context[item.key] else { return nil }
            if let text = RosterText.trimmed(raw) { return IdentityFact(label: item.label, value: text) }
            for field in fields {
                if let text = RosterText.trimmed(raw[field]) { return IdentityFact(label: item.label, value: text) }
            }
            return nil
        }
    }

    /// The whole answer as a file, for the share sheet.
    func shareSummary() {
        guard !rawJSON.isEmpty, let data = rawJSON.data(using: .utf8) else { return }
        OpenClawShareHelper.share(data: data, filename: "run-inspector.json")
    }
}

/// The inspector as a sheet (a phone, or any narrow window): the column under a bar with Share and Done.
struct OpenClawRunInspectorSheet: View {
    @Bindable var model: OpenClawRunInspectorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OCPage {
                OpenClawRunInspectorBody(model: model)
            }
            .navigationTitle("Run inspector")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                if !model.queryRunId.isEmpty || !model.queryExecutionId.isEmpty {
                    await model.inspect()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { model.shareSummary() } label: { Image(systemName: "square.and.arrow.up") }
                        .disabled(model.rawJSON.isEmpty)
                        .accessibilityLabel("Share run summary")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// The inspector as a side panel beside the page (a wide window): its own head with Share and Close.
struct OpenClawRunInspectorPanel: View {
    @Bindable var model: OpenClawRunInspectorModel
    var close: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: dp(14)) {
                HStack(spacing: dp(6)) {
                    Text("Run inspector")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Button { model.shareSummary() } label: { Image(systemName: "square.and.arrow.up") }
                        .ocButton(.ghost, iconOnly: true)
                        .disabled(model.rawJSON.isEmpty)
                        .accessibilityLabel("Share run summary")
                    Button(action: close) { Image(systemName: "xmark") }
                        .ocButton(.ghost, iconOnly: true)
                        .accessibilityLabel("Close run inspector")
                }
                OpenClawRunInspectorBody(model: model)
            }
            .padding(dp(14))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(OCColor.page)
        .tint(OCColor.accentText)
        .task {
            if !model.queryRunId.isEmpty || !model.queryExecutionId.isEmpty {
                await model.inspect()
            }
        }
        .accessibilityIdentifier("openclaw.activity.inspector")
    }
}

/// The inspector's column, in the web inspector's order: lookup, the warning and coverage, run summary, identity,
/// matching executions, decision receipts.
struct OpenClawRunInspectorBody: View {
    @Bindable var model: OpenClawRunInspectorModel

    var body: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            if let err = model.errorMessage {
                OCNotice(err, tone: .bad)
            }
            lookup
            if model.showsResult {
                coverage
                summary
                if !model.identityFacts.isEmpty { identity }
                if !model.candidates.isEmpty { executions }
                receipts
                if !model.rawJSON.isEmpty {
                    OCFold("Raw audit payload", isOpen: $model.showRawJSON) {
                        OCCode(model.rawJSON).padding(dp(10))
                    }
                }
            }
        }
    }

    private var lookup: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(spacing: dp(8)) {
                TextField("Run ID", text: $model.queryRunId)
                    .ocField(mono: true)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: model.queryRunId) { _, next in
                        if !next.isEmpty { model.queryExecutionId = "" }
                    }
                    .accessibilityLabel("Run ID")
                TextField("Execution ID", text: $model.queryExecutionId)
                    .ocField(mono: true)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onChange(of: model.queryExecutionId) { _, next in
                        if !next.isEmpty { model.queryRunId = "" }
                    }
                    .accessibilityLabel("Execution ID")
            }
            .submitLabel(.search)
            .onSubmit { if model.canInspect { Task { await model.inspect() } } }
            Button(model.loading ? "Inspecting…" : "Inspect") {
                Task { await model.inspect() }
            }
            .ocButton(.primary, fullWidth: true)
            .disabled(!model.canInspect)
            OCHint("Enter either a run ID or an execution ID.")
        }
    }

    private var coverageLabel: String {
        switch model.coverageState {
        case "enforced": "Enforced"
        case "attribution-only": "Attribution only"
        case "unattributed": "Unattributed"
        case "unsupported": "Unsupported"
        case "": "Inspection coverage"
        default: "Unknown"
        }
    }

    private var coverageTone: OCTone {
        switch model.coverageState {
        case "enforced": .ok
        case "attribution-only", "unattributed": .warn
        default: .neutral
        }
    }

    @ViewBuilder private var coverage: some View {
        OCNotice("Best-effort audit warning: for operational diagnostics, not a lossless compliance record.", tone: .warn)
        OCCard(spacing: 4) {
            Text(coverageLabel)
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(coverageTone == .neutral ? Color.hqLabel : coverageTone.color)
            Text(model.identityState.isEmpty
                 ? "Inspection coverage."
                 : "Inspection coverage. Evidence state: \(OpenClawActivityWords.status(model.identityState)).")
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
            if !model.coverageSummary.isEmpty {
                OCHint(model.coverageSummary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: some View {
        OCSection("Run summary") {
            OCRows {
                OCRow("Status", trailing: {
                    OCChip(OpenClawActivityWords.status(model.runStatus), tone: OpenClawActivityWords.tone(model.runStatus))
                })
                if !model.identityState.isEmpty {
                    OCRow("Identity", value: OpenClawActivityWords.status(model.identityState))
                }
                if !model.runToolName.isEmpty {
                    OCRow("Tool call", value: model.runToolName, monoValue: true)
                }
                if !model.runSession.isEmpty {
                    OCRow("Session", value: model.runSession)
                }
                if let ms = model.runRecordedAtMs, ms > 0 {
                    OCRow("Recorded at", value: Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .standard))
                }
            }
        }
    }

    private var identity: some View {
        OCSection("Identity and authority") {
            OCRows {
                ForEach(model.identityFacts) { fact in
                    OCRow(fact.label, value: fact.value, monoValue: true)
                }
            }
        }
    }

    private var executions: some View {
        OCSection("Matching executions", count: model.candidates.count) {
            OCRows {
                ForEach(model.candidates) { candidate in
                    Button {
                        model.queryRunId = ""
                        model.queryExecutionId = candidate.executionId
                        Task { await model.inspect() }
                    } label: {
                        HStack(spacing: dp(8)) {
                            Text(candidate.label)
                                .font(OCLook.mono)
                                .foregroundStyle(Color.hqLabel)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(Font.hq(.footnote, weight: .semibold))
                                .foregroundStyle(Color.hqLabel3)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, dp(16))
                        .padding(.vertical, dp(10))
                        .contentShape(Rectangle())
                    }
                    .ocPress()
                    .disabled(model.loading)
                    .accessibilityLabel("Inspect execution \(candidate.label)")
                }
            }
            if model.nextExecutionCursor != nil {
                Button("Load more executions") {
                    Task { await model.inspect(appendExecutions: true) }
                }
                .ocButton(.secondary, fullWidth: true)
                .disabled(model.loading)
            }
        }
    }

    private var receipts: some View {
        OCSection("Decision receipts", count: model.decisions.count,
                  hint: model.decisions.isEmpty ? nil : "Decision receipts are read-only.") {
            if model.decisions.isEmpty {
                OCCard {
                    Text(model.loading ? "Loading decisions…" : "No decision receipts returned.")
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else {
                ForEach(model.decisions) { decision in
                    OpenClawRunInspectorReceipt(decision: decision)
                }
                if model.nextDecisionCursor != nil {
                    Button("Load more receipts") {
                        Task { await model.inspect(appendDecisions: true) }
                    }
                    .ocButton(.secondary, fullWidth: true)
                    .disabled(model.loading)
                }
            }
        }
    }
}

/// One decision receipt: the outcome chip, what was decided on, the recorded reason.
private struct OpenClawRunInspectorReceipt: View {
    var decision: OpenClawRunInspectorModel.DecisionDisplay

    var body: some View {
        OCCard(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                if !decision.outcome.isEmpty {
                    OCChip(OpenClawActivityWords.status(decision.outcome), tone: OpenClawActivityWords.tone(decision.outcome))
                }
                Text(decision.title)
                    .font(Font.hq(.subheadline, weight: .medium))
                    .foregroundStyle(Color.hqLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if !decision.summary.isEmpty {
                Text(decision.summary)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !decision.detail.isEmpty {
                Text(decision.detail)
                    .font(Font.hq(.caption2))
                    .foregroundStyle(Color.hqLabel3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
