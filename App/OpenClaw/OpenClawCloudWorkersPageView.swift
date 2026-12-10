// [openclaw-look] Cloud workers: the web page's three views. Profiles (profiles, the prepared pool, repository
// defaults), Pool (the ready pool and HQ's running workers), Snapshots (warm images by profile). One layout from the
// look kit; a row's buttons sit at its right in a wide pane and wrap under its facts on a phone.

// solid-ok: these pages' small sheets draw the look kit's own page (OCPage), in both looks.
import SwiftUI
import UIKit

struct OCCloudWorkersPage: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    private static let docs = URL(string: "https://docs.openclaw.ai/gateway/cloud-workers")

    private var views: [(title: String, value: OpenClawSystemsWorktreesModel.WorkersView)] {
        OpenClawSystemsWorktreesModel.WorkersView.allCases.map { ($0.title, $0) }
    }

    var body: some View {
        let wide = sizeClass == .regular
        OCPage {
            OCSystemsPageLead(title: "Cloud workers",
                              subtitle: "Run agent sessions on ephemeral cloud machines instead of this gateway.",
                              learnMore: Self.docs, titled: !model.standalone)
            OCSystemsFamilyHeader(model: model)
            // The page's own three views: the full width, as the web's pill (OCSeg hugs its labels for a choice
            // inside a card).
            OCSeg("View", options: views, selection: $model.workersView, fills: true)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("openclaw.cloud-workers.view")
            switch model.workersView {
            case .profiles: OCCloudProfilesView(model: model, wide: wide)
            case .pool: OCCloudPoolView(model: model, wide: wide)
            case .snapshots: OCCloudSnapshotsView(model: model, wide: wide)
            }
        }
        .refreshable { await model.loadAll() }
        .task(id: model.workersView) {
            // The ready pool refreshes every 10 seconds while its view is on screen.
            guard model.workersView == .pool else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if Task.isCancelled { break }
                if !model.busy && !model.loading { await model.loadEnvironments() }
            }
        }
        .modifier(OCCloudSheets(model: model))
        .modifier(OCCloudDialogs(model: model))
    }
}

/// A row with a name, chips beside it, a line of facts and buttons: the buttons at the right in a wide pane, under
/// the facts on a phone, so nothing runs off the edge.
private struct OCCloudRow<Chips: View, Buttons: View>: View {
    var title: String
    var mono = false
    var facts: String?
    var wide: Bool
    @ViewBuilder var chips: Chips
    @ViewBuilder var buttons: Buttons

    var body: some View {
        Group {
            if wide {
                HStack(alignment: .center, spacing: dp(12)) {
                    words.frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: dp(8)) { buttons }
                }
            } else {
                VStack(alignment: .leading, spacing: dp(8)) {
                    words
                    HStack(spacing: dp(8)) { buttons }
                }
            }
        }
        .ocSystemsRowRoom()
    }

    private var name: some View {
        Text(title)
            .font(mono ? OCLook.mono : Font.hq(.subheadline, weight: .semibold))
            .foregroundStyle(Color.hqLabel)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            if wide {
                OCChipFlow {
                    name
                    chips
                }
            } else {
                // On a phone the chip sits at the right of the name, as on the web's narrow page.
                HStack(spacing: dp(8)) {
                    name
                    Spacer(minLength: 0)
                    chips
                }
            }
            if let facts, !facts.isEmpty {
                Text(facts)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Profiles

private struct OCCloudProfilesView: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    var body: some View {
        if !model.isAdmin {
            OCNotice("Administrator access is required to manage cloud worker profiles.")
        }
        profiles
        pool
        repositories
    }

    private var profiles: some View {
        let rows = model.profileRows
        return VStack(alignment: .leading, spacing: dp(8)) {
            OCCloudSectionHead(title: "Profiles", count: rows.count,
                               sentence: wide ? "Each profile defines how its provider provisions and retires a worker." : nil) {
                Button("Add profile") { model.profileEditor = OpenClawSystemsWorktreesModel.ProfileDraft() }
                    .ocButton(.primary)
                    .disabled(!model.canManageCloud || model.busy)
                    .accessibilityIdentifier("openclaw.cloud-workers.addProfile")
            }
            OCRows {
                if rows.isEmpty {
                    OCHint("No cloud worker profiles yet.").ocSystemsRowRoom()
                }
                ForEach(rows) { row in
                    profileRow(row)
                }
            }
        }
    }

    private func profileRow(_ row: OpenClawSystemsWorktreesModel.ProfileRow) -> some View {
        // Only a Crabbox profile with a machine class can be edited here, as on the web page.
        let editable = row.config.map { ($0.providerId.isEmpty || $0.providerId == "crabbox") && !$0.machineClass.isEmpty } ?? false
        return OCCloudRow(title: row.id, facts: facts(row), wide: wide, chips: {
            if row.advertised {
                OCChip("Advertised", tone: .ok)
            } else {
                OCChip("Unavailable")
            }
        }, buttons: {
            Button("Launch") { Task { await model.createWorker(profileId: row.id) } }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                .disabled(!model.isAdmin || !row.advertised || model.busy)
                .accessibilityLabel("Launch a worker from \(row.id)")
            Button("Edit") {
                if let config = row.config { model.profileEditor = model.draft(for: config) }
            }
            .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
            .disabled(!model.canManageCloud || !editable || model.busy)
            .accessibilityLabel("Edit \(row.id)")
            Button("Delete") { model.confirmDeleteProfile = row }
                .ocButton(.danger)
                .disabled(!model.canManageCloud || row.config == nil || model.busy)
                .accessibilityLabel("Delete \(row.id)")
        })
    }

    private func facts(_ row: OpenClawSystemsWorktreesModel.ProfileRow) -> String {
        var parts: [String] = []
        if let config = row.config {
            parts.append("Provider: \(config.providerId.isEmpty ? "crabbox" : config.providerId)")
            if !config.backend.isEmpty { parts.append("Crabbox backend: \(config.backend)") }
            if !config.machineClass.isEmpty { parts.append("Class: \(config.machineClass)") }
            parts.append("Operating system: \(config.target.isEmpty ? "Provider default" : config.target)")
            parts.append("Max lifetime: \(config.ttl.isEmpty ? "Unknown" : config.ttl)")
            parts.append("Idle stop: \(config.idleTimeout.isEmpty ? "Unknown" : config.idleTimeout)")
            parts.append("Desktop: \(config.desktop ? "on" : "off")")
        }
        if let ready = row.readyWorkers { parts.append("Ready workers: \(ready)") }
        if row.config == nil {
            // Why Edit and Delete are off: the profile is advertised but has no entry in the gateway's config.
            parts.append("Not in this gateway's config, so it can be launched but not edited here")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var pool: some View {
        if wide {
            OCCard {
                HStack(alignment: .center, spacing: dp(16)) {
                    poolWords.frame(maxWidth: .infinity, alignment: .leading)
                    poolField
                }
            }
        } else {
            OCCard {
                poolWords
                poolField
            }
        }
    }

    private var poolWords: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            Text("Prepared pool").font(Font.hq(.subheadline, weight: .semibold)).foregroundStyle(Color.hqLabel)
            OCHint("Maximum unassigned workers across projects and profiles. Leave empty for the default of 4; zero drains unused reserves and stops refill. Reserves incur running-machine charges.")
        }
    }

    private var poolField: some View {
        HStack(spacing: dp(8)) {
            TextField("4", text: $model.poolLimitDraft)
                .keyboardType(.numberPad)
                .ocField(mono: true)
                .frame(width: dp(110))
                .accessibilityLabel("Prepared pool")
            Button("Save pool") { Task { await model.savePoolLimit() } }
                .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                .disabled(!model.canManageCloud || model.busy)
                .accessibilityIdentifier("openclaw.cloud-workers.savePool")
        }
    }

    private var repositories: some View {
        VStack(alignment: .leading, spacing: dp(8)) {
            OCCloudSectionHead(title: "Repositories", count: model.repoDefaults.count,
                               sentence: wide ? "Choose the default cloud worker profile for each repository. Explicit session profile choices take precedence." : nil) {
                Button("Add repository") {
                    model.repoEditor = OpenClawSystemsWorktreesModel.RepoDraft(profileId: model.configProfiles.first?.id ?? "")
                }
                .ocButton(.primary)
                .disabled(!model.canManageCloud || model.configProfiles.isEmpty || model.busy)
                .accessibilityIdentifier("openclaw.cloud-workers.addRepository")
            }
            OCRows {
                if model.repoDefaults.isEmpty {
                    OCHint("No repository has a default profile.").ocSystemsRowRoom()
                }
                ForEach(model.repoDefaults) { repo in
                    OCCloudRow(title: repo.repository, mono: true, facts: "Default profile: \(repo.profileId)", wide: wide, chips: {
                        EmptyView()
                    }, buttons: {
                        Button("Edit") {
                            model.repoEditor = OpenClawSystemsWorktreesModel.RepoDraft(
                                original: repo, repository: repo.repository, profileId: repo.profileId)
                        }
                        .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                        .disabled(!model.canManageCloud || model.busy)
                        .accessibilityLabel("Edit \(repo.repository)")
                    })
                    .contextMenu {
                        if model.canManageCloud {
                            Button("Delete", systemImage: "trash", role: .destructive) { model.confirmDeleteRepo = repo }
                        }
                    }
                }
            }
        }
    }
}

/// A section's name and count, the page's sentence under it (left off on a phone), and its button at the right.
private struct OCCloudSectionHead<Action: View>: View {
    var title: String
    var count: Int
    var sentence: String?
    @ViewBuilder var action: Action

    var body: some View {
        HStack(alignment: .center, spacing: dp(12)) {
            VStack(alignment: .leading, spacing: dp(4)) {
                OCLabel(title, count: count)
                if let sentence { OCHint(sentence) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            action
        }
    }
}

// MARK: - Pool

private struct OCCloudPoolView: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    private var workers: [OpenClawSystemsWorktreesModel.EnvItem] {
        model.environments.filter { OpenClawSystemsSupport.canDestroyEnvironment(type: $0.type) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            OCLabel("Ready pool")
            OCHint("Workers preparing for upcoming sessions and spares already running. Refreshes every 10 seconds while this view is visible.")
        }
        if !model.isAdmin {
            OCNotice("Administrator access is required to view the ready pool.")
        }
        OCGrid(minimum: 72, spacing: 8) {
            OCStat("Ready", value: "\(count("ready"))", tone: count("ready") > 0 ? .ok : .neutral)
            OCStat("Preparing", value: "\(count("preparing"))")
            OCStat("Releasing", value: "\(count("releasing"))")
            OCStat("Attention", value: "\(count("attention"))", tone: count("attention") > 0 ? .warn : .neutral)
        }
        OCHint(capacity)
        if model.poolWorkers.isEmpty {
            OCCard {
                OCHint("No unassigned prepared workers. Eligible sessions prepare a reserve after activation; Profiles controls the target and pool limit.")
            }
        } else {
            OCRows {
                ForEach(model.poolWorkers) { worker in
                    poolRow(worker)
                }
            }
        }
        VStack(alignment: .leading, spacing: dp(8)) {
            OCSystemsSectionHead("Running workers", count: workers.count) { EmptyView() }
            OCRows {
                if workers.isEmpty {
                    OCHint("No worker environments reported.").ocSystemsRowRoom()
                }
                ForEach(workers) { env in
                    workerRow(env)
                }
            }
        }
    }

    private func count(_ state: String) -> Int { model.poolWorkers.filter { $0.state == state }.count }

    private var capacity: String {
        guard model.poolKnown else { return "Pool inventory unavailable" }
        guard let limit = model.poolMaxTotal else { return "\(model.poolReservedCount) reserve slots in use" }
        if limit == 0 { return "Unused workers awaiting release: \(model.poolReservedCount)" }
        return "\(model.poolReservedCount) of \(limit) reserve slots in use"
    }

    private func poolRow(_ worker: OpenClawSystemsWorktreesModel.PoolWorker) -> some View {
        let tone: OCTone = worker.state == "ready" ? .ok : (worker.state == "attention" ? .bad : .warn)
        let env = model.environments.first { $0.id == worker.id }
        return OCCloudRow(title: worker.profileId.isEmpty ? worker.project : "\(worker.project) · \(worker.profileId)",
                          facts: facts(worker), wide: wide, chips: {
                              OCChip(worker.label, tone: tone)
                          }, buttons: {
                              // A stuck prepared worker can be destroyed like any other worker: never forced, and it asks first.
                              if worker.state == "attention", model.isAdmin, let env,
                                 OpenClawSystemsSupport.canDestroyEnvironment(type: env.type) {
                                  Button("Destroy") { model.confirmDestroyWorker = env }
                                      .ocButton(.danger)
                                      .disabled(model.busy)
                                      .accessibilityLabel("Destroy \(env.label)")
                              }
                          })
    }

    private func facts(_ worker: OpenClawSystemsWorktreesModel.PoolWorker) -> String {
        var parts: [String] = []
        switch worker.purpose {
        case "reserve": parts.append("Automatic reserve")
        case "build": parts.append("On-demand build")
        default: break
        }
        if let age = OCSystemsText.span(worker.ageMs) { parts.append("Age: \(age)") }
        if let expires = worker.expiresAtMs {
            let time = Date(timeIntervalSince1970: expires / 1000).formatted(date: .omitted, time: .shortened)
            parts.append(worker.expired ? "Expired \(time)" : "Expires \(time)")
        }
        if let error = worker.error { parts.append(error) }
        return parts.joined(separator: " · ")
    }

    private func workerRow(_ env: OpenClawSystemsWorktreesModel.EnvItem) -> some View {
        let state = OpenClawSystemsWorktreesModel.statusWord(env.status)
        let tone: OCTone = env.status == "error" ? .bad : (env.status == "starting" || env.status == "stopping" ? .warn : (state.online ? .ok : .neutral))
        return OCCloudRow(title: env.label, facts: "\(env.type) · \(env.status) · \(env.attachedCount) session(s)", wide: wide, chips: {
            OCChip(state.word, tone: tone)
        }, buttons: {
            // Destroy is offered on workers only (never a node or the gateway host) and only to administrators.
            if model.isAdmin && OpenClawSystemsSupport.canDestroyEnvironment(type: env.type) {
                Button("Destroy") { model.confirmDestroyWorker = env }
                    .ocButton(.danger)
                    .disabled(model.busy)
                    .accessibilityLabel("Destroy \(env.label)")
            }
        })
        .contextMenu {
            if model.isAdmin && OpenClawSystemsSupport.canDestroyEnvironment(type: env.type) {
                Button("Destroy", systemImage: "trash", role: .destructive) { model.confirmDestroyWorker = env }
            }
        }
    }
}

// MARK: - Snapshots

private struct OCCloudSnapshotsView: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    var wide: Bool

    private typealias Snapshot = OpenClawSystemsWorktreesModel.CrabboxImageRow

    /// Every known profile, then any other profile an image names; each with its images.
    private struct SnapshotGroup: Identifiable {
        var id: String
        var images: [Snapshot]
    }

    private var groups: [SnapshotGroup] {
        var ids = model.profileRows.map(\.id)
        for image in model.crabboxImages where !ids.contains(image.profileId) { ids.append(image.profileId) }
        return ids.map { id in SnapshotGroup(id: id, images: model.crabboxImages.filter { $0.profileId == id }) }
    }

    var body: some View {
        if !model.isAdmin {
            OCNotice("Administrator access is required to inspect and manage snapshots.")
        } else if !model.supports("crabbox.images.list") {
            OCNotice("Snapshots are available when the Crabbox worker provider is enabled and the Gateway advertises them.")
        } else {
            actions
            OCGrid(minimum: wide ? 72 : 130, spacing: 8) {
                OCStat("Images", value: "\(model.crabboxImages.filter { !$0.checkpointId.isEmpty }.count)")
                OCStat("Building", value: "\(model.crabboxImages.filter { building($0) }.count)")
                OCStat("Held by sessions", value: "\(model.crabboxImages.filter { $0.held || $0.allocationCount > 0 }.count)")
                OCStat("Needs attention", value: "\(attention)", tone: attention > 0 ? .warn : .neutral)
            }
            let shown = self.groups
            if shown.isEmpty {
                OCCard { OCHint("No snapshots are recorded locally.") }
            }
            ForEach(shown) { group in
                OCSection(group.id.isEmpty ? "Unlabeled profile" : group.id, hint: policyLine(group.id)) {
                    if group.images.isEmpty {
                        OCCard { OCHint("No snapshots are recorded for this profile.") }
                    } else {
                        OCRows {
                            ForEach(group.images) { image in
                                imageRow(image)
                            }
                        }
                    }
                }
            }
            ForEach(model.crabboxLegacyLeases, id: \.self) { selector in
                OCNotice("Paused: uncertain · Stuck capture for \(selector). Recover clears the stuck state so the next worker can capture again.",
                         tone: .warn) {
                    Button("Recover") { Task { await model.recoverCrabboxCapture(selector: selector) } }
                        .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                        .disabled(model.busy)
                        .accessibilityLabel("Recover \(selector)")
                }
            }
        }
    }

    private var attention: Int {
        model.crabboxImages.filter { $0.capturePhase == "uncertain" }.count + model.crabboxLegacyLeases.count
    }

    private func building(_ image: Snapshot) -> Bool {
        guard let phase = image.capturePhase else { return false }
        return phase != "uncertain"
    }

    private var actions: some View {
        HStack(spacing: dp(8)) {
            Button("Prepare warm snapshot…") {
                if model.prepareProfileId.isEmpty { model.prepareProfileId = model.workerProfiles.first?.id ?? "" }
                model.showingPrepareSheet = true
            }
            .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
            .disabled(model.workerProfiles.isEmpty)
            .accessibilityIdentifier("openclaw.cloud-workers.prepare")
            Button("Retention policy") {
                model.retentionDraft = model.retention
                model.showingRetention = true
            }
            .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
            .disabled(!model.canManageCloud)
            .accessibilityIdentifier("openclaw.cloud-workers.retention")
            Spacer(minLength: 0)
        }
    }

    private func policyLine(_ profileId: String) -> String? {
        var parts: [String] = []
        switch model.configProfiles.first(where: { $0.id == profileId })?.warmImage {
        case "on": parts.append("Warm images on")
        case "off": parts.append("Warm images off")
        default: break
        }
        if model.configLoaded {
            parts.append("Retention policy: Refresh after \(model.retention.refreshAfter)")
            parts.append("Retain unused \(model.retention.retainUnused)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func state(_ image: Snapshot) -> (text: String, tone: OCTone) {
        switch image.capturePhase {
        case "uncertain": return ("Paused: uncertain", .warn)
        case "scrubbing": return ("Building: scrubbing", .warn)
        case "creating": return ("Building: creating", .warn)
        case .some(_): return ("Building", .warn)
        case .none: break
        }
        if image.retiring { return ("Retiring", .warn) }
        if image.held { return ("Held by sessions", .warn) }
        switch image.state {
        case "available", "ready": return ("Available", .ok)
        case "no-image": return ("No image", .neutral)
        default: return (image.state.capitalized, .neutral)
        }
    }

    private func facts(_ image: Snapshot) -> String {
        var parts: [String] = []
        if let created = OCSystemsText.ago(image.createdAtMs) { parts.append("Created \(created)") }
        if let used = OCSystemsText.ago(image.lastDemandAtMs) { parts.append("Last used \(used)") }
        parts.append("Allocations: \(image.allocationCount)")
        if let commit = image.baseCommit { parts.append("Commit: \(commit.prefix(8))") }
        if let runtime = image.runtimeDigest { parts.append("Runtime: \(runtime)") }
        if !image.checkpointId.isEmpty { parts.append(String(image.checkpointId.prefix(16))) }
        if let previous = image.previousCheckpointId {
            var line = "Previous: \(previous.prefix(16))"
            if let created = OCSystemsText.ago(image.previousCreatedAtMs) { line += " created \(created)" }
            parts.append(line)
        }
        return parts.joined(separator: " · ")
    }

    private func imageRow(_ image: Snapshot) -> some View {
        let shownState = self.state(image)
        // While a capture or a checkpoint's deletion is under way the image cannot be changed, as on the web page.
        let locked = image.capturePhase != nil || image.retiring
        return OCCloudRow(title: image.isProject ? (image.projectLabel ?? "Project image") : "Machine image",
                          facts: facts(image), wide: wide, chips: {
                              OCChip(shownState.text, tone: shownState.tone)
                              if image.pinned { OCChip("Pinned", tone: .accent) }
                          }, buttons: {
                              if !image.checkpointId.isEmpty {
                                  Button(image.pinned ? "Unpin" : "Pin") { Task { await model.pinCrabboxImage(image, pinned: !image.pinned) } }
                                      .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                                      .disabled(locked || model.busy)
                                  if image.previousCheckpointId != nil {
                                      Button("Roll back") { model.confirmRollbackImage = image }
                                          .ocButton(.secondary)   // system-ink-ok: a button kind from the look kit, not an ink
                                          .disabled(locked || model.busy)
                                  }
                                  Button("Delete") { model.confirmDeleteImage = image }
                                      .ocButton(.danger)
                                      .disabled(model.busy)
                              }
                          })
    }
}

// MARK: - Sheets

private struct OCCloudSheets: ViewModifier {
    @Bindable var model: OpenClawSystemsWorktreesModel

    func body(content: Content) -> some View {
        content
            .sheet(item: $model.profileEditor) { draft in OCCloudProfileEditor(model: model, draft: draft) }
            .sheet(item: $model.repoEditor) { draft in OCCloudRepoEditor(model: model, draft: draft) }
            .sheet(isPresented: $model.showingPrepareSheet) { OCCloudPrepareSheet(model: model) }
            .sheet(isPresented: $model.showingRetention) { OCCloudRetentionSheet(model: model) }
    }
}

/// Add or edit a profile, with the web page's field names.
private struct OCCloudProfileEditor: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    @State var draft: OpenClawSystemsWorktreesModel.ProfileDraft

    private var warmOptions: [(title: String, value: String)] { [("Auto", "auto"), ("On", "on"), ("Off", "off")] }

    var body: some View {
        NavigationStack {
            OCPage {
                OCSystemsSheetError(message: model.errorMessage)
                OCCard(spacing: 14) {
                    OCFieldGroup("Profile ID", hint: draft.originalId == nil ? nil : "A saved profile keeps its ID.") {
                        field("linux-standard", text: $draft.profileId, mono: true).disabled(draft.originalId != nil)
                    }
                    OCFieldGroup("Crabbox backend") { field("hetzner", text: $draft.backend, mono: true) }
                    OCFieldGroup("Operating system") { field("Provider default", text: $draft.target, mono: true) }
                    OCFieldGroup("Machine class") { field("standard", text: $draft.machineClass, mono: true) }
                }
                OCCard(spacing: 14) {
                    OCFieldGroup("Max lifetime") { field("8h", text: $draft.ttl, mono: true) }
                    OCFieldGroup("Idle stop") { field("45m", text: $draft.idleTimeout, mono: true) }
                    OCFieldGroup("Setup command") { field("Optional", text: $draft.setup, mono: true) }
                }
                OCRows {
                    OCToggleRow("Desktop", isOn: $draft.desktop)
                    OCRow("Warm images", trailing: {
                        OCSeg("Warm images", options: warmOptions, selection: $draft.warmImage)
                    })
                }
                OCCard(spacing: 14) {
                    OCFieldGroup("Ready workers") {
                        field("Default", text: $draft.readyWorkers, mono: true).keyboardType(.numberPad)
                    }
                    OCFieldGroup("Suspend after") { field("Never", text: $draft.suspendAfter, mono: true) }
                }
            }
            .navigationTitle(draft.originalId == nil ? "Add profile" : "Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.profileEditor = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { _ = await model.saveProfile(draft) } }.disabled(model.busy)
                }
            }
        }
    }

    private func field(_ prompt: String, text: Binding<String>, mono: Bool) -> some View {
        TextField(prompt, text: text)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .ocField(mono: mono)
    }
}

/// A repository and the profile its sessions use by default.
private struct OCCloudRepoEditor: View {
    @Bindable var model: OpenClawSystemsWorktreesModel
    @State var draft: OpenClawSystemsWorktreesModel.RepoDraft

    var body: some View {
        NavigationStack {
            OCPage {
                OCSystemsSheetError(message: model.errorMessage)
                OCCard(spacing: 14) {
                    OCFieldGroup("Repository", hint: "The host and path, such as github.com/example/storefront.") {
                        TextField("github.com/example/storefront", text: $draft.repository)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .ocField(mono: true)
                    }
                    OCFieldGroup("Default profile") {
                        Menu {
                            ForEach(model.configProfiles) { profile in
                                Button(profile.id) { draft.profileId = profile.id }
                            }
                        } label: {
                            OCMenuLabel(text: draft.profileId.isEmpty ? "Choose a profile" : draft.profileId)
                        }
                    }
                }
                if let original = draft.original {
                    Button("Delete repository default") { model.confirmDeleteRepo = original }
                        .ocButton(.danger, fullWidth: true)
                        .disabled(model.busy)
                }
            }
            .navigationTitle(draft.original == nil ? "Add repository" : "Edit repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.repoEditor = nil } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { _ = await model.saveRepository(draft) } }.disabled(model.busy)
                }
            }
            .confirmationDialog(
                "Remove the default profile for \(model.confirmDeleteRepo?.repository ?? "")?",
                isPresented: Binding(get: { model.confirmDeleteRepo != nil }, set: { if !$0 { model.confirmDeleteRepo = nil } }),
                titleVisibility: .visible
            ) {
                if let repo = model.confirmDeleteRepo {
                    Button("Delete", role: .destructive) { Task { await model.deleteRepository(repo) } }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// HQ's "Prepare warm snapshot": a profile and the project's path on the gateway.
private struct OCCloudPrepareSheet: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        NavigationStack {
            OCPage {
                OCSystemsSheetError(message: model.errorMessage)
                OCCard(spacing: 14) {
                    OCFieldGroup("Profile") {
                        Menu {
                            ForEach(model.workerProfiles) { profile in
                                Button(profile.label) { model.prepareProfileId = profile.id }
                            }
                        } label: {
                            OCMenuLabel(text: model.workerProfiles.first { $0.id == model.prepareProfileId }?.label ?? "Choose a profile")
                        }
                    }
                    OCFieldGroup("Project path", hint: "The repository's folder on the gateway's machine.") {
                        TextField("/Users/me/app", text: $model.prepareProjectPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .ocField(mono: true)
                    }
                }
            }
            .navigationTitle("Prepare snapshot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingPrepareSheet = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Prepare") { Task { await model.prepareWorkerSnapshot() } }
                        .disabled(model.prepareProfileId.isEmpty || model.prepareProjectPath.isEmpty || model.busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct OCCloudRetentionSheet: View {
    @Bindable var model: OpenClawSystemsWorktreesModel

    var body: some View {
        NavigationStack {
            OCPage {
                OCSystemsSheetError(message: model.errorMessage)
                OCCard(spacing: 14) {
                    OCFieldGroup("Refresh after", hint: "A snapshot older than this is rebuilt, such as 24h.") {
                        TextField("24h", text: $model.retentionDraft.refreshAfter)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .ocField(mono: true)
                    }
                    OCFieldGroup("Retain unused", hint: "An unused snapshot is kept this long, such as 14d.") {
                        TextField("14d", text: $model.retentionDraft.retainUnused)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .ocField(mono: true)
                    }
                }
                OCRows {
                    OCToggleRow("Keep the previous snapshot", subtitle: "Pinned snapshots are always kept.",
                                isOn: $model.retentionDraft.keepPrevious)
                }
            }
            .navigationTitle("Retention policy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.showingRetention = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await model.saveRetention() } }.disabled(model.busy)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Questions

private struct OCCloudDialogs: ViewModifier {
    @Bindable var model: OpenClawSystemsWorktreesModel

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                "Destroy cloud worker \"\(model.confirmDestroyWorker?.label ?? "")\"?",
                isPresented: Binding(get: { model.confirmDestroyWorker != nil }, set: { if !$0 { model.confirmDestroyWorker = nil } }),
                titleVisibility: .visible
            ) {
                if let env = model.confirmDestroyWorker {
                    Button("Destroy Worker", role: .destructive) { Task { await model.destroyWorker(env) } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Delete this snapshot?",
                isPresented: Binding(get: { model.confirmDeleteImage != nil }, set: { if !$0 { model.confirmDeleteImage = nil } }),
                titleVisibility: .visible
            ) {
                if let image = model.confirmDeleteImage {
                    Button("Delete Image", role: .destructive) { Task { await model.deleteCrabboxImage(image) } }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(
                "Roll back snapshot?",
                isPresented: Binding(get: { model.confirmRollbackImage != nil }, set: { if !$0 { model.confirmRollbackImage = nil } }),
                titleVisibility: .visible
            ) {
                if let image = model.confirmRollbackImage {
                    Button("Roll back") { Task { await model.rollbackCrabboxImage(image) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Restore this previous checkpoint as the current image. The current image becomes the previous generation, or is retired when the retention policy keeps no previous generation unless it is pinned. Existing allocations keep their recorded checkpoint.")
            }
            .confirmationDialog(
                "Delete profile \"\(model.confirmDeleteProfile?.id ?? "")\"?",
                isPresented: Binding(get: { model.confirmDeleteProfile != nil }, set: { if !$0 { model.confirmDeleteProfile = nil } }),
                titleVisibility: .visible
            ) {
                if let profile = model.confirmDeleteProfile {
                    Button("Delete Profile", role: .destructive) { Task { await model.deleteProfile(profile) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Repositories that use it lose their default profile.")
            }
            .confirmationDialog(
                "Remove the default profile for \(model.confirmDeleteRepo?.repository ?? "")?",
                isPresented: Binding(
                    get: { model.confirmDeleteRepo != nil && model.repoEditor == nil },
                    set: { if !$0, model.repoEditor == nil { model.confirmDeleteRepo = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let repo = model.confirmDeleteRepo {
                    Button("Delete", role: .destructive) { Task { await model.deleteRepository(repo) } }
                }
                Button("Cancel", role: .cancel) {}
            }
    }
}
