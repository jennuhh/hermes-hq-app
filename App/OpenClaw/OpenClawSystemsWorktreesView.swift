// OpenClaw-native Systems, Cloud Workers, Git Worktrees, Projects & Portals backed by
// `system.info`, `node.list`, `backup.status`, `storage.locations.probe`, `environments.*`, `crabbox.images.list`,
// `worktrees.*`, `projects.*`, and `portal.*`.

import Observation
import SwiftUI
import UIKit

@MainActor
enum OpenClawSystemsWorktreesScreen {
    static func make(client: any GatewayClient, account: GatewayAccount) -> UIViewController {
        let model = OpenClawSystemsWorktreesModel(client: client, account: account)
        let page = MorePageController(title: "Systems & Worktrees", identifier: "openclaw.systems.page", OpenClawSystemsWorktreesView(model: model))
        page.retained = [model]
        page.keyRefresh = { [weak model] in Task { await model?.loadAll() } }
        page.onAppear = { [weak model] in Task { await model?.loadAll() } }
        return page
    }
}

@MainActor @Observable
final class OpenClawSystemsWorktreesModel {
    enum Tab: String, CaseIterable, Identifiable {
        case systems = "Systems"
        case workers = "Workers"
        case worktrees = "Worktrees"
        case portals = "Portals"
        var id: String { rawValue }
    }

    struct EnvItem: Identifiable, Hashable {
        var id: String
        var label: String
        var type: String
        var status: String
        var platform: String?
        var attachedCount: Int
    }

    struct BackupTarget: Identifiable, Hashable {
        var id: String
        var kind: String
        var target: String
        var status: String
        var createdAt: String?
    }

    struct WorktreeItem: Identifiable, Hashable {
        var id: String
        var name: String
        var branch: String
        var path: String
        var ownerKind: String
    }

    struct ProjectItem: Identifiable, Hashable {
        var id: String
        var displayName: String
        var source: String
        var repoRoot: String?
    }

    struct PortalItem: Identifiable, Hashable {
        var id: String
        var title: String
        var publicUrl: String
        var port: Int
    }

    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored let account: GatewayAccount

    var tab: Tab = .systems
    var loading = false
    var busy = false
    var errorMessage: String?
    var noticeMessage: String?

    // System info & backups
    var machineName = ""
    var osLabel = ""
    var nodeVersion = ""
    var cpuCount = 0
    var memUsedText = ""
    var backups: [BackupTarget] = []

    // Cloud workers / environments
    var environments: [EnvItem] = []
    var crabboxImageCount = 0

    // Worktrees & projects
    var worktrees: [WorktreeItem] = []
    var projects: [ProjectItem] = []
    var showingAddProject = false
    var gitUrlDraft = ""
    var projectNameDraft = ""

    // Portals
    var portals: [PortalItem] = []

    init(client: any GatewayClient, account: GatewayAccount) {
        self.client = client
        self.account = account
    }

    func loadAll() async {
        loading = true; errorMessage = nil; defer { loading = false }

        if let info = try? await client.call("system.info", .object([:]), timeout: .seconds(15)) {
            machineName = info["machineName"]?.string ?? info["hostname"]?.string ?? ""
            osLabel = info["osLabel"]?.string ?? info["platform"]?.string ?? ""
            nodeVersion = info["nodeVersion"]?.string ?? ""
            cpuCount = info["cpuCount"]?.int ?? 0
            if let total = info["memoryTotalBytes"]?.double, let free = info["memoryFreeBytes"]?.double, total > 0 {
                let used = max(0, total - free)
                let fmt = ByteCountFormatter()
                fmt.countStyle = .memory
                memUsedText = "\(fmt.string(fromByteCount: Int64(used))) / \(fmt.string(fromByteCount: Int64(total)))"
            }
        }

        if let bk = try? await client.call("backup.status", .object([:]), timeout: .seconds(15)) {
            backups = (bk["targets"]?.array ?? []).enumerated().compactMap { idx, t in
                guard let target = t["target"]?.string else { return nil }
                return BackupTarget(
                    id: "\(idx)-\(target)",
                    kind: t["kind"]?.string ?? "archive",
                    target: target,
                    status: t["latest"]?["status"]?.string ?? "unknown",
                    createdAt: t["latest"]?["createdAt"]?.string
                )
            }
        }

        if let env = try? await client.call("environments.list", .object([:]), timeout: .seconds(15)) {
            environments = (env["environments"]?.array ?? []).compactMap { e in
                guard let id = e["id"]?.string else { return nil }
                return EnvItem(
                    id: id,
                    label: e["label"]?.string ?? id,
                    type: e["type"]?.string ?? "local",
                    status: e["status"]?.string ?? "unknown",
                    platform: e["platform"]?.string,
                    attachedCount: e["worker"]?["attachedSessionIds"]?.array?.count ?? 0
                )
            }
        }

        if let cb = try? await client.call("crabbox.images.list", .object([:]), timeout: .seconds(15)) {
            crabboxImageCount = cb["images"]?.array?.count ?? 0
        }

        if let wt = try? await client.call("worktrees.list", .object([:]), timeout: .seconds(15)) {
            worktrees = (wt["worktrees"]?.array ?? []).compactMap { w in
                guard let id = w["id"]?.string else { return nil }
                return WorktreeItem(
                    id: id,
                    name: w["name"]?.string ?? id,
                    branch: w["branch"]?.string ?? "",
                    path: w["path"]?.string ?? "",
                    ownerKind: w["ownerKind"]?.string ?? "manual"
                )
            }
        }

        if let pr = try? await client.call("projects.list", .object(["includeObserved": .bool(true)]), timeout: .seconds(15)) {
            projects = (pr["projects"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return ProjectItem(
                    id: id,
                    displayName: p["displayName"]?.string ?? id,
                    source: p["source"]?.string ?? "workspace",
                    repoRoot: p["repoRoot"]?.string
                )
            }
        }

        if let pt = try? await client.call("portal.list", .object([:]), timeout: .seconds(15)) {
            portals = (pt["portals"]?.array ?? []).compactMap { p in
                guard let id = p["id"]?.string else { return nil }
                return PortalItem(
                    id: id,
                    title: p["title"]?.string ?? id,
                    publicUrl: p["publicUrl"]?.string ?? p["url"]?.string ?? "",
                    port: p["port"]?.int ?? 0
                )
            }
        }
    }

    func destroyEnvironment(_ env: EnvItem) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("environments.destroy", .object(["environmentId": .string(env.id)]), timeout: .seconds(25))
            noticeMessage = "Destroyed worker \(env.label)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func removeWorktree(_ wt: WorktreeItem) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("worktrees.remove", .object(["id": .string(wt.id)]), timeout: .seconds(25))
            noticeMessage = "Removed worktree \(wt.name)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func gcWorktrees() async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            let res = try await client.call("worktrees.gc", .object([:]), timeout: .seconds(30))
            let removed = res["removed"]?.array?.count ?? 0
            noticeMessage = "Worktree GC finished (\(removed) removed)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func addProject() async {
        let url = gitUrlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        var params: [String: JSONValue] = ["gitUrl": .string(url)]
        let name = projectNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { params["name"] = .string(name) }
        do {
            _ = try await client.call("projects.add", .object(params), timeout: .seconds(30))
            showingAddProject = false; gitUrlDraft = ""; projectNameDraft = ""
            noticeMessage = "Added project repository."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }

    func closePortal(_ portal: PortalItem) async {
        busy = true; errorMessage = nil; noticeMessage = nil; defer { busy = false }
        do {
            _ = try await client.call("portal.close", .object(["id": .string(portal.id)]), timeout: .seconds(15))
            noticeMessage = "Closed portal \(portal.title)."
            await loadAll()
        } catch { errorMessage = OpenClawErrors.message(for: error) }
    }
}

struct OpenClawSystemsWorktreesView: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        List {
            Section {
                HQSegmentedPicker("View", options: OpenClawSystemsWorktreesModel.Tab.allCases.map { ($0.rawValue, $0) }, selection: $model.tab)
                    .labelsHidden()
            }

            if let notice = model.noticeMessage {
                Section {
                    Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen)
                }
            }
            if let err = model.errorMessage {
                Section {
                    Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed)
                }
            }

            switch model.tab {
            case .systems:
                Section {
                    if !model.machineName.isEmpty { LabeledContent("Host", value: model.machineName) }
                    if !model.osLabel.isEmpty { LabeledContent("OS", value: model.osLabel) }
                    if model.cpuCount > 0 { LabeledContent("CPUs", value: "\(model.cpuCount)") }
                    if !model.memUsedText.isEmpty { LabeledContent("Memory", value: model.memUsedText) }
                    if !model.nodeVersion.isEmpty { LabeledContent("Runtime", value: model.nodeVersion) }
                } header: { HQSectionLabel { Text("Gateway Host") } }

                Section {
                    if model.backups.isEmpty {
                        Text("No backup targets configured.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.backups) { bk in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(bk.target).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                    Text(bk.kind).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                Text(bk.status.capitalized)
                                    .font(Font.hq(.caption).weight(.medium))
                                    .foregroundStyle(bk.status == "ok" ? Color.hqGreen : Color.hqRed)
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Backups") } }

            case .workers:
                Section {
                    if model.crabboxImageCount > 0 {
                        LabeledContent("Warm Crabbox Images", value: "\(model.crabboxImageCount)")
                    }
                    if model.environments.isEmpty {
                        Text("No cloud or local worker environments reported.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.environments) { env in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(env.label).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Text("\(env.type) · \(env.status) · \(env.attachedCount) session(s)")
                                        .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                if env.type != "local" {
                                    Button("Destroy", role: .destructive) { Task { await model.destroyEnvironment(env) } }
                                        .font(Font.hq(.caption)).disabled(model.busy)
                                }
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Environments & Cloud Workers") } }

            case .worktrees:
                Section {
                    if model.worktrees.isEmpty {
                        Text("No active git worktrees.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.worktrees) { wt in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(wt.name).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    Text("\(wt.branch) · \(wt.ownerKind)")
                                        .font(Font.hqSystem(.caption, design: .monospaced))
                                        .foregroundStyle(Color.hqLabel2)
                                }
                                Spacer()
                                Button("Remove", role: .destructive) { Task { await model.removeWorktree(wt) } }
                                    .font(Font.hq(.caption)).disabled(model.busy)
                            }
                        }
                    }
                    Button("Run Worktree Garbage Collection") { Task { await model.gcWorktrees() } }.disabled(model.busy)
                } header: { HQSectionLabel { Text("Git Worktrees (\(model.worktrees.count))") } }

                Section {
                    if model.projects.isEmpty {
                        Text("No registered repositories.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.projects) { p in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.displayName).font(Font.hq(.body)).foregroundStyle(Color.hqLabel)
                                Text(p.repoRoot ?? p.source).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                            }
                        }
                    }
                    Button("Add Git Repository…") { model.showingAddProject = true }
                } header: { HQSectionLabel { Text("Projects (\(model.projects.count))") } }

            case .portals:
                Section {
                    if model.portals.isEmpty {
                        Text("No live agent web app portals running right now.")
                            .font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.portals) { portal in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(portal.title).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                    if let url = URL(string: portal.publicUrl) {
                                        Link(portal.publicUrl, destination: url).font(Font.hq(.caption))
                                    } else {
                                        Text("Port \(portal.port)").font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                Spacer()
                                Button("Close", role: .destructive) { Task { await model.closePortal(portal) } }
                                    .font(Font.hq(.caption)).disabled(model.busy)
                            }
                        }
                    }
                } header: { HQSectionLabel { Text("Active Portals (\(model.portals.count))") } }
            }
        }
        .listStyle(.insetGrouped)
        .hqGroupedPage()
        .refreshable { await model.loadAll() }
        .sheet(isPresented: $model.showingAddProject) {
            NavigationStack {
                Form {
                    Section {
                        TextField("https://github.com/org/repo.git", text: $model.gitUrlDraft)
                            .font(Font.hqSystem(.body, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Display name (optional)", text: $model.projectNameDraft)
                            .font(Font.hq(.body))
                    } header: { HQSectionLabel { Text("Git Repository") } }
                }
                .hqGroupedPage()
                .navigationTitle("Add Project")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingAddProject = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") { Task { await model.addProject() } }
                            .disabled(model.gitUrlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                    }
                }
            }
        }
    }
}
