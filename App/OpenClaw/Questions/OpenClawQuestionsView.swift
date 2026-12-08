// OpenClaw Questions Inbox & Responder (`question.list`, `question.get`, `question.resolve`).
// Supports multi-question records, single/multi-select options (honoring `option.value ?? option.label`),
// free-text & `answerFormat == "lines"`, external links (`OpenClawAuthBrowser`), secret-flagged fields
// (`SecureField`), and secret-store bindings (`secretStore.name`, `allowedHosts`, `secretStoreExisting`).

import SwiftUI
import UIKit

@MainActor
enum OpenClawQuestionsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawQuestionsModel(client: client, account: account)
        let page = MorePageController(
            title: "Questions",
            identifier: "openclaw-questions.page",
            OpenClawQuestionsView(model: model)
        )
        page.retained = [model]
        page.onAppear = { [weak model] in
            Task { await model?.load() }
        }
        return page
    }
}

nonisolated struct OpenClawQuestionOption: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var value: String
    var description: String?
}

nonisolated struct OpenClawQuestionSecretStore: Equatable, Sendable {
    var name: String
    var kind: String // "secret" | "env"
    var allowedHosts: [String]
    var reason: String?
    var existingUpdatedAtMs: Int?
    var existingUpdatedBy: String?
}

nonisolated struct OpenClawQuestionItem: Identifiable, Equatable, Sendable {
    var id: String // questionId
    var header: String
    var question: String
    var url: String?
    var options: [OpenClawQuestionOption]
    var multiSelect: Bool
    var isLinesFormat: Bool
    var allowEmpty: Bool
    var defaultAnswers: [String]
    var isOther: Bool
    var isSecret: Bool
    var presentation: String?
    var secretStore: OpenClawQuestionSecretStore?
}

nonisolated struct OpenClawQuestionRecord: Identifiable, Equatable, Sendable {
    var id: String
    var status: String
    var agentId: String?
    var sessionKey: String?
    var createdAtMs: Int?
    var expiresAtMs: Int?
    var questions: [OpenClawQuestionItem]

    static func parse(_ raw: JSONValue) -> OpenClawQuestionRecord? {
        let obj = raw["question"]?.object != nil ? raw["question"]! : raw
        guard let id = obj["id"]?.string, !id.isEmpty else { return nil }
        let items: [OpenClawQuestionItem] = (obj["questions"]?.array ?? []).enumerated().compactMap { idx, q in
            guard let qid = q["questionId"]?.string, !qid.isEmpty,
                  let text = q["question"]?.string, !text.isEmpty else { return nil }
            let opts: [OpenClawQuestionOption] = (q["options"]?.array ?? []).enumerated().compactMap { oIdx, opt in
                guard let label = opt["label"]?.string, !label.isEmpty else { return nil }
                let val = opt["value"]?.string.flatMap { $0.isEmpty ? nil : $0 } ?? label
                return OpenClawQuestionOption(
                    id: "\(oIdx):\(val)",
                    label: label,
                    value: val,
                    description: opt["description"]?.string
                )
            }
            var secretStore: OpenClawQuestionSecretStore?
            if let ss = q["secretStore"]?.object, let name = ss["name"]?.string, !name.isEmpty {
                let existing = q["secretStoreExisting"]?.object
                secretStore = OpenClawQuestionSecretStore(
                    name: name,
                    kind: ss["kind"]?.string ?? "secret",
                    allowedHosts: (ss["allowedHosts"]?.array ?? []).compactMap(\.string),
                    reason: ss["reason"]?.string,
                    existingUpdatedAtMs: existing?["updatedAtMs"]?.int,
                    existingUpdatedBy: existing?["updatedBy"]?.string
                )
            }
            return OpenClawQuestionItem(
                id: qid.isEmpty ? "q-\(idx)" : qid,
                header: q["header"]?.string ?? "",
                question: text,
                url: q["url"]?.string,
                options: opts,
                multiSelect: q["multiSelect"]?.bool == true,
                isLinesFormat: q["answerFormat"]?.string == "lines",
                allowEmpty: q["allowEmpty"]?.bool == true,
                defaultAnswers: (q["defaultAnswers"]?.array ?? []).compactMap(\.string),
                isOther: q["isOther"]?.bool ?? false,
                isSecret: q["isSecret"]?.bool == true || secretStore != nil,
                presentation: q["presentation"]?.string ?? obj["presentation"]?.string,
                secretStore: secretStore
            )
        }
        guard !items.isEmpty else { return nil }
        return OpenClawQuestionRecord(
            id: id,
            status: obj["status"]?.string ?? "pending",
            agentId: obj["agentId"]?.string,
            sessionKey: obj["sessionKey"]?.string,
            createdAtMs: obj["createdAtMs"]?.int,
            expiresAtMs: obj["expiresAtMs"]?.int,
            questions: items
        )
    }
}

@MainActor @Observable
final class OpenClawQuestionsModel {
    @ObservationIgnored let client: any GatewayClient
    let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()

    var records: [OpenClawQuestionRecord] = []
    var selected: OpenClawQuestionRecord?
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // Active question sheet drafts keyed by questionId
    var selectedSingle: [String: String] = [:] // qid -> option.value
    var selectedMulti: [String: Set<String>] = [:] // qid -> set of option.value
    var textDrafts: [String: String] = [:]
    var allowedHostsDraft: String = ""

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var scopeBlocked: Bool {
        guard let h = handshake, h.isPopulated else { return false }
        return !h.hasScope("operator.questions", method: "question.list")
    }

    var methodUnsupported: Bool {
        guard let h = handshake, h.isPopulated else { return false }
        return !h.supportsMethod("question.list")
    }

    func load() async {
        guard !scopeBlocked, !methodUnsupported else { return }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("question.list", params: .object([:]), timeout: .seconds(15))
            let arr = res["questions"]?.array ?? res.array ?? []
            records = arr.compactMap(OpenClawQuestionRecord.parse)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func openRecord(_ record: OpenClawQuestionRecord) async {
        errorMessage = nil
        noticeMessage = nil
        // Refresh full record via `question.get` in case options or secretStoreExisting updated.
        var fresh = record
        if let res = try? await client.openClawNativeRequest("question.get", params: .object(["id": .string(record.id)]), timeout: .seconds(10)),
           let parsed = OpenClawQuestionRecord.parse(res) {
            fresh = parsed
        }
        selectedSingle = [:]
        selectedMulti = [:]
        textDrafts = [:]
        allowedHostsDraft = ""

        for q in fresh.questions {
            if !q.defaultAnswers.isEmpty {
                if q.multiSelect {
                    selectedMulti[q.id] = Set(q.defaultAnswers)
                } else if q.options.contains(where: { $0.value == q.defaultAnswers.first }) {
                    selectedSingle[q.id] = q.defaultAnswers.first
                } else {
                    textDrafts[q.id] = q.isLinesFormat ? q.defaultAnswers.joined(separator: "\n") : (q.defaultAnswers.first ?? "")
                }
            }
            if let ss = q.secretStore, ss.kind == "secret", !ss.allowedHosts.isEmpty {
                allowedHostsDraft = ss.allowedHosts.joined(separator: ", ")
            }
        }
        selected = fresh
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    func submitSelected() async {
        guard let rec = selected else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }

        var answersMap: [String: JSONValue] = [:]
        var hasSecretKindStore = false
        for q in rec.questions {
            if q.secretStore?.kind == "secret" { hasSecretKindStore = true }
            var values: [String] = []
            if q.multiSelect {
                let picked = q.options.filter { selectedMulti[q.id]?.contains($0.value) == true }.map(\.value)
                values.append(contentsOf: picked)
                let extra = (textDrafts[q.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !extra.isEmpty {
                    if q.isLinesFormat {
                        values.append(contentsOf: extra.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
                    } else {
                        values.append(extra)
                    }
                }
            } else if let picked = selectedSingle[q.id], !picked.isEmpty {
                values = [picked]
            } else {
                let raw = textDrafts[q.id] ?? ""
                let preserveWhitespace = q.isSecret || q.presentation?.lowercased() == "form"
                let typed = preserveWhitespace ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !typed.isEmpty {
                    if q.isLinesFormat && !preserveWhitespace {
                        values = typed.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    } else if q.isLinesFormat {
                        values = typed.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.isEmpty }
                    } else {
                        values = [typed]
                    }
                }
            }
            if values.isEmpty && !q.allowEmpty {
                errorMessage = "Please answer \"\(q.header.isEmpty ? q.question : q.header)\" before submitting."
                return
            }
            answersMap[q.id] = .array(values.map(JSONValue.string))
        }

        var params: [String: JSONValue] = [
            "id": .string(rec.id),
            "answers": .object(["answers": .object(answersMap)]),
        ]
        if hasSecretKindStore {
            let hosts = allowedHostsDraft
                .split(whereSeparator: { $0 == "," || $0.isNewline })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !hosts.isEmpty {
                params["secretStoreAllowedHosts"] = .array(hosts.map(JSONValue.string))
            }
        }

        do {
            _ = try await client.openClawNativeRequest("question.resolve", params: .object(params), timeout: .seconds(25))
            clearDrafts()
            selected = nil
            noticeMessage = "Answer submitted."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func clearDrafts() {
        selectedSingle = [:]
        selectedMulti = [:]
        textDrafts = [:]
        allowedHostsDraft = ""
    }

    func cancelSelected() async {
        guard let rec = selected else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("question.resolve", params: .object([
                "id": .string(rec.id),
                "cancel": .bool(true),
            ]), timeout: .seconds(20))
            clearDrafts()
            selected = nil
            noticeMessage = "Question skipped."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawQuestionsView: View {
    @Bindable var model: OpenClawQuestionsModel

    var body: some View {
        Group {
            if model.methodUnsupported {
                OpenClawScopeGateView(
                    symbol: "questionmark.bubble",
                    title: "Questions Not Available",
                    message: "This OpenClaw gateway does not advertise the `question.list` method."
                )
            } else if model.scopeBlocked {
                OpenClawScopeGateView(
                    symbol: "lock.shield",
                    title: "Permission Required",
                    message: "Your operator token needs `operator.questions` (or `operator.admin`) to answer OpenClaw questions."
                )
            } else {
                List {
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
                    if model.loading && model.records.isEmpty {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Loading pending questions…")
                                    .font(Font.hq(.subheadline))
                                    .foregroundStyle(Color.hqLabel2)
                            }
                        }
                    } else if model.records.isEmpty {
                        Section {
                            HQEmptyStateView(
                                symbol: "questionmark.bubble",
                                title: "No Pending Questions",
                                text: "When an agent asks a structured question or requests a secret, it appears here and in its chat.",
                                placement: .inline
                            )
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        Section {
                            ForEach(model.records) { rec in
                                Button {
                                    Task { await model.openRecord(rec) }
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack {
                                            Text(rec.questions.first?.header.isEmpty == false ? rec.questions[0].header : "Agent Question")
                                                .font(Font.hq(.body).weight(.semibold))
                                                .foregroundStyle(Color.hqLabel)
                                            Spacer()
                                            if rec.questions.contains(where: { $0.secretStore != nil }) {
                                                Label("Secret", systemImage: "key.fill")
                                                    .font(Font.hq(.caption2).weight(.semibold))
                                                    .foregroundStyle(Color.hqOrange)
                                            }
                                            if let exp = rec.expiresAtMs {
                                                let secs = max(0, Int((Double(exp) / 1000.0) - Date().timeIntervalSince1970))
                                                Text(secs > 60 ? "\(secs / 60)m left" : "\(secs)s left")
                                                    .font(Font.hq(.caption2).monospacedDigit())
                                                    .foregroundStyle(Color.hqLabel2)
                                            }
                                        }
                                        Text(rec.questions.first?.question ?? "")
                                            .font(Font.hq(.subheadline))
                                            .foregroundStyle(Color.hqLabel2)
                                            .lineLimit(2)
                                        if let agent = rec.agentId {
                                            Text("\(agent) · \(rec.questions.count) question\(rec.questions.count == 1 ? "" : "s")")
                                                .font(Font.hq(.caption2))
                                                .foregroundStyle(Color.hqLabel3)
                                        }
                                    }
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.plain)
                            }
                        } header: {
                            HQSectionLabel { Text("Pending Questions (\(model.records.count))") }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .hqGroupedPage()
                .refreshable { await model.load() }
            }
        }
        .onOpenClawEvents(client: model.client, matching: ["question.requested", "question.resolved"]) { _ in
            await model.load()
        }
        .sheet(item: $model.selected) { rec in
            OpenClawQuestionResponderSheet(model: model, record: rec)
        }
    }
}

private struct OpenClawQuestionResponderSheet: View {
    @Bindable var model: OpenClawQuestionsModel
    let record: OpenClawQuestionRecord

    var body: some View {
        NavigationStack {
            Form {
                if let err = model.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }
                ForEach(record.questions) { q in
                    Section {
                        Text(q.question)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel)

                        if let urlStr = q.url, !urlStr.isEmpty {
                            HStack {
                                Button {
                                    model.openExternalURL(urlStr)
                                } label: {
                                    Label("Open Link", systemImage: "safari")
                                }
                                Spacer()
                                Button {
                                    UIPasteboard.general.string = urlStr
                                } label: {
                                    Label("Copy", systemImage: "doc.on.doc")
                                        .font(Font.hq(.caption))
                                }
                            }
                        }

                        if let ss = q.secretStore {
                            VStack(alignment: .leading, spacing: 4) {
                                Label("Saves directly to Gateway \(ss.kind == "env" ? "Environment" : "Secret Store"): \(ss.name)", systemImage: "lock.fill")
                                    .font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(Color.hqOrange)
                                if let reason = ss.reason, !reason.isEmpty {
                                    Text(reason)
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                if ss.existingUpdatedAtMs != nil {
                                    Text("An existing value is already stored; submitting replaces it.")
                                        .font(Font.hq(.caption2))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                            }
                            .padding(.vertical, 2)
                        }

                        if !q.options.isEmpty {
                            ForEach(q.options) { opt in
                                Button {
                                    if q.multiSelect {
                                        var set = model.selectedMulti[q.id] ?? []
                                        if set.contains(opt.value) { set.remove(opt.value) } else { set.insert(opt.value) }
                                        model.selectedMulti[q.id] = set
                                    } else {
                                        model.selectedSingle[q.id] = opt.value
                                        model.textDrafts[q.id] = ""
                                    }
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(opt.label).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                            if let desc = opt.description, !desc.isEmpty {
                                                Text(desc).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                            }
                                        }
                                        Spacer()
                                        let chosen = q.multiSelect
                                            ? (model.selectedMulti[q.id]?.contains(opt.value) == true)
                                            : (model.selectedSingle[q.id] == opt.value)
                                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(chosen ? Color.hqTint : Color.hqLabel3)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if q.options.isEmpty || q.isOther {
                            let binding = Binding(
                                get: { model.textDrafts[q.id] ?? "" },
                                set: { newVal in
                                    model.textDrafts[q.id] = newVal
                                    if !q.multiSelect && !newVal.isEmpty {
                                        model.selectedSingle[q.id] = nil
                                    }
                                }
                            )
                            if q.isSecret {
                                SecureField(q.secretStore != nil ? "Enter secret value…" : "Enter secret answer…", text: binding)
                                    .font(Font.hq(.body))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            } else if q.isLinesFormat {
                                TextField("One entry per line…", text: binding, axis: .vertical)
                                    .lineLimit(3...8)
                                    .font(Font.hq(.body))
                            } else {
                                TextField(q.options.isEmpty ? "Type your answer…" : "Or type another answer…", text: binding, axis: .vertical)
                                    .lineLimit(1...4)
                                    .font(Font.hq(.body))
                            }
                        }

                        if let ss = q.secretStore, ss.kind == "secret" {
                            TextField("Allowed hosts (comma-separated, optional)", text: $model.allowedHostsDraft)
                                .font(Font.hq(.footnote))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    } header: {
                        HQSectionLabel { Text(q.header.isEmpty ? "Question" : q.header) }
                    }
                }

                Section {
                    Button(model.busy ? "Submitting…" : "Submit Answer") {
                        Task { await model.submitSelected() }
                    }
                    .disabled(model.busy)

                    Button("Skip / Cancel Question", role: .destructive) {
                        Task { await model.cancelSelected() }
                    }
                    .disabled(model.busy)
                }
            }
            .hqGroupedPage()
            .navigationTitle("Answer Question")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        model.clearDrafts()
                        model.selected = nil
                    }
                }
            }
        }
    }
}
