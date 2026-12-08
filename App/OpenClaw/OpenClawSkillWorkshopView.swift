// Dedicated OpenClaw Skill Workshop screen backed by `skills.proposals.*` and `skills.workshop.read`.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSkillWorkshopScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) -> UIViewController {
        let model = OpenClawSkillWorkshopModel(client: client, account: account, bots: bots)
        let page = MorePageController(title: "Skill Workshop", identifier: "openclaw.skill-workshop.page", OpenClawSkillWorkshopView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSkillWorkshopModel {
    enum Tab: String, CaseIterable, Identifiable {
        case proposals = "Proposals"
        case installed = "Workshop Skills"
        var id: String { rawValue }
    }

    struct Proposal: Identifiable, Hashable {
        var id: String
        var skillName: String
        var kind: String
        var status: String
        var summary: String
        var revisionHash: String
        var evaluationVerdict: String?
        var updatedAt: String?
    }

    struct InstalledSkill: Identifiable, Hashable {
        var id: String { name }
        var name: String
        var skillKey: String
        var description: String
    }

    struct ProposalDetail {
        var proposal: Proposal
        var content: String
        var diff: String
        var evaluationSummary: String
        var events: [String]
    }

    let client: any GatewayClient
    let account: GatewayAccount
    let bots: [Bot]

    var selectedTab: Tab = .proposals
    var selectedAgentId = ""
    var statusFilter = "all"
    var proposals: [Proposal] = []
    var installedSkills: [InstalledSkill] = []
    var historyScanSummary = ""

    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    // Inspector sheets
    var inspectedDetail: ProposalDetail?
    var showDetailSheet = false
    var revisionInstructions = ""

    var inspectedSkillTitle = ""
    var inspectedSkillContent = ""
    var showSkillReaderSheet = false

    // New proposal sheet
    var showCreateSheet = false
    var draftSkillName = ""
    var draftDescription = ""
    var draftContent = ""
    var draftReason = ""

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.bots = bots
    }

    var filteredProposals: [Proposal] {
        if statusFilter == "all" { return proposals }
        return proposals.filter { $0.status.lowercased() == statusFilter.lowercased() }
    }

    private func baseParams() -> [String: JSONValue] {
        selectedAgentId.isEmpty ? [:] : ["agentId": .string(selectedAgentId)]
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let res = try await client.call("skills.proposals.list", .object(baseParams()), timeout: .seconds(15))
            let rawProposals = res["proposals"]?.array ?? res["items"]?.array ?? []
            proposals = rawProposals.compactMap { p in
                let rec = p["record"] ?? p
                guard let id = rec["id"]?.string ?? p["proposalId"]?.string ?? p["id"]?.string, !id.isEmpty else { return nil }
                let name = rec["skillName"]?.string ?? rec["name"]?.string ?? p["skillName"]?.string ?? id
                let kind = rec["kind"]?.string ?? rec["operation"]?.string ?? "update"
                let status = rec["status"]?.string ?? p["status"]?.string ?? "pending"
                let summary = rec["reason"]?.string ?? rec["summary"]?.string ?? rec["description"]?.string ?? ""
                let rev = p["revisionHash"]?.string ?? rec["revisionHash"]?.string ?? ""
                let verdict = p["evaluation"]?["verdict"]?.string ?? rec["evaluation"]?["verdict"]?.string
                let updated = rec["updatedAt"]?.string ?? rec["createdAt"]?.string
                return Proposal(id: id, skillName: name, kind: kind, status: status, summary: summary, revisionHash: rev, evaluationVerdict: verdict, updatedAt: updated)
            }

            let rawInstalled = res["installedSkills"]?.array ?? []
            installedSkills = rawInstalled.compactMap { s in
                guard let name = s["name"]?.string, !name.isEmpty else { return nil }
                return InstalledSkill(
                    name: name,
                    skillKey: s["skillKey"]?.string ?? name,
                    description: s["description"]?.string ?? ""
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let scan = try? await client.call("skills.proposals.historyStatus", .object(baseParams()), timeout: .seconds(10)) {
            let running = scan["running"]?.bool ?? false
            let scanned = scan["scannedSessions"]?.int ?? scan["scanned"]?.int
            let created = scan["proposalsCreated"]?.int ?? scan["created"]?.int
            var parts: [String] = []
            if running { parts.append("Scan running") }
            if let scanned { parts.append("\(scanned) sessions scanned") }
            if let created { parts.append("\(created) proposals") }
            historyScanSummary = parts.joined(separator: " · ")
        }
    }

    func inspect(_ proposal: Proposal) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params = baseParams()
        params["proposalId"] = .string(proposal.id)
        do {
            let res = try await client.call("skills.proposals.inspect", .object(params), timeout: .seconds(15))
            let rec = res["record"] ?? res
            let rev = res["revisionHash"]?.string ?? proposal.revisionHash
            let content = res["proposedContent"]?.string ?? res["content"]?.string ?? rec["content"]?.string ?? ""
            let diff = res["diff"]?.string ?? res["patch"]?.string ?? ""
            let evalSummary = res["evaluation"]?["summary"]?.string ?? res["evaluation"]?["verdict"]?.string ?? proposal.evaluationVerdict ?? ""

            var eventLines: [String] = []
            if let evRes = try? await client.call("skills.proposals.events.list", .object(params), timeout: .seconds(10)) {
                let rawEv = evRes["events"]?.array ?? []
                eventLines = rawEv.compactMap { e in
                    let type = e["type"]?.string ?? e["kind"]?.string ?? "event"
                    let msg = e["message"]?.string ?? e["summary"]?.string ?? ""
                    return msg.isEmpty ? type : "\(type): \(msg)"
                }
            }

            var updated = proposal
            updated.revisionHash = rev
            if let st = rec["status"]?.string { updated.status = st }
            inspectedDetail = ProposalDetail(
                proposal: updated,
                content: content,
                diff: diff,
                evaluationSummary: evalSummary,
                events: eventLines
            )
            revisionInstructions = ""
            showDetailSheet = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func readWorkshopSkill(_ skill: InstalledSkill) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params = baseParams()
        params["name"] = .string(skill.name)
        do {
            let res = try await client.call("skills.workshop.read", .object(params), timeout: .seconds(15))
            inspectedSkillTitle = res["name"]?.string ?? skill.name
            inspectedSkillContent = res["content"]?.string ?? ""
            showSkillReaderSheet = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runHistoryScan() async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            _ = try await client.call("skills.proposals.historyScan", .object(baseParams()), timeout: .seconds(25))
            banner = "Started session history scan for skill proposals."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func createProposal() async {
        let name = draftSkillName.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = draftContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !content.isEmpty else { return }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        var params = baseParams()
        params["name"] = .string(name)
        params["skillName"] = .string(name)
        params["content"] = .string(content)
        let desc = draftDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        if !desc.isEmpty { params["description"] = .string(desc) }
        let reason = draftReason.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reason.isEmpty { params["reason"] = .string(reason) }
        do {
            _ = try await client.call("skills.proposals.create", .object(params), timeout: .seconds(20))
            draftSkillName = ""
            draftDescription = ""
            draftContent = ""
            draftReason = ""
            showCreateSheet = false
            banner = "Created proposal for \"\(name)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func proposalAction(_ method: String, proposal: Proposal, label: String, extra: [String: JSONValue] = [:]) async {
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        var params = baseParams()
        params["proposalId"] = .string(proposal.id)
        if !proposal.revisionHash.isEmpty {
            params["expectedRevisionHash"] = .string(proposal.revisionHash)
        }
        for (k, v) in extra { params[k] = v }
        do {
            _ = try await client.call(method, .object(params), timeout: .seconds(25))
            banner = "\(label): \(proposal.skillName)"
            showDetailSheet = false
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawSkillWorkshopView: View {
    @Bindable var model: OpenClawSkillWorkshopModel

    var body: some View {
        List {
            if let banner = model.banner {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(banner)
                            .font(Font.hqSystem(.footnote))
                    }
                }
            }

            if let err = model.errorMessage {
                Section {
                    Text(err)
                        .font(Font.hqSystem(.footnote))
                        .foregroundStyle(.red)
                }
            }

            Section {
                HQSegmentedPicker("View", options: OpenClawSkillWorkshopModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.selectedTab)
                    .labelsHidden()

                if !model.bots.isEmpty {
                    Picker("Agent Workspace", selection: $model.selectedAgentId) {
                        Text("Default Agent").tag("")
                        ForEach(model.bots) { bot in
                            Text(bot.name).tag(bot.id)
                        }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in
                        Task { await model.load() }
                    }
                }
            }

            if model.selectedTab == .proposals {
                proposalsSections
            } else {
                installedSections
            }
        }
        .hqGroupedPage()
        .refreshable { await model.load() }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.showCreateSheet = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $model.showCreateSheet) {
            OpenClawCreateSkillProposalSheet(model: model)
        }
        .sheet(isPresented: $model.showDetailSheet) {
            if let detail = model.inspectedDetail {
                OpenClawProposalInspectorSheet(model: model, detail: detail)
            }
        }
        .sheet(isPresented: $model.showSkillReaderSheet) {
            NavigationStack {
                ScrollView {
                    Text(model.inspectedSkillContent.isEmpty ? "Empty skill file." : model.inspectedSkillContent)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .textSelection(.enabled)
                }
                .navigationTitle(model.inspectedSkillTitle)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { model.showSkillReaderSheet = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var proposalsSections: some View {
        Section("Workshop Actions") {
            Button {
                model.showCreateSheet = true
            } label: {
                Label("New Skill Proposal", systemImage: "wand.and.stars")
            }
            .disabled(model.busy)

            Button {
                Task { await model.runHistoryScan() }
            } label: {
                Label("Scan Session History for Skills", systemImage: "magnifyingglass.circle")
            }
            .disabled(model.busy)

            if !model.historyScanSummary.isEmpty {
                Text(model.historyScanSummary)
                    .font(Font.hqSystem(.caption))
                    .foregroundStyle(Color.hqLabel2)
            }

            Picker("Status Filter", selection: $model.statusFilter) {
                Text("All (\(model.proposals.count))").tag("all")
                Text("Pending").tag("pending")
                Text("Applied").tag("applied")
                Text("Rejected").tag("rejected")
                Text("Quarantined").tag("quarantined")
            }
        }

        Section("Proposals (\(model.filteredProposals.count))") {
            if model.loading && model.proposals.isEmpty {
                ProgressView("Loading skill proposals…")
            } else if model.filteredProposals.isEmpty {
                Text("No skill proposals match this filter.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.filteredProposals) { prop in
                    Button {
                        Task { await model.inspect(prop) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(prop.skillName)
                                    .font(Font.hqSystem(.body, weight: .medium))
                                    .foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(prop.status.capitalized)
                                    .font(Font.hqSystem(.caption, weight: .semibold))
                                    .foregroundStyle(prop.status == "pending" ? Color.hqOrange : (prop.status == "applied" ? Color.hqGreen : Color.hqLabel2))
                            }
                            if !prop.summary.isEmpty {
                                Text(prop.summary)
                                    .font(Font.hqSystem(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(2)
                            }
                            HStack(spacing: 10) {
                                Text(prop.kind)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .foregroundStyle(Color.hqLabel2)
                                if let verdict = prop.evaluationVerdict, !verdict.isEmpty {
                                    Text("Eval: \(verdict)")
                                        .font(Font.hqSystem(.caption))
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var installedSections: some View {
        Section("Writable Workshop Skills (\(model.installedSkills.count))") {
            if model.installedSkills.isEmpty {
                Text("No writable workspace skills reported.")
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.installedSkills) { skill in
                    Button {
                        Task { await model.readWorkshopSkill(skill) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(skill.name)
                                .font(Font.hqSystem(.body, weight: .medium))
                                .foregroundStyle(Color.hqLabel)
                            if !skill.description.isEmpty {
                                Text(skill.description)
                                    .font(Font.hqSystem(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct OpenClawCreateSkillProposalSheet: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Skill Proposal") {
                    TextField("Skill Name (e.g. deploy-helper)", text: $model.draftSkillName)
                        .autocorrectionDisabled()
                    TextField("Description (optional)", text: $model.draftDescription)
                    TextField("Reason / Goal (optional)", text: $model.draftReason)
                }
                Section("SKILL.md Content") {
                    TextEditor(text: $model.draftContent)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .frame(minHeight: 200)
                }
            }
            .hqGroupedPage()
            .navigationTitle("New Skill Proposal")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        Task { await model.createProposal() }
                    }
                    .disabled(model.draftSkillName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.draftContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
    }
}

private struct OpenClawProposalInspectorSheet: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    let detail: OpenClawSkillWorkshopModel.ProposalDetail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Overview") {
                    LabeledContent("Skill", value: detail.proposal.skillName)
                    LabeledContent("Status", value: detail.proposal.status.capitalized)
                    LabeledContent("Operation", value: detail.proposal.kind)
                    if !detail.evaluationSummary.isEmpty {
                        LabeledContent("Evaluation", value: detail.evaluationSummary)
                    }
                    if !detail.proposal.summary.isEmpty {
                        Text(detail.proposal.summary)
                            .font(Font.hqSystem(.footnote))
                    }
                }

                if !detail.diff.isEmpty {
                    Section("Diff") {
                        ScrollView {
                            Text(detail.diff)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                    }
                }

                if !detail.content.isEmpty {
                    Section("Proposed SKILL.md") {
                        ScrollView {
                            Text(detail.content)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 220)
                    }
                }

                Section("Actions") {
                    Button {
                        Task { await model.proposalAction("skills.proposals.evaluate", proposal: detail.proposal, label: "Evaluated") }
                    } label: {
                        Label("Evaluate Proposal", systemImage: "checkmark.seal")
                    }
                    .disabled(model.busy)

                    Button {
                        Task { await model.proposalAction("skills.proposals.apply", proposal: detail.proposal, label: "Applied") }
                    } label: {
                        Label("Apply Proposal", systemImage: "checkmark.circle.fill")
                    }
                    .disabled(model.busy)

                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Revision instructions…", text: $model.revisionInstructions, axis: .vertical)
                            .lineLimit(2...4)
                        Button("Request Revision") {
                            let note = model.revisionInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !note.isEmpty else { return }
                            Task {
                                await model.proposalAction(
                                    "skills.proposals.requestRevision",
                                    proposal: detail.proposal,
                                    label: "Requested revision",
                                    extra: [
                                        "instructions": .string(note),
                                        "idempotencyKey": .string(UUID().uuidString),
                                    ]
                                )
                            }
                        }
                        .disabled(model.revisionInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                    }

                    Button(role: .destructive) {
                        Task { await model.proposalAction("skills.proposals.quarantine", proposal: detail.proposal, label: "Quarantined") }
                    } label: {
                        Label("Quarantine", systemImage: "shield.slash")
                    }
                    .disabled(model.busy)

                    Button(role: .destructive) {
                        Task { await model.proposalAction("skills.proposals.reject", proposal: detail.proposal, label: "Rejected") }
                    } label: {
                        Label("Reject Proposal", systemImage: "xmark.circle")
                    }
                    .disabled(model.busy)
                }

                if !detail.events.isEmpty {
                    Section("History (\(detail.events.count))") {
                        ForEach(Array(detail.events.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Inspect Proposal")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
