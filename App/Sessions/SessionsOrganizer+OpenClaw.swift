// OpenClaw custom session groups CRUD sheet (`sessions.groups.list`, `put`, `rename`, `delete`,
// `defaults`, `update`), mounted from the Sessions context menu's "Move to Group › Manage Groups…".
// Follows exact OpenClaw 2026.10.2 closed schemas (`rename { name, to }`, `delete { name }`,
// `update { name, cwd: string|null, worktree: bool }`) and refreshes `SessionStore` after rename.

import SwiftUI
import UIKit

@MainActor
extension SessionsOrganizer {
    func openOpenClawGroupsManager() {
        guard let client = (services as? AppModel)?.gateway, let store else { return }
        let model = OpenClawGroupsManagerModel(client: client, readOnly: store.readOnlyGateway, onChanged: { [weak store] in
            store?.readInFull()
        })
        let sheet = UIHostingController(rootView: HQScaledRoot(OpenClawGroupsManagerSheet(model: model)))
        sheet.modalPresentationStyle = .formSheet
        surface?.present(sheet, animated: true)
    }

    /// Both the inline pick and Other Bots keep the chosen group through session creation.
    func newChat(inOpenClawGroup groupId: String, profile: String?) {
        let prefix = SessionListPipeline.openClawGroupPrefix
        let id = groupId.hasPrefix(prefix) ? String(groupId.dropFirst(prefix.count)) : groupId
        guard services.account?.isOpenClaw == true, let group = store?.openClawGroups.first(where: { $0.id == id }) else { return }
        let account = services.account?.id
        let start: (String) -> Void = { [weak self] profile in
            guard let self, self.services.account?.id == account else { return }
            self.newChat(profile: profile, folder: group.defaultDirectory, start: ["category": .string(group.name)])
        }
        if let profile { start(profile) }
        else { chooseBot(project: (group.name, []), start) }
    }

    func openOpenClawManageSessions() {
        guard let host else { return }
        OpenClawManageSessions.present(from: host, services: services)
    }
}

nonisolated struct OpenClawGroupEntry: Identifiable, Equatable, Sendable {
    var id: String { name }
    var name: String
    var position: Int
    var cwd: String?
    var worktree: Bool
}

@MainActor @Observable
final class OpenClawGroupsManagerModel {
    @ObservationIgnored let client: any GatewayClient
    @ObservationIgnored private let readOnly: Bool
    @ObservationIgnored let onChanged: @MainActor () -> Void

    private(set) var groups: [OpenClawGroupEntry] = []
    var newGroupName = ""
    var editingGroup: OpenClawGroupEntry?
    var renameDraft = ""
    var cwdDraft = ""
    var worktreeDraft = false
    private(set) var busy = false
    private(set) var loading = false
    private(set) var loaded = false
    private(set) var defaultsLoaded = false

    func allows(_ method: String) -> Bool {
        let info = client.openClawHandshakeInfo ?? .empty
        return !readOnly && info.supportsMethod(method) && info.hasScope("operator.write", method: method)
    }

    var canChange: Bool { loaded && !busy && !loading }
    var canEditDefaults: Bool { defaultsLoaded && allows("sessions.groups.update") }
    var canEdit: Bool { allows("sessions.groups.rename") || canEditDefaults }
    var errorMessage: String?

    init(client: any GatewayClient, readOnly: Bool = false, onChanged: @escaping @MainActor () -> Void) {
        self.client = client
        self.readOnly = readOnly
        self.onChanged = onChanged
    }

    func load() async {
        guard !busy, !loading, editingGroup == nil else { return }
        await reload()
    }

    private func defaults() async -> [JSONValue]? {
        guard allows("sessions.groups.defaults") else { return nil }
        let response = try? await client.openClawNativeRequest("sessions.groups.defaults", params: .object([:]), timeout: .seconds(12))
        return response?["defaults"]?.array ?? response?.array
    }

    private func reload() async {
        loading = true
        loaded = false
        errorMessage = nil
        defer { loading = false }
        do {
            async let listTask = client.openClawNativeRequest("sessions.groups.list", params: .object([:]), timeout: .seconds(12))
            async let defaultsTask = defaults()
            let listRes = try await listTask
            let rawDefaults = await defaultsTask
            var defaultsByName: [String: (cwd: String?, worktree: Bool)] = [:]
            for d in rawDefaults ?? [] {
                if let name = d["name"]?.string, !name.isEmpty {
                    defaultsByName[name] = (RosterText.trimmed(d["cwd"]), d["worktree"]?.bool ?? false)
                }
            }

            // put replaces the full list. Never enable edits against a partial or stale result.
            let invalid = MenusError("OpenClaw returned an incomplete group list. Try loading it again.")
            guard let rawGroups = listRes["groups"]?.array else { throw invalid }
            var seen = Set<String>()
            groups = try rawGroups.enumerated().map { idx, g in
                guard let name = RosterText.trimmed(g["name"]), seen.insert(name).inserted else { throw invalid }
                let pos = g["position"]?.int ?? idx
                let def = defaultsByName[name]
                return OpenClawGroupEntry(
                    name: name,
                    position: pos,
                    cwd: def?.cwd,
                    worktree: def?.worktree ?? false
                )
            }
            .sorted { $0.position < $1.position }
            defaultsLoaded = rawDefaults != nil
            loaded = true
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func addGroup() async {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canChange, allows("sessions.groups.put"), !trimmed.isEmpty else { return }
        guard !groups.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            errorMessage = "A group named \"\(trimmed)\" already exists."
            return
        }
        busy = true
        errorMessage = nil
        defer { busy = false }
        let names = groups.map(\.name) + [trimmed]
        do {
            _ = try await client.openClawNativeRequest("sessions.groups.put", params: .object([
                "names": .array(names.map(JSONValue.string)),
            ]), timeout: .seconds(15))
            newGroupName = ""
            await reload()
            onChanged()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func moveGroups(from source: IndexSet, to destination: Int) async {
        guard canChange, allows("sessions.groups.put"), !source.isEmpty,
              source.allSatisfy(groups.indices.contains), (0...groups.count).contains(destination) else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        let previous = groups
        var reordered = groups
        reordered.move(fromOffsets: source, toOffset: destination)
        groups = reordered
        do {
            _ = try await client.openClawNativeRequest("sessions.groups.put", params: .object([
                "names": .array(reordered.map { JSONValue.string($0.name) }),
            ]), timeout: .seconds(15))
            onChanged()
        } catch {
            groups = previous
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func beginEditing(_ group: OpenClawGroupEntry) {
        guard canChange, canEdit, groups.contains(group) else { return }
        editingGroup = group
        renameDraft = group.name
        cwdDraft = group.cwd ?? ""
        worktreeDraft = group.worktree
        errorMessage = nil
    }

    func saveEdits() async {
        guard canChange, let group = editingGroup else { return }
        let targetName = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else {
            errorMessage = "Group name cannot be empty."
            return
        }
        guard !groups.contains(where: { $0.id != group.id && $0.name.caseInsensitiveCompare(targetName) == .orderedSame }) else {
            errorMessage = "A group with this name already exists."
            return
        }
        let trimmedCwd = cwdDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let updateDefaults = trimmedCwd != (group.cwd ?? "") || worktreeDraft != group.worktree
        guard targetName == group.name || allows("sessions.groups.rename"), !updateDefaults || canEditDefaults else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        var renamed = false
        do {
            if targetName != group.name {
                _ = try await client.openClawNativeRequest("sessions.groups.rename", params: .object([
                    "name": .string(group.name),
                    "to": .string(targetName),
                ]), timeout: .seconds(15))
                renamed = true
            }
            if updateDefaults {
                _ = try await client.openClawNativeRequest("sessions.groups.update", params: .object([
                    "name": .string(targetName),
                    "cwd": trimmedCwd.isEmpty ? .null : .string(trimmedCwd),
                    "worktree": .bool(worktreeDraft),
                ]), timeout: .seconds(15))
            }
            editingGroup = nil
            await reload()
            // `sessions.groups.rename` repoints every member session's `category` on the gateway,
            // so always refresh the Sessions list so local `openClawGroupId` stays accurate.
            onChanged()
        } catch {
            if renamed {
                // Keep the drafts, but only retry the second request on the next save.
                if let index = groups.firstIndex(of: group) { groups[index].name = targetName }
                editingGroup?.name = targetName
                onChanged()
            }
            let message = OpenClawErrors.message(for: error)
            errorMessage = renamed ? "Group renamed. Couldn’t save its defaults. \(message)" : message
        }
    }

    func deleteGroup(_ group: OpenClawGroupEntry) async {
        guard canChange, allows("sessions.groups.delete"), groups.contains(group) else { return }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("sessions.groups.delete", params: .object([
                "name": .string(group.name),
            ]), timeout: .seconds(15))
            if editingGroup?.name == group.name { editingGroup = nil }
            await reload()
            onChanged()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawGroupsManagerSheet: View {
    @Bindable var model: OpenClawGroupsManagerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var deletion: OpenClawGroupEntry?

    private var wide: Bool { sizeClass == .regular }

    /// The edit form is a sheet on a phone and a card under the list in a wide pane.
    private var editSheet: Binding<OpenClawGroupEntry?> {
        Binding(
            get: { wide ? nil : model.editingGroup },
            set: { if $0 == nil { model.editingGroup = nil } }
        )
    }

    var body: some View {
        NavigationStack {
            OCPage {
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad) {
                        if !model.loaded {
                            Button("Try Again") { Task { await model.load() } }.ocButton()
                        }
                    }
                }
                if model.loaded && !model.defaultsLoaded && model.allows("sessions.groups.defaults") {
                    OCNotice("Group defaults are unavailable. Refresh to try again.", tone: .warn)
                }
                if model.allows("sessions.groups.put") {
                    createSection.disabled(!model.canChange)
                }
                groupsSection
                if wide, let group = model.editingGroup {
                    OCSection("Edit group · \(group.name)") {
                        OpenClawGroupEditCard(model: model)
                    }
                }
            }
            .refreshable { await model.load() }
            .navigationTitle("Session Groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(model.busy)
                }
            }
            .task { await model.load() }
            .alert("Delete group?", isPresented: Binding(
                get: { deletion != nil }, set: { if !$0 { deletion = nil } }
            ), presenting: deletion) { group in
                Button("Delete", role: .destructive) { Task { await model.deleteGroup(group) } }
                Button("Cancel", role: .cancel) {}
            } message: { group in
                Text("Delete “\(group.name)” from OpenClaw? This can’t be undone.")
            }
            .sheet(item: editSheet) { group in
                NavigationStack {
                    OCPage {
                        if let err = model.errorMessage {
                            OCNotice(err, tone: .bad)
                        }
                        OCSection("Edit group · \(group.name)") {
                            OpenClawGroupEditCard(model: model)
                        }
                    }
                    .navigationTitle("Edit Group")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { model.editingGroup = nil }.disabled(model.busy)
                        }
                    }
                }
                .interactiveDismissDisabled(model.busy)
            }
        }
        .interactiveDismissDisabled(model.busy)
    }

    private var canAdd: Bool {
        model.canChange && !model.newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var createSection: some View {
        OCSection("Create group") {
            HStack(spacing: dp(8)) {
                TextField("New group name…", text: $model.newGroupName)
                    .ocField()
                    .onSubmit { Task { await model.addGroup() } }
                    .accessibilityIdentifier("openclaw.groups.new-name")
                Button("Add") {
                    Task { await model.addGroup() }
                }
                .ocButton()
                .disabled(!canAdd)
                .accessibilityIdentifier("openclaw.groups.add")
            }
        }
    }

    private var groupsSection: some View {
        OCSection(
            "Custom groups",
            count: model.groups.isEmpty ? nil : model.groups.count,
            hint: model.groups.isEmpty || !model.canEdit
                ? nil
                : "Select a group to edit it."
        ) {
            if model.loading && model.groups.isEmpty {
                OCCard {
                    HStack(spacing: dp(10)) {
                        ProgressView()
                        Text("Loading groups…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                }
            } else if model.groups.isEmpty && model.loaded {
                OCCard {
                    OCEmpty("No custom groups yet", message: model.allows("sessions.groups.put") ? "Create one above to organize sessions." : nil, systemImage: "folder")
                }
            } else if !model.groups.isEmpty {
                OCRows {
                    ForEach(Array(model.groups.enumerated()), id: \.element.id) { index, group in
                        groupRow(group, index: index)
                    }
                }
            }
        }
    }

    private func groupRow(_ group: OpenClawGroupEntry, index: Int) -> some View {
        HStack(spacing: 0) {
            Button {
                model.beginEditing(group)
            } label: {
                OpenClawGroupRowLabel(group: group, chosen: wide && model.editingGroup?.id == group.id)
            }
            .ocPress()
            .disabled(!model.canEdit || !model.canChange)
            .accessibilityHint(model.canEdit ? "Edits this group" : "")
            if model.allows("sessions.groups.put") || model.allows("sessions.groups.delete") {
                Menu {
                    groupActions(group, index: index)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(Font.hq(.body))
                        .foregroundStyle(Color.hqLabel2)
                        .frame(width: dp(44), height: dp(44))
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More for \(group.name)")
                .padding(.trailing, dp(6))
            }
        }
        .contextMenu { groupActions(group, index: index) }
        .disabled(!model.canChange)
    }

    @ViewBuilder private func groupActions(_ group: OpenClawGroupEntry, index: Int) -> some View {
        Button {
            model.beginEditing(group)
        } label: { Label("Edit Group…", systemImage: "pencil") }
        .disabled(!model.canEdit)
        if index > 0, model.allows("sessions.groups.put") {
            Button {
                Task { await model.moveGroups(from: IndexSet(integer: index), to: index - 1) }
            } label: { Label("Move Up", systemImage: "arrow.up") }
        }
        if index < model.groups.count - 1, model.allows("sessions.groups.put") {
            Button {
                Task { await model.moveGroups(from: IndexSet(integer: index), to: index + 2) }
            } label: { Label("Move Down", systemImage: "arrow.down") }
        }
        if model.allows("sessions.groups.delete") {
            Button(role: .destructive) { deletion = group } label: { Label("Delete", systemImage: "trash") }
        }
    }
}

/// One group's row: folder, name, its default folder in the code face, the Auto-worktree mark.
private struct OpenClawGroupRowLabel: View {
    var group: OpenClawGroupEntry
    var chosen: Bool

    var body: some View {
        HStack(alignment: .center, spacing: dp(12)) {
            OCRowIcon(systemName: "folder", tone: chosen ? .accent : .neutral)
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(group.name)
                    .font(OCLook.rowTitle.weight(.medium))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Text(group.cwd ?? "No default folder")
                    .font(OCLook.mono)
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if group.worktree {
                OCChip("Auto-worktree", tone: .accent)
            }
            Image(systemName: "chevron.right")
                .font(Font.hq(.footnote, weight: .semibold))
                .foregroundStyle(Color.hqLabel3)
                .accessibilityHidden(true)
        }
        .padding(.leading, dp(16))
        .padding(.trailing, dp(4))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, minHeight: dp(DeviceWord.isMac ? 36 : 44), alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The edit form: name, the new-session defaults, Cancel and Save Changes.
private struct OpenClawGroupEditCard: View {
    @Bindable var model: OpenClawGroupsManagerModel

    var body: some View {
        OCCard(spacing: 12) {
            OCFieldGroup("Name") {
                TextField("Group name", text: $model.renameDraft)
                    .ocField()
                    .disabled(!model.allows("sessions.groups.rename"))
                    .accessibilityIdentifier("openclaw.groups.edit-name")
            }
            if model.canEditDefaults {
                OCLabel("New session defaults")
                OCFieldGroup("Default working directory (optional)") {
                    TextField("/Users/me/project", text: $model.cwdDraft)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .ocField(mono: true)
                }
                Toggle(isOn: $model.worktreeDraft) {
                    Text("Create git worktree by default").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                }
                .ocSwitch()
            }
            HStack(spacing: dp(8)) {
                Button("Cancel") { model.editingGroup = nil }
                    .ocButton(fullWidth: true)
                Button(model.busy ? "Saving…" : "Save Changes") {
                    Task { await model.saveEdits() }
                }
                .ocButton(.primary, fullWidth: true)
                .disabled(model.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .disabled(!model.canChange)
    }
}
