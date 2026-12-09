// Detail & editor sheets for OpenClaw Skills (Overview + Skill Card + API key/Remove Key + per-skill env,
// ClawHub Detail, and multi-file Skill Library Editor with lifecycle mutations & rollback).

import SwiftUI

struct OpenClawSkillDetailSheet: View {
    @Bindable var model: OpenClawSkillsModel
    let skill: OpenClawSkillsModel.SkillItem
    @Environment(\.dismiss) private var dismiss

    @State private var detailTab = 0 // 0 Overview, 1 Skill Card
    @State private var apiKeyDraft = ""
    @State private var envKeyDraft = ""
    @State private var envValDraft = ""
    @State private var confirmRemoveKey = false

    var body: some View {
        NavigationStack {
            List {
                if skill.hasSkillCard {
                    Section {
                        Picker("View", selection: $detailTab) {
                            Text("Overview").tag(0)
                            Text("Skill Card").tag(1)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if detailTab == 1 {
                    Section("SKILL.md Card") {
                        if let md = model.detailSkillCardMarkdown {
                            Text(LocalizedStringKey(md))
                                .font(Font.hq(.footnote))
                                .textSelection(.enabled)
                        } else {
                            ProgressView("Loading skill card…")
                        }
                    }
                } else {
                    Section("Overview") {
                        LabeledContent("Key", value: skill.skillKey)
                        LabeledContent("Source", value: skill.source)
                        LabeledContent("Status", value: skill.eligible ? "Ready" : "Needs Setup")
                        if let path = skill.filePath {
                            Text(path).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2)
                        }
                        if let hp = skill.homepage {
                            Button("Open Homepage") { model.openExternalURL(hp) }
                                .font(Font.hq(.caption))
                        }
                        if !skill.description.isEmpty {
                            Text(skill.description).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                        }
                    }

                    if skill.blockedByAllowlist || skill.blockedByAgentFilter || skill.platformIncompatible || skill.missing.summary != nil {
                        Section("Requirements & Eligibility") {
                            if skill.blockedByAllowlist {
                                Label("Blocked by gateway skill allowlist.", systemImage: "hand.raised").foregroundStyle(Color.hqOrange)
                            }
                            if skill.blockedByAgentFilter {
                                Label("Excluded by this agent's skill filter.", systemImage: "line.3.horizontal.decrease.circle").foregroundStyle(Color.hqOrange)
                            }
                            if skill.platformIncompatible {
                                Label("Incompatible with gateway host OS.", systemImage: "desktopcomputer.trianglebadge.exclamationmark").foregroundStyle(Color.hqRed)
                            }
                            if let miss = skill.missing.summary {
                                Text("Missing \(miss)").font(Font.hq(.footnote)).foregroundStyle(Color.hqOrange)
                            }
                            if model.isAdmin {
                                ForEach(skill.matchingInstallOptions) { opt in
                                    Button("Install Dependency: \(opt.label)") {
                                        Task { await model.runLocalInstall(skill: skill, option: opt) }
                                    }
                                    .disabled(model.busyKey != nil)
                                }
                            }
                        }
                    }

                    if let chSlug = skill.clawhubSlug {
                        Section("ClawHub Package") {
                            LabeledContent("Slug", value: chSlug)
                            if let ver = skill.clawhubVersion { LabeledContent("Installed Version", value: "v\(ver)") }
                            if let status = skill.clawhubStatus { LabeledContent("Link Status", value: status) }
                            if let verdict = model.securityVerdictsBySlug[chSlug] {
                                LabeledContent("Security Verdict", value: verdict.decision)
                                if !verdict.reasons.isEmpty {
                                    Text(verdict.reasons.joined(separator: " • "))
                                        .font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                                }
                                if let audit = verdict.auditUrl {
                                    Button("Open Security Audit") { model.openExternalURL(audit) }
                                        .font(Font.hq(.caption))
                                }
                            }
                            if model.isAdmin {
                                Button("Update from ClawHub") {
                                    Task { await model.updateClawHubSkills(slug: chSlug) }
                                }
                                .disabled(model.busyKey != nil)
                            }
                        }
                    }

                    if model.isAdmin {
                        if let envName = skill.primaryEnv {
                            Section("API Key (\(envName))") {
                                SecureField("Enter new \(envName)…", text: $apiKeyDraft)
                                HStack(spacing: 12) {
                                    Button("Save Key") {
                                        let key = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !key.isEmpty else { return }
                                        apiKeyDraft = ""
                                        Task { await model.saveSkillConfig(for: skill, apiKey: key, env: nil) }
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyKey != nil)

                                    Spacer()

                                    // Explicit removal sends `apiKey: ""` intentionally (never triggered by blank Save!).
                                    Button("Remove Key", role: .destructive) {
                                        confirmRemoveKey = true
                                    }
                                    .disabled(model.busyKey != nil)
                                }
                            }
                        }

                        Section("Skill Environment Override") {
                            TextField("ENV_VAR_NAME", text: $envKeyDraft)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                            SecureField("Value", text: $envValDraft)
                                .font(Font.hqSystem(.footnote, design: .monospaced))
                            Button("Save Env Variable") {
                                let k = envKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !k.isEmpty else { return }
                                let v = envValDraft
                                envKeyDraft = ""; envValDraft = ""
                                Task { await model.saveSkillConfig(for: skill, apiKey: nil, env: [k: v]) }
                            }
                            .disabled(envKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busyKey != nil)
                        }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(skill.name)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Remove stored key for \(skill.name)?", isPresented: $confirmRemoveKey, titleVisibility: .visible) {
                Button("Remove Key", role: .destructive) {
                    Task { await model.saveSkillConfig(for: skill, apiKey: "", env: nil) }
                }
                Button("Cancel", role: .cancel) {}
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct OpenClawClawHubDetailSheet: View {
    @Bindable var model: OpenClawSkillsModel
    let detail: OpenClawSkillsModel.ClawHubDetail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Package") {
                    LabeledContent("Ref", value: detail.installRef)
                    if let owner = detail.ownerHandle { LabeledContent("Owner", value: "@\(owner)") }
                    if let ver = detail.latestVersion { LabeledContent("Version", value: "v\(ver)") }
                    if let sec = detail.securitySummary { LabeledContent("Security", value: sec) }
                    if !detail.summary.isEmpty {
                        Text(detail.summary).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                    }
                    ForEach(detail.warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle")
                            .font(Font.hq(.caption))
                            .foregroundStyle(Color.hqOrange)
                    }
                }

                if let changelog = detail.changelog, !changelog.isEmpty {
                    Section("Changelog") {
                        Text(LocalizedStringKey(changelog))
                            .font(Font.hq(.footnote))
                            .textSelection(.enabled)
                    }
                }

                Section("Install") {
                    if model.isAdmin {
                        Button("Install to Workspace") {
                            let item = OpenClawSkillsSupport.HubItem(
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
                            Task { await model.installFromClawHub(item) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busyKey != nil)
                    }
                    if model.canWrite {
                        Button("Import to Personal Skill Library") {
                            Task { await model.importClawHubToLibrary(installRef: detail.installRef, slug: detail.slug, version: detail.latestVersion) }
                        }
                        .disabled(model.busyKey != nil)
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(detail.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

struct OpenClawLibraryEditorSheet: View {
    @Bindable var model: OpenClawSkillsModel
    @State var detail: OpenClawSkillsModel.LibraryDetail
    @Environment(\.dismiss) private var dismiss

    @State private var newFilePath = ""
    @State private var newFileContent = ""
    @State private var newFileExec = false
    @State private var confirmRemove = false
    @State private var confirmTransfer = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Skill Metadata") {
                    LabeledContent("Slug", value: detail.slug)
                    LabeledContent("Revision", value: String(detail.revision.prefix(12)))
                    LabeledContent("Visibility", value: detail.shared ? "Team Shared" : "Personal")
                    LabeledContent("State", value: detail.enabled ? "Enabled" : "Disabled")
                }

                Section("SKILL.md Content") {
                    TextEditor(text: $detail.content)
                        .font(Font.hqSystem(.footnote, design: .monospaced))
                        .frame(minHeight: 180)
                        .disabled(!detail.canEdit)
                }

                Section("Support Files (\(detail.files.count))") {
                    ForEach($detail.files) { $file in
                        DisclosureGroup(file.path) {
                            TextEditor(text: $file.content)
                                .font(Font.hqSystem(.caption2, design: .monospaced))
                                .frame(minHeight: 90)
                                .onChange(of: file.content) { _, _ in file.isExistingUnchanged = false }
                            Toggle("Executable", isOn: $file.executable)
                                .onChange(of: file.executable) { _, _ in file.isExistingUnchanged = false }
                            if detail.canEdit {
                                Button("Remove File", role: .destructive) {
                                    detail.files.removeAll { $0.path == file.path }
                                }
                                .font(Font.hq(.caption))
                            }
                        }
                    }
                    if detail.canEdit {
                        TextField("Add file path (e.g. scripts/run.sh)", text: $newFilePath)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("File content", text: $newFileContent, axis: .vertical).lineLimit(2...5)
                        Toggle("Executable", isOn: $newFileExec)
                        Button("Add Support File") {
                            let path = newFilePath.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !path.isEmpty else { return }
                            detail.files.append(.init(path: path, content: newFileContent, executable: newFileExec, isExistingUnchanged: false))
                            newFilePath = ""; newFileContent = ""; newFileExec = false
                        }
                        .disabled(newFilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if detail.canEdit {
                    Section("Lifecycle") {
                        Button(detail.enabled ? "Disable Skill" : "Enable Skill") {
                            Task { await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision, action: detail.enabled ? "disable" : "enable") }
                        }
                        Button(detail.shared ? "Unshare from Team" : "Share with Team") {
                            Task { await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision, action: detail.shared ? "unshare" : "share") }
                        }
                        if model.isAdmin {
                            Button("Transfer Ownership to Team") { confirmTransfer = true }
                        }
                        if detail.revisions.count > 1 {
                            Menu("Rollback to Revision") {
                                ForEach(detail.revisions.filter { $0 != detail.revision }, id: \.self) { rev in
                                    Button(String(rev.prefix(12))) {
                                        Task { await model.mutateLibrarySkill(skillId: detail.skillId, expectedRevision: detail.revision, action: "rollback", targetRevision: rev) }
                                    }
                                }
                            }
                        }
                        Button("Remove Skill", role: .destructive) { confirmRemove = true }
                    }
                }
            }
            .hqGroupedPage()
            .navigationTitle(detail.slug)
            .navigationBarTitleDisplayMode(.inline)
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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if detail.canEdit {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { Task { await model.saveLibrarySkill(detail) } }
                            .disabled(model.busyKey != nil || detail.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }
}
