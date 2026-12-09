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

    @ObservationIgnored let client: any GatewayClient

    var queryRunId: String
    var queryExecutionId: String
    var runStatus = ""
    var identityState = ""
    var coverageSummary = ""
    var candidates: [CandidateExecution] = []
    var decisions: [DecisionDisplay] = []
    var nextDecisionCursor: String?
    var nextExecutionCursor: String?
    var rawJSON = ""
    var showRawJSON = false
    var loading = false
    var errorMessage: String?

    init(client: any GatewayClient, runId: String = "", executionId: String = "") {
        self.client = client
        self.queryRunId = runId
        self.queryExecutionId = executionId
    }

    func inspect(appendDecisions: Bool = false, appendExecutions: Bool = false) async {
        let rid = queryRunId.trimmingCharacters(in: .whitespacesAndNewlines)
        let eid = queryExecutionId.trimmingCharacters(in: .whitespacesAndNewlines)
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
            runStatus = res["run"]?["status"]?.string ?? "unknown"
            identityState = res["identity"]?["state"]?.string ?? ""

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
            } else {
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
            } else {
                decisions = parsedDecs
            }

            nextDecisionCursor = RosterText.trimmed(res["nextDecisionCursor"])
            nextExecutionCursor = RosterText.trimmed(res["nextExecutionCursor"])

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
}

struct OpenClawRunInspectorSheet: View {
    @Bindable var model: OpenClawRunInspectorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let err = model.errorMessage {
                    Section {
                        Text(err).font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
                    }
                }

                Section("Lookup (`runId` XOR `executionId`)") {
                    TextField("Run ID", text: $model.queryRunId)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: model.queryRunId) { _, next in
                            if !next.isEmpty { model.queryExecutionId = "" }
                        }
                    TextField("Execution ID", text: $model.queryExecutionId)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onChange(of: model.queryExecutionId) { _, next in
                            if !next.isEmpty { model.queryRunId = "" }
                        }
                    Button(model.loading ? "Inspecting…" : "Inspect") {
                        Task { await model.inspect() }
                    }
                    .disabled(model.loading)
                }

                if !model.runStatus.isEmpty {
                    Section("Run Summary") {
                        LabeledContent("Status", value: model.runStatus)
                        if !model.identityState.isEmpty {
                            LabeledContent("Identity", value: model.identityState)
                        }
                        if !model.coverageSummary.isEmpty {
                            Text(model.coverageSummary)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                }

                if !model.candidates.isEmpty {
                    Section("Execution Candidates (\(model.candidates.count))") {
                        ForEach(model.candidates) { c in
                            Button(c.label) {
                                model.queryRunId = ""
                                model.queryExecutionId = c.executionId
                                Task { await model.inspect() }
                            }
                            .font(Font.hqSystem(.caption, design: .monospaced))
                        }
                        if model.nextExecutionCursor != nil {
                            Button("Load More Candidates") {
                                Task { await model.inspect(appendExecutions: true) }
                            }
                            .disabled(model.loading)
                        }
                    }
                }

                Section("Policy & Tool Decisions (\(model.decisions.count))") {
                    if model.decisions.isEmpty {
                        Text(model.loading ? "Loading decisions…" : "No decision displays returned.")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.decisions) { d in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(d.title).font(Font.hq(.subheadline).weight(.medium))
                                    Spacer()
                                    if !d.outcome.isEmpty {
                                        Text(d.outcome).font(Font.hq(.caption).weight(.semibold)).foregroundStyle(Color.hqTint)
                                    }
                                }
                                if !d.summary.isEmpty {
                                    Text(d.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                }
                                if !d.detail.isEmpty {
                                    Text(d.detail).font(Font.hq(.caption2)).foregroundStyle(Color.hqLabel3)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        if model.nextDecisionCursor != nil {
                            Button("Load More Decisions") {
                                Task { await model.inspect(appendDecisions: true) }
                            }
                            .disabled(model.loading)
                        }
                    }
                }

                if !model.rawJSON.isEmpty {
                    Section {
                        DisclosureGroup("Raw Audit Payload", isExpanded: $model.showRawJSON) {
                            Text(model.rawJSON)
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Run Inspector")
            .task {
                if !model.queryRunId.isEmpty || !model.queryExecutionId.isEmpty {
                    await model.inspect()
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
