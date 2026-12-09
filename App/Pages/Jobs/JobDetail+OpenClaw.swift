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

    /// One line for the "Scheduler Status & All Runs…" row: on or off, how many jobs, when it next wakes.
    func openClawSchedulerSummary() async -> String? {
        guard let client = services?.gateway,
              let st = try? await client.openClawNativeRequest("cron.status", params: .object([:]), timeout: .seconds(12)) else { return nil }
        var parts: [String] = []
        if let enabled = st["enabled"]?.bool { parts.append(enabled ? "Enabled" : "Disabled") }
        if let jobs = st["jobs"]?.int { parts.append(jobs == 1 ? "1 job" : "\(jobs) jobs") }
        if let next = OpenClawTranslation.unixSeconds(st["nextWakeAtMs"]).map({ Date(timeIntervalSince1970: $0) }), next > Date() {
            parts.append("next wake \(UsageDates.until(next, now: Date()))")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - OpenClaw Job Detail Sections

/// Name and value lines in a card (the facts of a job, a run, the scheduler).
private struct OpenClawJobFacts: View {
    struct Fact: Identifiable {
        var id: String { name }
        var name: String
        var value: String
        var tone: OCTone = .neutral
    }

    var facts: [Fact]

    var body: some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: dp(16), verticalSpacing: dp(8)) {
            ForEach(facts) { fact in
                GridRow {
                    Text(fact.name)
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .gridColumnAlignment(.leading)
                    Text(fact.value)
                        .font(OCLook.mono)
                        .foregroundStyle(fact.tone == .neutral ? Color.hqLabel : fact.tone.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// The job page's OpenClaw part. The job page is a list, so this is one bare list row holding the kit's cards.
struct OpenClawJobDetailSections: View {
    let model: JobDetailModel
    let job: CronJob
    @State private var cloning = false
    @State private var schedulerSummary: String?

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: dp(12)) {
                if model.isOpenClawReadOnly {
                    OCNotice("Browsing only. Automation changes require operator.admin access.", tone: .warn, systemImage: "lock.shield")
                        .accessibilityIdentifier("job.openclaw.read-only")
                }
                OCSection("OpenClaw execution") {
                    if !facts.isEmpty {
                        OCCard { OpenClawJobFacts(facts: facts) }
                    }
                    actionRows
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .hqDesktopBareRow()
            .task(id: job.id) { schedulerSummary = await model.openClawSchedulerSummary() }
        }
    }

    private var facts: [OpenClawJobFacts.Fact] {
        var rows: [OpenClawJobFacts.Fact] = []
        if let target = job.ocSessionTarget { rows.append(.init(name: "Session Target", value: target)) }
        if let kind = job.ocPayloadKind { rows.append(.init(name: "Payload Kind", value: kind)) }
        if let wake = job.ocWakeMode { rows.append(.init(name: "Wake Mode", value: wake)) }
        if let tz = job.ocScheduleTz { rows.append(.init(name: "Timezone", value: tz)) }
        if let thinking = job.ocThinking { rows.append(.init(name: "Thinking", value: thinking)) }
        if let timeout = job.ocTimeoutSeconds { rows.append(.init(name: "Timeout", value: "\(timeout)s")) }
        if let to = job.ocDeliveryTo, !to.isEmpty { rows.append(.init(name: "Delivery Target", value: to)) }
        if let thread = job.ocDeliveryThreadId, !thread.isEmpty { rows.append(.init(name: "Thread ID", value: thread)) }
        if job.ocDeleteAfterRun == true { rows.append(.init(name: "One-Shot", value: "Deletes after run")) }
        if let errs = job.ocConsecutiveErrors, errs > 0 {
            rows.append(.init(name: "Consecutive Errors", value: "\(errs)", tone: .bad))
        }
        if let reason = job.ocAutoDisabledReason, !reason.isEmpty {
            rows.append(.init(name: "Auto-Disabled", value: reason, tone: .warn))
        }
        if let rev = job.ocConfigRevision, !rev.isEmpty { rows.append(.init(name: "Config Revision", value: rev)) }
        return rows
    }

    private var actionRows: some View {
        OCRows {
            Button {
                model.openOpenClawScratchpad()
            } label: {
                OCRow("Job Scratchpad…", subtitle: "Shared notes kept across runs of this job.", chevron: true,
                      leading: { OCRowIcon(systemName: "note.text") })
            }
            .ocPress()
            .accessibilityIdentifier("job.openclaw.scratchpad")

            Button {
                model.openOpenClawAllRuns()
            } label: {
                OCRow("Scheduler Status & All Runs…", subtitle: schedulerSummary, chevron: true,
                      leading: { OCRowIcon(systemName: "clock.arrow.circlepath") })
            }
            .ocPress()
            .accessibilityIdentifier("job.openclaw.all-runs")

            if !model.isOpenClawReadOnly {
                Button {
                    cloning = true
                    Task {
                        await model.cloneOpenClawJob()
                        cloning = false
                    }
                } label: {
                    OCRow(cloning ? "Cloning…" : "Clone Job", leading: { OCRowIcon(systemName: "doc.on.doc") })
                }
                .ocPress()
                .disabled(cloning)
                .accessibilityIdentifier("job.openclaw.clone")
            }
        }
    }
}

/// How a run ended, as the chip the run rows and the transcript show.
private enum OpenClawRunWords {
    static func tone(_ status: String?) -> OCTone {
        switch (status ?? "").lowercased() {
        case "ok", "success", "succeeded", "completed", "done": .ok
        case "error", "failed", "failure", "timeout": .bad
        case "skipped": .warn
        default: .neutral
        }
    }

    static func chip(_ status: String) -> String {
        switch status.lowercased() {
        case "ok": "OK"
        default: status.capitalized
        }
    }

    static func duration(_ ms: Int) -> String {
        ms >= 1000 ? String(format: "%.1fs", Double(ms) / 1000.0) : "\(ms)ms"
    }

    static func delivery(_ status: String?) -> String? {
        guard let status, !status.isEmpty else { return nil }
        switch status.lowercased() {
        case "delivered": return "Delivered"
        case "not-delivered", "not_delivered", "failed": return "Not delivered"
        case "not-requested", "not_requested": return "Not requested"
        default: return status.capitalized
        }
    }

    static func tokens(_ run: CronRun) -> String? {
        guard let total = run.ocTotalTokens else { return nil }
        return total == 0 ? "no tokens" : "\(UsageFormat.compact(total)) tokens"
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
            OCPage {
                if !summaryFacts.isEmpty || model.run.ocStatus?.isEmpty == false {
                    OCSection("Run summary") {
                        OCCard(spacing: 12) {
                            if let status = model.run.ocStatus, !status.isEmpty {
                                HStack(spacing: dp(8)) {
                                    Text("Status").font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                    OCChip(OpenClawRunWords.chip(status), tone: OpenClawRunWords.tone(status))
                                }
                                .accessibilityElement(children: .combine)
                            }
                            if !summaryFacts.isEmpty { OpenClawJobFacts(facts: summaryFacts) }
                        }
                    }
                }

                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }

                if !model.activities.isEmpty {
                    OCSection("Activity") {
                        OCCard(spacing: 6) {
                            ForEach(Array(model.activities.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(Font.hq(.caption))
                                    .foregroundStyle(Color.hqLabel2)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }

                OCSection("Transcript") {
                    transcript
                }
            }
            .refreshable { await model.load() }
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

    private var summaryFacts: [OpenClawJobFacts.Fact] {
        var rows: [OpenClawJobFacts.Fact] = []
        if let dur = model.run.ocDurationMs { rows.append(.init(name: "Duration", value: OpenClawRunWords.duration(dur))) }
        if let modelName = model.run.ocModel, !modelName.isEmpty { rows.append(.init(name: "Model", value: modelName)) }
        if let delivery = model.run.ocDeliveryStatus, !delivery.isEmpty { rows.append(.init(name: "Delivery", value: delivery)) }
        if let tot = model.run.ocTotalTokens {
            let extra = [
                model.run.ocCacheReadTokens.map { "cache read \(UsageFormat.compact($0))" },
                model.run.ocCacheWriteTokens.map { "cache write \(UsageFormat.compact($0))" },
            ].compactMap { $0 }.joined(separator: ", ")
            rows.append(.init(name: "Tokens", value: extra.isEmpty ? UsageFormat.compact(tot) : "\(UsageFormat.compact(tot)) (\(extra))"))
        }
        return rows
    }

    @ViewBuilder private var transcript: some View {
        if model.loading && model.messages.isEmpty {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Loading run transcript…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if model.messages.isEmpty {
            OCCard {
                Text(model.run.preview ?? "No transcript messages saved for this run.")
                    .font(Font.hq(.subheadline))
                    .foregroundStyle(Color.hqLabel2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            OCRows {
                ForEach(model.messages) { msg in
                    VStack(alignment: .leading, spacing: dp(4)) {
                        Text(msg.role.capitalized)
                            .font(Font.hq(.caption).weight(.semibold))
                            .foregroundStyle(msg.role == "user" ? OCColor.accentText : Color.hqLabel2)
                        Text(msg.text)
                            .font(Font.hq(.subheadline))
                            .foregroundStyle(Color.hqLabel)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, dp(16))
                    .padding(.vertical, dp(10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let cursor = model.nextCursor {
                Button(model.loadingMore ? "Loading…" : "Load More Messages") {
                    Task { await model.load(cursor: cursor) }
                }
                .ocButton()
                .disabled(model.loadingMore)
                .frame(maxWidth: .infinity)
            }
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
            OCPage {
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                if let notice = model.noticeMessage {
                    OCNotice(notice, tone: .ok)
                }
                OCSection("Persistent scratchpad", hint: hint) {
                    if model.loading {
                        OCCard {
                            HStack(spacing: dp(10)) {
                                ProgressView()
                                Text("Loading scratchpad…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                            }
                        }
                    } else {
                        TextEditor(text: $model.content)
                            .font(Font.hqSystem(.footnote, design: .monospaced))
                            .foregroundStyle(Color.hqLabel)
                            .scrollContentBackground(.hidden)
                            .padding(dp(8))
                            .frame(minHeight: dp(240))
                            .ocCardBack()
                            .accessibilityLabel("Scratchpad")
                            .accessibilityIdentifier("job.openclaw.scratchpad.text")
                    }
                }
                HStack(spacing: dp(8)) {
                    Button("Clear Scratchpad", role: .destructive) {
                        Task { await model.save(clear: true) }
                    }
                    .ocButton(.danger, fullWidth: true)
                    Button(model.saving ? "Saving…" : "Save Scratchpad") {
                        Task { await model.save(clear: false) }
                    }
                    .ocButton(.primary, fullWidth: true)
                }
                .disabled(model.saving || model.loading)
            }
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

    private var hint: String {
        var text = "Shared notes kept across runs of this job. Saving needs operator.admin access."
        if let max = model.maxBytes {
            text += " Up to \(ByteCountFormatter.string(fromByteCount: Int64(max), countStyle: .file))."
        }
        return text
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
    @State private var search = ""
    @State private var deliveryFilter = "all"
    @State private var newestFirst = true

    private typealias Item = (jobId: String, jobName: String, run: CronRun)

    private static let statuses: [(title: String, value: String)] = [
        ("All statuses", "all"), ("OK", "ok"), ("Error", "error"), ("Skipped", "skipped"),
    ]

    var body: some View {
        NavigationStack {
            OCPage {
                schedulerSection
                filterSection
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad)
                }
                OCSection("Run history", count: model.runs.isEmpty ? nil : shown.count) {
                    runsCard
                }
            }
            .refreshable { await model.load() }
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

    @ViewBuilder private var schedulerSection: some View {
        if model.schedulerEnabled != nil || model.totalJobs != nil || model.nextWakeDate != nil {
            OCSection("Scheduler") {
                OCGrid(minimum: 130) {
                    if let enabled = model.schedulerEnabled {
                        OCStat("Scheduler", value: enabled ? "Enabled" : "Disabled", tone: enabled ? .ok : .warn)
                    }
                    if let total = model.totalJobs {
                        OCStat("Automations", value: "\(total)")
                    }
                    if let next = model.nextWakeDate {
                        OCStat("Next wake", value: next > Date() ? UsageDates.until(next, now: Date()) : "Now",
                               note: next.formatted(date: .abbreviated, time: .shortened))
                    }
                }
            }
        }
    }

    private var filterSection: some View {
        OCFieldGroup("Search runs") {
            OCSearchField("Summary, error, or task", text: $search)
                .accessibilityIdentifier("job.openclaw.runs.search")
            OCChipFlow {
                Menu {
                    Picker("Status", selection: $model.statusFilter) {
                        ForEach(Self.statuses, id: \.value) { Text($0.title).tag($0.value) }
                    }
                } label: {
                    OCMenuLabel(text: Self.statuses.first { $0.value == model.statusFilter }?.title ?? "All statuses")
                }
                .accessibilityIdentifier("job.openclaw.runs.status")
                Menu {
                    Picker("Delivery", selection: $deliveryFilter) {
                        Text("All delivery").tag("all")
                        Text("Delivered").tag("delivered")
                        Text("Not delivered").tag("not")
                    }
                } label: {
                    OCMenuLabel(text: deliveryFilter == "all" ? "All delivery" : (deliveryFilter == "delivered" ? "Delivered" : "Not delivered"))
                }
                Button {
                    newestFirst.toggle()
                } label: {
                    OCMenuLabel(text: newestFirst ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Changes the order")
            }
        }
        .onChange(of: model.statusFilter) { _, _ in Task { await model.load() } }
    }

    private var shown: [Item] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var rows = model.runs.filter { item in
            let delivered = (item.run.ocDeliveryStatus ?? "").lowercased() == "delivered"
            if deliveryFilter == "delivered", !delivered { return false }
            if deliveryFilter == "not", delivered { return false }
            guard !words.isEmpty else { return true }
            return item.jobName.lowercased().contains(words)
                || (item.run.preview ?? "").lowercased().contains(words)
                || (item.run.ocStatus ?? "").lowercased().contains(words)
        }
        if !newestFirst { rows.reverse() }
        return rows
    }

    @ViewBuilder private var runsCard: some View {
        let rows = shown
        if model.loading && model.runs.isEmpty {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Loading runs…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if rows.isEmpty {
            OCCard { OCEmpty("No cron runs matched this filter.") }
        } else {
            OCRows {
                ForEach(rows, id: \.run.id) { item in
                    Button {
                        inspecting = OpenClawCronRunTranscriptModel(
                            client: model.client,
                            jobId: item.jobId,
                            jobTitle: item.jobName,
                            run: item.run
                        )
                    } label: {
                        OpenClawCronRunRow(jobName: item.jobName, run: item.run)
                    }
                    .ocPress()
                    .accessibilityIdentifier("job.openclaw.run-row.\(item.run.id)")
                }
            }
        }
    }

    private struct SheetBox: Identifiable {
        let id: String
        let model: OpenClawCronRunTranscriptModel
    }
}

/// One run: its status chip, the job and when, how long it took; what it said; model, tokens and delivery.
private struct OpenClawCronRunRow: View {
    var jobName: String
    var run: CronRun

    var body: some View {
        let label = JobWords.cronRunLabel(run)
        let facts = [run.ocModel, OpenClawRunWords.tokens(run)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                if let status = run.ocStatus, !status.isEmpty {
                    OCChip(OpenClawRunWords.chip(status), tone: OpenClawRunWords.tone(status))
                }
                Text(jobName)
                    .font(OCLook.rowTitle.weight(.medium))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Spacer(minLength: dp(4))
                if let dur = run.ocDurationMs {
                    Text(OpenClawRunWords.duration(dur)).font(OCLook.mono).foregroundStyle(Color.hqLabel2)
                }
            }
            Text(label.title).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            if let preview = run.preview, !preview.isEmpty {
                Text(preview)
                    .font(Font.hq(.footnote))
                    .foregroundStyle(Color.hqLabel2)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            if !facts.isEmpty || run.ocDeliveryStatus?.isEmpty == false {
                HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                    Text(facts).font(Font.hqSystem(.caption2, design: .monospaced)).foregroundStyle(Color.hqLabel2).lineLimit(1)
                    Spacer(minLength: dp(4))
                    if let delivery = OpenClawRunWords.delivery(run.ocDeliveryStatus) {
                        Text(delivery).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
                    }
                }
            }
        }
        .padding(.horizontal, dp(16))
        .padding(.vertical, dp(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
