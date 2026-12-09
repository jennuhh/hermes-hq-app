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

    var body: some View {
        NavigationStack {
            List {
                if let err = model.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                Section {
                    HStack(spacing: 8) {
                        TextField("New group name…", text: $model.newGroupName)
                            .font(Font.hq(.body))
                            .onSubmit { Task { await model.addGroup() } }
                        Button("Add") {
                            Task { await model.addGroup() }
                        }
                        .disabled(model.busy || model.newGroupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    HQSectionLabel { Text("Create Group") }
                }

                Section {
                    if model.loading && model.groups.isEmpty {
                        ProgressView()
                    } else if model.groups.isEmpty {
                        Text("No custom groups yet. Create one above to organize sessions.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.groups) { group in
                            Button {
                                model.beginEditing(group)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(group.name)
                                            .font(Font.hq(.body).weight(.medium))
                                            .foregroundStyle(Color.hqLabel)
                                        let subtitle = [
                                            group.cwd,
                                            group.worktree ? "Auto-worktree" : nil,
                                        ].compactMap { $0 }.joined(separator: " · ")
                                        if !subtitle.isEmpty {
                                            Text(subtitle)
                                                .font(Font.hq(.caption))
                                                .foregroundStyle(Color.hqLabel2)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(Font.hq(.caption))
                                        .foregroundStyle(Color.hqLabel3)
                                }
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) {
                                    Task { await model.deleteGroup(group) }
                                }
                            }
                        }
                        .onMove { src, dst in
                            Task { await model.moveGroups(from: src, to: dst) }
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Custom Groups") }
                } footer: {
                    HQSectionFooter { Text("Tap a group to rename it or set its default working directory and worktree mode.") }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle("Session Groups")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if model.groups.count > 1 {
                    ToolbarItem(placement: .primaryAction) {
                        EditButton()
                    }
                }
            }
            .task { await model.load() }
            .sheet(item: $model.editingGroup) { _ in
                NavigationStack {
                    Form {
                        Section {
                            TextField("Group name", text: $model.renameDraft)
                                .font(Font.hq(.body))
                        } header: {
                            HQSectionLabel { Text("Name") }
                        }
                        Section {
                            TextField("Default working directory (optional)", text: $model.cwdDraft)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Toggle("Create git worktree by default", isOn: $model.worktreeDraft)
                        } header: {
                            HQSectionLabel { Text("New Session Defaults") }
                        }
                        Section {
                            Button(model.busy ? "Saving…" : "Save Changes") {
                                Task { await model.saveEdits() }
                            }
                            .disabled(model.busy)
                        }
                    }
                    .hqGroupedPage()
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
}
