// OpenClaw-native Skills & Tools hub: Installed skills (`skills.status`, `skills.update`, `skills.install`),
// ClawHub discovery (`skills.search`, `skills.detail`, `skills.install {source:"clawhub"}`), and Tools catalog (`tools.catalog`).

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSkillsScreen {
    static func make(client: any GatewayClient, account: GatewayAccount, agentId: String? = nil) -> UIViewController {
        let model = OpenClawSkillsModel(client: client, account: account, agentId: agentId)
        let page = MorePageController(title: "Skills & Tools", identifier: "openclaw.skills.page", OpenClawSkillsView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSkillsModel {
    enum Tab: String, CaseIterable, Identifiable {
        case installed = "Installed"
        case discover = "ClawHub"
        case workshop = "Workshop"
        case library = "Library"
        case tools = "Tools"
        var id: String { rawValue }
    }

    struct ProposalRow: Identifiable, Hashable {
        var id: String
        var title: String
        var skillName: String
        var kind: String
        var status: String
        var scanState: String
        var revisionHash: String?
    }

    struct LibraryRow: Identifiable, Hashable {
        var id: String
        var slug: String
        var name: String
        var description: String
        var revision: String
        var shared: Bool
    }

    struct InstallOption: Identifiable, Hashable {
        var id: String
        var label: String
    }

    struct SkillItem: Identifiable, Hashable {
        var id: String
        var skillKey: String
        var name: String
        var description: String
        var emoji: String?
        var source: String
        var enabled: Bool
        var eligible: Bool
        var primaryEnv: String?
        var missingSummary: String?
        var installOptions: [InstallOption]
    }

    struct HubItem: Identifiable, Hashable {
        var id: String
        var slug: String
        var displayName: String
        var summary: String
        var version: String?
        var ownerHandle: String?
        var trustState: String?
    }

    struct ToolGroup: Identifiable, Hashable {
        var id: String
        var label: String
        var source: String
        var tools: [ToolItem]
    }

    struct ToolItem: Identifiable, Hashable {
        var id: String
        var label: String
        var description: String
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount
    let agentId: String?

    var tab: Tab = .installed
    var skills: [SkillItem] = []
    var hubResults: [HubItem] = []
    var proposals: [ProposalRow] = []
    var libraryEntries: [LibraryRow] = []
    var toolGroups: [ToolGroup] = []
    var searchQuery = ""
    var loading = false
    var searchingHub = false
    var busyKey: String?
    var errorMessage: String?
    var noticeMessage: String?

    // API key sheet
    var editingSkill: SkillItem?
    var apiKeyDraft = ""

    init(client: any GatewayClient, account: GatewayAccount, agentId: String? = nil) {
        self.client = client
        self.account = account
        self.agentId = agentId
    }

    func loadAll() async {
        loading = true
        errorMessage = nil
        defer { loading = false }

        var params: [String: JSONValue] = [:]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }

        do {
            let status = try await client.call("skills.status", .object(params), timeout: .seconds(20))
            parseSkills(status)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }

        if let tools = try? await client.call("tools.catalog", .object(params), timeout: .seconds(20)) {
            parseTools(tools)
        }
        if let prop = try? await client.call("skills.proposals.list", .object(params), timeout: .seconds(15)) {
            proposals = (prop["proposals"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return ProposalRow(
                    id: id,
                    title: p["title"]?.string ?? p["skillName"]?.string ?? id,
                    skillName: p["skillName"]?.string ?? "",
                    kind: p["kind"]?.string ?? "update",
                    status: p["status"]?.string ?? "pending",
                    scanState: p["scanState"]?.string ?? "pending",
                    revisionHash: p["revisionHash"]?.string
                )
            }
        }
        if let lib = try? await client.call("skills.library.list", .object(["scope": .string("all")]), timeout: .seconds(15)) {
            libraryEntries = (lib["entries"]?.array ?? []).compactMap { e in
                guard let id = e["skillId"]?.string, let name = e["name"]?.string else { return nil }
                return LibraryRow(
                    id: id,
                    slug: e["slug"]?.string ?? id,
                    name: name,
                    description: e["description"]?.string ?? "",
                    revision: e["revision"]?.string ?? "",
                    shared: e["shared"]?.bool ?? false
                )
            }
        }
    }

    func proposalAction(_ prop: ProposalRow, method: String, label: String) async {
        busyKey = prop.id; errorMessage = nil; noticeMessage = nil; defer { busyKey = nil }
        var params: [String: JSONValue] = ["proposalId": .string(prop.id)]
        if let hash = prop.revisionHash, !hash.isEmpty { params["expectedRevisionHash"] = .string(hash) }
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            _ = try await client.call(method, .object(params), timeout: .seconds(30))
            noticeMessage = "\(label) “\(prop.title)”."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func searchHub() async {
        searchingHub = true
        errorMessage = nil
        defer { searchingHub = false }
        var params: [String: JSONValue] = ["limit": .number(30)]
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty { params["query"] = .string(q) }
        do {
            let res = try await client.call("skills.search", .object(params), timeout: .seconds(20))
            hubResults = (res["results"]?.array ?? []).compactMap { item in
                guard let slug = item["slug"]?.string, !slug.isEmpty else { return nil }
                return HubItem(
                    id: slug,
                    slug: slug,
                    displayName: item["displayName"]?.string ?? slug,
                    summary: item["summary"]?.string ?? "",
                    version: item["version"]?.string,
                    ownerHandle: item["ownerHandle"]?.string,
                    trustState: item["trustState"]?.string
                )
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func toggle(_ skill: SkillItem, enabled: Bool) async {
        busyKey = skill.skillKey
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        do {
            _ = try await client.call("skills.update", .object([
                "skillKey": .string(skill.skillKey),
                "enabled": .bool(enabled),
            ]), timeout: .seconds(20))
            if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
                skills[idx].enabled = enabled
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func saveApiKey(for skill: SkillItem, key: String) async {
        busyKey = skill.skillKey
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        do {
            _ = try await client.call("skills.update", .object([
                "skillKey": .string(skill.skillKey),
                "apiKey": .string(key),
            ]), timeout: .seconds(20))
            noticeMessage = "Updated key for \(skill.name)."
            editingSkill = nil
            apiKeyDraft = ""
            await loadAll()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func runLocalInstall(skill: SkillItem, option: InstallOption) async {
        busyKey = skill.skillKey
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = [
            "name": .string(skill.name),
            "installId": .string(option.id),
        ]
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            let res = try await client.call("skills.install", .object(params), timeout: .seconds(60))
            noticeMessage = res["message"]?.string ?? "Installed \(skill.name)."
            await loadAll()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func installFromClawHub(_ item: HubItem) async {
        busyKey = item.slug
        errorMessage = nil
        noticeMessage = nil
        defer { busyKey = nil }
        var params: [String: JSONValue] = [
            "source": .string("clawhub"),
            "slug": .string(item.slug),
        ]
        if let version = item.version, !version.isEmpty { params["version"] = .string(version) }
        if let agentId, !agentId.isEmpty { params["agentId"] = .string(agentId) }
        do {
            let res = try await client.call("skills.install", .object(params), timeout: .seconds(60))
            noticeMessage = res["message"]?.string ?? "Installed \(item.displayName)."
            await loadAll()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func parseSkills(_ payload: JSONValue) {
        skills = (payload["skills"]?.array ?? []).compactMap { s in
            guard let name = s["name"]?.string ?? s["skillKey"]?.string, !name.isEmpty else { return nil }
            let key = s["skillKey"]?.string ?? name
            var missingParts: [String] = []
            if let m = s["missing"]?.object {
                let bins = m["bins"]?.array?.compactMap(\.string) ?? []
                let env = m["env"]?.array?.compactMap(\.string) ?? []
                let cfg = m["config"]?.array?.compactMap(\.string) ?? []
                let os = m["os"]?.array?.compactMap(\.string) ?? []
                if !bins.isEmpty { missingParts.append("bins: \(bins.joined(separator: ", "))") }
                if !env.isEmpty { missingParts.append("env: \(env.joined(separator: ", "))") }
                if !cfg.isEmpty { missingParts.append("config: \(cfg.joined(separator: ", "))") }
                if !os.isEmpty { missingParts.append("os: \(os.joined(separator: ", "))") }
            }
            let installs: [InstallOption] = (s["install"]?.array ?? []).compactMap { opt in
                guard let id = opt["id"]?.string else { return nil }
                return InstallOption(id: id, label: opt["label"]?.string ?? id)
            }
            return SkillItem(
                id: key,
                skillKey: key,
                name: name,
                description: s["description"]?.string ?? "",
                emoji: s["emoji"]?.string,
                source: s["source"]?.string ?? "openclaw",
                enabled: !(s["disabled"]?.bool ?? false),
                eligible: s["eligible"]?.bool ?? true,
                primaryEnv: s["primaryEnv"]?.string,
                missingSummary: missingParts.isEmpty ? nil : missingParts.joined(separator: " · "),
                installOptions: installs
            )
        }
    }

    private func parseTools(_ payload: JSONValue) {
        toolGroups = (payload["groups"]?.array ?? []).compactMap { g in
            guard let id = g["id"]?.string else { return nil }
            let tools: [ToolItem] = (g["tools"]?.array ?? []).compactMap { t in
                guard let tid = t["id"]?.string else { return nil }
                return ToolItem(
                    id: tid,
                    label: t["label"]?.string ?? tid,
                    description: t["description"]?.string ?? ""
                )
            }
            return ToolGroup(
                id: id,
                label: g["label"]?.string ?? id.capitalized,
                source: g["source"]?.string ?? "core",
                tools: tools
            )
        }
    }
}

struct OpenClawSkillsView: View {
    @Bindable var model: OpenClawSkillsModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("Section", options: OpenClawSkillsModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
                    .onChange(of: model.tab) { _, newValue in
                        if newValue == .discover && model.hubResults.isEmpty {
                            Task { await model.searchHub() }
                        }
                    }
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
            case .installed:
                installedSection
            case .discover:
                discoverSection
            case .workshop:
                workshopSection
            case .library:
                librarySection
            case .tools:
                toolsSection
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .sheet(item: $model.editingSkill) { skill in
            NavigationStack {
                Form {
                    Section {
                        SecureField(skill.primaryEnv ?? "API Key", text: $model.apiKeyDraft)
                            .font(Font.hq(.body))
                    } header: {
                        HQSectionLabel { Text(skill.primaryEnv ?? "Skill API Key") }
                    } footer: {
                        Text("Stored securely on your OpenClaw gateway for \(skill.name).")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqLabel2)
                    }
                }
                .hqGroupedPage()
                .navigationTitle("Configure \(skill.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { model.editingSkill = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task { await model.saveApiKey(for: skill, key: model.apiKeyDraft) }
                        }
                        .disabled(model.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyKey != nil)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var installedSection: some View {
        Section {
            if model.loading && model.skills.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Loading OpenClaw skills…")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else if model.skills.isEmpty {
                Text("No skills installed on this OpenClaw gateway yet. Switch to ClawHub to browse and install skills.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.skills) { skill in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .top, spacing: 8) {
                            if let emoji = skill.emoji, !emoji.isEmpty {
                                Text(emoji).font(Font.hq(.title3))
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(skill.name)
                                    .font(Font.hq(.body).weight(.medium))
                                    .foregroundStyle(Color.hqLabel)
                                if !skill.description.isEmpty {
                                    Text(skill.description)
                                        .font(Font.hq(.footnote))
                                        .foregroundStyle(Color.hqLabel2)
                                        .lineLimit(3)
                                }
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { skill.enabled },
                                set: { newValue in Task { await model.toggle(skill, enabled: newValue) } }
                            ))
                            .labelsHidden()
                            .disabled(model.busyKey == skill.skillKey)
                        }

                        if let missing = skill.missingSummary {
                            Text("Missing \(missing)")
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqOrange)
                        }

                        HStack(spacing: 12) {
                            Text(skill.eligible ? "Ready" : "Needs Setup")
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(skill.eligible ? Color.hqGreen : Color.hqOrange)
                            if skill.primaryEnv != nil {
                                Button("Set API Key…") {
                                    model.apiKeyDraft = ""
                                    model.editingSkill = skill
                                }
                                .font(Font.hq(.caption))
                            }
                            ForEach(skill.installOptions) { opt in
                                Button(opt.label) {
                                    Task { await model.runLocalInstall(skill: skill, option: opt) }
                                }
                                .font(Font.hq(.caption))
                                .disabled(model.busyKey != nil)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("Installed Skills (\(model.skills.count))") }
        }
    }

    @ViewBuilder
    private var discoverSection: some View {
        Section {
            HStack {
                TextField("Search ClawHub skills…", text: $model.searchQuery)
                    .font(Font.hq(.body))
                    .submitLabel(.search)
                    .onSubmit { Task { await model.searchHub() } }
                Button("Search") { Task { await model.searchHub() } }
                    .font(Font.hq(.subheadline))
                    .disabled(model.searchingHub)
            }
        }

        Section {
            if model.searchingHub {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Searching ClawHub…")
                        .font(Font.hq(.subheadline))
                        .foregroundStyle(Color.hqLabel2)
                }
            } else if model.hubResults.isEmpty {
                Text("Search ClawHub to discover and install skills directly onto your OpenClaw gateway.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.hubResults) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName)
                                    .font(Font.hq(.body).weight(.medium))
                                    .foregroundStyle(Color.hqLabel)
                                if let owner = item.ownerHandle, !owner.isEmpty {
                                    Text("@\(owner)" + (item.version.map { " · v\($0)" } ?? ""))
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                            }
                            Spacer()
                            Button(model.busyKey == item.slug ? "Installing…" : "Install") {
                                Task { await model.installFromClawHub(item) }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.busyKey != nil)
                        }
                        if !item.summary.isEmpty {
                            Text(item.summary)
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("ClawHub Registry") }
        }
    }

    @ViewBuilder
    private var workshopSection: some View {
        Section {
            if model.proposals.isEmpty {
                Text("No skill workshop proposals pending.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.proposals) { prop in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(prop.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            Text(prop.status.capitalized)
                                .font(Font.hq(.caption).weight(.medium))
                                .foregroundStyle(prop.status == "applied" ? Color.hqGreen : Color.hqOrange)
                        }
                        Text("\(prop.skillName) · \(prop.kind) · scan: \(prop.scanState)")
                            .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        if prop.status == "pending" {
                            HStack(spacing: 12) {
                                Button("Evaluate") { Task { await model.proposalAction(prop, method: "skills.proposals.evaluate", label: "Evaluated") } }
                                    .font(Font.hq(.caption)).disabled(model.busyKey != nil)
                                Button("Apply") { Task { await model.proposalAction(prop, method: "skills.proposals.apply", label: "Applied") } }
                                    .font(Font.hq(.caption)).disabled(model.busyKey != nil)
                                Button("Reject", role: .destructive) { Task { await model.proposalAction(prop, method: "skills.proposals.reject", label: "Rejected") } }
                                    .font(Font.hq(.caption)).disabled(model.busyKey != nil)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            HQSectionLabel { Text("Skill Workshop Proposals (\(model.proposals.count))") }
        }
    }

    @ViewBuilder
    private var librarySection: some View {
        Section {
            if model.libraryEntries.isEmpty {
                Text("No personal or team skills saved in the Skill Library yet.")
                    .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
            } else {
                ForEach(model.libraryEntries) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                            Spacer()
                            Text(entry.shared ? "Team" : "Personal").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                        }
                        if !entry.description.isEmpty {
                            Text(entry.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
            }
        } header: {
            HQSectionLabel { Text("Skill Library (\(model.libraryEntries.count))") }
        }
    }

    @ViewBuilder
    private var toolsSection: some View {
        if model.toolGroups.isEmpty {
            Section {
                Text("No tool catalog reported by this OpenClaw gateway.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
            }
        } else {
            ForEach(model.toolGroups) { group in
                Section {
                    ForEach(group.tools) { tool in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tool.label)
                                .font(Font.hq(.body).weight(.medium))
                                .foregroundStyle(Color.hqLabel)
                            if !tool.description.isEmpty {
                                Text(tool.description)
                                    .font(Font.hq(.footnote))
                                    .foregroundStyle(Color.hqLabel2)
                                    .lineLimit(3)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    HQSectionLabel { Text("\(group.label) (\(group.tools.count))") }
                }
            }
        }
    }
}
