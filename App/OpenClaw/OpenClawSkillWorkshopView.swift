// Dedicated OpenClaw Skill Workshop screen backed by `skills.proposals.*`, `skills.workshop.read`,
// Self-Learning config (`skills.workshop.autonomous.mode`), and "Learn from Conversations" (`sessions.create`).
// Retired `historyStatus` / `historyScan` RPCs are completely removed.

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
        var title: String
        var skillName: String
        var kind: String
        var status: String
        var description: String
        var scanState: String
        var revisionHash: String
        var degradedState: String?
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
        var goal: String?
        var evidence: String?
        var originSessionKey: String?
        var scan: OpenClawWorkshopSupport.ScanSummary?
        var evalOutcomes: [OpenClawWorkshopSupport.EvalOutcome]
        var supportFiles: [OpenClawWorkshopSupport.SupportFile]
        var events: [String]
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    @ObservationIgnored let bots: [Bot]

    var selectedTab: Tab = .proposals
    var selectedAgentId = ""
    var statusFilter = "all" // all | pending | applied | rejected | quarantined | stale
    var proposals: [Proposal] = []
    var installedSkills: [InstalledSkill] = []

    // Self-Learning (`skills.workshop.autonomous.mode`)
    var selfLearningEnabled = true
    var cronDisabledWarning = false
    var configBaseHash: String?

    var loading = false
    var busy = false
    var banner: String?
    var errorMessage: String?

    // Inspector & Revise sheet
    var inspectedDetail: ProposalDetail?
    var showDetailSheet = false
    var revisionInstructions = ""
    var manualReviseContent = ""
    var showManualReviseEditor = false
    var revisionConflictBanner: String?

    // Skill reader & Propose Update
    var inspectedSkillTitle = ""
    var inspectedSkillDescription = ""
    var inspectedSkillContent = ""
    var showSkillReaderSheet = false
    var proposingUpdateForSkill: InstalledSkill?
    var updateDraftContent = ""
    var updateDraftGoal = ""

    // New proposal sheet (`skills.proposals.create` requires `name`, `description`, `content`)
    var showCreateSheet = false
    var draftSkillName = ""
    var draftDescription = ""
    var draftContent = ""
    var draftGoal = ""
    var draftEvidence = ""

    init(client: any GatewayClient, account: GatewayAccount, bots: [Bot]) {
        self.client = client
        self.account = account
        self.bots = bots
    }

    var handshake: OpenClawHandshakeInfo? { client.openClawHandshakeInfo }

    var isAdmin: Bool {
        guard let h = handshake, h.isPopulated else { return true }
        return h.hasScope("operator.admin", method: "skills.proposals.apply")
    }

    var filteredProposals: [Proposal] {
        if statusFilter == "all" { return proposals }
        return proposals.filter { $0.status.lowercased() == statusFilter.lowercased() }
    }

    private func baseParams() -> [String: JSONValue] {
        selectedAgentId.isEmpty ? [:] : ["agentId": .string(selectedAgentId)]
    }

    // MARK: Load

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        do {
            let res = try await client.openClawNativeRequest("skills.proposals.list", params: .object(baseParams()), timeout: .seconds(15))
            proposals = (res["proposals"]?.array ?? []).compactMap { p in
                guard let id = RosterText.trimmed(p["id"]) else { return nil }
                return Proposal(
                    id: id,
                    title: RosterText.trimmed(p["title"]) ?? RosterText.trimmed(p["skillName"]) ?? id,
                    skillName: p["skillName"]?.string ?? id,
                    kind: p["kind"]?.string ?? "update",
                    status: p["status"]?.string ?? "pending",
                    description: p["description"]?.string ?? "",
                    scanState: p["scanState"]?.string ?? "pending",
                    revisionHash: p["revisionHash"]?.string ?? "",
                    degradedState: RosterText.trimmed(p["degradedState"]),
                    updatedAt: RosterText.trimmed(p["updatedAt"])
                )
            }

            installedSkills = (res["installedSkills"]?.array ?? []).compactMap { s in
                guard let name = RosterText.trimmed(s["name"]) else { return nil }
                return InstalledSkill(
                    name: name,
                    skillKey: RosterText.trimmed(s["skillKey"]) ?? name,
                    description: s["description"]?.string ?? ""
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        // Load Self-Learning mode (`skills.workshop.autonomous.mode`) & cron warning
        if let snap = try? await OpenClawConfigPatcher.fetch(client: client, timeout: .seconds(12)) {
            configBaseHash = snap.hash
            let mode = snap.effectiveConfig["skills"]?["workshop"]?["autonomous"]?["mode"]?.string ?? "auto"
            selfLearningEnabled = (mode != "off")
            cronDisabledWarning = (snap.effectiveConfig["cron"]?["enabled"]?.bool == false)
        }
    }

    // MARK: Self-Learning & Learn from Conversations

    func setSelfLearning(_ enabled: Bool) async {
        guard isAdmin else { return }
        let previous = selfLearningEnabled
        selfLearningEnabled = enabled
        busy = true
        errorMessage = nil
        defer { busy = false }
        let mode = enabled ? "auto" : "off"
        let patch: JSONValue = .object([
            "skills": .object(["workshop": .object(["autonomous": .object(["mode": .string(mode)])])]),
        ])
        do {
            _ = try await OpenClawConfigPatcher.patch(client: client, patchObject: patch, note: "workshop: autonomous.mode", baseHash: configBaseHash)
            banner = enabled ? "Enabled autonomous skill self-learning." : "Paused autonomous skill self-learning."
            await load()
        } catch {
            selfLearningEnabled = previous
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func learnFromConversations() async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params: [String: JSONValue] = [
            "displayName": .string("Skill Workshop: Learn from Conversations"),
            "message": .string(OpenClawWorkshopSupport.learningPrompt),
            "idempotencyKey": .string(UUID().uuidString),
        ]
        if !selectedAgentId.isEmpty { params["agentId"] = .string(selectedAgentId) }
        do {
            let res = try await client.openClawNativeRequest("sessions.create", params: .object(params), timeout: .seconds(25))
            if let key = RosterText.trimmed(res["key"]) ?? RosterText.trimmed(res["sessionKey"]) {
                NotificationHub.shared.openChat?(key, selectedAgentId.isEmpty ? nil : selectedAgentId)
            } else {
                banner = "Started learning session."
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Inspect & Diff

    func inspect(_ proposal: Proposal) async {
        busy = true
        errorMessage = nil
        revisionConflictBanner = nil
        defer { busy = false }
        var params = baseParams()
        params["proposalId"] = .string(proposal.id)
        do {
            let res = try await client.openClawNativeRequest("skills.proposals.inspect", params: .object(params), timeout: .seconds(15))
            let rec = res["record"] ?? .object([:])
            let rev = RosterText.trimmed(res["revisionHash"]) ?? proposal.revisionHash
            let content = res["content"]?.string ?? ""
            let supportFiles: [OpenClawWorkshopSupport.SupportFile] = (res["supportFiles"]?.array ?? []).compactMap { sf in
                guard let path = RosterText.trimmed(sf["path"]) else { return nil }
                return OpenClawWorkshopSupport.SupportFile(path: path, content: sf["content"]?.string ?? "")
            }

            // Compute client-side unified diff against installed workspace skill for update proposals!
            var diffText = ""
            if proposal.kind == "update" {
                var readParams = baseParams()
                readParams["name"] = .string(proposal.skillName)
                if let existing = try? await client.openClawNativeRequest("skills.workshop.read", params: .object(readParams), timeout: .seconds(12)),
                   let existingContent = existing["content"]?.string {
                    diffText = OpenClawWorkshopSupport.computeUnifiedLineDiff(oldText: existingContent, newText: content)
                }
            }

            var eventLines: [String] = []
            if let evRes = try? await client.openClawNativeRequest("skills.proposals.events.list", params: .object(params), timeout: .seconds(10)) {
                eventLines = (evRes["events"]?.array ?? []).map(OpenClawWorkshopSupport.formatLifecycleEvent)
            }

            var updated = proposal
            updated.revisionHash = rev
            if let st = rec["status"]?.string { updated.status = st }

            inspectedDetail = ProposalDetail(
                proposal: updated,
                content: content,
                diff: diffText,
                goal: RosterText.trimmed(rec["goal"]),
                evidence: RosterText.trimmed(rec["evidence"]),
                originSessionKey: RosterText.trimmed(rec["origin"]?["sessionKey"]),
                scan: OpenClawWorkshopSupport.parseScan(rec),
                evalOutcomes: OpenClawWorkshopSupport.parseEvaluationOutcomes(rec),
                supportFiles: supportFiles,
                events: eventLines
            )
            manualReviseContent = content
            showManualReviseEditor = false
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
            let res = try await client.openClawNativeRequest("skills.workshop.read", params: .object(params), timeout: .seconds(15))
            inspectedSkillTitle = res["name"]?.string ?? skill.name
            inspectedSkillDescription = res["description"]?.string ?? skill.description
            inspectedSkillContent = res["content"]?.string ?? ""
            proposingUpdateForSkill = skill
            updateDraftContent = inspectedSkillContent
            updateDraftGoal = ""
            showSkillReaderSheet = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    // MARK: Create / Update / Revise / Request Revision / Apply / Reject / Quarantine

    func createProposal() async {
        guard let params = OpenClawWorkshopSupport.buildCreateParams(
            agentId: selectedAgentId.isEmpty ? nil : selectedAgentId,
            name: draftSkillName,
            description: draftDescription,
            content: draftContent,
            goal: draftGoal,
            evidence: draftEvidence
        ) else {
            errorMessage = "Skill Name, Description, and SKILL.md Content are all required."
            return
        }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("skills.proposals.create", params: params, timeout: .seconds(20))
            let createdName = draftSkillName
            draftSkillName = ""; draftDescription = ""; draftContent = ""; draftGoal = ""; draftEvidence = ""
            showCreateSheet = false
            banner = "Created proposal for \"\(createdName)\"."
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func submitSkillUpdateProposal() async {
        guard let skill = proposingUpdateForSkill,
              let params = OpenClawWorkshopSupport.buildUpdateParams(
                agentId: selectedAgentId.isEmpty ? nil : selectedAgentId,
                skillName: skill.name,
                description: inspectedSkillDescription,
                content: updateDraftContent,
                goal: updateDraftGoal
              ) else { return }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("skills.proposals.update", params: params, timeout: .seconds(20))
            showSkillReaderSheet = false
            banner = "Created update proposal for \"\(skill.name)\"."
            selectedTab = .proposals
            await load()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveManualRevision(for proposal: Proposal) async {
        let trimmed = manualReviseContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var params = baseParams()
        params["proposalId"] = .string(proposal.id)
        if !proposal.revisionHash.isEmpty { params["expectedRevisionHash"] = .string(proposal.revisionHash) }
        params["content"] = .string(trimmed)
        do {
            _ = try await client.openClawNativeRequest("skills.proposals.revise", params: .object(params), timeout: .seconds(20))
            banner = "Revised draft for \(proposal.skillName)."
            await load()
            await inspect(proposal)
        } catch {
            handleMutationError(error, proposal: proposal)
        }
    }

    func requestRevision(for detail: ProposalDetail) async {
        let instr = revisionInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instr.isEmpty, !detail.proposal.revisionHash.isEmpty else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }

        // Resolve active origin session or create a dedicated Workshop revision session (sessionKey is REQUIRED!).
        var sessionKey = detail.originSessionKey ?? ""
        if sessionKey.isEmpty {
            var createParams: [String: JSONValue] = [
                "displayName": .string("Skill Workshop: \(detail.proposal.skillName)"),
                "idempotencyKey": .string(UUID().uuidString),
            ]
            if !selectedAgentId.isEmpty { createParams["agentId"] = .string(selectedAgentId) }
            do {
                let created = try await client.openClawNativeRequest("sessions.create", params: .object(createParams), timeout: .seconds(20))
                sessionKey = RosterText.trimmed(created["key"]) ?? RosterText.trimmed(created["sessionKey"]) ?? ""
            } catch {
                errorMessage = OpenClawErrors.message(for: error)
                return
            }
        }
        guard let params = OpenClawWorkshopSupport.buildRequestRevisionParams(
            agentId: selectedAgentId.isEmpty ? nil : selectedAgentId,
            proposalId: detail.proposal.id,
            expectedRevisionHash: detail.proposal.revisionHash,
            instructions: instr,
            sessionKey: sessionKey
        ) else {
            errorMessage = "Unable to build revision request (missing sessionKey or revisionHash)."
            return
        }
        do {
            _ = try await client.openClawNativeRequest("skills.proposals.requestRevision", params: params, timeout: .seconds(30))
            banner = "Requested revision for \(detail.proposal.skillName)."
            showDetailSheet = false
            NotificationHub.shared.openChat?(sessionKey, selectedAgentId.isEmpty ? nil : selectedAgentId)
            await load()
        } catch {
            handleMutationError(error, proposal: detail.proposal)
        }
    }

    func proposalAction(_ method: String, proposal: Proposal, label: String, reason: String? = nil) async {
        guard proposal.degradedState == nil else {
            errorMessage = "Proposal draft is missing and cannot be mutated."
            return
        }
        if (method == "skills.proposals.apply" || method == "skills.proposals.reject"), proposal.revisionHash.isEmpty {
            errorMessage = "Proposal revision hash is missing; reload before proceeding."
            return
        }
        busy = true
        errorMessage = nil
        banner = nil
        defer { busy = false }
        var params = baseParams()
        params["proposalId"] = .string(proposal.id)
        if !proposal.revisionHash.isEmpty {
            params["expectedRevisionHash"] = .string(proposal.revisionHash)
        }
        if let r = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            params["reason"] = .string(r)
        }
        do {
            _ = try await client.openClawNativeRequest(method, params: .object(params), timeout: .seconds(30))
            banner = "\(label): \(proposal.skillName)"
            if method != "skills.proposals.evaluate" {
                showDetailSheet = false
                await load()
            } else {
                await load()
                await inspect(proposal)
            }
        } catch {
            handleMutationError(error, proposal: proposal)
        }
    }

    private func handleMutationError(_ error: Error, proposal: Proposal) {
        if OpenClawWorkshopSupport.isRevisionChanged(error) {
            revisionConflictBanner = "This proposal changed on the gateway. Reloaded the latest revision — please review before retrying."
            Task {
                await load()
                if showDetailSheet { await inspect(proposal) }
            }
        } else {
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
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.hqGreen)
                        Text(banner).font(Font.hqSystem(.footnote))
                    }
                }
            }
            if let err = model.errorMessage {
                Section {
                    Text(err).font(Font.hqSystem(.footnote)).foregroundStyle(Color.hqRed)
                }
            }

            Section {
                HQSegmentedPicker("View", options: OpenClawSkillWorkshopModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.selectedTab)
                    .labelsHidden()

                if !model.bots.isEmpty {
                    Picker("Agent Workspace", selection: $model.selectedAgentId) {
                        Text("Default Agent").tag("")
                        ForEach(model.bots) { bot in Text(bot.name).tag(bot.id) }
                    }
                    .onChange(of: model.selectedAgentId) { _, _ in Task { await model.load() } }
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
        .onOpenClawEvents(client: model.client, matching: ["skills.changed"]) { _ in
            await model.load()
        }
        .toolbar {
            if model.isAdmin {
                ToolbarItem(placement: .primaryAction) {
                    Button { model.showCreateSheet = true } label: { Image(systemName: "plus") }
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
                Form {
                    Section("SKILL.md Content") {
                        TextEditor(text: $model.updateDraftContent)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .frame(minHeight: 220)
                            .disabled(!model.isAdmin)
                    }
                    if model.isAdmin {
                        Section("Propose Update") {
                            TextField("Update goal (optional)", text: $model.updateDraftGoal)
                            Button("Submit Update Proposal") {
                                Task { await model.submitSkillUpdateProposal() }
                            }
                            .disabled(model.busy || model.updateDraftContent == model.inspectedSkillContent)
                        }
                    }
                }
                .hqGroupedPage()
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
        Section("Workshop & Self-Learning") {
            Toggle("Autonomous Self-Learning", isOn: Binding(
                get: { model.selfLearningEnabled },
                set: { next in Task { await model.setSelfLearning(next) } }
            ))
            .disabled(model.busy || !model.isAdmin)

            if model.cronDisabledWarning {
                Label("Gateway cron is disabled; weekly autonomous skill reviews are paused.", systemImage: "exclamationmark.triangle")
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqOrange)
            }

            Button {
                Task { await model.learnFromConversations() }
            } label: {
                Label("Learn from Conversations", systemImage: "bubble.left.and.sparkles")
            }
            .disabled(model.busy)

            if model.isAdmin {
                Button {
                    model.showCreateSheet = true
                } label: {
                    Label("New Skill Proposal", systemImage: "wand.and.stars")
                }
                .disabled(model.busy)
            }

            Picker("Status Filter", selection: $model.statusFilter) {
                Text("All (\(model.proposals.count))").tag("all")
                Text("Pending").tag("pending")
                Text("Applied").tag("applied")
                Text("Rejected").tag("rejected")
                Text("Quarantined").tag("quarantined")
                Text("Stale").tag("stale")
            }
        }

        Section("Proposals (\(model.filteredProposals.count))") {
            if model.loading && model.proposals.isEmpty {
                ProgressView("Loading skill proposals…")
            } else if model.filteredProposals.isEmpty {
                Text("No skill proposals match this filter.").foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.filteredProposals) { prop in
                    Button {
                        Task { await model.inspect(prop) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(prop.title).font(Font.hqSystem(.body, weight: .medium)).foregroundStyle(Color.hqLabel)
                                Spacer()
                                Text(prop.status.capitalized)
                                    .font(Font.hqSystem(.caption, weight: .semibold))
                                    .foregroundStyle(prop.status == "pending" ? Color.hqOrange : (prop.status == "applied" ? Color.hqGreen : Color.hqLabel2))
                            }
                            if !prop.description.isEmpty {
                                Text(prop.description).font(Font.hqSystem(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                            }
                            HStack(spacing: 10) {
                                Text("\(prop.skillName) · \(prop.kind)").font(Font.hqSystem(.caption, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                                Text("scan: \(prop.scanState)").font(Font.hqSystem(.caption2)).foregroundStyle(prop.scanState == "clean" ? Color.hqGreen : Color.hqOrange)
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
                Text("No writable workspace skills reported.").foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.installedSkills) { skill in
                    Button {
                        Task { await model.readWorkshopSkill(skill) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(skill.name).font(Font.hqSystem(.body, weight: .medium)).foregroundStyle(Color.hqLabel)
                            if !skill.description.isEmpty {
                                Text(skill.description).font(Font.hqSystem(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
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

    private var canCreate: Bool {
        !model.draftSkillName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.draftDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.draftContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.busy
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Skill Proposal") {
                    TextField("Skill Name (e.g. deploy-helper)", text: $model.draftSkillName)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    TextField("Description (required)", text: $model.draftDescription)
                    TextField("Goal (optional)", text: $model.draftGoal)
                    TextField("Evidence (optional)", text: $model.draftEvidence)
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
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { Task { await model.createProposal() } }
                        .disabled(!canCreate)
                }
            }
        }
    }
}

private struct OpenClawProposalInspectorSheet: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    let detail: OpenClawSkillWorkshopModel.ProposalDetail
    @Environment(\.dismiss) private var dismiss

    private var canMutate: Bool {
        model.isAdmin && detail.proposal.status == "pending" && detail.proposal.degradedState == nil && !detail.proposal.revisionHash.isEmpty
    }

    var body: some View {
        NavigationStack {
            List {
                if let conflict = model.revisionConflictBanner {
                    Section {
                        Label(conflict, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqOrange)
                    }
                }

                Section("Overview") {
                    LabeledContent("Skill", value: detail.proposal.skillName)
                    LabeledContent("Status", value: detail.proposal.status.capitalized)
                    LabeledContent("Operation", value: detail.proposal.kind)
                    if !detail.proposal.description.isEmpty {
                        Text(detail.proposal.description).font(Font.hq(.footnote))
                    }
                    if let g = detail.goal { LabeledContent("Goal", value: g) }
                    if let ev = detail.evidence { LabeledContent("Evidence", value: ev) }
                }

                if let scan = detail.scan {
                    Section("Static Security Scan") {
                        LabeledContent("State", value: scan.state)
                        LabeledContent("Findings", value: "\(scan.critical) critical · \(scan.warn) warn · \(scan.info) info")
                        ForEach(scan.findings, id: \.self) { f in
                            Text(f).font(Font.hq(.caption)).foregroundStyle(scan.critical > 0 ? Color.hqRed : Color.hqOrange)
                        }
                    }
                }

                if !detail.evalOutcomes.isEmpty {
                    Section("Evaluation Outcomes (\(detail.evalOutcomes.count))") {
                        ForEach(detail.evalOutcomes) { o in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text("\(o.pluginId) · \(o.evaluatorId)").font(Font.hq(.caption).weight(.semibold))
                                    Spacer()
                                    Text(o.decision ?? o.status)
                                        .font(Font.hq(.caption).weight(.semibold))
                                        .foregroundStyle(o.decision == "pass" ? Color.hqGreen : (o.decision == "block" ? Color.hqRed : Color.hqOrange))
                                }
                                if let sum = o.summary { Text(sum).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2) }
                                if let rsn = o.decisionReason { Text(rsn).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel3) }
                                if let err = o.error { Text(err).font(Font.hq(.caption)).foregroundStyle(Color.hqRed) }
                            }
                        }
                    }
                }

                if !detail.diff.isEmpty {
                    Section("Unified Diff vs Workspace") {
                        ScrollView(.horizontal) {
                            Text(detail.diff)
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }

                if !detail.content.isEmpty {
                    Section("Proposed SKILL.md") {
                        if model.showManualReviseEditor {
                            TextEditor(text: $model.manualReviseContent)
                                .font(Font.hqSystem(.caption, design: .monospaced))
                                .frame(minHeight: 180)
                            Button("Save Manual Revision") {
                                Task { await model.saveManualRevision(for: detail.proposal) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busy)
                        } else {
                            ScrollView {
                                Text(detail.content)
                                    .font(Font.hqSystem(.caption, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(maxHeight: 200)
                            if canMutate {
                                Button("Edit Draft Directly (`revise`)") {
                                    model.showManualReviseEditor = true
                                }
                                .font(Font.hq(.caption))
                            }
                        }
                    }
                }

                if !detail.supportFiles.isEmpty {
                    Section("Support Files (\(detail.supportFiles.count))") {
                        ForEach(detail.supportFiles) { sf in
                            DisclosureGroup(sf.path) {
                                Text(sf.content)
                                    .font(Font.hqSystem(.caption2, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }

                if canMutate {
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
                            TextField("Ask agent to revise…", text: $model.revisionInstructions, axis: .vertical)
                                .lineLimit(2...4)
                            Button("Request Agent Revision") {
                                Task { await model.requestRevision(for: detail) }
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
                }

                if !detail.events.isEmpty {
                    Section("Lifecycle History (\(detail.events.count))") {
                        ForEach(Array(detail.events.enumerated()), id: \.offset) { _, line in
                            Text(line).font(Font.hqSystem(.caption2, design: .monospaced))
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle("Inspect Proposal")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
