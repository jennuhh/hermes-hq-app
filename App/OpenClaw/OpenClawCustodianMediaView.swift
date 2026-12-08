// OpenClaw-native Custodian ("Ask OpenClaw" caretaker chat + changes ledger), Meetings & Logbook
// (`transcripts.*`, `logbook.*`), and User Profile, GitHub Identity & Artifacts (`users.*`, `tools.github.*`, `artifacts.*`).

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
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawCustodianModel {
    struct Turn: Identifiable, Hashable {
        var id: String
        var role: String
        var text: String
    }

    struct ChangeEntry: Identifiable, Hashable {
        var id: String
        var source: String
        var summary: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    let sessionId = "hq-custodian-\(UUID().uuidString.prefix(8))"
    var turns: [Turn] = []
    var changes: [ChangeEntry] = []
    var draft = ""
    var sending = false
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        if let hist = try? await client.call("openclaw.chat.history", .object(["limit": .number(50)]), timeout: .seconds(15)) {
            turns = (hist["turns"]?.array ?? []).enumerated().compactMap { idx, t in
                guard let text = t["text"]?.string, !text.isEmpty else { return nil }
                return Turn(id: "\(idx)-\(t["at"]?.double ?? 0)", role: t["role"]?.string ?? "assistant", text: text)
            }
        }
        if let ch = try? await client.call("openclaw.changes.list", .object(["limit": .number(30)]), timeout: .seconds(15)) {
            changes = (ch["entries"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string, let sum = e["summary"]?.string else { return nil }
                return ChangeEntry(id: id, source: e["source"]?.string ?? "gateway", summary: sum)
            }
        }
    }

    func send() async {
        let msg = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        draft = ""
        turns.append(Turn(id: UUID().uuidString, role: "user", text: msg))
        sending = true; errorMessage = nil; defer { sending = false }
        do {
            let res = try await client.call("openclaw.chat", .object([
                "sessionId": .string(sessionId),
                "message": .string(msg),
            ]), timeout: .seconds(45))
            if let reply = res["reply"]?.string, !reply.isEmpty {
                turns.append(Turn(id: UUID().uuidString, role: "assistant", text: reply))
            }
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawCustodianView: View {
    @Bindable var model: OpenClawCustodianModel

    var body: some View {
        List {
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
                }
            }

            Section {
                if model.turns.isEmpty {
                    Text("Ask OpenClaw's built-in caretaker to configure channels, check health, or adjust gateway settings.")
                        .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.turns) { turn in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(turn.role == "user" ? "You" : "OpenClaw")
                                .font(Font.hq(.caption).weight(.semibold))
                                .foregroundStyle(turn.role == "user" ? Color.hqTint : Color.hqLabel2)
                            Text(turn.text)
                                .font(Font.hq(.body))
                                .foregroundStyle(Color.hqLabel)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 2)
                    }
                }
                HStack(spacing: 8) {
                    TextField("Ask OpenClaw…", text: $model.draft)
                        .font(Font.hq(.body))
                        .submitLabel(.send)
                        .onSubmit { Task { await model.send() } }
                    Button(model.sending ? "…" : "Send") { Task { await model.send() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.sending || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: { HQSectionLabel { Text("Custodian Chat") } }

            if !model.changes.isEmpty {
                Section {
                    ForEach(model.changes.prefix(20)) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel)
                            Text(c.source).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                } header: { HQSectionLabel { Text("Recent System Changes") } }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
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

    struct TranscriptRow: Identifiable, Hashable {
        var id: String
        var title: String
        var provider: String
        var utteranceCount: Int
        var overview: String?
    }

    struct LogbookCard: Identifiable, Hashable {
        var id: String
        var title: String
        var summary: String
        var category: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .meetings
    var transcripts: [TranscriptRow] = []
    var selectedSummaryTitle = ""
    var selectedSummaryMarkdown = ""
    var showingSummary = false

    var logbookCaptureEnabled = false
    var logbookCards: [LogbookCard] = []
    var standupText = ""
    var askDraft = ""
    var askAnswer = ""
    var busy = false
    var errorMessage: String?

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func load() async {
        errorMessage = nil
        if let tr = try? await client.call("transcripts.list", .object(["limit": .number(40)]), timeout: .seconds(15)) {
            transcripts = (tr["sessions"]?.array ?? []).compactMap { s in
                guard let sel = s["selector"]?.string else { return nil }
                return TranscriptRow(
                    id: sel,
                    title: s["title"]?.string ?? sel,
                    provider: s["providerName"]?.string ?? s["providerId"]?.string ?? "transcript",
                    utteranceCount: s["utteranceCount"]?.int ?? 0,
                    overview: s["overview"]?.string
                )
            }
        }
        if let lb = try? await client.call("logbook.status", .object([:]), timeout: .seconds(15)) {
            logbookCaptureEnabled = lb["captureEnabled"]?.bool ?? false
        }
        if let tl = try? await client.call("logbook.timeline", .object([:]), timeout: .seconds(15)) {
            logbookCards = (tl["cards"]?.array ?? []).compactMap { c in
                guard let id = c["id"]?.string, let title = c["title"]?.string else { return nil }
                return LogbookCard(id: id, title: title, summary: c["summary"]?.string ?? "", category: c["category"]?.string ?? "")
            }
        }
    }

    func summarize(_ row: TranscriptRow) async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("transcripts.summarize", .object(["selector": .string(row.id)]), timeout: .seconds(45))
            selectedSummaryTitle = row.title
            selectedSummaryMarkdown = res["summary"]?["markdown"]?.string ?? res["summary"]?["overview"]?.string ?? "No summary available."
            showingSummary = true
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func loadStandup() async {
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("logbook.standup", .object(["refresh": .bool(true)]), timeout: .seconds(30))
            standupText = res["text"]?.string ?? ""
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func askLogbook() async {
        let q = askDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        busy = true; errorMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("logbook.ask", .object(["question": .string(q)]), timeout: .seconds(30))
            askAnswer = res["answer"]?.string ?? ""
        } catch { errorMessage = OpenClawErrors.message(for: error) }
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
            if let err = model.errorMessage {
                Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
            }

            switch model.tab {
            case .meetings:
                Section {
                    if model.transcripts.isEmpty {
                        Text("No meeting transcripts recorded yet.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.transcripts) { row in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(row.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Spacer()
                                    Text("\(row.utteranceCount) lines").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if let ov = row.overview, !ov.isEmpty {
                                    Text(ov).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                }
                                Button("Summarize Transcript") { Task { await model.summarize(row) } }
                                    .font(Font.hq(.caption))
                                    .disabled(model.busy)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: { HQSectionLabel { Text("Meeting Transcripts") } }

            case .logbook:
                Section {
                    LabeledContent("Screen Capture") {
                        Text(model.logbookCaptureEnabled ? "Active" : "Off")
                            .font(Font.hq(.body))
                            .foregroundStyle(model.logbookCaptureEnabled ? Color.hqGreen : Color.hqLabel2)
                    }
                    Button(model.busy ? "Generating…" : "Generate Daily Standup") { Task { await model.loadStandup() } }
                        .disabled(model.busy)
                    if !model.standupText.isEmpty {
                        Text(model.standupText).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel).textSelection(.enabled)
                    }
                } header: { HQSectionLabel { Text("Daily Logbook") } }

                Section {
                    HStack {
                        TextField("Ask about your day…", text: $model.askDraft).font(Font.hq(.body))
                        Button("Ask") { Task { await model.askLogbook() } }.disabled(model.busy || model.askDraft.isEmpty)
                    }
                    if !model.askAnswer.isEmpty {
                        Text(model.askAnswer).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel).textSelection(.enabled)
                    }
                } header: { HQSectionLabel { Text("Ask Logbook") } }

                if !model.logbookCards.isEmpty {
                    Section {
                        ForEach(model.logbookCards) { card in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(card.title).font(Font.hq(.subheadline).weight(.medium)).foregroundStyle(Color.hqLabel)
                                Text(card.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                    } header: { HQSectionLabel { Text("Today's Timeline") } }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
        .sheet(isPresented: $model.showingSummary) {
            NavigationStack {
                ScrollView {
                    Text(model.selectedSummaryMarkdown)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .background(Color.hqGroupedPage)
                .navigationTitle(model.selectedSummaryTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.showingSummary = false } } }
            }
        }
    }
}

// MARK: - Profile, GitHub Identity & Artifacts

@MainActor
enum OpenClawProfileActivityScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawProfileActivityModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Profile & Artifacts", identifier: "openclaw.profile.page", OpenClawProfileActivityView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawProfileActivityModel {
    struct ArtifactRow: Identifiable, Hashable {
        var id: String
        var title: String
        var type: String
        var mimeType: String?
        var url: String?
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let defaultAgentId: String

    var profileId = ""
    var displayName = ""
    var githubLogin: String?
    var personalFileText = ""
    var personalFileHash: String?
    var artifacts: [ArtifactRow] = []
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.defaultAgentId = bots.first(where: { $0.id == "main" || $0.id == "default" })?.id ?? bots.first?.id ?? "main"
    }

    func load() async {
        errorMessage = nil
        if let me = try? await client.call("users.self", .object([:]), timeout: .seconds(15)) {
            let p = me["profile"] ?? me
            profileId = p["id"]?.string ?? ""
            displayName = p["displayName"]?.string ?? ""
            githubLogin = p["githubIdentity"]?["login"]?.string
        }
        if let pf = try? await client.call("users.personalFile.get", .object(["agentId": .string(defaultAgentId)]), timeout: .seconds(15)) {
            personalFileText = pf["content"]?.string ?? ""
            personalFileHash = pf["hash"]?.string
        }
        if let gh = try? await client.call("users.github.status", .object([:]), timeout: .seconds(15)), githubLogin == nil {
            githubLogin = gh["personal"]?["account"]?["login"]?.string ?? gh["system"]?["account"]?["login"]?.string
        }
        if let art = try? await client.call("artifacts.list", .object(["agentId": .string(defaultAgentId)]), timeout: .seconds(15)) {
            artifacts = (art["artifacts"]?.array ?? []).compactMap { a in
                guard let id = a["id"]?.string else { return nil }
                return ArtifactRow(
                    id: id,
                    title: a["title"]?.string ?? id,
                    type: a["type"]?.string ?? "file",
                    mimeType: a["mimeType"]?.string,
                    url: a["image"]?["url"]?.string
                )
            }
        }
    }

    func saveProfile() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            if !profileId.isEmpty {
                _ = try await client.call("users.setDisplayName", .object([
                    "profileId": .string(profileId),
                    "displayName": displayName.isEmpty ? .null : .string(displayName),
                ]), timeout: .seconds(15))
            }
            let res = try await client.call("users.personalFile.set", .object([
                "agentId": .string(defaultAgentId),
                "content": .string(personalFileText),
                "expectedHash": personalFileHash.map { .string($0) } ?? .null,
            ]), timeout: .seconds(15))
            personalFileHash = res["hash"]?.string
            noticeMessage = "Saved profile & personal instructions."
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }
}

struct OpenClawProfileActivityView: View {
    @Bindable var model: OpenClawProfileActivityModel

    var body: some View {
        List {
            if let notice = model.noticeMessage {
                Section { Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen) }
            }
            if let err = model.errorMessage {
                Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
            }

            Section {
                TextField("Display Name", text: $model.displayName).font(Font.hq(.body))
                if let gh = model.githubLogin, !gh.isEmpty {
                    LabeledContent("GitHub Identity", value: "@\(gh)")
                }
            } header: { HQSectionLabel { Text("Your OpenClaw Profile") } }

            Section {
                TextEditor(text: $model.personalFileText)
                    .font(Font.hq(.footnote))
                    .frame(minHeight: 140)
                Button(model.busy ? "Saving…" : "Save Profile & Instructions") {
                    Task { await model.saveProfile() }
                }
                .disabled(model.busy)
            } header: { HQSectionLabel { Text("Personal Instructions") } }

            Section {
                if model.artifacts.isEmpty {
                    Text("No generated artifacts reported for this agent.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                } else {
                    ForEach(model.artifacts) { art in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(art.title).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                Text(art.mimeType ?? art.type).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                            }
                            Spacer()
                            if let u = art.url, let url = URL(string: u) {
                                Link("Open", destination: url).font(Font.hq(.caption))
                            }
                        }
                    }
                }
            } header: { HQSectionLabel { Text("Artifacts (\(model.artifacts.count))") } }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.load() }
    }
}
