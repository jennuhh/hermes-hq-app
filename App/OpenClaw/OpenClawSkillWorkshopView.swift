// Dedicated OpenClaw Skill Workshop screen backed by `skills.proposals.*`, `skills.workshop.read`,
// Self-Learning config (`skills.workshop.autonomous.mode`), and "Learn from Conversations" (`sessions.create`).
// Retired `historyStatus` / `historyScan` RPCs are completely removed.
// [openclaw-look] Laid out once from the look kit, to the web page's plan: Skills and Suggestions tabs, the
// Self-learning switch and Learn button on one line, then one panel (search, list, the chosen one beside it on a wide
// page; a pushed page on a phone). The page says "suggestion" where the gateway and this model say "proposal".

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSkillWorkshopScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, bots: [Bot], agentId: String? = nil) -> UIViewController {
        let model = OpenClawSkillWorkshopModel(client: client, account: account, bots: bots)
        model.selectedAgentId = agentId ?? ""
        let page = MorePageController(title: OpenClawPageTitle.skillWorkshop, identifier: "openclaw.skill-workshop.page", OpenClawSkillWorkshopView(model: model))
        page.retained = [model]
        model.openHub = { [weak page, weak model] tab in
            guard let model else { return }
            OCSkillsHub.open(tab, from: page, client: model.client, account: model.account,
                             agentId: model.selectedAgentId.isEmpty ? nil : model.selectedAgentId)
        }
        model.pushPage = { [weak page, weak model] kind in
            guard let page, let model, let nav = page.navigationController else { return }
            if let shown = model.pushedPage, nav.viewControllers.contains(where: { $0 === shown }) { return }
            let next: UIViewController
            switch kind {
            case .skill:
                let pushed = MorePageController(title: "Skill", identifier: "openclaw.skill-workshop.skill",
                                                OpenClawWorkshopSkillPage(model: model))
                pushed.onDisappear = { [weak model, weak pushed] in
                    if pushed?.isMovingFromParent == true { model?.showSkillReaderSheet = false }
                }
                next = pushed
            case .suggestion:
                let pushed = MorePageController(title: "Suggestion", identifier: "openclaw.skill-workshop.suggestion",
                                                OpenClawWorkshopSuggestionPage(model: model))
                pushed.onDisappear = { [weak model, weak pushed] in
                    if pushed?.isMovingFromParent == true { model?.showDetailSheet = false }
                }
                next = pushed
            }
            model.pushedPage = next
            nav.pushViewController(next, animated: true)
        }
        model.popPage = { [weak model] in
            guard let shown = model?.pushedPage, let nav = shown.navigationController, nav.topViewController === shown else { return }
            nav.popViewController(animated: true)
        }
        page.keyRefresh = { [weak model] in Task { await model?.load() } }
        page.onAppear = { [weak model] in Task { await model?.load() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSkillWorkshopModel {
    enum Tab: String, CaseIterable, Identifiable {
        case installed = "Skills"
        case proposals = "Suggestions"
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

    /// What a phone pushes as the next page: a workshop skill's instructions, or one suggestion.
    enum Pushed { case skill, suggestion }

    /// Saved version → current, for the skill that is open.
    enum SavedComparison: Equatable {
        case idle, loading, noSavedVersion, unchanged, failed
        case changed(String)
    }

    @ObservationIgnored var openHub: ((OCSkillsHubTab) -> Void)?
    @ObservationIgnored var pushPage: ((Pushed) -> Void)?
    @ObservationIgnored var popPage: (() -> Void)?
    @ObservationIgnored weak var pushedPage: UIViewController?

    var selectedTab: Tab = .installed
    var installedSearch = ""
    var proposalSearch = ""
    var savedComparison: SavedComparison = .idle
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

    /// The status filter is on past decisions (the web calls those records).
    var showsRecords: Bool { ["applied", "rejected", "quarantined", "stale"].contains(statusFilter) }

    /// The suggestions the status filter and the search field leave.
    var visibleProposals: [Proposal] {
        let q = proposalSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return filteredProposals }
        return filteredProposals.filter { "\($0.title) \($0.skillName) \($0.description) \($0.kind)".lowercased().contains(q) }
    }

    var visibleInstalledSkills: [InstalledSkill] {
        let q = installedSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return installedSkills }
        return installedSkills.filter { "\($0.name) \($0.skillKey) \($0.description)".lowercased().contains(q) }
    }

    func count(status: String) -> Int {
        status == "all" ? proposals.count : proposals.count(where: { $0.status.lowercased() == status })
    }

    var pendingCount: Int { count(status: "pending") }

    /// The suggestion before or after the open one in the list as shown (Previous / Next under the list).
    func neighbour(_ step: Int) -> Proposal? {
        let shown = visibleProposals
        guard let id = inspectedDetail?.proposal.id, let index = shown.firstIndex(where: { $0.id == id }) else { return nil }
        let next = index + step
        return shown.indices.contains(next) ? shown[next] : nil
    }

    /// Compares the open skill with its last applied suggestion (the saved version), as the web's
    /// "Instruction changes" does. Reads only: `skills.proposals.inspect`.
    func loadSavedComparison() async {
        guard let skill = proposingUpdateForSkill else { return }
        let applied = proposals.filter { $0.skillName == skill.name && $0.status.lowercased() == "applied" }
        guard let saved = applied.max(by: { ($0.updatedAt ?? "") < ($1.updatedAt ?? "") }) else {
            savedComparison = .noSavedVersion
            return
        }
        savedComparison = .loading
        var params = baseParams()
        params["proposalId"] = .string(saved.id)
        do {
            let res = try await client.openClawNativeRequest("skills.proposals.inspect", params: .object(params), timeout: .seconds(15))
            guard proposingUpdateForSkill?.name == skill.name else { return }
            let diff = OpenClawWorkshopSupport.computeUnifiedLineDiff(oldText: res["content"]?.string ?? "", newText: inspectedSkillContent)
            savedComparison = diff.isEmpty ? .unchanged : .changed(diff)
        } catch {
            savedComparison = .failed
        }
    }

    private func baseParams() -> [String: JSONValue] {
        selectedAgentId.isEmpty ? [:] : ["agentId": .string(selectedAgentId)]
    }

    // MARK: Load

    func load() async {
        let agent = selectedAgentId
        loading = true
        errorMessage = nil
        defer { if selectedAgentId == agent { loading = false } }

        do {
            let res = try await client.openClawNativeRequest("skills.proposals.list", params: .object(baseParams()), timeout: .seconds(15))
            guard selectedAgentId == agent else { return }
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
            guard selectedAgentId == agent else { return }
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
            savedComparison = .idle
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

// MARK: - Words and small pieces

@MainActor
private enum OCWorkshopWords {
    static let statuses = ["all", "pending", "applied", "rejected", "quarantined", "stale"]

    static func tone(status: String) -> OCTone {
        switch status.lowercased() {
        case "pending": .warn
        case "applied": .ok
        case "quarantined": .bad
        default: .neutral
        }
    }

    static func tone(scan: String) -> OCTone {
        switch scan.lowercased() {
        case "clean": .ok
        case "pending": .neutral
        default: .warn
        }
    }

    static func tone(decision: String?) -> OCTone {
        switch decision?.lowercased() {
        case "pass": .ok
        case "block": .bad
        case "revise": .warn
        default: .neutral
        }
    }

    static func date(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(raw) { return date }
        if let date = try? Date.ISO8601FormatStyle().parse(raw) { return date }
        if let number = Double(raw) { return Date(timeIntervalSince1970: number > 100_000_000_000 ? number / 1000 : number) }
        return nil
    }

    /// Today, Yesterday or Earlier: the list's groups.
    static func day(_ raw: String?) -> String {
        guard let date = date(raw) else { return "Earlier" }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return "Earlier"
    }

    /// SKILL.md without its front matter (the name and description are already in the head).
    static func body(of markdown: String) -> String {
        let lines = markdown.components(separatedBy: "\n")
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return markdown }
        return lines[(end + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private struct OCWorkshopNotices: View {
    var model: OpenClawSkillWorkshopModel

    var body: some View {
        if let banner = model.banner { OCNotice(banner, tone: .ok) }
        if let error = model.errorMessage { OCNotice(error, tone: .bad) }
    }
}

/// A unified diff with a red or green back on each changed line.
private struct OCWorkshopDiff: View {
    var text: String

    private func ink(_ line: String) -> Color {
        if line.hasPrefix("@@") { return Color.hqLabel2 }
        if line.hasPrefix("+") { return Color.hqGreen }
        if line.hasPrefix("-") { return Color.hqRed }
        return Color.hqLabel
    }

    private func back(_ line: String) -> Color {
        if line.hasPrefix("+") { return Color.hqGreen.opacity(0.12) }
        if line.hasPrefix("-") { return Color.hqRed.opacity(0.12) }
        return Color.clear
    }

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line.isEmpty ? " " : line)
                    .font(Font.hqSystem(.caption, design: .monospaced))
                    .foregroundStyle(ink(line))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, dp(12))
                    .padding(.vertical, dp(1))
                    .background(back(line))
            }
        }
        .padding(.vertical, dp(8))
        .ocCardBack(.control, fill: OCColor.inset)
        .textSelection(.enabled)
        .accessibilityLabel("Instruction changes")
    }
}

/// The "Turn on self-learning" card, shown while the switch is off.
private struct OCWorkshopLearningCard: View {
    var model: OpenClawSkillWorkshopModel

    var body: some View {
        OCCard {
            Text("Turn on self-learning")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
            OCHint("OpenClaw learns from completed work and improves reusable skills in the background. Reviews use your configured model.")
            OCFlowLayout(spacing: dp(8)) {
                Button("Enable self-learning") { Task { await model.setSelfLearning(true) } }
                    .ocButton(.primary)
                    .disabled(model.busy || !model.isAdmin)
                if model.isAdmin {
                    Button("New suggestion") { model.showCreateSheet = true }
                        .ocButton()
                        .disabled(model.busy)
                }
            }
        }
    }
}

// MARK: - Page

struct OpenClawSkillWorkshopView: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var wide: Bool { sizeClass == .regular }

    var body: some View {
        OCPage {
            OCPageHead(subtitle: "The skills your agent uses now, suggestions waiting for review, and past decisions.",
                       learnMore: URL(string: OCSkillsHub.workshopDocs),
                       openHelp: { OpenClawAuthBrowserHolder.open(OCSkillsHub.workshopDocs) }) {
                if wide { wideHeadActions }
            }
            OCSkillsHubTabs(current: .workshop) { model.openHub?($0) }
            tabRow
            if model.cronDisabledWarning {
                OCNotice("Weekly reviews paused. Enable cron in Automation settings.", tone: .warn)
            }
            OCWorkshopNotices(model: model)
            if model.selectedTab == .installed {
                OCWorkshopSkillsPanel(model: model, wide: wide)
            } else {
                OCWorkshopSuggestionsPanel(model: model, wide: wide)
                if !wide, !model.selfLearningEnabled { OCWorkshopLearningCard(model: model) }
            }
        }
        .refreshable { await model.load() }
        .onOpenClawEvents(client: model.client, matching: ["skills.changed"]) { _ in
            await model.load()
        }
        .onChange(of: model.selectedAgentId) { _, _ in
            model.proposals = []
            model.installedSkills = []
            model.inspectedDetail = nil
            model.proposingUpdateForSkill = nil
            model.showSkillReaderSheet = false
            model.showDetailSheet = false
            Task { await model.load() }
        }
        .toolbar {
            if !wide {
                // One item a button, as a UIKit page's bar items: the same round buttons and spacing (review 2026-12-09).
                if model.isAdmin {
                    ToolbarItem(placement: .primaryAction) {
                        Button { model.showCreateSheet = true } label: { Image(systemName: "plus") }
                            .accessibilityLabel("New suggestion")
                            .ocBarGlyph()
                    }
                    .ocBarItem()
                }
                ToolbarItem(placement: .primaryAction) { moreMenu.ocBarGlyph() }
                    .ocBarItem()
            }
        }
        .sheet(isPresented: $model.showCreateSheet) {
            OpenClawCreateSkillProposalSheet(model: model)
        }
    }

    // MARK: Head

    private var workspaceTitle: String {
        model.bots.first(where: { $0.id == model.selectedAgentId })?.name ?? "Default"
    }

    @ViewBuilder private var workspacePicker: some View {
        Picker("Agent workspace", selection: $model.selectedAgentId) {
            Text("Default agent").tag("")
            ForEach(model.bots) { bot in Text(bot.name).tag(bot.id) }
        }
        .disabled(model.busy)
    }

    @ViewBuilder private var wideHeadActions: some View {
        if !model.bots.isEmpty {
            Menu { workspacePicker } label: {
                OCMenuLabel(text: "Workspace: \(workspaceTitle)", systemImage: "person.crop.square")
            }
            .accessibilityIdentifier("openclaw.skill-workshop.workspace")
        }
        if model.isAdmin {
            Button { model.showCreateSheet = true } label: { Label("New suggestion", systemImage: "plus") }
                .ocButton()
                .disabled(model.busy)
        }
        Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
            .ocButton(.secondary, iconOnly: true)
            .disabled(model.loading)
            .accessibilityLabel("Refresh")
    }

    private var moreMenu: some View {
        Menu {
            if !model.bots.isEmpty { workspacePicker }
            Button { Task { await model.learnFromConversations() } } label: {
                Label("Learn from past conversations", systemImage: "wand.and.stars")
            }
            .disabled(model.busy)
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("openclaw.skill-workshop.more")
    }

    // MARK: Tabs, Self-learning, Learn

    private func tabCount(_ tab: OpenClawSkillWorkshopModel.Tab) -> Int {
        tab == .installed ? model.installedSkills.count : model.pendingCount
    }

    /// The look's underline tabs; with the look off, iOS's one segmented control with the count in each title
    /// ("Skills 5"), so it matches the hub's control above it and leaves room for the switch beside it.
    @ViewBuilder private var innerTabs: some View { innerTabs(fitted: false) }

    /// `fitted`: with the look off, each segment as wide as its own label ("Skills 5" no longer as wide as
    /// "Suggestions 2"), so the switch fits beside them on a phone, as in the mockup.
    @ViewBuilder private func innerTabs(fitted: Bool) -> some View {
        if OCLook.on {
            OCTabs(OpenClawSkillWorkshopModel.Tab.allCases, selection: $model.selectedTab,
                   identifier: "openclaw.skill-workshop.tabs",
                   count: { tabCount($0) }) { $0.rawValue }
                .fixedSize(horizontal: true, vertical: false)
        } else {
            let tabs = OpenClawSkillWorkshopModel.Tab.allCases
            let options = tabs.map { (title: "\($0.rawValue) \(tabCount($0).formatted())", value: $0) }
            let segments = Group {
                if fitted {
                    HQSegmentedPicker("Workshop section", options: options, selection: $model.selectedTab, keepsLabelsWhole: true)
                        .fixedSize()
                        // UIKit's segments take their titles once: new counts make the control again.
                        .id(options.map(\.title).joined(separator: "|"))
                } else {
                    OCSeg("Workshop section", options: options, selection: $model.selectedTab)
                }
            }
            .accessibilityIdentifier("openclaw.skill-workshop.tabs")
            #if DEBUG
            segments.task {
                // `-HQDebugOpenClawTab <title>` picks a tab here too, as it does on `OCTabs`.
                if let tab = OpenClawPageDebugHook.wantedTab(among: tabs, bar: "openclaw.skill-workshop.tabs", title: { $0.rawValue }) {
                    model.selectedTab = tab
                }
            }
            #else
            segments
            #endif
        }
    }

    private var selfLearning: some View { selfLearning(compact: false) }

    /// `compact`: the label a step smaller and closer to the switch, for the phone's one row with the tabs.
    private func selfLearning(compact: Bool) -> some View {
        HStack(spacing: dp(compact ? 6 : 8)) {
            Toggle("Self-learning", isOn: Binding(
                get: { model.selfLearningEnabled },
                set: { next in Task { await model.setSelfLearning(next) } }
            ))
            .labelsHidden()
            .ocSwitch()
            .disabled(model.busy || !model.isAdmin)
            .accessibilityIdentifier("openclaw.skill-workshop.self-learning")
            Text("Self-learning")
                .font(Font.hq(compact ? .footnote : .subheadline))
                .foregroundStyle(Color.hqLabel)
                .lineLimit(1)
                .accessibilityHidden(true)
        }
        .fixedSize()
    }

    private var learnButton: some View {
        Button { Task { await model.learnFromConversations() } } label: {
            Label("Learn from past conversations", systemImage: "wand.and.stars")
        }
        .ocButton(.secondary, fullWidth: !wide)
        .disabled(model.busy)
    }

    @ViewBuilder private var tabRow: some View {
        if wide {
            HStack(spacing: dp(16)) {
                innerTabs
                selfLearning
                Spacer(minLength: 0)
                learnButton
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(12)) {
                    innerTabs
                    Spacer(minLength: 0)
                    selfLearning
                }
                HStack(spacing: dp(8)) {
                    innerTabs(fitted: true)
                    Spacer(minLength: 0)
                    selfLearning(compact: true)
                }
                VStack(alignment: .leading, spacing: dp(10)) {
                    innerTabs
                    selfLearning
                }
            }
            learnButton
        }
    }
}

/// Opens a help link in the in-app browser, keeping it alive while it shows.
@MainActor
private enum OpenClawAuthBrowserHolder {
    private static let browser = OpenClawAuthBrowser()

    static func open(_ raw: String) {
        guard let url = URL(string: raw) else { return }
        browser.open(url)
    }
}

/// The bordered panel both tabs share: a bar on top, the content under a hairline.
private struct OCWorkshopPanel<Bar: View, Content: View>: View {
    @ViewBuilder var bar: Bar
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            bar
                .padding(.horizontal, dp(12))
                .padding(.vertical, dp(10))
            OCDivider()
            content
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .ocCardBack()
    }
}

/// One row of a panel's list: the accent bar and a soft back mark the one that is open beside it.
private struct OCWorkshopListRow<Content: View>: View {
    var chosen: Bool
    var action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            content
                .padding(.horizontal, dp(14))
                .padding(.vertical, dp(12))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(chosen ? OCColor.accent.opacity(0.10) : Color.clear)
                .overlay(alignment: .leading) {
                    if chosen { Rectangle().fill(OCColor.accent).frame(width: dp(2)) }
                }
                .contentShape(Rectangle())
        }
        .ocPress()
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

// MARK: - Skills tab

private struct OCWorkshopSkillsPanel: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    var wide: Bool

    private var openName: String? { model.showSkillReaderSheet ? model.proposingUpdateForSkill?.name : nil }

    private func open(_ skill: OpenClawSkillWorkshopModel.InstalledSkill) {
        guard !model.busy else { return }
        Task {
            await model.readWorkshopSkill(skill)
            if !wide, model.showSkillReaderSheet { model.pushPage?(.skill) }
        }
    }

    var body: some View {
        OCWorkshopPanel {
            HStack(spacing: dp(10)) {
                OCSearchField("Search skills", text: $model.installedSearch)
                if wide { OCHint("\(model.installedSkills.count) installed").fixedSize() }
                if !wide {
                    Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                        .ocButton(.secondary, iconOnly: true)
                        .disabled(model.loading)
                        .accessibilityLabel("Refresh")
                }
            }
        } content: {
            if model.installedSkills.isEmpty {
                empty
            } else if wide {
                HStack(alignment: .top, spacing: 0) {
                    list.frame(width: dp(270))
                    detail
                        .padding(dp(16))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(OCColor.divider).frame(width: HQShape.hairline)
                        }
                }
            } else {
                list
            }
        }
        .task(id: wide ? model.visibleInstalledSkills.first?.name : nil) {
            guard wide, openName == nil, !model.busy, let first = model.visibleInstalledSkills.first else { return }
            await model.readWorkshopSkill(first)
        }
    }

    @ViewBuilder private var empty: some View {
        if model.loading {
            OCSkillsLoading(text: "Loading skills…")
        } else if model.errorMessage != nil {
            Button("Retry") { Task { await model.load() } }.ocButton().frame(maxWidth: .infinity).padding(dp(16))
        } else {
            OCEmpty("No skills installed yet.", message: "Apply a suggestion and it appears here as an installed skill.",
                    systemImage: "book") {
                Button("See suggestions") { model.selectedTab = .proposals }
                    .ocButton()
            }
        }
    }

    @ViewBuilder private var list: some View {
        let shown = model.visibleInstalledSkills
        if shown.isEmpty {
            OCEmpty("No matching skills", systemImage: "magnifyingglass") {
                Button("Clear Search") { model.installedSearch = "" }
                    .ocButton()
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, skill in
                    if index > 0 { OCDivider() }
                    OCWorkshopListRow(chosen: wide && openName == skill.name, action: { open(skill) }) {
                        HStack(spacing: dp(8)) {
                            VStack(alignment: .leading, spacing: dp(4)) {
                                Text(skill.name)
                                    .font(OCLook.mono)
                                    .foregroundStyle(Color.hqLabel)
                                    .lineLimit(1)
                                if !skill.description.isEmpty {
                                    Text(skill.description)
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                }
                            }
                            Spacer(minLength: 0)
                            if !wide {
                                Image(systemName: "chevron.right")
                                    .font(Font.hq(.footnote, weight: .semibold))
                                    .foregroundStyle(Color.hqLabel3)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityIdentifier("openclaw.skill-workshop.skill.\(skill.name)")
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if openName != nil {
            OCWorkshopSkillDetail(model: model)
        } else {
            OCEmpty("Pick a skill", message: "Select a skill to see its instructions or changes.", systemImage: "book")
        }
    }
}

/// A workshop skill: SKILL.md as formatted text, the changes since its saved version, and Propose update.
private struct OCWorkshopSkillDetail: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    @State private var pane = 0 // 0 SKILL.md, 1 Instruction changes
    @State private var proposing = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(model.inspectedSkillTitle)
                    .font(Font.hqSystem(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color.hqLabel)
                if !model.inspectedSkillDescription.isEmpty { OCHint(model.inspectedSkillDescription) }
            }
            OCFlowLayout(spacing: dp(8)) {
                OCSeg("View", options: [(title: "SKILL.md", value: 0), (title: "Instruction changes", value: 1)], selection: $pane)
                if model.isAdmin {
                    Button("Propose update") { proposing = true }
                        .ocButton(.outline)
                        .disabled(model.busy)
                }
            }
            OCDivider()
            if pane == 0 { instructions } else { changes }
        }
        .task(id: "\(model.inspectedSkillTitle)|\(pane)") {
            if pane == 1, model.savedComparison == .idle { await model.loadSavedComparison() }
        }
        .sheet(isPresented: $proposing) {
            OCWorkshopProposeUpdateSheet(model: model)
        }
    }

    @ViewBuilder private var instructions: some View {
        let text = OCWorkshopWords.body(of: model.inspectedSkillContent)
        if text.isEmpty {
            OCHint("This skill has no instructions yet.")
        } else {
            AttributedTextView(text: PagesMarkdown.attributed(text, category: UIContentSizeCategory(typeSize)))
        }
    }

    @ViewBuilder private var changes: some View {
        switch model.savedComparison {
        case .idle, .loading:
            OCSkillsLoading(text: "Comparing saved instructions…")
        case .noSavedVersion:
            OCHint("No saved version is available to compare with this skill.")
        case .failed:
            OCNotice("Could not load saved versions. Refresh to try again.", tone: .warn)
        case .unchanged:
            OCEmpty("No instruction changes", message: "The instructions match the saved version.")
        case .changed(let diff):
            OCLabel("Saved version → current")
            OCWorkshopDiff(text: diff)
            OCHint("Compares saved instructions with the installed skill. Intermediate edits and supporting files are not shown.")
        }
    }
}

/// Propose update: the skill's text to change, an optional goal, then Submit Update Proposal.
private struct OCWorkshopProposeUpdateSheet: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            OCPage {
                OCWorkshopNotices(model: model)
                OCSection("SKILL.md content") {
                    OCSkillsEditor(text: $model.updateDraftContent, minHeight: 220, label: "SKILL.md content")
                }
                OCSection("Propose update", hint: "The update is saved as a pending suggestion. Nothing changes until you tap Apply.") {
                    OCCard {
                        OCFieldGroup("Goal (optional)") {
                            TextField("What should get better?", text: $model.updateDraftGoal)
                                .ocField()
                        }
                        Button("Submit Update Proposal") { Task { await model.submitSkillUpdateProposal() } }
                            .ocButton(.primary, fullWidth: true)
                            .disabled(model.busy || model.updateDraftContent == model.inspectedSkillContent)
                    }
                }
            }
            .navigationTitle(model.inspectedSkillTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .onChange(of: model.showSkillReaderSheet) { _, open in
            if !open { dismiss() }
        }
    }
}

/// A phone's next page for one workshop skill.
struct OpenClawWorkshopSkillPage: View {
    var model: OpenClawSkillWorkshopModel

    var body: some View {
        OCPage {
            OCWorkshopNotices(model: model)
            OCWorkshopSkillDetail(model: model)
        }
        .onChange(of: model.showSkillReaderSheet) { _, open in
            if !open { model.popPage?() }
        }
    }
}

// MARK: - Suggestions tab

private struct OCWorkshopSuggestionsPanel: View {
    @Bindable var model: OpenClawSkillWorkshopModel
    var wide: Bool

    private var openId: String? { model.showDetailSheet ? model.inspectedDetail?.proposal.id : nil }

    private func open(_ proposal: OpenClawSkillWorkshopModel.Proposal) {
        guard !model.busy else { return }
        Task {
            await model.inspect(proposal)
            if !wide, model.showDetailSheet { model.pushPage?(.suggestion) }
        }
    }

    private func statusTitle(_ status: String) -> String {
        let name = status.capitalized
        let count = model.count(status: status)
        return (status == "all" || status == "pending") && count > 0 ? "\(name) \(count)" : name
    }

    private var statusOptions: [(title: String, value: String)] {
        OCWorkshopWords.statuses.map { (title: statusTitle($0), value: $0) }
    }

    private var search: some View {
        OCSearchField(model.showsRecords ? "Search records…" : "Search suggestions…", text: $model.proposalSearch)
    }

    private var statusMenu: some View {
        Menu {
            Picker("Status", selection: $model.statusFilter) {
                ForEach(OCWorkshopWords.statuses, id: \.self) { status in
                    Text(statusTitle(status)).tag(status)
                }
            }
        } label: {
            OCMenuLabel(text: statusTitle(model.statusFilter), systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityIdentifier("openclaw.skill-workshop.status")
    }

    @ViewBuilder private var bar: some View {
        if wide {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: dp(10)) {
                    search.frame(minWidth: dp(200))
                    OCSeg("Status", options: statusOptions, selection: $model.statusFilter)
                }
                HStack(spacing: dp(10)) {
                    search
                    statusMenu
                }
            }
        } else {
            HStack(spacing: dp(8)) {
                search
                statusMenu
                Button { Task { await model.load() } } label: { Image(systemName: "arrow.clockwise") }
                    .ocButton(.secondary, iconOnly: true)
                    .disabled(model.loading)
                    .accessibilityLabel("Refresh")
            }
        }
    }

    var body: some View {
        OCWorkshopPanel {
            bar
        } content: {
            if wide {
                HStack(alignment: .top, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        list
                        pager
                    }
                    .frame(width: dp(290))
                    detail
                        .padding(dp(16))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(OCColor.divider).frame(width: HQShape.hairline)
                        }
                }
            } else {
                list
            }
        }
    }

    // MARK: List

    private var groups: [(day: String, rows: [OpenClawSkillWorkshopModel.Proposal])] {
        let shown = model.visibleProposals
        return ["Today", "Yesterday", "Earlier"].compactMap { day in
            let rows = shown.filter { OCWorkshopWords.day($0.updatedAt) == day }
            return rows.isEmpty ? nil : (day: day, rows: rows)
        }
    }

    @ViewBuilder private var list: some View {
        if model.loading && model.proposals.isEmpty {
            OCSkillsLoading(text: "Loading suggestions…")
        } else if model.visibleProposals.isEmpty {
            emptyList
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups, id: \.day) { group in
                    OCLabel(group.day)
                        .padding(.horizontal, dp(14))
                        .padding(.top, dp(12))
                        .padding(.bottom, dp(4))
                    ForEach(group.rows) { proposal in
                        OCWorkshopListRow(chosen: wide && openId == proposal.id, action: { open(proposal) }) {
                            OCWorkshopSuggestionRow(proposal: proposal)
                        }
                        .accessibilityIdentifier("openclaw.skill-workshop.suggestion.\(proposal.id)")
                        OCDivider()
                    }
                }
            }
        }
    }

    @ViewBuilder private var emptyList: some View {
        if model.proposals.isEmpty && model.errorMessage != nil {
            Button("Retry") { Task { await model.load() } }.ocButton().frame(maxWidth: .infinity).padding(dp(16))
        } else if !model.proposalSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            OCEmpty(model.showsRecords ? "No matching records" : "No matching suggestions", systemImage: "magnifyingglass") {
                Button("Clear Search") { model.proposalSearch = "" }
                    .ocButton()
            }
        } else if model.statusFilter != "all" && !model.proposals.isEmpty {
            OCEmpty("No \(model.statusFilter) suggestions") {
                Button("Show All") { model.statusFilter = "all" }.ocButton()
            }
        } else if model.showsRecords {
            OCEmpty("No records yet.")
        } else {
            OCEmpty("No suggestions waiting", message: "New suggestions appear here when they need review.")
        }
    }

    @ViewBuilder private var pager: some View {
        let shown = model.visibleProposals
        if let id = openId, let index = shown.firstIndex(where: { $0.id == id }) {
            HStack(spacing: dp(6)) {
                Button { if let previous = model.neighbour(-1) { open(previous) } } label: {
                    Label("Previous", systemImage: "chevron.left")
                }
                .disabled(index == 0 || model.busy)
                Spacer(minLength: 0)
                Text("\(index + 1) of \(shown.count)").monospacedDigit().foregroundStyle(Color.hqLabel2)
                Spacer(minLength: 0)
                Button { if let next = model.neighbour(1) { open(next) } } label: {
                    HStack(spacing: dp(4)) {
                        Text("Next")
                        Image(systemName: "chevron.right").accessibilityHidden(true)
                    }
                }
                .disabled(index >= shown.count - 1 || model.busy)
            }
            .font(Font.hq(.caption))
            .foregroundStyle(Color.hqLabel)
            .buttonStyle(.plain)
            .padding(.horizontal, dp(14))
            .padding(.vertical, dp(10))
        }
    }

    // MARK: Beside the list

    @ViewBuilder private var detail: some View {
        if model.showDetailSheet, let shown = model.inspectedDetail {
            OCWorkshopSuggestionDetail(model: model, detail: shown, wide: true)
                .id(shown.proposal.id)
        } else {
            VStack(alignment: .leading, spacing: dp(12)) {
                if model.proposals.isEmpty {
                    OCEmpty("No suggestions yet",
                            message: "Your agent hasn’t suggested any skills. New suggestions appear here for review.",
                            systemImage: "wand.and.stars")
                } else {
                    OCEmpty("Pick a suggestion", message: "Select a suggestion to review it.", systemImage: "wand.and.stars")
                }
                if !model.selfLearningEnabled { OCWorkshopLearningCard(model: model) }
            }
        }
    }
}

private struct OCWorkshopSuggestionRow: View {
    var proposal: OpenClawSkillWorkshopModel.Proposal

    private var line: String { proposal.description.isEmpty ? proposal.title : proposal.description }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                Text(proposal.skillName)
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Spacer(minLength: 0)
                OCChip(proposal.status.capitalized, tone: OCWorkshopWords.tone(status: proposal.status))
            }
            if !line.isEmpty, line != proposal.skillName {
                Text(line)
                    .font(Font.hq(.caption))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Text([proposal.kind, "scan \(proposal.scanState)", OCWorkshopWords.day(proposal.updatedAt)].joined(separator: " · "))
                .font(Font.hq(.caption2))
                .foregroundStyle(Color.hqLabel3)
                .lineLimit(1)
            if let degraded = proposal.degradedState {
                Text("Draft missing: \(degraded)").font(Font.hq(.caption2)).foregroundStyle(Color.hqRed).lineLimit(1)
            }
        }
    }
}

// MARK: - One suggestion

/// Apply, Evaluate, (Revise,) Reject and the ••• menu with Quarantine: in the head on a wide page, pinned at the
/// bottom of a phone's page.
private struct OCWorkshopSuggestionActions: View {
    var model: OpenClawSkillWorkshopModel
    var proposal: OpenClawSkillWorkshopModel.Proposal
    var revise: (() -> Void)?

    var body: some View {
        Button {
            Task { await model.proposalAction("skills.proposals.apply", proposal: proposal, label: "Applied") }
        } label: { Label("Apply", systemImage: "checkmark") }
        .ocButton(.primary)
        .disabled(model.busy)

        Button("Evaluate") {
            Task { await model.proposalAction("skills.proposals.evaluate", proposal: proposal, label: "Evaluated") }
        }
        .ocButton()
        .disabled(model.busy)

        if let revise {
            Button("Revise", action: revise)
                .ocButton()
                .disabled(model.busy)
        }

        Button("Reject") {
            Task { await model.proposalAction("skills.proposals.reject", proposal: proposal, label: "Rejected") }
        }
        .ocButton()
        .disabled(model.busy)

        Menu {
            Button(role: .destructive) {
                Task { await model.proposalAction("skills.proposals.quarantine", proposal: proposal, label: "Quarantined") }
            } label: { Label("Quarantine", systemImage: "shield.slash") }
        } label: {
            Image(systemName: "ellipsis")
                .font(Font.hq(.subheadline, weight: .semibold))
                .foregroundStyle(Color.hqLabel)
                .frame(width: dp(DeviceWord.isMac ? 28 : 36), height: dp(DeviceWord.isMac ? 28 : 36))
                .ocCardBack(.control, fill: OCColor.inset)
        }
        .disabled(model.busy)
        .accessibilityLabel("More actions")
    }
}

private struct OCWorkshopSuggestionDetail: View {
    enum Pane: String, CaseIterable { case changes = "Changes", proposed = "Proposed SKILL.md", files = "Support files", history = "History" }

    @Bindable var model: OpenClawSkillWorkshopModel
    let detail: OpenClawSkillWorkshopModel.ProposalDetail
    var wide: Bool
    @State private var pane: Pane = .changes
    @FocusState private var revising: Bool

    private var proposal: OpenClawSkillWorkshopModel.Proposal { detail.proposal }

    private var canMutate: Bool {
        model.isAdmin && proposal.status == "pending" && proposal.degradedState == nil && !proposal.revisionHash.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            head
            if let conflict = model.revisionConflictBanner { OCNotice(conflict, tone: .warn) }
            if let degraded = proposal.degradedState { OCNotice("The draft file is missing (\(degraded)).", tone: .bad) }
            if wide, hasOverview, !detail.evalOutcomes.isEmpty {
                HStack(alignment: .top, spacing: dp(12)) {
                    overview.frame(maxWidth: .infinity, alignment: .topLeading)
                    VStack(alignment: .leading, spacing: dp(12)) { evaluations }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            } else {
                overview
                evaluations
            }
            scanFindings
            changesSection
            if canMutate { reviseSection }
        }
    }

    // MARK: Head

    private var head: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                Text(proposal.skillName)
                    .font(Font.hqSystem(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color.hqLabel)
                OCHint(proposal.description.isEmpty ? proposal.title : proposal.description)
            }
            if wide, canMutate {
                OCFlowLayout(spacing: dp(8)) {
                    OCWorkshopSuggestionActions(model: model, proposal: proposal, revise: { revising = true })
                }
            }
            OCChipFlow {
                OCChip(proposal.status.capitalized, tone: OCWorkshopWords.tone(status: proposal.status))
                OCChip(proposal.kind)
                OCChip("scan \(proposal.scanState)", tone: OCWorkshopWords.tone(scan: proposal.scanState))
                if !detail.supportFiles.isEmpty {
                    OCChip("\(detail.supportFiles.count) support \(detail.supportFiles.count == 1 ? "file" : "files")")
                }
                OCChip(OCWorkshopWords.day(proposal.updatedAt))
            }
        }
    }

    // MARK: Overview, scan, evaluation

    private var scanLine: String? {
        guard let scan = detail.scan else { return nil }
        let total = scan.critical + scan.warn + scan.info
        guard total > 0 else { return "\(scan.state) · 0 findings" }
        return "\(scan.state) · \(scan.critical) critical · \(scan.warn) warn · \(scan.info) info"
    }

    private var hasOverview: Bool { detail.goal != nil || detail.evidence != nil || scanLine != nil }

    @ViewBuilder private var overview: some View {
        if hasOverview {
            OCRows {
                if let goal = detail.goal { OCRow("Goal", value: goal) }
                if let evidence = detail.evidence { OCRow("Evidence", value: evidence) }
                if let scanLine { OCRow("Static security scan", value: scanLine) }
            }
        }
    }

    @ViewBuilder private var scanFindings: some View {
        if let scan = detail.scan, !scan.findings.isEmpty {
            OCSection("Scan findings", count: scan.findings.count) {
                OCCard(spacing: 6) {
                    ForEach(scan.findings, id: \.self) { finding in
                        Text(finding)
                            .font(Font.hq(.caption))
                            .foregroundStyle(scan.critical > 0 ? Color.hqRed : Color.hqOrange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private var evaluations: some View {
        ForEach(detail.evalOutcomes) { outcome in
            OCCard(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text("Evaluation")
                        .font(Font.hq(.subheadline, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    OCChip((outcome.decision ?? outcome.status).capitalized, tone: OCWorkshopWords.tone(decision: outcome.decision))
                    Spacer(minLength: 0)
                    Text("\(outcome.pluginId) · \(outcome.evaluatorId)")
                        .font(Font.hq(.caption))
                        .foregroundStyle(Color.hqLabel2)
                        .lineLimit(1)
                }
                if let summary = outcome.summary {
                    Text(summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel).fixedSize(horizontal: false, vertical: true)
                }
                if let reason = outcome.decisionReason { OCHint(reason) }
                if let error = outcome.error {
                    Text(error).font(Font.hq(.caption)).foregroundStyle(Color.hqRed).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Instruction changes

    private var changesSection: some View {
        OCSection("Instruction changes") {
            OCTabs(Pane.allCases, selection: $pane, identifier: "openclaw.skill-workshop.suggestion.panes") { $0.rawValue }
            switch pane {
            case .changes: changes
            case .proposed: proposed
            case .files: files
            case .history: history
            }
        }
    }

    @ViewBuilder private var changes: some View {
        if detail.diff.isEmpty {
            OCHint(proposal.kind == "update" ? "No instruction changes against the installed skill."
                                              : "A new skill: there is no saved version to compare it with.")
        } else {
            OCWorkshopDiff(text: detail.diff)
        }
    }

    @ViewBuilder private var proposed: some View {
        if model.showManualReviseEditor {
            OCSkillsEditor(text: $model.manualReviseContent, minHeight: 200, label: "Proposed SKILL.md")
            HStack(spacing: dp(8)) {
                Button("Save") { Task { await model.saveManualRevision(for: proposal) } }
                    .ocButton(.primary)
                    .disabled(model.busy || model.manualReviseContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Save manual revision")
                Button("Cancel") {
                    model.manualReviseContent = detail.content
                    model.showManualReviseEditor = false
                }
                .ocButton(.ghost)
                Spacer(minLength: 0)
            }
        } else if detail.content.isEmpty {
            OCHint("This suggestion has no draft text.")
        } else {
            OCCode(detail.content)
        }
    }

    @ViewBuilder private var files: some View {
        if detail.supportFiles.isEmpty {
            OCHint("No support files.")
        } else {
            ForEach(detail.supportFiles) { file in
                Text(file.path).font(OCLook.mono).foregroundStyle(Color.hqLabel2).lineLimit(1).truncationMode(.middle)
                OCCode(file.content)
            }
        }
    }

    @ViewBuilder private var history: some View {
        if detail.events.isEmpty {
            OCHint("No history yet.")
        } else {
            OCCode(detail.events.joined(separator: "\n"))
        }
    }

    // MARK: Revise

    private var reviseSection: some View {
        OCSection("Revise") {
            OCCard {
                OCHint("Tell the agent what should change. The suggestion stays pending and the workshop creates a revised version.")
                TextField("Example: add a safer dry-run step.", text: $model.revisionInstructions, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($revising)
                    .padding(.vertical, dp(6))
                    .ocField()
                    .accessibilityLabel("What should change")
                OCFlowLayout(spacing: dp(8)) {
                    Button("Edit draft directly") {
                        model.showManualReviseEditor = true
                        pane = .proposed
                    }
                    .ocButton()
                    .disabled(detail.content.isEmpty)
                    Button("Send revision") { Task { await model.requestRevision(for: detail) } }
                        .ocButton(.outline)
                        .disabled(model.revisionInstructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                }
            }
        }
    }
}

/// A phone's next page for one suggestion, its actions pinned at the bottom.
struct OpenClawWorkshopSuggestionPage: View {
    var model: OpenClawSkillWorkshopModel

    private var mutable: OpenClawSkillWorkshopModel.Proposal? {
        guard let proposal = model.inspectedDetail?.proposal,
              model.isAdmin, proposal.status == "pending", proposal.degradedState == nil, !proposal.revisionHash.isEmpty else { return nil }
        return proposal
    }

    var body: some View {
        OCPage {
            OCWorkshopNotices(model: model)
            if let detail = model.inspectedDetail {
                OCWorkshopSuggestionDetail(model: model, detail: detail, wide: false)
            } else {
                OCSkillsLoading(text: "Loading suggestion…")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let proposal = mutable {
                OCFlowLayout(spacing: dp(8)) {
                    OCWorkshopSuggestionActions(model: model, proposal: proposal, revise: nil)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, dp(16))
                .padding(.vertical, dp(10))
                .frame(maxWidth: .infinity)
                .background(OCColor.page)
                .overlay(alignment: .top) { OCDivider() }
            }
        }
        .onChange(of: model.showDetailSheet) { _, open in
            if !open { model.popPage?() }
        }
    }
}

// MARK: - New suggestion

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
            OCPage {
                OCWorkshopNotices(model: model)
                OCSection("Skill suggestion") {
                    OCCard(spacing: 12) {
                        OCFieldGroup("Skill name") {
                            TextField("deploy-helper", text: $model.draftSkillName)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .ocField(mono: true)
                        }
                        OCFieldGroup("Description (required)") {
                            TextField("What the skill does, in one line", text: $model.draftDescription)
                                .ocField()
                        }
                        OCFieldGroup("Goal (optional)") {
                            TextField("What should get better?", text: $model.draftGoal)
                                .ocField()
                        }
                        OCFieldGroup("Evidence (optional)") {
                            TextField("A chat or a mistake that shows the need", text: $model.draftEvidence)
                                .ocField()
                        }
                    }
                }
                OCSection("SKILL.md content", hint: "The suggestion is saved as Pending. Nothing changes until you tap Apply.") {
                    OCSkillsEditor(text: $model.draftContent, minHeight: 200, label: "SKILL.md content")
                }
            }
            .navigationTitle("New suggestion")
            .navigationBarTitleDisplayMode(.inline)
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
