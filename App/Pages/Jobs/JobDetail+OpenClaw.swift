// OpenClaw 2026.10.2 Cron Jobs parity extensions:
// - `cron.history({ id, runId | runAtMs, cursor?, limit? })` immutable run transcript viewer
// - `cron.scratch.{get,set}` per-job persistent scratchpad editor
// - `cron.status` scheduler health + global `cron.runs({ scope: "all" })` activity log
// - Clone Job, OpenClaw execution metadata, and `!isAdmin` read-only notice

import SwiftUI
import UIKit

@MainActor
extension JobDetailModel {
    var isOpenClaw: Bool { services?.account?.isOpenClaw == true }

    var isOpenClawReadOnly: Bool {
        guard isOpenClaw, let h = services?.gateway?.openClawHandshakeInfo, h.isPopulated else { return false }
        return !h.isAdmin
    }

    func openOpenClawRunTranscript(_ run: CronRun, job: CronJob, client: any GatewayClient, from host: UIViewController) {
        let model = OpenClawCronRunTranscriptModel(client: client, jobId: job.id, jobTitle: store.title(job), run: run)
        let vc = UIHostingController(rootView: HQScaledRoot(OpenClawCronRunTranscriptSheet(model: model)))
        vc.modalPresentationStyle = .pageSheet
        host.present(vc, animated: true)
    }

    func openOpenClawScratchpad() {
        guard let job, let client = services?.gateway, let host = controller else { return }
        let model = OpenClawCronScratchpadModel(client: client, jobId: job.id, jobTitle: store.title(job))
        let vc = UIHostingController(rootView: HQScaledRoot(OpenClawCronScratchpadSheet(model: model)))
        vc.modalPresentationStyle = .formSheet
        host.present(vc, animated: true)
    }

    func openOpenClawAllRuns() {
        guard let client = services?.gateway, let host = controller else { return }
        let model = OpenClawCronAllRunsModel(client: client)
        let vc = UIHostingController(rootView: HQScaledRoot(OpenClawCronAllRunsSheet(model: model)))
        vc.modalPresentationStyle = .pageSheet
        host.present(vc, animated: true)
    }

    func cloneOpenClawJob() async {
        guard let job, let client = services?.gateway else { return }
        var body: [String: JSONValue] = [
            "name": .string((job.name ?? "Job") + " (Copy)"),
            "prompt": .string(job.prompt ?? ""),
            "schedule": .string(JobWords.scheduleExpr(job)),
            "deliver": .string(job.deliver ?? "local"),
        ]
        if let m = job.model, !m.isEmpty { body["model"] = .string(m) }
        if let p = job.provider, !p.isEmpty { body["provider"] = .string(p) }
        if let st = job.ocSessionTarget { body["oc_session_target"] = .string(st) }
        if let pk = job.ocPayloadKind { body["oc_payload_kind"] = .string(pk) }
        if let tz = job.ocScheduleTz { body["oc_schedule_tz"] = .string(tz) }
        if let stg = job.ocScheduleStaggerMs { body["oc_schedule_stagger_ms"] = .number(Double(stg)) }
        if let anc = job.ocScheduleAnchorMs { body["oc_schedule_anchor_ms"] = .number(Double(anc)) }
        if let wm = job.ocWakeMode { body["oc_wake_mode"] = .string(wm) }
        if let th = job.ocThinking { body["oc_thinking"] = .string(th) }
        if let ts = job.ocTimeoutSeconds { body["oc_timeout_seconds"] = .number(Double(ts)) }
        if let da = job.ocDeleteAfterRun { body["oc_delete_after_run"] = .bool(da) }
        if let desc = job.ocDescription { body["oc_description"] = .string(desc) }
        if let dm = job.ocDeliveryMode { body["oc_delivery_mode"] = .string(dm) }
        if let dto = job.ocDeliveryTo { body["oc_delivery_to"] = .string(dto) }
        if let daid = job.ocDeliveryAccountId { body["oc_delivery_account_id"] = .string(daid) }
        if let dtid = job.ocDeliveryThreadId { body["oc_delivery_thread_id"] = .string(dtid) }
        if let dbe = job.ocDeliveryBestEffort { body["oc_delivery_best_effort"] = .bool(dbe) }
        let params = OpenClawTranslation.openClawCronAddParams(from: .object(body), profile: job.owner)
        _ = try? await client.openClawNativeRequest("cron.add", params: params, timeout: .seconds(20))
        await store.refresh()
    }
}

// MARK: - OpenClaw Job Detail Sections

struct OpenClawJobDetailSections: View {
    let model: JobDetailModel
    let job: CronJob
    @State private var cloning = false

    var body: some View {
        if model.isOpenClawReadOnly {
            Section {
                Label("Read-only operator token — `operator.admin` is required to create, edit, pause, run, or delete OpenClaw jobs.", systemImage: "lock.shield")
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqOrange)
            }
        }

        Section {
            if let target = job.ocSessionTarget {
                LabeledContent("Session Target", value: target)
            }
            if let kind = job.ocPayloadKind {
                LabeledContent("Payload Kind", value: kind)
            }
            if let wake = job.ocWakeMode {
                LabeledContent("Wake Mode", value: wake)
            }
            if let tz = job.ocScheduleTz {
                LabeledContent("Timezone", value: tz)
            }
            if let thinking = job.ocThinking {
                LabeledContent("Thinking", value: thinking)
            }
            if let timeout = job.ocTimeoutSeconds {
                LabeledContent("Timeout", value: "\(timeout)s")
            }
            if let to = job.ocDeliveryTo, !to.isEmpty {
                LabeledContent("Delivery Target", value: to)
            }
            if let thread = job.ocDeliveryThreadId, !thread.isEmpty {
                LabeledContent("Thread ID", value: thread)
            }
            if job.ocDeleteAfterRun == true {
                LabeledContent("One-Shot", value: "Deletes after run")
            }
            if let errs = job.ocConsecutiveErrors, errs > 0 {
                LabeledContent("Consecutive Errors", value: "\(errs)")
                    .foregroundStyle(Color.hqRed)
            }
            if let reason = job.ocAutoDisabledReason, !reason.isEmpty {
                LabeledContent("Auto-Disabled", value: reason)
                    .foregroundStyle(Color.hqOrange)
            }
            if let rev = job.ocConfigRevision, !rev.isEmpty {
                LabeledContent("Config Revision", value: rev)
            }

            Button {
                model.openOpenClawScratchpad()
            } label: {
                Label("Job Scratchpad…", systemImage: "note.text")
            }

            Button {
                model.openOpenClawAllRuns()
            } label: {
                Label("Scheduler Status & All Runs…", systemImage: "clock.arrow.circlepath")
            }

            if !model.isOpenClawReadOnly {
                Button {
                    cloning = true
                    Task {
                        await model.cloneOpenClawJob()
                        cloning = false
                    }
                } label: {
                    Label(cloning ? "Cloning…" : "Clone Job", systemImage: "doc.on.doc")
                }
                .disabled(cloning)
            }
        } header: {
            HQSectionLabel { Text("OpenClaw Execution") }
        }
    }
}

// MARK: - `cron.history` Run Transcript Sheet

nonisolated struct OpenClawCronTranscriptMessage: Identifiable, Sendable {
    var id: String
    var role: String
    var text: String
    var timestamp: Date?
}

@MainActor @Observable
final class OpenClawCronRunTranscriptModel {
    @ObservationIgnored let client: any GatewayClient
    let jobId: String
    let jobTitle: String
    let run: CronRun

    var messages: [OpenClawCronTranscriptMessage] = []
    var activities: [String] = []
    var nextCursor: String?
    var loading = false
    var loadingMore = false
    var errorMessage: String?

    init(client: any GatewayClient, jobId: String, jobTitle: String, run: CronRun) {
        self.client = client
        self.jobId = jobId
        self.jobTitle = jobTitle
        self.run = run
    }

    func load(cursor: String? = nil) async {
        if cursor == nil { loading = true } else { loadingMore = true }
        errorMessage = nil
        defer { loading = false; loadingMore = false }

        var params: [String: JSONValue] = [
            "id": .string(jobId),
            "limit": .number(100),
        ]
        if let runId = run.ocRunId, !runId.isEmpty {
            params["runId"] = .string(runId)
        } else if let runAtMs = run.ocRunAtMs {
            params["runAtMs"] = .number(Double(runAtMs))
        } else if let started = run.startedAt {
            params["runAtMs"] = .number((started * 1000.0).rounded())
        }
        if let cursor, !cursor.isEmpty {
            params["cursor"] = .string(cursor)
        }

        do {
            let res = try await client.openClawNativeRequest("cron.history", params: .object(params), timeout: .seconds(25))
            let rawMsgs = res["messages"]?.array ?? []
            let page = OpenClawTranslation.historyPage(
                sessionKey: run.ocSessionKey ?? run.id,
                profile: run.profile,
                payload: .object(["messages": .array(rawMsgs)]),
                requestedLimit: 100,
                requestedOffset: 0
            )
            let parsedMsgs: [OpenClawCronTranscriptMessage] = (page["messages"]?.array ?? []).enumerated().compactMap { idx, m in
                let content = m["content"]?.string ?? ""
                let reasoning = m["reasoning"]?.string ?? ""
                let body = !content.isEmpty ? content : reasoning
                guard !body.isEmpty else { return nil }
                let role = m["role"]?.string ?? "assistant"
                let ts = m["timestamp"]?.double.map { Date(timeIntervalSince1970: $0) }
                return OpenClawCronTranscriptMessage(id: "\(cursor ?? "p0")-\(idx)", role: role, text: body, timestamp: ts)
            }
            let parsedActivities: [String] = (res["activity"]?.array ?? []).compactMap { a in
                if let s = a.string, !s.isEmpty { return s }
                let label = RosterText.trimmed(a["summary"] ?? a["title"] ?? a["message"] ?? a["kind"] ?? a["type"])
                return label
            }
            if cursor == nil {
                messages = parsedMsgs
                activities = parsedActivities
            } else {
                messages.append(contentsOf: parsedMsgs)
                activities.append(contentsOf: parsedActivities)
            }
            nextCursor = RosterText.trimmed(res["nextCursor"])
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawCronRunTranscriptSheet: View {
    @Bindable var model: OpenClawCronRunTranscriptModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let status = model.run.ocStatus, !status.isEmpty {
                        LabeledContent("Status", value: status.capitalized)
                    }
                    if let dur = model.run.ocDurationMs {
                        LabeledContent("Duration", value: dur >= 1000 ? String(format: "%.1fs", Double(dur) / 1000.0) : "\(dur)ms")
                    }
                    if let modelName = model.run.ocModel, !modelName.isEmpty {
                        LabeledContent("Model", value: modelName)
                    }
                    if let delStatus = model.run.ocDeliveryStatus, !delStatus.isEmpty {
                        LabeledContent("Delivery", value: delStatus)
                    }
                    if let tot = model.run.ocTotalTokens {
                        let extra = [
                            model.run.ocCacheReadTokens.map { "cache read \(UsageFormat.compact($0))" },
                            model.run.ocCacheWriteTokens.map { "cache write \(UsageFormat.compact($0))" },
                        ].compactMap { $0 }.joined(separator: ", ")
                        LabeledContent("Tokens", value: extra.isEmpty ? UsageFormat.compact(tot) : "\(UsageFormat.compact(tot)) (\(extra))")
                    }
                } header: {
                    HQSectionLabel { Text("Run Summary") }
                }

                if let err = model.errorMessage {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle.fill")
                            .font(Font.hq(.footnote))
                            .foregroundStyle(Color.hqRed)
                    }
                }

                if !model.activities.isEmpty {
                    Section {
                        ForEach(Array(model.activities.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(Font.hq(.caption))
                                .foregroundStyle(Color.hqLabel2)
                        }
                    } header: {
                        HQSectionLabel { Text("Activity") }
                    }
                }

                Section {
                    if model.loading && model.messages.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Loading run transcript…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                        }
                    } else if model.messages.isEmpty {
                        Text(model.run.preview ?? "No transcript messages saved for this run.")
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.messages) { msg in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(msg.role.capitalized)
                                    .font(Font.hq(.caption).weight(.semibold))
                                    .foregroundStyle(msg.role == "user" ? Color.hqTint : Color.hqLabel2)
                                Text(msg.text)
                                    .font(Font.hq(.subheadline))
                                    .foregroundStyle(Color.hqLabel)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                        if let cursor = model.nextCursor {
                            Button(model.loadingMore ? "Loading…" : "Load More Messages") {
                                Task { await model.load(cursor: cursor) }
                            }
                            .disabled(model.loadingMore)
                        }
                    }
                } header: {
                    HQSectionLabel { Text("Transcript") }
                }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle(model.jobTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await model.load() }
        }
    }
}

// MARK: - `cron.scratch.{get,set}` Sheet

@MainActor @Observable
final class OpenClawCronScratchpadModel {
    @ObservationIgnored let client: any GatewayClient
    let jobId: String
    let jobTitle: String

    var content = ""
    var revision: Int?
    var maxBytes: Int?
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, jobId: String, jobTitle: String) {
        self.client = client
        self.jobId = jobId
        self.jobTitle = jobTitle
    }

    func load(preserveError: Bool = false) async {
        loading = true
        if !preserveError { errorMessage = nil }
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("cron.scratch.get", params: .object(["id": .string(jobId)]), timeout: .seconds(15))
            applyScratchResult(res)
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }

    private func applyScratchResult(_ res: JSONValue) {
        if let scratch = res["scratch"]?.object {
            content = scratch["content"]?.string ?? ""
            revision = res["currentRevision"]?.int ?? scratch["revision"]?.int
        } else if res["scratch"] == .null {
            content = ""
            revision = res["currentRevision"]?.int
        } else {
            // Backwards-compatible fallback for older fixtures
            content = res["content"]?.string ?? ""
            revision = res["currentRevision"]?.int ?? res["revision"]?.int
        }
        if let bytes = res["maxBytes"]?.int {
            maxBytes = bytes
        }
    }

    func save(clear: Bool = false) async {
        saving = true
        errorMessage = nil
        noticeMessage = nil
        defer { saving = false }
        var params: [String: JSONValue] = [
            "id": .string(jobId),
            "content": clear ? .null : .string(content),
        ]
        if let revision { params["expectedRevision"] = .number(Double(revision)) }
        do {
            let res = try await client.openClawNativeRequest("cron.scratch.set", params: .object(params), timeout: .seconds(15))
            if res["ok"]?.bool == false {
                let reason = res["reason"]?.string ?? "revision-conflict"
                if let current = res["currentRevision"]?.int {
                    errorMessage = "Scratchpad changed elsewhere (\(reason), revision \(current)). Reloaded latest version."
                } else {
                    errorMessage = "Scratchpad changed elsewhere (\(reason)). Reloaded latest version."
                }
                await load(preserveError: true)
                return
            }
            applyScratchResult(res)
            if clear { content = "" }
            noticeMessage = clear ? "Scratchpad cleared." : "Scratchpad saved."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawCronScratchpadSheet: View {
    @Bindable var model: OpenClawCronScratchpadModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let err = model.errorMessage {
                    Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
                }
                if let notice = model.noticeMessage {
                    Section { Label(notice, systemImage: "checkmark.circle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqGreen) }
                }
                Section {
                    if model.loading {
                        ProgressView()
                    } else {
                        TextEditor(text: $model.content)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .frame(minHeight: 220)
                    }
                } header: {
                    HQSectionLabel { Text("Persistent Scratchpad") }
                } footer: {
                    HQSectionFooter { Text("Shared notes persisted across runs of this cron job (requires `operator.admin`).") }
                }
                Section {
                    Button(model.saving ? "Saving…" : "Save Scratchpad") {
                        Task { await model.save(clear: false) }
                    }
                    .disabled(model.saving || model.loading)
                    Button("Clear Scratchpad", role: .destructive) {
                        Task { await model.save(clear: true) }
                    }
                    .disabled(model.saving || model.loading)
                }
            }
            .hqGroupedPage()
            .navigationTitle("\(model.jobTitle) Scratchpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await model.load() }
        }
    }
}

// MARK: - `cron.status` & Global All Runs (`cron.runs({ scope: "all" })`) Sheet

@MainActor @Observable
final class OpenClawCronAllRunsModel {
    @ObservationIgnored let client: any GatewayClient
    var schedulerEnabled: Bool?
    var totalJobs: Int?
    var nextWakeDate: Date?
    var statusFilter = "all" // all | ok | error | skipped
    var runs: [(jobId: String, jobName: String, run: CronRun)] = []
    var selectedRun: (jobId: String, jobName: String, run: CronRun)?
    var loading = false
    var errorMessage: String?

    init(client: any GatewayClient) {
        self.client = client
    }

    func load(preserveError: Bool = false) async {
        loading = true
        if !preserveError { errorMessage = nil }
        defer { loading = false }
        do {
            async let statusTask: JSONValue? = try? await client.openClawNativeRequest("cron.status", params: .object([:]), timeout: .seconds(12))
            var runParams: [String: JSONValue] = [
                "scope": .string("all"),
                "limit": .number(100),
            ]
            if statusFilter != "all" {
                runParams["status"] = .string(statusFilter)
            }
            async let runsTask = client.openClawNativeRequest("cron.runs", params: .object(runParams), timeout: .seconds(20))

            if let st = await statusTask {
                schedulerEnabled = st["enabled"]?.bool
                totalJobs = st["jobs"]?.int
                nextWakeDate = OpenClawTranslation.unixSeconds(st["nextWakeAtMs"]).map { Date(timeIntervalSince1970: $0) }
            }
            let rawRuns = try await runsTask
            let entries = rawRuns["entries"]?.array ?? []
            let translated = OpenClawTranslation.cronRunsPayload(from: rawRuns)
            let parsed = CronRun.list(translated)
            runs = zip(entries, parsed).map { raw, run in
                let jid = raw["jobId"]?.string ?? ""
                let jname = RosterText.trimmed(raw["jobName"]) ?? jid
                return (jid, jname, run)
            }
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawCronAllRunsSheet: View {
    @Bindable var model: OpenClawCronAllRunsModel
    @Environment(\.dismiss) private var dismiss
    @State private var inspecting: OpenClawCronRunTranscriptModel?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let enabled = model.schedulerEnabled {
                        LabeledContent("Scheduler", value: enabled ? "Enabled" : "Disabled")
                    }
                    if let total = model.totalJobs {
                        LabeledContent("Configured Jobs", value: "\(total)")
                    }
                    if let next = model.nextWakeDate {
                        LabeledContent("Next Wake", value: next.formatted(date: .abbreviated, time: .shortened))
                    }
                } header: { HQSectionLabel { Text("Cron Scheduler Status") } }

                Section {
                    Picker("Status", selection: $model.statusFilter) {
                        Text("All").tag("all")
                        Text("OK").tag("ok")
                        Text("Error").tag("error")
                        Text("Skipped").tag("skipped")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.statusFilter) { _, _ in Task { await model.load() } }
                }

                if let err = model.errorMessage {
                    Section { Label(err, systemImage: "exclamationmark.triangle.fill").font(Font.hq(.footnote)).foregroundStyle(Color.hqRed) }
                }

                Section {
                    if model.loading && model.runs.isEmpty {
                        ProgressView()
                    } else if model.runs.isEmpty {
                        Text("No cron runs matched this filter.").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    } else {
                        ForEach(model.runs, id: \.run.id) { item in
                            Button {
                                inspecting = OpenClawCronRunTranscriptModel(
                                    client: model.client,
                                    jobId: item.jobId,
                                    jobTitle: item.jobName,
                                    run: item.run
                                )
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack {
                                        Text(item.jobName).font(Font.hq(.body).weight(.medium)).foregroundStyle(Color.hqLabel)
                                        Spacer()
                                        if let st = item.run.ocStatus {
                                            Text(st.capitalized)
                                                .font(Font.hq(.caption).weight(.semibold))
                                                .foregroundStyle(st == "error" ? Color.hqRed : (st == "skipped" ? Color.hqOrange : Color.hqGreen))
                                        }
                                    }
                                    if let preview = item.run.preview, !preview.isEmpty {
                                        Text(preview).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2).lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                } header: { HQSectionLabel { Text("Recent Runs Across All Jobs") } }
            }
            .listStyle(.insetGrouped)
            .hqGroupedPage()
            .navigationTitle("Cron Runs & Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task { await model.load() }
            .sheet(item: Binding(
                get: { inspecting.map { SheetBox(id: $0.run.id, model: $0) } },
                set: { if $0 == nil { inspecting = nil } }
            )) { box in
                OpenClawCronRunTranscriptSheet(model: box.model)
            }
        }
    }

    private struct SheetBox: Identifiable {
        let id: String
        let model: OpenClawCronRunTranscriptModel
    }
}
