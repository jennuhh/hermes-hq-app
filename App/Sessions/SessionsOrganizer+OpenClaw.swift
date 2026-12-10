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
        let model = OpenClawGroupsManagerModel(client: client, onChanged: { [weak store] in
            store?.readInFull()
        })
        let sheet = UIHostingController(rootView: HQScaledRoot(OpenClawGroupsManagerSheet(model: model)))
        sheet.modalPresentationStyle = .formSheet
        surface?.present(sheet, animated: true)
    }

    /// [openclaw-chats] "New Chat in {group}": the chat starts in the group's default folder when it has one. The
    /// gateway files a chat under a group only once its session exists, so the new chat is not in the group yet.
    /// No `profile`: the New Chat sheet.
    func newChat(inOpenClawGroup groupId: String, profile: String?) {
        guard let profile else { compose(profile: nil); return }
        let prefix = SessionListPipeline.openClawGroupPrefix
        let id = groupId.hasPrefix(prefix) ? String(groupId.dropFirst(prefix.count)) : groupId
        let folder = store?.openClawGroups.first { $0.id == id }?.defaultDirectory
        newChat(profile: profile, folder: folder?.isEmpty == false ? folder : nil)
    }

    /// [openclaw-chats] Manage Sessions…: the sessions table (keys, kinds, status and tokens), as a sheet with Done.
    func openOpenClawManageSessions() {
        guard let host, let make = OpenClawManageSessions.make, let pages = services as? PagesServices,
              let client = pages.gateway, let account = pages.account else { return }
        let page = make(client, account)
        let nav = UINavigationController(rootViewController: page)
        page.navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .done, target: nil, action: nil)
        page.navigationItem.leftBarButtonItem?.primaryAction = UIAction { [weak nav] _ in nav?.dismiss(animated: true) }
        host.present(nav, animated: true)
    }
}

/// [openclaw-chats] The sessions table page, set by whoever builds it. Until it is set, the list shows no
/// "Manage Sessions…" row (no row that opens nothing).
@MainActor
enum OpenClawManageSessions {
    static var make: ((any GatewayClient, GatewayAccount) -> UIViewController)?
    static var isAvailable: Bool { make != nil }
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
    @ObservationIgnored let onChanged: @MainActor () -> Void

    var groups: [OpenClawGroupEntry] = []
    var newGroupName = ""
    var editingGroup: OpenClawGroupEntry?
    var renameDraft = ""
    var cwdDraft = ""
    var worktreeDraft = false
    var busy = false
    var loading = false
    var errorMessage: String?

    init(client: any GatewayClient, onChanged: @escaping @MainActor () -> Void) {
        self.client = client
        self.onChanged = onChanged
    }

    func load() async {
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            async let listTask = client.openClawNativeRequest("sessions.groups.list", params: .object([:]), timeout: .seconds(12))
            // `sessions.groups.defaults` requires `operator.write` — tolerate FORBIDDEN gracefully on read-only tokens.
            async let defaultsTask: JSONValue? = try? await client.openClawNativeRequest("sessions.groups.defaults", params: .object([:]), timeout: .seconds(12))

            let listRes = try await listTask
            let defaultsRes = await defaultsTask
            var defaultsByName: [String: (cwd: String?, worktree: Bool)] = [:]
            let rawDefaults = defaultsRes?["defaults"]?.array ?? defaultsRes?.array ?? []
            for d in rawDefaults {
                if let name = d["name"]?.string, !name.isEmpty {
                    defaultsByName[name] = (RosterText.trimmed(d["cwd"]), d["worktree"]?.bool ?? false)
                }
            }

            let rawGroups = listRes["groups"]?.array ?? []
            groups = rawGroups.enumerated().compactMap { idx, g in
                guard let name = RosterText.trimmed(g["name"]), !name.isEmpty else { return nil }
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
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func addGroup() async {
        let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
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
            await load()
            onChanged()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func moveGroups(from source: IndexSet, to destination: Int) async {
        var reordered = groups
        reordered.move(fromOffsets: source, toOffset: destination)
        groups = reordered
        do {
            _ = try await client.openClawNativeRequest("sessions.groups.put", params: .object([
                "names": .array(reordered.map { JSONValue.string($0.name) }),
            ]), timeout: .seconds(15))
            onChanged()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
            await load()
        }
    }

    func beginEditing(_ group: OpenClawGroupEntry) {
        editingGroup = group
        renameDraft = group.name
        cwdDraft = group.cwd ?? ""
        worktreeDraft = group.worktree
        errorMessage = nil
    }

    func saveEdits() async {
        guard let group = editingGroup else { return }
        let targetName = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty else {
            errorMessage = "Group name cannot be empty."
            return
        }
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            var activeName = group.name
            if targetName != group.name {
                _ = try await client.openClawNativeRequest("sessions.groups.rename", params: .object([
                    "name": .string(group.name),
                    "to": .string(targetName),
                ]), timeout: .seconds(15))
                activeName = targetName
            }
            let trimmedCwd = cwdDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedCwd != (group.cwd ?? "") || worktreeDraft != group.worktree {
                _ = try await client.openClawNativeRequest("sessions.groups.update", params: .object([
                    "name": .string(activeName),
                    "cwd": trimmedCwd.isEmpty ? .null : .string(trimmedCwd),
                    "worktree": .bool(worktreeDraft),
                ]), timeout: .seconds(15))
            }
            editingGroup = nil
            await load()
            // `sessions.groups.rename` repoints every member session's `category` on the gateway,
            // so always refresh the Sessions list so local `openClawGroupId` stays accurate.
            onChanged()
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    func deleteGroup(_ group: OpenClawGroupEntry) async {
        busy = true
        errorMessage = nil
        defer { busy = false }
        do {
            _ = try await client.openClawNativeRequest("sessions.groups.delete", params: .object([
                "name": .string(group.name),
            ]), timeout: .seconds(15))
            await load()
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
                    OCNotice(err, tone: .bad)
                }
                createSection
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
                    Button("Done") { dismiss() }
                }
            }
            .task { await model.load() }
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
                            Button("Cancel") { model.editingGroup = nil }
                        }
                    }
                }
            }
        }
    }

    private var canAdd: Bool {
        !model.busy && !model.newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
            hint: model.groups.isEmpty
                ? nil
                : "Tap a group to rename it or set its default working directory and worktree mode. Use ••• to reorder or delete it."
        ) {
            if model.loading && model.groups.isEmpty {
                OCCard {
                    HStack(spacing: dp(10)) {
                        ProgressView()
                        Text("Loading groups…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                }
            } else if model.groups.isEmpty {
                OCCard {
                    OCEmpty("No custom groups yet", message: "Create one above to organize sessions.", systemImage: "folder")
                }
            } else {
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
            .accessibilityHint("Edits this group")
            Menu {
                groupActions(group, index: index)
            } label: {
                Image(systemName: "ellipsis")
                    .font(Font.hq(.body))
                    .foregroundStyle(Color.hqLabel2)
                    .frame(width: dp(40), height: dp(40))
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More for \(group.name)")
            .padding(.trailing, dp(6))
        }
        .contextMenu { groupActions(group, index: index) }
    }

    @ViewBuilder private func groupActions(_ group: OpenClawGroupEntry, index: Int) -> some View {
        Button {
            model.beginEditing(group)
        } label: { Label("Edit Group…", systemImage: "pencil") }
        if index > 0 {
            Button {
                Task { await model.moveGroups(from: IndexSet(integer: index), to: index - 1) }
            } label: { Label("Move Up", systemImage: "arrow.up") }
        }
        if index < model.groups.count - 1 {
            Button {
                Task { await model.moveGroups(from: IndexSet(integer: index), to: index + 2) }
            } label: { Label("Move Down", systemImage: "arrow.down") }
        }
        Button(role: .destructive) {
            Task { await model.deleteGroup(group) }
        } label: { Label("Delete", systemImage: "trash") }
        .disabled(model.busy)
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
                    .accessibilityIdentifier("openclaw.groups.edit-name")
            }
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
            HStack(spacing: dp(8)) {
                Button("Cancel") { model.editingGroup = nil }
                    .ocButton(fullWidth: true)
                Button(model.busy ? "Saving…" : "Save Changes") {
                    Task { await model.saveEdits() }
                }
                .ocButton(.primary, fullWidth: true)
                .disabled(model.busy)
            }
        }
    }
}
