// OpenClaw Questions Inbox & Responder (`question.list`, `question.get`, `question.resolve`).
// Supports multi-question records, single/multi-select options (honoring `option.value ?? option.label`),
// free-text & `answerFormat == "lines"`, external links (`OpenClawAuthBrowser`), secret-flagged fields
// (`SecureField`), and secret-store bindings (`secretStore.name`, `allowedHosts`, `secretStoreExisting`).
//
// [openclaw-look] The page is laid out once from the look kit (OpenClawLookKit.swift). Each waiting request is the
// web's question card, answered in place: one step at a time with Back / Next, Submit on the last. The others sit
// folded; a wide pane lists them at the left with the open request's steps. "Just answered" is kept for this visit.

import SwiftUI
import UIKit

@MainActor
enum OpenClawQuestionsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawQuestionsModel(client: client, account: account)
        let page = MorePageController(
            title: OpenClawPageTitle.questions,
            identifier: "openclaw-questions.page",
            OpenClawQuestionsView(model: model)
        )
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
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

    /// The folded card's bold line.
    var title: String { questions.first?.question ?? "Question" }
    var hasSecret: Bool { questions.contains { $0.isSecret } }
    /// Every question may be left empty, so the agent's work does not wait on it: the card offers Dismiss.
    var isOptional: Bool { !questions.isEmpty && questions.allSatisfy(\.allowEmpty) }
}

@MainActor @Observable
final class OpenClawQuestionsModel {
    @ObservationIgnored let client: any GatewayClient
    let account: GatewayAccount
    @ObservationIgnored private let authBrowser = OpenClawAuthBrowser()

    var records: [OpenClawQuestionRecord] = []
    var listError: String?
    @ObservationIgnored private var listToken = 0
    enum DiscardAction { case fold, skip, open(OpenClawQuestionRecord), dismiss(OpenClawQuestionRecord) }
    var pendingDiscard: DiscardAction?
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
    @ObservationIgnored private var initialAllowedHosts = ""

    /// The step of the open request on show (a request holds up to three questions).
    var stepIndex = 0
    enum Sending: Equatable { case submit, skip, dismiss(String) }
    /// What `busy` is doing, so the button can say "Submitting…", "Skipping…" or "Dismissing…".
    var sending: Sending?
    /// The person folded the open card: nothing opens by itself until they open or finish one.
    var foldedByUser = false

    /// A question that left the waiting list during this visit, with the web's word for how.
    struct Outcome: Identifiable, Equatable {
        var id: String
        var title: String
        var agentId: String?
        var word: String
        var detail: String?
    }
    var recent: [Outcome] = []
    @ObservationIgnored private var known: [String: OpenClawQuestionRecord] = [:]
    @ObservationIgnored private var openToken = 0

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
        listToken += 1
        let token = listToken
        loading = true
        // With a card open, its error line ("Could not submit: …") stays through a live refresh.
        if selected == nil { errorMessage = nil }
        defer { if listToken == token { loading = false } }
        do {
            let res = try await client.openClawNativeRequest("question.list", params: .object([:]), timeout: .seconds(15))
            guard listToken == token else { return }
            listError = nil
            let arr = res["questions"]?.array ?? res.array ?? []
            records = arr.compactMap(OpenClawQuestionRecord.parse)
            for record in records { known[record.id] = record }
        } catch {
            if listToken == token && !Task.isCancelled { listError = OpenClawErrors.message(for: error) }
            return
        }
        // The open request is gone (answered elsewhere, expired): fold it. Then the first one waiting opens.
        if let open = selected, !records.contains(where: { $0.id == open.id }) {
            clearDrafts()
            pendingDiscard = nil
            selected = nil
            errorMessage = nil
        }
        if selected == nil, !foldedByUser, !busy, let first = records.first {
            await openRecord(first, keepMessages: true)
        }
    }

    /// Asking before a card is replaced is especially important for a multi-step answer.
    func request(_ action: DiscardAction) {
        guard !busy else { return }
        if case .dismiss(let record) = action, record.id != selected?.id {
            perform(action)
            return
        }
        if let selected, allowedHostsDraft != initialAllowedHosts ||
            selected.questions.contains(where: { answerValues(for: $0) != $0.defaultAnswers }) {
            pendingDiscard = action
        } else {
            perform(action)
        }
    }

    func perform(_ action: DiscardAction) {
        guard !busy else { return }
        switch action {
        case .fold: fold()
        case .skip: Task { await cancelSelected() }
        case .open(let record): Task { await openRecord(record) }
        case .dismiss(let record): Task { await dismiss(record) }
        }
    }

    func openRecord(_ record: OpenClawQuestionRecord, keepMessages: Bool = false) async {
        if !keepMessages {
            errorMessage = nil
            noticeMessage = nil
        }
        openToken += 1
        let token = openToken
        // Refresh full record via `question.get` in case options or secretStoreExisting updated.
        var fresh = record
        if let res = try? await client.openClawNativeRequest("question.get", params: .object(["id": .string(record.id)]), timeout: .seconds(10)),
           let parsed = OpenClawQuestionRecord.parse(res) {
            fresh = parsed
        }
        guard token == openToken, !busy else { return }
        foldedByUser = false
        stepIndex = 0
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
        initialAllowedHosts = allowedHostsDraft
        selected = fresh
    }

    func openExternalURL(_ raw: String) {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return }
        authBrowser.open(url)
    }

    /// What the drafts hold for one question, as `question.resolve` takes it.
    func answerValues(for q: OpenClawQuestionItem) -> [String] {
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
        return values
    }

    private func missingAnswer(_ q: OpenClawQuestionItem) -> String {
        "Please answer \"\(q.header.isEmpty ? q.question : q.header)\" before submitting."
    }

    /// Show another step of the open request.
    func jump(to step: Int) {
        guard let rec = selected, rec.questions.indices.contains(step) else { return }
        errorMessage = nil
        stepIndex = step
    }

    /// Next on a step, Submit on the last.
    func advance() async {
        guard let rec = selected, !busy else { return }
        let step = min(max(0, stepIndex), rec.questions.count - 1)
        guard step < rec.questions.count - 1 else {
            await submitSelected()
            return
        }
        let q = rec.questions[step]
        if answerValues(for: q).isEmpty && !q.allowEmpty {
            errorMessage = missingAnswer(q)
            return
        }
        errorMessage = nil
        stepIndex = step + 1
    }

    /// Fold the open card (the sheet's Close): its drafts go, the request stays waiting.
    func fold() {
        openToken += 1
        clearDrafts()
        selected = nil
        foldedByUser = true
        errorMessage = nil
    }

    func submitSelected() async {
        guard let rec = selected else { return }
        busy = true
        sending = .submit
        errorMessage = nil
        defer { busy = false; sending = nil }

        var answersMap: [String: JSONValue] = [:]
        var hasSecretKindStore = false
        var summary: String?
        for (step, q) in rec.questions.enumerated() {
            if q.secretStore?.kind == "secret" { hasSecretKindStore = true }
            let values = answerValues(for: q)
            if values.isEmpty && !q.allowEmpty {
                stepIndex = step
                errorMessage = missingAnswer(q)
                return
            }
            if summary == nil, !q.isSecret, !values.isEmpty {
                summary = values.map { value in q.options.first(where: { $0.value == value })?.label ?? value }.joined(separator: ", ")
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
            foldedByUser = false
            file(Outcome(id: rec.id, title: rec.title, agentId: rec.agentId, word: "Answered", detail: summary))
            noticeMessage = "Answer submitted."
            busy = false
            sending = nil
            await load()
        } catch {
            errorMessage = "Could not submit: \(OpenClawErrors.message(for: error))"
        }
    }

    func clearDrafts() {
        selectedSingle = [:]
        selectedMulti = [:]
        textDrafts = [:]
        allowedHostsDraft = ""
        initialAllowedHosts = ""
    }

    func cancelSelected() async {
        guard let rec = selected else { return }
        busy = true
        sending = .skip
        errorMessage = nil
        defer { busy = false; sending = nil }
        do {
            _ = try await client.openClawNativeRequest("question.resolve", params: .object([
                "id": .string(rec.id),
                "cancel": .bool(true),
            ]), timeout: .seconds(20))
            clearDrafts()
            selected = nil
            foldedByUser = false
            file(Outcome(id: rec.id, title: rec.title, agentId: rec.agentId, word: "Skipped", detail: nil))
            noticeMessage = "Question skipped."
            busy = false
            sending = nil
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    /// Dismiss an optional question from its folded card: the same skip call, filed under "Just answered".
    func dismiss(_ rec: OpenClawQuestionRecord) async {
        guard !busy else { return }
        busy = true
        sending = .dismiss(rec.id)
        errorMessage = nil
        defer { busy = false; sending = nil }
        do {
            _ = try await client.openClawNativeRequest("question.resolve", params: .object([
                "id": .string(rec.id),
                "cancel": .bool(true),
            ]), timeout: .seconds(20))
            if selected?.id == rec.id {
                clearDrafts()
                selected = nil
            }
            file(Outcome(id: rec.id, title: rec.title, agentId: rec.agentId, word: "Dismissed",
                         detail: "You can still answer this question later."))
            noticeMessage = "Question dismissed. Work continues."
            busy = false
            sending = nil
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Just answered

    private func file(_ outcome: Outcome) {
        recent.removeAll { $0.id == outcome.id }
        recent.insert(outcome, at: 0)
        if recent.count > 6 { recent.removeLast(recent.count - 6) }
    }

    /// A `question.resolved` event: file the question under "Just answered" with the web's word, unless this page
    /// resolved it itself (that entry says more).
    func noteResolved(_ payload: JSONValue) {
        guard let id = payload["id"]?.string, !id.isEmpty, let rec = known[id] else { return }
        if recent.contains(where: { $0.id == id }) { return }
        if busy, selected?.id == id || sending == .dismiss(id) { return }
        let word: String
        switch payload["status"]?.string {
        case "answered": word = "Answered elsewhere"
        case "cancelled": word = "Skipped"
        case "expired": word = "Expired"
        default: word = "Unavailable"
        }
        file(Outcome(id: id, title: rec.title, agentId: rec.agentId, word: word, detail: nil))
    }
}

// MARK: - Page

struct OpenClawQuestionsView: View {
    @Bindable var model: OpenClawQuestionsModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }
    private var usable: Bool { !model.methodUnsupported && !model.scopeBlocked }

    var body: some View {
        OCPage(subtitle: "Answer your agents’ questions and secret requests here or in chat.",
               actions: {
                   if wide && usable {
                       QuestionsLiveChip()
                       Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                           .ocButton(.secondary, iconOnly: true)
                           .disabled(model.loading)
                           .accessibilityLabel("Refresh")
                           .accessibilityIdentifier("openclaw.questions.refresh")
                   }
               },
               content: { content })
            .refreshable { await model.load() }
            .alert("Discard your answers?", isPresented: Binding(
                get: { model.pendingDiscard != nil },
                set: { if !$0 { model.pendingDiscard = nil } }
            ), presenting: model.pendingDiscard) { action in
                Button("Discard Answers", role: .destructive) { model.perform(action) }
                Button("Keep Editing", role: .cancel) {}
            } message: { action in
                switch action {
                case .skip, .dismiss: Text("This skips the request and deletes your unsent answers.")
                case .fold, .open: Text("Your changes will be lost. The request will stay in Pending.")
                }
            }
            .onOpenClawEvents(client: model.client, matching: ["question.requested", "question.resolved"]) { event in
                if event.name == "question.resolved" { model.noteResolved(event.payload) }
                await model.load()
            }
    }

    @ViewBuilder private var content: some View {
        if model.methodUnsupported {
            QuestionsStateCard(symbol: "exclamationmark.triangle", title: "Questions Not Available",
                               message: "This OpenClaw gateway does not advertise the question.list method.")
        } else if model.scopeBlocked {
            QuestionsStateCard(symbol: "lock", title: "Permission Required",
                               message: "Your operator token needs operator.questions (or operator.admin) to answer OpenClaw questions.")
        } else {
            if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
            // A failed answer shows inside its card; this strip is for the list itself.
            if model.selected == nil, let failure = model.errorMessage { OCNotice(failure, tone: .bad) }
            if let failure = model.listError {
                OCNotice(failure, tone: .bad) {
                    Button("Try Again") { Task { await model.load() } }.ocButton().disabled(model.loading)
                }
            }
            if model.loading && model.records.isEmpty {
                OCCard {
                    HStack(spacing: dp(10)) {
                        ProgressView()
                        Text("Loading pending questions…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                }
            } else if model.records.isEmpty {
                if model.listError == nil {
                    QuestionsStateCard(symbol: "questionmark.bubble", title: "No Pending Questions",
                                       message: "New requests will appear here and in their chats.")
                }
                QuestionsRecentList(model: model)
            } else if wide {
                wideBody
            } else {
                compactBody
            }
        }
    }

    /// iPhone: one column. The open request is its card, the others are folded, each in its place in the list.
    @ViewBuilder private var compactBody: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            OCLabel("Pending", count: model.records.count)
            Spacer(minLength: 0)
            QuestionsLiveChip()
        }
        // Flush with the cards and the page title in both looks (as the Secrets count row is): the Live chip ends
        // at the cards' right edge.
        .padding(.horizontal, dp(OCLook.on ? 2 : 0))
        ForEach(model.records) { record in
            if let open = model.selected, open.id == record.id {
                OpenClawQuestionCard(model: model, record: open, wide: false)
            } else {
                QuestionFoldedCard(model: model, record: record, chosen: false, wide: false)
            }
        }
        QuestionsRecentList(model: model)
    }

    /// Mac and iPad: the list, the open request's steps and what was just answered at the left; the open card fills
    /// the right.
    private var wideBody: some View {
        HStack(alignment: .top, spacing: dp(24)) {
            VStack(alignment: .leading, spacing: dp(10)) {
                OCLabel("Pending", count: model.records.count)
                    .padding(.horizontal, dp(OCLook.on ? 2 : 0))
                ForEach(model.records) { record in
                    QuestionFoldedCard(model: model, record: record, chosen: model.selected?.id == record.id, wide: true)
                }
                if let open = model.selected, open.questions.count > 1 {
                    QuestionStepsList(model: model, record: open).padding(.top, dp(8))
                }
                QuestionsRecentList(model: model).padding(.top, dp(8))
            }
            .frame(width: dp(330), alignment: .leading)
            VStack(alignment: .leading, spacing: dp(12)) {
                if let open = model.selected {
                    OpenClawQuestionCard(model: model, record: open, wide: true)
                } else {
                    OCCard {
                        OCEmpty("No question open", message: "Pick a waiting request on the left to answer it.",
                                systemImage: "questionmark.bubble")
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Small pieces

/// The page is getting `question.requested` and `question.resolved` as they happen.
private struct QuestionsLiveChip: View {
    var body: some View {
        OCChip("Live", tone: .ok, dot: true)
            .accessibilityLabel("Live updates on")
    }
}

/// A full-page state (nothing waiting, no permission, not supported): two lines in the middle of a card.
private struct QuestionsStateCard: View {
    var symbol: String
    var title: String
    var message: String

    var body: some View {
        OCCard { OCEmpty(title, message: message, systemImage: symbol) }
    }
}

/// An agent's face: its first letter on a disc, the same colour for the same agent.
private struct QuestionAgentFace: View {
    var name: String?

    private var fill: Color {
        let colours = [Color.hqTint, Color.hqGreen, Color.hqOrange, Color.hqRed]
        let sum = (name ?? "").unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 1024 }
        return colours[sum % colours.count]
    }

    var body: some View {
        Text(String((name ?? "?").prefix(1)).uppercased())
            .font(Font.hq(.caption2, weight: .bold))
            .foregroundStyle(Color.hqOnTint)
            .frame(width: dp(22), height: dp(22))
            .background(fill, in: Circle())
            .accessibilityHidden(true)
    }
}

/// Time left to answer: amber under a minute.
private struct QuestionTimeChip: View {
    var expiresAtMs: Int?

    private static func words(_ seconds: Int) -> String {
        if seconds >= 3600 { return "\(seconds / 3600)h left" }
        if seconds >= 60 { return "\(seconds / 60)m left" }
        return "\(seconds)s left"
    }

    var body: some View {
        if let expiresAtMs {
            TimelineView(.periodic(from: .now, by: 1)) { moment in
                let left = Int(Double(expiresAtMs) / 1000 - moment.date.timeIntervalSince1970)
                if left <= 0 {
                    OCChip("Expired", systemImage: "clock")
                } else {
                    OCChip(Self.words(left), tone: left < 60 ? .warn : .neutral, systemImage: "clock")
                }
            }
        }
    }
}

private extension OpenClawQuestionItem {
    /// What kind of answer the step wants, for the steps list.
    var answerKind: String {
        if isSecret { return "Secret" }
        if !options.isEmpty {
            return multiSelect ? "Pick any · \(options.count) options" : "Pick one"
        }
        var line = isLinesFormat ? "One entry per line" : "Type an answer"
        if let first = defaultAnswers.first, !first.isEmpty { line += " · default \"\(first)\"" }
        return line
    }

    var stepName: String { header.isEmpty ? question : header }
}

private extension OpenClawQuestionRecord {
    /// The session's short name for a "who asked" line: the key without its "agent:<id>:" lead
    /// ("agent:otto:main" reads "main"). A key in another shape is shown whole.
    var sessionName: String? {
        guard let key = sessionKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        let parts = key.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "agent", !parts[1].isEmpty, !parts[2].isEmpty else { return key }
        return String(parts[2])
    }
}

// MARK: - Folded card

/// A waiting request, folded: who asked, what, how long is left. A tap opens it in place.
private struct QuestionFoldedCard: View {
    @Bindable var model: OpenClawQuestionsModel
    var record: OpenClawQuestionRecord
    /// The open request, in the wide pane's list.
    var chosen: Bool
    var wide: Bool

    private var who: String {
        let parts = [record.agentId, record.sessionName].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? "Agent" : parts.joined(separator: " · ")
    }

    private var hint: String? {
        if let store = record.questions.compactMap(\.secretStore).first {
            return "Stores \(store.name) as \(store.kind == "env" ? "Agent-readable environment" : "Protected secret")"
        }
        let count = record.questions.count
        if count > 1 {
            if chosen { return "\(count) questions · \(min(model.stepIndex, count - 1) + 1) of \(count)" }
            return record.questions.contains(where: \.multiSelect) ? "\(count) questions · pick any" : "\(count) questions"
        }
        return record.questions.first?.multiSelect == true ? "Pick any" : nil
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            HStack(alignment: .center, spacing: dp(8)) {
                QuestionAgentFace(name: record.agentId)
                Text(who).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel).lineLimit(1)
                Spacer(minLength: 0)
                if record.hasSecret { OCChip("Secret", tone: .accent, systemImage: "key") }
                QuestionTimeChip(expiresAtMs: record.expiresAtMs)
            }
            HStack(alignment: .center, spacing: dp(8)) {
                Text(record.title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel3)
                    .accessibilityHidden(true)
            }
            if wide, !record.isOptional, let hint { OCHint(hint).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
        VStack(alignment: .leading, spacing: dp(8)) {
            Button {
                guard !chosen else { return }
                model.request(.open(record))
            } label: { summary }
                .ocPress()
                .disabled(model.busy)
                .accessibilityHint("Expand question")
                .accessibilityAddTraits(chosen ? .isSelected : [])
            if record.isOptional {
                HStack(alignment: .center, spacing: dp(8)) {
                    OCHint("Optional · work can continue")
                    Spacer(minLength: 0)
                    Button(model.sending == .dismiss(record.id) ? "Dismissing…" : "Dismiss") {
                        model.request(.dismiss(record))
                    }
                    .ocButton()
                    .disabled(model.busy)
                }
            }
        }
        .padding(.horizontal, dp(14))
        .padding(.vertical, dp(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(fill: chosen ? OCColor.accent.opacity(0.1) : nil)
        .overlay {
            if chosen { shape.strokeBorder(OCColor.accent.opacity(0.56), lineWidth: HQShape.hairline).allowsHitTesting(false) }
        }
        .accessibilityIdentifier("openclaw.questions.row.\(record.id)")
    }
}

/// The open request's steps (a wide pane; on a phone they are the menu on the card's "1 / 3").
private struct QuestionStepsList: View {
    @Bindable var model: OpenClawQuestionsModel
    var record: OpenClawQuestionRecord

    var body: some View {
        OCSection("This request") {
            OCRows {
                ForEach(Array(record.questions.enumerated()), id: \.element.id) { step, question in
                    Button { model.jump(to: step) } label: {
                        OCRow(question.stepName, subtitle: question.answerKind, leading: {
                            Text("\(step + 1)")
                                .font(OCLook.mono)
                                .foregroundStyle(step == model.stepIndex ? OCColor.accentText : Color.hqLabel2)
                                .accessibilityHidden(true)
                        }, trailing: {
                            if step == model.stepIndex {
                                OCChip("Now", tone: .accent)
                            } else if step == model.stepIndex + 1 {
                                Text("Next").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                            }
                        })
                    }
                    .ocPress()
                    .disabled(model.busy)
                    .accessibilityHint("Shows this step")
                }
            }
        }
    }
}

/// What left the waiting list during this visit: Answered, Skipped, Dismissed, Expired, Answered elsewhere.
private struct QuestionsRecentList: View {
    @Bindable var model: OpenClawQuestionsModel

    private func line(_ item: OpenClawQuestionsModel.Outcome) -> String {
        [item.agentId, item.word, item.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func glyph(_ item: OpenClawQuestionsModel.Outcome) -> String {
        switch item.word {
        case "Answered", "Answered elsewhere": "checkmark"
        case "Expired": "clock"
        default: "xmark"
        }
    }

    var body: some View {
        if !model.recent.isEmpty {
            OCSection("Just answered") {
                OCRows {
                    ForEach(model.recent) { item in
                        OCRow(item.title, subtitle: line(item), leading: {
                            OCRowIcon(systemName: glyph(item), tone: item.word == "Answered" ? .ok : .neutral)
                        }, trailing: {
                            // Still open on the gateway: it can be answered after all.
                            if let waiting = model.records.first(where: { $0.id == item.id }) {
                                Button("Answer") { model.request(.open(waiting)) }
                                    .ocButton(.ghost)
                                    .disabled(model.busy)
                            }
                        })
                    }
                }
            }
        }
    }
}

// MARK: - The question card

/// One waiting request, answered in place: the web's question card. A request's questions are stepped through one at
/// a time; Submit on the last sends them all with `question.resolve`.
struct OpenClawQuestionCard: View {
    @Bindable var model: OpenClawQuestionsModel
    let record: OpenClawQuestionRecord
    var wide: Bool
    @State private var reveal = false

    private var step: Int { min(max(0, model.stepIndex), record.questions.count - 1) }
    private var question: OpenClawQuestionItem { record.questions[step] }
    private var isLast: Bool { step == record.questions.count - 1 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.card), style: .continuous)
        VStack(alignment: .leading, spacing: dp(wide ? 12 : 10)) {
            topLine
            requester
            prompt
            if let store = question.secretStore { QuestionStoreBlock(store: store) }
            if let link = question.url, !link.isEmpty { QuestionLinkRow(model: model, link: link, wide: wide) }
            answerArea
            if let failure = model.errorMessage {
                Text(failure)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqRed)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("openclaw.questions.error")
            }
            foot
        }
        .padding(.horizontal, dp(wide ? 22 : 16))
        .padding(.vertical, dp(wide ? 18 : 14))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack()
        .overlay {
            // The accent edge marks the open card in the look only. A Native card is filled with no edge; its coral
            // "Waiting for your answer" line marks it.
            if OCLook.on {
                shape.strokeBorder(OCColor.accent.opacity(0.4), lineWidth: HQShape.hairline).allowsHitTesting(false)
            }
        }
        .disabled(model.busy)
        .onChange(of: question.id) { _, _ in reveal = false }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("openclaw.questions.card")
    }

    // MARK: Head

    private var topLine: some View {
        let look = OCLook.on
        let count = record.questions.count
        return HStack(alignment: .center, spacing: dp(8)) {
            Text(look ? "WAITING FOR YOUR ANSWER" : "Waiting for your answer")
                .font(Font.hq(.caption2, weight: .semibold))
                .tracking(look ? 0.9 : 0)
                .foregroundStyle(OCColor.accentText)
                .lineLimit(1)
                .accessibilityLabel("Waiting for your answer")
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if count > 1 {
                Menu {
                    ForEach(Array(record.questions.enumerated()), id: \.element.id) { index, item in
                        Button("\(index + 1). \(item.stepName)") { model.jump(to: index) }
                    }
                } label: {
                    Text("\(step + 1) / \(count)")
                        .font(OCLook.mono)
                        .foregroundStyle(Color.hqLabel2)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Step \(step + 1) of \(count)")
                .accessibilityHint("Jumps to a step")
            }
            Button { model.request(.fold) } label: {
                Image(systemName: "chevron.down")
                    .font(Font.hq(.footnote, weight: .semibold))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: dp(28), height: dp(28))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Collapse question")
        }
    }

    private var requester: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            QuestionAgentFace(name: record.agentId)
            OCHint("Requested by \(record.agentId ?? "Unknown") · \(record.sessionName ?? "Unknown")")
                .frame(maxWidth: .infinity, alignment: .leading)
            QuestionTimeChip(expiresAtMs: record.expiresAtMs)
        }
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            if !question.header.isEmpty || question.isSecret {
                HStack(spacing: dp(6)) {
                    if !question.header.isEmpty { OCChip(question.header) }
                    if question.isSecret { OCChip("Secret", tone: .accent, systemImage: "key") }
                }
            }
            Text(question.question)
                .font(Font.hq(wide ? .title3 : .headline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            if let reason = question.secretStore?.reason, !reason.isEmpty { OCHint(reason) }
        }
    }

    // MARK: Answer

    private var draft: Binding<String> {
        let item = question
        return Binding(
            get: { model.textDrafts[item.id] ?? "" },
            set: { next in
                model.textDrafts[item.id] = next
                if !item.multiSelect && !next.isEmpty { model.selectedSingle[item.id] = nil }
            }
        )
    }

    private func isChosen(_ option: OpenClawQuestionOption) -> Bool {
        question.multiSelect
            ? model.selectedMulti[question.id]?.contains(option.value) == true
            : model.selectedSingle[question.id] == option.value
    }

    private func pick(_ option: OpenClawQuestionOption) {
        let item = question
        Haptics.play(.selection)
        if item.multiSelect {
            var picked = model.selectedMulti[item.id] ?? []
            if picked.contains(option.value) { picked.remove(option.value) } else { picked.insert(option.value) }
            model.selectedMulti[item.id] = picked
        } else {
            model.selectedSingle[item.id] = option.value
            model.textDrafts[item.id] = ""
        }
    }

    @ViewBuilder private var answerArea: some View {
        let item = question
        if !item.options.isEmpty {
            VStack(alignment: .leading, spacing: dp(8)) {
                ForEach(item.options) { option in
                    QuestionOptionRow(option: option, multi: item.multiSelect, chosen: isChosen(option), wide: wide) { pick(option) }
                }
            }
        }
        if item.options.isEmpty {
            OCFieldGroup("Answer", hint: linesHint) { field }
        } else if item.isOther {
            field
            if let linesHint { OCHint(linesHint) }
        }
        if let store = item.secretStore, store.kind == "secret" {
            OCFieldGroup("Allowed hosts", hint: "Exact hostnames only, comma-separated. Optional.") {
                TextField("api.example.com", text: $model.allowedHostsDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .ocField(mono: true)
            }
        }
    }

    /// The web's hint under a long text box, where there is a ⌘ key.
    private var linesHint: String? {
        question.isLinesFormat && !question.isSecret && DeviceWord.isMac ? "Enter adds a line · ⌘Enter to continue" : nil
    }

    @ViewBuilder private var field: some View {
        let item = question
        if item.isSecret {
            let placeholder = item.secretStore != nil ? "Enter secret value…" : "Enter secret answer…"
            HStack(spacing: dp(6)) {
                Group {
                    if reveal { TextField(placeholder, text: draft) } else { SecureField(placeholder, text: draft) }
                }
                .textFieldStyle(.plain)
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Button { reveal.toggle() } label: {
                    Image(systemName: reveal ? "eye.slash" : "eye")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(width: dp(28), height: dp(28))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(reveal ? "Hide answer" : "Show answer")
            }
            .padding(.leading, dp(12))
            .padding(.trailing, dp(6))
            .frame(minHeight: dp(DeviceWord.isMac ? 28 : 38))
            .ocFieldBack()
        } else if item.isLinesFormat {
            TextField("One entry per line…", text: draft, axis: .vertical)
                .lineLimit(3...8)
                .padding(.vertical, dp(8))
                .ocField()
        } else {
            TextField(item.options.isEmpty ? "Type your answer…" : "Type your own answer here", text: draft, axis: .vertical)
                .lineLimit(1...4)
                .padding(.vertical, dp(8))
                .ocField()
        }
    }

    // MARK: Foot

    private var foot: some View {
        HStack(alignment: .center, spacing: dp(8)) {
            Button(model.sending == .skip ? "Skipping…" : "Skip") {
                model.request(.skip)
            }
            .ocButton(.ghost)
            .accessibilityIdentifier("openclaw.questions.skip")
            Spacer(minLength: 0)
            if record.questions.count > 1 {
                Button("Back") { model.jump(to: step - 1) }
                    .ocButton()
                    .disabled(step == 0)
            }
            Button(model.sending == .submit ? "Submitting…" : (isLast ? "Submit" : "Next")) {
                Task { await model.advance() }
            }
            .ocButton(.primary)
            .keyboardShortcut(.return, modifiers: .command)
            .accessibilityIdentifier("openclaw.questions.submit")
        }
    }
}

/// One choice: a radio or a check box, the label and its line, in a bordered row.
private struct QuestionOptionRow: View {
    var option: OpenClawQuestionOption
    var multi: Bool
    var chosen: Bool
    var wide: Bool
    var pick: () -> Void

    private var glyph: String {
        if multi { return chosen ? "checkmark.square.fill" : "square" }
        return chosen ? "largecircle.fill.circle" : "circle"
    }

    var body: some View {
        let look = OCLook.on
        let shape = RoundedRectangle(cornerRadius: OCLook.radius(.control), style: .continuous)
        Button(action: pick) {
            HStack(alignment: .top, spacing: dp(10)) {
                Image(systemName: glyph)
                    .font(Font.hq(.body))
                    .foregroundStyle(chosen ? OCColor.accentText : Color.hqLabel3)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(option.label).font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
                    if let note = option.description, !note.isEmpty {
                        Text(note).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, dp(wide ? 16 : 12))
            .padding(.vertical, dp(wide ? 14 : 10))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(chosen ? OCColor.accent.opacity(0.12) : (look ? Color.clear : OCColor.inset), in: shape)
            .overlay {
                if look || chosen {
                    shape.strokeBorder(chosen ? OCColor.accent.opacity(0.56) : OCColor.edge, lineWidth: HQShape.hairline)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Where a secret answer goes: "Stores NAME as Protected secret", and what it replaces.
private struct QuestionStoreBlock: View {
    var store: OpenClawQuestionSecretStore

    private var entry: AttributedString {
        var text = AttributedString("Stores ")
        var name = AttributedString(store.name)
        name.font = OCLook.mono
        text.append(name)
        text.append(AttributedString(" as \(store.kind == "env" ? "Agent-readable environment" : "Protected secret")"))
        return text
    }

    private var replaces: String? {
        guard let updated = store.existingUpdatedAtMs else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        let when = formatter.localizedString(for: Date(timeIntervalSince1970: Double(updated) / 1000), relativeTo: Date())
        var line = "Replaces \(store.name) — last updated \(when)"
        if let by = store.existingUpdatedBy, !by.isEmpty { line += " by \(by)" }
        return line
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Image(systemName: "lock").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
                Text(entry).foregroundStyle(Color.hqLabel).fixedSize(horizontal: false, vertical: true)
            }
            .font(Font.hq(.footnote))
            if let replaces { OCHint(replaces) }
        }
        .padding(.horizontal, dp(12))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .ocCardBack(.control, fill: OCColor.inset)
        .accessibilityElement(children: .combine)
    }
}

/// A link the question asks you to open first: Open link and Copy on one row, the web's hint under them.
private struct QuestionLinkRow: View {
    var model: OpenClawQuestionsModel
    var link: String
    var wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(spacing: dp(8)) {
                Button { model.openExternalURL(link) } label: {
                    Label("Open link", systemImage: "arrow.up.right.square")
                }
                .ocButton(.secondary, fullWidth: true)
                Button {
                    UIPasteboard.general.string = link
                    Haptics.play(.light)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .ocButton(.secondary, iconOnly: true)
                .accessibilityLabel("Copy link")
            }
            OCHint("Complete the step in the new tab, then return here to submit your answer.")
            if wide {
                Text(link)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
    }
}
