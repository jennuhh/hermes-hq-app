// [openclaw-look] Worktrees: the managed checkouts in one card (active and restorable together, newest first), the
// New worktree rows at the top of that card, and HQ's Projects list under it. One layout from the look kit.

// solid-ok: these pages' small sheets draw the look kit's own page (OCPage), in both looks.
import SwiftUI
import UIKit

struct OCWorktreesPage: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private static let docs = URL(string: "https://docs.openclaw.ai/concepts/managed-worktrees")

    var body: some View {
        let wide = sizeClass == .regular
        OCPage {
            if model.standalone {
                // The web's two tabs: Sessions is HQ's own Sessions list. Under Systems' own tabs they would make two
                // strips, so they show only on the page of its own.
                OCTabs(OCWorktreesTab.allCases, selection: Binding<OCWorktreesTab>(get: { .worktrees }, set: { tab in
                    if tab == .sessions { openSessions() }
                }), identifier: "openclaw.worktrees.tabs") { $0.rawValue }
            }
            OCSystemsFamilyHeader(model: model)
            OCPageHead(subtitle: "Isolated agent task checkouts and recovery snapshots.", learnMore: Self.docs) { EmptyView() }
            if !model.firstLoad && !model.isAdmin {
                OCNotice("Browsing only. Worktree changes require operator.admin access.", tone: .accent)
            }
            if let summary = model.gcSummary {
                OCNotice(summary).accessibilityIdentifier("openclaw.worktrees.cleanup")
            }
            if !model.firstLoad {
                managedHead(wide)
                OCWorktreesCard(model: model, wide: wide)
                OCWorktreesProjects(model: model, wide: wide)
            }
        }
        .refreshable { await model.loadAll() }
        .sheet(isPresented: $model.showingAddProject) { OCWorktreesAddProjectSheet(model: model) }
        .modifier(OCWorktreesDialogs(model: model))
    }

    private func openSessions() {
        guard let root = MainTabController.current else { return }
        root.select(.sessions)
        root.sessionsViewController.navigationController?.popToRootViewController(animated: false)
    }

    /// "Managed worktrees", its sentence, and the two buttons: beside the name in a wide pane, under it at full
    /// width on a phone.
    @ViewBuilder
    private func managedHead(_ wide: Bool) -> some View {
        if wide {
            OCSystemsSectionHead("Managed worktrees", hint: "Isolated repository checkouts owned by OpenClaw.") {
                HStack(spacing: dp(8)) { buttons(fullWidth: false) }
            }
        } else {
            VStack(alignment: .leading, spacing: dp(10)) {
                OCSystemsSectionHead("Managed worktrees", hint: "Isolated repository checkouts owned by OpenClaw.") { EmptyView() }
                HStack(spacing: dp(8)) { buttons(fullWidth: true) }
            }
        }
    }

    @ViewBuilder
    private func buttons(fullWidth: Bool) -> some View {
        Button("New worktree") { model.toggleCreateWorktree() }
            .ocButton(.secondary, fullWidth: fullWidth)
            .disabled(!model.isAdmin || model.busy)
            .accessibilityIdentifier("openclaw.worktrees.new")
        Button("Clean up now") { Task { await model.gcWorktrees() } }
            .ocButton(.secondary, fullWidth: fullWidth)
            .disabled(!model.isAdmin || model.busy)
            .accessibilityIdentifier("openclaw.worktrees.cleanup.run")
    }
}

/// The web page's two tabs.
private enum OCWorktreesTab: String, CaseIterable, Hashable {
    case sessions = "Sessions"
    case worktrees = "Worktrees"
}

// MARK: - The card of worktrees

private struct OCWorktreesCard: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    var body: some View {
        let records = model.sortedWorktrees
        OCRows {
            if model.showingCreateWorktree && model.isAdmin {
                OCWorktreesCreateRows(model: model, wide: wide)
            }
            if records.isEmpty && model.errorMessage == nil {
                OCHint("No managed worktrees.").ocSystemsRowRoom()
            }
            ForEach(records) { record in
                OCWorktreeRow(model: model, record: record, wide: wide)
            }
        }
    }
}

/// Repository, Name, Base branch, Create: the New worktree rows, in the same card as the list.
private struct OCWorktreesCreateRows: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    private var fieldWidth: CGFloat { dp(wide ? 330 : 190) }

    var body: some View {
        OCRow("Repository", trailing: {
            HStack(spacing: dp(6)) {
                TextField("/Users/me/Projects/app", text: $model.wtRepoRoot)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit { repositoryChanged() }
                    .ocField(mono: true)
                    .accessibilityLabel("Repository")
                let roots = model.projects.compactMap(\.repoRoot)
                if !roots.isEmpty {
                    Menu {
                        ForEach(roots, id: \.self) { root in
                            Button(OCSystemsText.shortPath(root)) {
                                model.wtRepoRoot = root
                                repositoryChanged()
                            }
                        }
                    } label: {
                        suggestionsMark
                    }
                    .accessibilityLabel("Projects")
                }
            }
            .frame(width: fieldWidth)
        })
        OCRow("Name", trailing: {
            TextField("auto", text: $model.wtNameDraft)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .ocField()
                .frame(width: fieldWidth)
                .accessibilityLabel("Name")
        })
        OCRow("Base branch", trailing: {
            HStack(spacing: dp(6)) {
                TextField("Remote default", text: $model.wtBaseRefDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .ocField()
                    .accessibilityLabel("Base branch")
                if !model.wtBranches.isEmpty {
                    Menu {
                        ForEach(model.wtBranches, id: \.self) { branch in
                            Button(branch) { model.wtBaseRefDraft = branch }
                        }
                    } label: {
                        suggestionsMark
                    }
                    .accessibilityLabel("Branches")
                }
            }
            .frame(width: fieldWidth)
        })
        OCRow("New worktree", trailing: {
            Button("Create") { Task { await model.createWorktree() } }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                .disabled(model.wtRepoRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                .accessibilityIdentifier("openclaw.worktrees.create")
        })
    }

    private var suggestionsMark: some View {
        Image(systemName: "chevron.up.chevron.down")
            .font(Font.hq(.caption, weight: .semibold))
            .foregroundStyle(Color.hqLabel2)
            .frame(width: dp(30), height: dp(30))
            .contentShape(Rectangle())
    }

    private func repositoryChanged() {
        model.wtBaseRefDraft = ""
        Task { await model.loadBranchesForWorktreeRepo() }
    }
}

/// One worktree: its name, "repository · branch · owner · last active", Active or Restorable, and Delete or Restore.
private struct OCWorktreeRow: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var record: OpenClawSystemsSupport.WorktreeRecord
    var wide: Bool

    private static let sessionLink = URL(string: "hq-worktree://session")

    var body: some View {
        Group {
            if wide {
                HStack(alignment: .center, spacing: dp(10)) {
                    VStack(alignment: .leading, spacing: dp(2)) {
                        name
                        facts
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    chip
                    action
                }
            } else {
                // Two lines, as on the web: the name with its chip, then the facts with Delete or Restore beside them.
                VStack(alignment: .leading, spacing: dp(4)) {
                    HStack(spacing: dp(8)) {
                        name
                        Spacer(minLength: 0)
                        chip
                    }
                    HStack(alignment: .center, spacing: dp(10)) {
                        facts.frame(maxWidth: .infinity, alignment: .leading)
                        action
                    }
                }
            }
        }
        .ocSystemsRowRoom()
        .contentShape(Rectangle())
        .contextMenu {
            if record.ownerKind == "session", let owner = record.ownerId {
                Button("Open session", systemImage: "bubble.left") { model.openSession(owner) }
            }
            if model.isAdmin {
                if record.isRemoved {
                    Button("Restore", systemImage: "arrow.uturn.backward") { Task { await model.restoreWorktree(record) } }
                } else {
                    Button("Delete", systemImage: "trash", role: .destructive) { model.confirmRemoveWorktree = record }
                }
            }
        }
    }

    private var name: some View {
        Text(record.name)
            .font(Font.hq(.subheadline, weight: .semibold))
            .foregroundStyle(record.isRemoved ? Color.hqLabel2 : Color.hqLabel)
            .lineLimit(1)
    }

    @ViewBuilder private var chip: some View {
        if record.isRemoved {
            OCChip("Restorable")
        } else {
            OCChip("Active", tone: .ok, dot: true)
        }
    }

    @ViewBuilder private var action: some View {
        if record.isRemoved {
            Button("Restore") { Task { await model.restoreWorktree(record) } }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                .disabled(!model.isAdmin || model.busy)
                .accessibilityLabel("Restore \(record.name)")
        } else {
            Button("Delete") { model.confirmRemoveWorktree = record }
                .ocButton(.danger)
                .disabled(!model.isAdmin || model.busy)
                .accessibilityLabel("Delete \(record.name)")
        }
    }

    /// The owner word is the web page's: Session (a link to that chat), Workboard, Manual.
    private var line: AttributedString {
        var parts: [String] = []
        if let root = record.repoRoot { parts.append(OCSystemsText.shortPath(root)) }
        if !record.branch.isEmpty {
            parts.append(record.baseRef.map { "\(record.branch) ← \($0)" } ?? record.branch)
        }
        var text = AttributedString(parts.isEmpty ? "" : parts.joined(separator: " · ") + " · ")
        switch record.ownerKind {
        case "session":
            var owner = AttributedString("Session")
            if record.ownerId != nil { owner.link = Self.sessionLink }
            text += owner
        case "workboard":
            text += AttributedString("Workboard")
        default:
            text += AttributedString("Manual")
        }
        if let when = OCSystemsText.ago(model.worktreeLastActive[record.id]) {
            text += AttributedString(" · \(when)")
        }
        return text
    }

    private var facts: some View {
        VStack(alignment: .leading, spacing: dp(2)) {
            Text(line)
                .font(Font.hq(.footnote))
                .foregroundStyle(Color.hqLabel2)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, OpenURLAction { _ in
                    if let owner = record.ownerId { model.openSession(owner) }
                    return .handled
                })
            if let protection = record.gcProtection {
                Text("GC protection: \(protection)")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Projects

/// Registered repositories, then observed checkouts that can be registered: an HQ list the web page lacks.
private struct OCWorktreesProjects: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCSystemsSectionHead("Projects", count: model.projects.count,
                                 hint: wide ? "Repositories worktrees are cut from. Observed checkouts can be registered." : nil) {
                Button("Add project") { model.showingAddProject = true }
                    .ocButton()
                    .accessibilityIdentifier("openclaw.worktrees.addProject")
            }
            OCRows {
                if model.projects.isEmpty && model.errorMessage == nil {
                    OCHint("No registered repositories.").ocSystemsRowRoom()
                }
                ForEach(model.projects) { project in
                    row(project.displayName, subtitle: facts(project)) {
                        if model.isAdmin {
                            Button("Remove") { model.confirmRemoveProject = project }
                                .ocButton(.danger)
                                .disabled(model.busy)
                                .accessibilityLabel("Remove \(project.displayName)")
                        }
                    }
                    .contextMenu {
                        if model.isAdmin {
                            Button("Remove", systemImage: "trash", role: .destructive) { model.confirmRemoveProject = project }
                        }
                    }
                }
                if model.isAdmin {
                    ForEach(model.observedProjects) { observed in
                        row(observed.displayName, subtitle: "Observed: \(observed.repoRoot ?? "")") {
                            Button("Register") {
                                Task { await model.registerLocalProject(path: observed.repoRoot, name: observed.displayName) }
                            }
                            .ocButton()
                            .disabled(model.busy)
                            .accessibilityLabel("Register \(observed.displayName)")
                        }
                    }
                }
            }
        }
    }

    /// A project: its name in bold (as a worktree's), "kind · where" under it, the button at the right.
    private func row<Trailing: View>(_ title: String, subtitle: String,
                                     @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(title)
                    .font(Font.hq(.subheadline, weight: .semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Text(subtitle)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .ocSystemsRowRoom()
        .contentShape(Rectangle())
    }

    /// "workspace · /Users/me/Projects/site", "git · github.com/example/reports": the kind, then the remote or the
    /// folder.
    private func facts(_ project: OpenClawSystemsWorktreesModel.ProjectItem) -> String {
        let kind = project.remote != nil && project.source == "registered" ? "git" : project.source
        if let remote = project.remote { return "\(kind) · \(OCWorktreesProjects.shortRemote(remote))" }
        guard let root = project.repoRoot else { return kind }
        return "\(kind) · \(root)"
    }

    /// "git@example.com:example/site.git" or "https://example.com/example/site.git" as "example.com/example/site".
    static func shortRemote(_ remote: String) -> String {
        var text = remote
        for prefix in ["https://", "http://", "ssh://", "git@"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasSuffix(".git") { text.removeLast(4) }
        if let colon = text.firstIndex(of: ":"), !text[..<colon].contains("/") {
            text.replaceSubrange(colon...colon, with: "/")
        }
        return text
    }
}

// MARK: - Add project

/// The Add project sheet: Git URL, Local path (administrators), GitHub search. Each search result adds itself, so
/// the Add at the top shows for the other two only.
private struct OCWorktreesAddProjectSheet: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    private var sources: [(title: String, value: Int)] {
        model.isAdmin
            ? [("Git URL", 0), ("Local path", 1), ("GitHub search", 2)]
            : [("Git URL", 0), ("GitHub search", 2)]
    }

    var body: some View {
        NavigationStack {
            OCPage {
                OCSeg("Source", options: sources, selection: $model.addProjectMode)
                OCSystemsSheetError(message: model.errorMessage)
                switch model.addProjectMode {
                case 0: gitURL
                case 1: localPath
                default: search
                }
            }
            .navigationTitle("Add project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingAddProject = false } }
                if model.addProjectMode != 2 {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") {
                            if model.addProjectMode == 0 {
                                Task { await model.addProjectByGitUrl() }
                            } else {
                                Task { await model.registerLocalProject() }
                            }
                        }
                        .disabled(model.busy)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder private var gitURL: some View {
        OCCard(spacing: 14) {
            OCFieldGroup("Git URL") {
                TextField("https://github.com/example/repo.git", text: $model.gitUrlDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .ocField(mono: true)
            }
            OCFieldGroup("Display name (optional)") {
                TextField("Display name", text: $model.projectNameDraft).ocField()
            }
        }
    }

    @ViewBuilder private var localPath: some View {
        OCCard(spacing: 14) {
            OCFieldGroup("Local path", hint: "An existing repository on the gateway's machine.") {
                TextField("/Users/me/Projects/repo", text: $model.localPathDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .ocField(mono: true)
            }
            OCFieldGroup("Display name (optional)") {
                TextField("Display name", text: $model.projectNameDraft).ocField()
            }
        }
    }

    @ViewBuilder private var search: some View {
        let query = model.remoteSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        OCLabel("Search remote repositories")
        HStack(spacing: dp(8)) {
            OCSearchField("Repository name", text: $model.remoteSearchQuery)
                .submitLabel(.search)
                .onSubmit { Task { await model.searchRemoteProjects() } }
            Button("Search") { Task { await model.searchRemoteProjects() } }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                .disabled(model.busy || query.isEmpty)
        }
        if model.remoteSearching {
            HQDelayedProgressView(label: "Searching repositories…")
        } else if model.remoteSearchCompleted == query && model.remoteSearchResults.isEmpty {
            OCEmpty("No matching repositories", systemImage: "magnifyingglass") {
                Button("Clear search") { model.remoteSearchQuery = "" }.ocButton()
            }
        } else if model.remoteSearchCompleted == query {
            OCRows {
                ForEach(model.remoteSearchResults) { repo in
                    OCRow(repo.name, subtitle: repo.description, trailing: {
                        Button("Add") { Task { await model.addProjectByGitUrl(repo.gitUrl, name: repo.name) } }
                            .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                            .disabled(model.busy)
                            .accessibilityLabel("Add \(repo.name)")
                    })
                }
            }
        }
    }
}

// MARK: - Questions

/// Delete asks "Snapshot and delete …?" first; only a failed safety snapshot brings the second question.
private struct OCWorktreesDialogs: ViewModifier {
    @Bindable var model: OpenClawSystemsWorktreesModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Snapshot and delete \(model.confirmRemoveWorktree?.name ?? "")?",
                isPresented: Binding(get: { model.confirmRemoveWorktree != nil }, set: { if !$0 { model.confirmRemoveWorktree = nil } }),
                titleVisibility: .visible
            ) {
                if let worktree = model.confirmRemoveWorktree {
                    Button("Delete", role: .destructive) { Task { await model.removeWorktree(worktree, force: false) } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .alert(
                "Snapshot failed",
                isPresented: Binding(get: { model.forceRemovePrompt != nil }, set: { if !$0 { model.forceRemovePrompt = nil } })
            ) {
                if let prompt = model.forceRemovePrompt {
                    Button("Delete without a snapshot", role: .destructive) {
                        Task { await model.removeWorktree(prompt.worktree, force: true) }
                    }
                }
                Button("Keep worktree", role: .cancel) {}
            } message: {
                Text("Snapshot failed: \(model.forceRemovePrompt?.snapshotError ?? "unknown error"). Delete without a snapshot? Uncommitted changes in “\(model.forceRemovePrompt?.worktree.name ?? "")” will be lost for good.")
            }
            .confirmationDialog(
                "Remove project \"\(model.confirmRemoveProject?.displayName ?? "")\"?",
                isPresented: Binding(get: { model.confirmRemoveProject != nil }, set: { if !$0 { model.confirmRemoveProject = nil } }),
                titleVisibility: .visible
            ) {
                if let project = model.confirmRemoveProject {
                    Button("Remove from Registry Only", role: .destructive) {
                        model.deleteProjectCheckout = false
                        Task { await model.removeProject(project) }
                    }
                    Button("Remove & Delete Local Checkout", role: .destructive) {
                        model.deleteProjectCheckout = true
                        Task { await model.removeProject(project) }
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
