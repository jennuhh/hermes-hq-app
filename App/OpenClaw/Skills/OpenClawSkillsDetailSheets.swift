// Detail & editor sheets for OpenClaw Skills (Overview + Skill Card + API key/Remove Key + per-skill env,
// ClawHub Detail, and multi-file Skill Library Editor with lifecycle mutations & rollback).
// [openclaw-look] Each sheet is a column of the look kit's cards under section names; a wide sheet (the Mac, an
// iPad) lays the skill's cards out in two columns with SKILL.md in the second.

import SwiftUI

// MARK: - Installed skill

struct OpenClawSkillDetailSheet: View {
    @Bindable var model: OpenClawSkillsModel
    let skill: OpenClawSkillsModel.SkillItem
    @Environment(\.dismiss) private var dismiss

    @State private var detailTab = 0 // 0 Overview, 1 Skill Card
    @State private var apiKeyDraft = ""
    @State private var envKeyDraft = ""
    @State private var envValDraft = ""
    @State private var confirmRemoveKey = false
    @State private var width: CGFloat = 0

    /// The skill as the page holds it now (the switch and a save change it under the open sheet).
    private var current: OpenClawSkillsModel.SkillItem { model.skills.first(where: { $0.id == skill.id }) ?? skill }
    private var wide: Bool { width >= 700 }
    private var verdict: OpenClawSkillsModel.SecurityVerdict? { current.clawhubSlug.flatMap { model.securityVerdictsBySlug[$0] } }

    var body: some View {
        NavigationStack {
            OCPage(maxWidth: 1100) {
                OCSkillsNotices(model: model)
                if wide {
                    HStack(alignment: .top, spacing: dp(16)) {
                        VStack(alignment: .leading, spacing: dp(14)) {
                            headCard
                            requirements
                            installSection
                            apiKeySection
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        VStack(alignment: .leading, spacing: dp(14)) {
                            packageSection
                            lifecycleSection
                            envSection
                            if current.hasSkillCard { skillCardSection }
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                } else {
                    headCard
                    if current.hasSkillCard {
                        OCSeg("View", options: [(title: "Overview", value: 0), (title: "Skill card", value: 1)], selection: $detailTab)
                    }
                    if detailTab == 1, current.hasSkillCard {
                        skillCardSection
                    } else {
                        requirements
                        installSection
                        packageSection
                        lifecycleSection
                        apiKeySection
                        envSection
                    }
                }
            }
            .navigationTitle(current.name)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Remove stored key for \(current.name)?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
                Button("Remove Key", role: .destructive) {
                    Task { await model.saveSkillConfig(for: current, apiKey: "", env: nil) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .presentationSizing(.page)
    }

    // MARK: Head card

    private var sourceLine: String {
        [current.sourceTitle, current.clawhubVersion.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    private var headCard: some View {
        OCCard {
            HStack(alignment: .center, spacing: dp(12)) {
                OCSkillsTile(emoji: current.emoji, side: 44)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(current.name)
                        .font(Font.hq(.body, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    OCHint(sourceLine)
                }
                Spacer(minLength: 0)
                Toggle("Enabled", isOn: Binding(
                    get: { current.enabled },
                    set: { newValue in Task { await model.toggle(current, enabled: newValue) } }
                ))
                .labelsHidden()
                .ocSwitch()
                .disabled(model.busyKey != nil || !model.isAdmin)
                .accessibilityIdentifier("openclaw.skills.detail.enabled")
            }
            if !current.description.isEmpty { OCHint(current.description) }
            OCChipFlow {
                if !current.enabled { OCChip("Disabled") }
                OCChip(current.eligible ? "Ready" : "Needs setup", tone: current.eligible ? .ok : .warn)
                if current.always { OCChip("Always on") }
                if let verdict {
                    OCChip("Audit: \(verdict.decision)", tone: verdict.securityPassed == false ? .bad : .ok)
                }
                if current.clawhubSlug != nil { OCChip("ClawHub") }
            }
        }
    }

    // MARK: Requirements, install

    private var statusText: String {
        if let missing = current.missing.summary { return "Missing \(missing)" }
        return current.eligible ? "Ready" : "Needs setup"
    }

    private var requirements: some View {
        OCSection("Requirements & eligibility") {
            OCRows {
                if current.blockedByAllowlist {
                    OCSkillsWarnLine(text: "Blocked by gateway skill allowlist.", systemImage: "hand.raised")
                }
                if current.blockedByAgentFilter {
                    OCSkillsWarnLine(text: "Excluded by this agent's skill filter.", systemImage: "line.3.horizontal.decrease.circle")
                }
                if current.platformIncompatible {
                    OCSkillsWarnLine(text: "Incompatible with gateway host OS.", systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                                     tone: .bad)
                }
                OCRow("Status", value: statusText, titleTone: nil)
                OCRow("Key", value: current.skillKey, monoValue: true)
                OCRow("Source", value: current.source)
                if let path = current.filePath { OCRow("File", value: path, monoValue: true) }
            }
        }
    }

    @ViewBuilder private var installSection: some View {
        let options = current.matchingInstallOptions
        if model.isAdmin, !options.isEmpty {
            OCSection("Install") {
                OCRows {
                    ForEach(options) { option in
                        OCRow("Install dependency", subtitle: installLine(option), trailing: {
                            Button {
                                Task { await model.runLocalInstall(skill: current, option: option) }
                            } label: { Label("Install", systemImage: "arrow.down.to.line") }
                            .ocButton(.outline)
                            .disabled(model.busyKey != nil)
                            .accessibilityLabel("Install dependency: \(option.label)")
                        })
                    }
                }
            }
        }
    }

    private func installLine(_ option: OpenClawSkillsSupport.InstallOption) -> String {
        let bins = option.bins.joined(separator: ", ")
        return [option.kind, bins.isEmpty ? option.label : bins].joined(separator: " · ")
    }

    // MARK: ClawHub package, lifecycle

    @ViewBuilder private var packageSection: some View {
        if let slug = current.clawhubSlug {
            OCSection("ClawHub package") {
                OCRows {
                    OCRow("Slug", value: slug, monoValue: true)
                    if let version = current.clawhubVersion { OCRow("Installed version", value: "v\(version)") }
                    if let status = current.clawhubStatus { OCRow("Link status", value: status) }
                    if let verdict {
                        OCRow("Security verdict", value: verdict.decision)
                        if !verdict.reasons.isEmpty {
                            OCHint(verdict.reasons.joined(separator: " • "))
                                .padding(.horizontal, dp(16))
                                .padding(.vertical, dp(10))
                        }
                    }
                }
            }
        }
    }

    private var canUpdate: Bool { model.isAdmin && current.clawhubSlug != nil }

    @ViewBuilder private var lifecycleSection: some View {
        if canUpdate || verdict?.auditUrl != nil || current.homepage != nil {
            OCSection("Lifecycle") {
                OCCard {
                    OCFlowLayout(spacing: dp(8)) {
                        if canUpdate, let slug = current.clawhubSlug {
                            Button { Task { await model.updateClawHubSkills(slug: slug) } } label: {
                                Label("Update from ClawHub", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .ocButton()
                            .disabled(model.busyKey != nil)
                        }
                        if let audit = verdict?.auditUrl {
                            Button { model.openExternalURL(audit) } label: { Label("Security Audit", systemImage: "shield") }
                                .ocButton()
                                .accessibilityLabel("Open Security Audit")
                        }
                        if let homepage = current.homepage {
                            Button { model.openExternalURL(homepage) } label: { Label("Homepage", systemImage: "arrow.up.right.square") }
                                .ocButton()
                                .accessibilityLabel("Open Homepage")
                        }
                    }
                }
            }
        }
    }

    // MARK: API key, environment

    @ViewBuilder private var apiKeySection: some View {
        if model.isAdmin, let envName = current.primaryEnv {
            OCSection("API key (\(envName))") {
                OCCard {
                    SecureField("Enter new \(envName)…", text: $apiKeyDraft)
                        .ocField()
                    HStack(spacing: dp(8)) {
                        Button("Save Key") {
                            let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !key.isEmpty else { return }
                            apiKeyDraft = ""
                            Task { await model.saveSkillConfig(for: current, apiKey: key, env: nil) }
                        }
                        .ocButton(.primary)
                        .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyKey != nil)

                        // Explicit removal sends `apiKey: ""` intentionally (never triggered by blank Save!).
                        Button("Remove Key") { confirmRemoveKey = true }
                            .ocButton(.ghost)
                            .disabled(model.busyKey != nil)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    @ViewBuilder private var envSection: some View {
        if model.isAdmin {
            OCSection("Skill environment override") {
                OCCard {
                    envFields
                    HStack {
                        Button("Save Env Variable") {
                            let key = envKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !key.isEmpty else { return }
                            let value = envValDraft
                            envKeyDraft = ""; envValDraft = ""
                            Task { await model.saveSkillConfig(for: current, apiKey: nil, env: [key: value]) }
                        }
                        .ocButton()
                        .disabled(envKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyKey != nil)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    @ViewBuilder private var envFields: some View {
        let name = TextField("ENV_VAR_NAME", text: $envKeyDraft)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .ocField(mono: true)
        let value = SecureField("Value", text: $envValDraft)
            .ocField(mono: true)
        if wide {
            HStack(spacing: dp(8)) { name; value }
        } else {
            name
            value
        }
    }

    // MARK: SKILL.md

    private var skillCardSection: some View {
        OCSection("SKILL.md") {
            if let markdown = model.detailSkillCardMarkdown {
                OCCode(markdown)
            } else if let error = model.detailSkillCardError {
                OCNotice(error, tone: .bad) {
                    Button("Retry") { Task { await model.loadSkillCard(for: current) } }.ocButton()
                }
            } else {
                OCSkillsLoading(text: "Loading skill card…").ocCardBack()
            }
        }
    }
}

// MARK: - ClawHub package

struct OpenClawClawHubDetailSheet: View {
    @Bindable var model: OpenClawSkillsModel
    let detail: OpenClawSkillsModel.ClawHubDetail
    @Environment(\.dismiss) private var dismiss

    private var sourceLine: String {
        ["ClawHub", detail.ownerHandle.map { "@\($0)" }, detail.latestVersion.map { "v\($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            OCPage {
                OCSkillsNotices(model: model)
                headCard
                ForEach(detail.warnings, id: \.self) { warning in
                    OCNotice(warning, tone: .warn)
                }
                OCSection("Package") {
                    OCRows {
                        OCRow("Ref", value: detail.installRef, monoValue: true)
                        if let owner = detail.ownerHandle { OCRow("Owner", value: "@\(owner)") }
                        if let version = detail.latestVersion { OCRow("Version", value: "v\(version)") }
                        if let security = detail.securitySummary { OCRow("Security verdict", value: security) }
                    }
                }
                OCSection("Install") {
                    OCCard { installButtons }
                }
                if let changelog = detail.changelog, !changelog.isEmpty {
                    OCSection("Changelog") {
                        OCCard {
                            Text(LocalizedStringKey(changelog))
                                .font(Font.hq(.footnote))
                                .foregroundStyle(Color.hqLabel)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .navigationTitle(detail.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var headCard: some View {
        OCCard {
            HStack(alignment: .center, spacing: dp(12)) {
                OCSkillsTile(systemName: "shippingbox", side: 44)
                VStack(alignment: .leading, spacing: dp(2)) {
                    Text(detail.displayName)
                        .font(Font.hq(.body, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                    OCHint(sourceLine)
                }
                Spacer(minLength: 0)
            }
            if !detail.summary.isEmpty { OCHint(detail.summary) }
            if let security = detail.securitySummary {
                OCChipFlow { OCChip("Audit: \(security)") }
            }
        }
    }

    private var hubItem: OpenClawSkillsSupport.HubItem {
        OpenClawSkillsSupport.HubItem(
            installRef: detail.installRef,
            slug: detail.slug,
            displayName: detail.displayName,
            summary: detail.summary,
            version: detail.latestVersion,
            ownerHandle: detail.ownerHandle,
            trustState: nil,
            installOnly: false,
            registry: nil
        )
    }

    @ViewBuilder private var installButtons: some View {
        if model.isAdmin {
            Button("Install to Workspace") { Task { await model.installFromClawHub(hubItem) } }
                .ocButton(.primary, fullWidth: true)
                .disabled(model.busyKey != nil)
        }
        if model.canWrite {
            Button("Import to Personal Skill Library") {
                Task { await model.importClawHubToLibrary(installRef: detail.installRef, slug: detail.slug, version: detail.latestVersion) }
            }
            .ocButton(.secondary, fullWidth: true)
            .disabled(model.busyKey != nil)
        }
        if !model.isAdmin && !model.canWrite {
            OCHint("This device may read ClawHub but not install from it.")
        }
    }
}

// MARK: - Library editor

/// The Library editor as a sheet (a phone); a wide page shows `OpenClawLibraryEditorContent` beside its list instead.
struct OpenClawLibraryEditorSheet: View {
    @Bindable var model: OpenClawSkillsModel
    var detail: OpenClawSkillsModel.LibraryDetail

    var body: some View {
        NavigationStack {
            OCPage {
                OCSkillsNotices(model: model)
                OpenClawLibraryEditorContent(model: model, detail: detail, inSheet: true)
            }
        }
    }
}

struct OpenClawLibraryEditorContent: View {
    @Bindable var model: OpenClawSkillsModel
    @State var detail: OpenClawSkillsModel.LibraryDetail
    var inSheet: Bool
    @Environment(\.dismiss) private var dismiss

    @State private var newFilePath = ""
    @State private var newFileContent = ""
    @State private var newFileExec = false
    @State private var addingFile = false
    @State private var openFiles: Set<String> = []
    @State private var confirmRemove = false
    @State private var confirmTransfer = false

    private var canSave: Bool {
        model.busyKey == nil && !detail.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var headLine: String {
        [detail.shared ? "Team" : "Personal", "revision \(detail.revision.prefix(12))", detail.enabled ? nil : "disabled"]
            .compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        // Beside the list on a wide page the editor must not rename the page or add to its bar; only the sheet does.
        if inSheet {
            column
                .navigationTitle(detail.slug)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        if detail.canEdit {
                            Button("Save") { Task { await model.saveLibrarySkill(detail) } }
                                .disabled(!canSave)
                        }
                    }
                }
        } else {
            column
        }
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: dp(14)) {
            head
            OCRows {
                OCRow("Slug", value: detail.slug, monoValue: true)
                OCRow("Revision", value: String(detail.revision.prefix(12)), monoValue: true)
                OCRow("Visibility", value: detail.shared ? "Team" : "Personal")
                OCRow("State", value: detail.enabled ? "Enabled" : "Disabled")
            }
            OCSection("SKILL.md content") {
                OCSkillsEditor(text: $detail.content, minHeight: 180, label: "SKILL.md content")
                    .disabled(!detail.canEdit)
            }
            filesSection
            if detail.canEdit { lifecycle }
        }
        .confirmationDialog("Remove \"\(detail.slug)\" from Skill Library?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task { await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision, action: "remove") }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Transfer \"\(detail.slug)\" to Team ownership?", isPresented: $confirmTransfer, titleVisibility: .visible) {
            Button("Transfer") {
                Task { await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision, action: "transfer") }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Head

    private var olderRevisions: [String] { detail.revisions.filter { $0 != detail.revision } }

    private var head: some View {
        VStack(alignment: .leading, spacing: dp(10)) {
            VStack(alignment: .leading, spacing: dp(2)) {
                Text(detail.slug)
                    .font(Font.hqSystem(.body, design: .monospaced).weight(.semibold))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                OCHint(headLine)
            }
            OCFlowLayout(spacing: dp(8)) {
                if detail.canEdit, detail.revisions.count > 1 {
                    Menu {
                        ForEach(olderRevisions, id: \.self) { revision in
                            Button(String(revision.prefix(12))) {
                                Task {
                                    await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision,
                                                                   action: "rollback", targetRevision: revision)
                                }
                            }
                        }
                    } label: {
                        OCMenuLabel(text: "Rollback to Revision")
                    }
                    .disabled(model.busyKey != nil)
                }
                if !inSheet {
                    if detail.canEdit {
                        Button("Save") { Task { await model.saveLibrarySkill(detail) } }
                            .ocButton(.primary)
                            .disabled(!canSave)
                    }
                    Button("Close") { model.editingLibraryDetail = nil }
                        .ocButton(.ghost)
                }
            }
        }
    }

    // MARK: Support files

    private var filesSection: some View {
        OCSection("Support files", count: detail.files.count) {
            if detail.canEdit {
                Button(addingFile ? "Cancel" : "Add Support File") { addingFile.toggle() }
                    .font(Font.hq(.footnote))
                    .foregroundStyle(OCColor.accentText)
                    .buttonStyle(.plain)
            }
        } content: {
            if !detail.files.isEmpty {
                OCRows {
                    ForEach($detail.files) { $file in
                        fileRow($file)
                    }
                }
            } else if !addingFile {
                OCHint("No support files.")
            }
            if addingFile, detail.canEdit { addFileCard }
        }
    }

    private func fileRow(_ file: Binding<OpenClawSkillsModel.LibraryFileDraft>) -> some View {
        let path = file.wrappedValue.path
        let isOpen = openFiles.contains(path)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: dp(8)) {
                Button {
                    if isOpen { openFiles.remove(path) } else { openFiles.insert(path) }
                } label: {
                    HStack(spacing: dp(8)) {
                        Image(systemName: "doc").foregroundStyle(Color.hqLabel2).accessibilityHidden(true)
                        Text(path)
                            .font(OCLook.mono)
                            .foregroundStyle(Color.hqLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isOpen ? "Open" : "Closed")
                if file.wrappedValue.executable { OCChip("Executable") }
                if detail.canEdit {
                    Button("Remove File") {
                        openFiles.remove(path)
                        detail.files.removeAll { $0.path == path }
                    }
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqRed)
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
            if isOpen {
                VStack(alignment: .leading, spacing: dp(8)) {
                    OCSkillsEditor(text: file.content, minHeight: 90, label: "File content")
                        .onChange(of: file.wrappedValue.content) { _, _ in file.wrappedValue.isExistingUnchanged = false }
                    Toggle("Executable", isOn: file.executable)
                        .font(OCLook.rowTitle)
                        .foregroundStyle(Color.hqLabel)
                        .ocSwitch()
                        .onChange(of: file.wrappedValue.executable) { _, _ in file.wrappedValue.isExistingUnchanged = false }
                }
                .disabled(!detail.canEdit)
                .padding(.horizontal, dp(16))
                .padding(.bottom, dp(12))
            }
        }
    }

    private var addFileCard: some View {
        OCCard {
            OCFieldGroup("File path") {
                TextField("scripts/run.sh", text: $newFilePath)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .ocField(mono: true)
            }
            OCFieldGroup("File content") {
                OCSkillsEditor(text: $newFileContent, minHeight: 80, label: "File content")
            }
            Toggle("Executable", isOn: $newFileExec)
                .font(OCLook.rowTitle)
                .foregroundStyle(Color.hqLabel)
                .ocSwitch()
            HStack {
                Button("Add Support File") {
                    let path = newFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !path.isEmpty else { return }
                    detail.files.append(.init(path: path, content: newFileContent, executable: newFileExec, isExistingUnchanged: false))
                    newFilePath = ""; newFileContent = ""; newFileExec = false
                    addingFile = false
                }
                .ocButton(.outline)
                .disabled(newFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: Lifecycle

    private var lifecycle: some View {
        OCFlowLayout(spacing: dp(8)) {
            Button(detail.enabled ? "Disable Skill" : "Enable Skill") {
                Task {
                    await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision,
                                                   action: detail.enabled ? "disable" : "enable")
                }
            }
            .ocButton()
            Button(detail.shared ? "Unshare from Team" : "Share with Team") {
                Task {
                    await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision,
                                                   action: detail.shared ? "unshare" : "share")
                }
            }
            .ocButton()
            if model.isAdmin {
                Button("Transfer Ownership to Team") { confirmTransfer = true }
                    .ocButton()
            }
            Button { confirmRemove = true } label: { Label("Remove Skill", systemImage: "trash") }
                .ocButton(.danger)
        }
        .disabled(model.busyKey != nil)
    }
}
