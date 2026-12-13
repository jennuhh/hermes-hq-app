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
        if store.readOnlyGateway { return true }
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
        let model = OpenClawCronScratchpadModel(client: client, jobId: job.id, jobTitle: store.title(job), readOnly: isOpenClawReadOnly)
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
        guard !cloning, !isOpenClawReadOnly, let job, let client = services?.gateway else { return }
        cloning = true
        cloneError = nil
        clonedTitle = nil
        defer { cloning = false }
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
        do {
            let created = try await client.openClawNativeRequest("cron.add", params: params, timeout: .seconds(20))
            clonedTitle = created["name"]?.string ?? body["name"]?.string
            await store.refresh()
        } catch {
            cloneError = OpenClawErrors.message(for: error)
        }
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

/// The job page on an OpenClaw gateway (jobs-2): the name with its state chip and one summary line, the warnings, then
/// Settings | Run history. Settings holds General, Schedule and Delivery as the web names them, the OpenClaw execution
/// facts and HQ's scratchpad and scheduler rows; Run history holds the runs with a search and two filters. On a phone
/// Run now is the bar's play button and the rest sit in the bar's "…" menu (JobDetailViewController); on the Mac the
/// buttons stand in the head. Editing still happens in HQ's job editor.
struct OpenClawJobPage: View {
    @Bindable var model: JobDetailModel
    let job: CronJob
    var titleUnderBar: (Bool) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var tab: Tab = .settings
    @State private var search = ""
    @State private var statusFilter = "all"
    @State private var deliveryFilter = "all"
    @State private var newestFirst = true

    enum Tab: Hashable { case settings, runs }

    private var wide: Bool { sizeClass == .regular }
    private var store: JobsStore { model.store }

    var body: some View {
        OCPage {
            head
            if let error = model.cloneError {
                OCNotice("Couldn’t confirm the copy. \(error)", tone: .bad)
            } else if let title = model.clonedTitle {
                OCNotice("Created “\(title)”.", tone: .ok)
            }
            warnings
            if model.isOpenClawReadOnly {
                OCNotice("Browsing only. Automation changes require operator.admin access.", tone: .warn, systemImage: "lock.shield")
                    .accessibilityIdentifier("job.openclaw.read-only")
            }
            OCTabs([Tab.settings, Tab.runs], selection: $tab, identifier: "job.openclaw.tabs") { $0 == .settings ? "Settings" : "Run history" }
            switch tab {
            case .settings: settings
            case .runs: runHistory
            }
        }
        .refreshable {
            _ = await store.reload(job)
            await model.loadRuns()
        }
        .onChange(of: job.lastRunAt) { model.lastRunChanged() }
    }

    // MARK: Head

    private var stateChip: (text: String, tone: OCTone) {
        if store.showsRunning(job) || JobWords.isRunning(job) { return ("Running", .accent) }
        if JobActions.isPaused(job) { return ("Paused", .neutral) }
        switch JobWords.jobState(job) {
        case "completed": return ("Completed", .neutral)
        case "disabled": return ("Disabled", .warn)
        default: return ("Active", .ok)
        }
    }

    private var agentName: String {
        let name = (job.profileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? job.owner : name
    }

    private var head: some View {
        let chip = stateChip
        return VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .center, spacing: dp(10)) {
                HStack(alignment: .firstTextBaseline, spacing: dp(10)) {
                    Text(store.title(job))
                        .font(Font.hq(DeviceWord.isMac ? .title3 : .title2, weight: .semibold))
                        .foregroundStyle(Color.hqLabel)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("job.title")
                        .onScrollVisibilityChange(threshold: 0.2) { visible in titleUnderBar(!visible) }
                    OCChip(chip.text, tone: chip.tone, dot: true)
                        .fixedSize()
                        .accessibilityIdentifier("job.status")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if DeviceWord.isMac { macButtons }
            }
            TimelineView(.everyMinute) { context in
                HStack(alignment: .firstTextBaseline, spacing: dp(6)) {
                    HeadImage(raw: nil, profile: job.owner, size: dp(16))
                        .clipShape(Circle())
                        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - dp(2) }
                        .accessibilityHidden(true)
                    Text(summary(now: context.date))
                        .font(Font.hq(.footnote))
                        .foregroundStyle(Color.hqLabel2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if JobWords.jobIsScriptOnly(job) { OCChip("Script", mono: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "otto · Every Friday at 4:00 PM · Next run in 9h · Last run 14h ago" (the web's summary line).
    private func summary(now: Date) -> String {
        var parts = [agentName]
        if let words = job.ocDescription?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty { parts.append(words) }
        parts.append(JobWords.scheduleWords(job, now: now))
        let state = JobWords.jobState(job)
        if !JobActions.isPaused(job), state != "completed", state != "disabled",
           let next = job.nextRunAt, !next.isEmpty, JobWords.nextRunOverdue(job, now: now) == nil {
            parts.append("Next run \(JobWords.relativeDateTime(next, now: now))")
        }
        if let last = job.lastRunAt, !last.isEmpty { parts.append("Last run \(JobWords.relativeDateTime(last, now: now))") }
        return parts.joined(separator: " · ")
    }

    /// The Mac's actions beside the name (jobs-2): Run now, Edit, Clone, Pause, and the "…" menu.
    private var macButtons: some View {
        let busy = store.isBusy(job)
        let runOut = store.showsRunning(job)
        let paused = JobActions.isPaused(job)
        return HStack(spacing: dp(8)) {
            Button { model.run() } label: {
                Label { Text("Run now") } icon: {
                    if runOut || JobWords.isRunning(job) { ProgressView().controlSize(.mini) } else { Image(systemName: "play") }
                }
            }
            .ocButton()
            .disabled(model.isOpenClawReadOnly || busy || runOut || JobWords.runIsOut(job))
            .accessibilityIdentifier("job.run")
            Button { model.edit() } label: { Label("Edit", systemImage: "pencil") }
                .ocButton()
                .disabled(model.isOpenClawReadOnly)
                .accessibilityIdentifier("job.edit")
            if !model.isOpenClawReadOnly {
                Button { Task { await model.cloneOpenClawJob() } } label: { Label("Clone", systemImage: "doc.on.doc") }
                    .ocButton()
                    .disabled(model.cloning)
                    .accessibilityIdentifier("job.openclaw.clone")
            }
            Button { model.togglePause() } label: {
                Label(paused ? "Resume" : "Pause", systemImage: paused ? "play.circle" : "pause")
            }
            .ocButton()
            .disabled(model.isOpenClawReadOnly || busy)
            .accessibilityIdentifier("job.pause")
            Menu {
                Button { model.openOpenClawScratchpad() } label: { Label("Job Scratchpad…", systemImage: "note.text") }
                Button { model.openOpenClawAllRuns() } label: { Label("Scheduler Status & All Runs…", systemImage: "clock.arrow.circlepath") }
                Divider()
                Button(role: .destructive) { model.delete() } label: { Label("Delete Job", systemImage: "trash") }
                    .disabled(model.isOpenClawReadOnly)
            } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .ocButton(iconOnly: true)
                .fixedSize()
                .accessibilityLabel("More")
                .accessibilityIdentifier("job.more")
        }
        .fixedSize()
    }

    // MARK: Warnings (above the tabs)

    @ViewBuilder private var warnings: some View {
        if let error = job.lastError, !error.isEmpty {
            VStack(alignment: .leading, spacing: dp(8)) {
                OCNotice("Last run failed: \(JobWords.lastErrorSummary(error))", tone: .bad) {
                    Button(model.errorOpen ? "Hide" : "Details") {
                        Haptics.play(.selection)
                        HQMotion.withAnimation(.snappy) { model.errorOpen.toggle() }
                    }
                    .ocButton(.ghost)
                    .accessibilityIdentifier("job.error")
                }
                if model.errorOpen { OCCode(error) }
                HStack(spacing: dp(8)) {
                    Button("Edit Job") { model.edit() }
                        .ocButton()
                        .accessibilityIdentifier("job.error.edit")
                    Button("Run Again") { model.run() }
                        .ocButton(.danger)
                        .accessibilityIdentifier("job.error.run")
                }
                .disabled(store.isBusy(job))
            }
        }
        TimelineView(.everyMinute) { context in
            if !JobActions.isPaused(job), JobWords.nextRunOverdue(job, now: context.date) != nil {
                OCNotice("Overdue since \(JobWords.relativeDateTime(job.nextRunAt, now: context.date)).", tone: .warn)
            }
        }
        if let reason = job.ocAutoDisabledReason, !reason.isEmpty {
            OCNotice("Auto-disabled: \(reason)", tone: .warn)
        }
    }

    // MARK: Settings tab

    @ViewBuilder private var settings: some View {
        if wide {
            HStack(alignment: .top, spacing: dp(20)) {
                VStack(alignment: .leading, spacing: dp(16)) { settingsCards }
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: dp(16)) {
                    OpenClawJobExecution(model: model, job: job)
                    deleteButton
                }
                .frame(width: dp(320))
            }
        } else {
            settingsCards
            OpenClawJobExecution(model: model, job: job)
            deleteButton
        }
    }

    @ViewBuilder private var settingsCards: some View {
        OCSection("General") {
            OCRows {
                OCRow("Name", value: store.title(job))
                OCRow("Agent", trailing: {
                    HStack(spacing: dp(6)) {
                        HeadImage(raw: nil, profile: job.owner, size: dp(18)).clipShape(Circle()).accessibilityHidden(true)
                        Text(agentName).font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                    }
                })
                if let jobModel = job.model, !jobModel.isEmpty {
                    OCRow("Model", value: ModelNames.displayModelName(jobModel, provider: job.provider ?? ""))
                }
                prompt
            }
        }
        OCSection("Schedule") {
            OCRows {
                OCRow("Repeat", value: repeatWord)
                OCRow("Expression", subtitle: JobWords.scheduleWords(job), value: JobWords.scheduleExpr(job), monoValue: true)
                if let target = job.ocSessionTarget, !target.isEmpty {
                    OCRow("Runs in", subtitle: "Main posts into the agent’s timeline. Isolated runs a dedicated agent turn.",
                          value: target.lowercased() == "main" ? "Main session" : "Isolated session")
                }
            }
        }
        OCSection("Delivery") {
            OCRows {
                if let mode = job.ocDeliveryMode, !mode.isEmpty { OCRow("Mode", value: deliveryModeWord(mode)) }
                OCRow("Channel", value: JobWords.humanDeliver(job.deliver ?? "", origin: job.origin, labels: JobDelivery.labels,
                                                             names: JobWords.knownChatNames(store.jobs)))
                    .accessibilityIdentifier("job.delivers")
                if let bestEffort = job.ocDeliveryBestEffort {
                    OCRow("Best effort delivery", subtitle: "Do not fail the task if delivery itself fails.", value: bestEffort ? "On" : "Off")
                }
            }
        }
    }

    /// The prompt (or script) in the code face, in an inset box under its name (jobs-2): six lines, then Show all.
    @ViewBuilder private var prompt: some View {
        let text = JobWords.jobDescription(job)
        if !text.isEmpty {
            let scriptOnly = JobWords.jobIsScriptOnly(job) && (job.prompt ?? "").isEmpty
            let long = text.count > 360 || text.split(separator: "\n", omittingEmptySubsequences: false).count > 6
            VStack(alignment: .leading, spacing: dp(8)) {
                Text(scriptOnly ? "Script" : "Prompt").font(OCLook.rowTitle).foregroundStyle(Color.hqLabel)
                OCCode(text, lineLimit: model.promptOpen ? nil : 6)
                    .accessibilityIdentifier("job.prompt")
                if long && !model.promptOpen {
                    Button("Show All") { Haptics.play(.selection); HQMotion.withAnimation(.snappy) { model.promptOpen = true } }
                        .ocButton(.ghost)
                }
            }
            .padding(.horizontal, dp(16))
            .padding(.vertical, dp(12))
        }
    }

    private var repeatWord: String {
        switch (job.ocScheduleKind ?? "").lowercased() {
        case "every", "interval": "Interval"
        case "at", "once": "Once"
        case "cron": "Cron"
        default: (job.ocScheduleKind ?? "").isEmpty ? "Cron" : (job.ocScheduleKind ?? "").capitalized
        }
    }

    private func deliveryModeWord(_ mode: String) -> String {
        switch mode.lowercased() {
        case "announce": "Announce summary"
        case "none": "None"
        case "webhook": "Webhook"
        default: mode.capitalized
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) { model.delete() } label: {
            Label("Delete Job", systemImage: "trash")
        }
        .ocButton(.danger, fullWidth: true)
        .disabled(model.isOpenClawReadOnly)
        .accessibilityIdentifier("job.delete")
    }

    // MARK: Run history tab

    private static let statuses: [(title: String, value: String)] = [
        ("All statuses", "all"), ("OK", "ok"), ("Error", "error"), ("Skipped", "skipped"),
    ]

    private var shownRuns: [CronRun] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var rows = model.runs.filter { run in
            let status = (run.ocStatus ?? "").lowercased()
            let tone = OpenClawRunWords.tone(status)
            if statusFilter == "ok", tone != .ok { return false }
            if statusFilter == "error", tone != .bad { return false }
            if statusFilter == "skipped", tone != .warn { return false }
            let delivered = (run.ocDeliveryStatus ?? "").lowercased() == "delivered"
            if deliveryFilter == "delivered", !delivered { return false }
            if deliveryFilter == "not", delivered { return false }
            guard !words.isEmpty else { return true }
            return (run.preview ?? "").lowercased().contains(words) || status.contains(words)
                || JobWords.cronRunLabel(run).title.lowercased().contains(words)
        }
        if !newestFirst { rows.reverse() }
        return rows
    }

    @ViewBuilder private var runHistory: some View {
        OCFieldGroup("Search runs", hint: JobWords.lastRunNote(job)) {
            OCSearchField("Summary, error, or task", text: $search)
                .accessibilityIdentifier("job.openclaw.runs.search")
            OCChipFlow {
                Menu {
                    Picker("Status", selection: $statusFilter) {
                        ForEach(Self.statuses, id: \.value) { Text($0.title).tag($0.value) }
                    }
                } label: {
                    OCMenuLabel(text: Self.statuses.first { $0.value == statusFilter }?.title ?? "All statuses")
                }
                Menu {
                    Picker("Delivery", selection: $deliveryFilter) {
                        Text("All delivery").tag("all")
                        Text("Delivered").tag("delivered")
                        Text("Not delivered").tag("not")
                    }
                } label: {
                    OCMenuLabel(text: deliveryFilter == "all" ? "All delivery" : (deliveryFilter == "delivered" ? "Delivered" : "Not delivered"))
                }
                Button { newestFirst.toggle() } label: {
                    OCMenuLabel(text: newestFirst ? "Newest first" : "Oldest first", systemImage: "arrow.up.arrow.down")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Changes the order")
            }
        }
        let rows = shownRuns
        if !model.runsLoaded {
            OCCard {
                HStack(spacing: dp(10)) {
                    ProgressView()
                    Text("Loading runs…").font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                }
            }
        } else if model.runs.isEmpty {
            OCCard {
                OCEmpty(model.runsFailed ? "Couldn’t load the run history."
                        : JobWords.lastRunNote(job) == nil ? "No saved runs yet" : "No output saved from its runs",
                        systemImage: "clock")
            }
        } else if rows.isEmpty {
            OCCard { OCEmpty("No runs match these filters.", systemImage: "line.3.horizontal.decrease.circle") }
        } else {
            OCRows {
                ForEach(rows) { run in
                    Button { model.open(run) } label: { OpenClawCronRunRow(jobName: nil, run: run) }
                        .ocPress()
                        .accessibilityIdentifier("job.run-row.\(run.id)")
                }
            }
        }
    }
}

/// The OpenClaw execution facts and HQ's rows for the job's scratchpad, the scheduler and Clone (jobs-2: the right
/// column on the Mac, under Delivery on a phone).
struct OpenClawJobExecution: View {
    let model: JobDetailModel
    let job: CronJob
    @State private var schedulerSummary: String?

    var body: some View {
        VStack(alignment: .leading, spacing: dp(16)) {
            if !facts.isEmpty {
                OCSection("OpenClaw execution") {
                    OCCard { OpenClawJobFacts(facts: facts) }
                }
            }
            actionRows
        }
        .task(id: job.id) { schedulerSummary = await model.openClawSchedulerSummary() }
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
                    Task { await model.cloneOpenClawJob() }
                } label: {
                    OCRow(model.cloning ? "Cloning…" : "Clone Job", leading: { OCRowIcon(systemName: "doc.on.doc") })
                }
                .ocPress()
                .disabled(model.cloning)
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
                            .font(Font.hq(.caption, weight: .semibold))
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

    let readOnly: Bool
    private(set) var saved: String?
    private(set) var recoveredDraft: String?
    var content = "" {
        didSet { if oldValue != content { noticeMessage = nil } }
    }
    var isDirty: Bool { saved.map { $0 != content } ?? false }
    var overLimit: Bool { maxBytes.map { content.utf8.count > $0 } ?? false }
    var revision: Int?
    var maxBytes: Int?
    var loading = false
    var saving = false
    var errorMessage: String?
    var noticeMessage: String?

    init(client: any GatewayClient, jobId: String, jobTitle: String, readOnly: Bool = false) {
        self.readOnly = readOnly
        self.client = client
        self.jobId = jobId
        self.jobTitle = jobTitle
    }

    func restoreDraft() {
        guard let recoveredDraft, !saving, !loading else { return }
        content = recoveredDraft
        self.recoveredDraft = nil
        errorMessage = nil
    }

    func load(preserveError: Bool = false) async {
        guard !loading, preserveError || !isDirty else { return }
        loading = true
        if !preserveError { errorMessage = nil }
        defer { loading = false }
        do {
            let res = try await client.openClawNativeRequest("cron.scratch.get", params: .object(["id": .string(jobId)]), timeout: .seconds(15))
            applyScratchResult(res)
            saved = content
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
        guard saved != nil, !saving, !loading, !readOnly, clear || !overLimit else { return }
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
                if isDirty { recoveredDraft = content }
                errorMessage = "The scratchpad changed elsewhere (\(reason)). Review the latest version before saving."
                await load(preserveError: true)
                return
            }
            // A successful acknowledgement can carry only a new revision.
            if res["scratch"] != nil || res["content"] != nil { applyScratchResult(res) }
            else { revision = res["currentRevision"]?.int ?? res["revision"]?.int }
            if clear { content = "" }
            saved = content
            recoveredDraft = nil
            noticeMessage = clear ? "Scratchpad cleared." : "Scratchpad saved."
        } catch {
            errorMessage = OpenClawErrors.message(for: error)
        }
    }
}

struct OpenClawCronScratchpadSheet: View {
    @Bindable var model: OpenClawCronScratchpadModel
    @Environment(\.dismiss) private var dismiss

    @State private var confirmClear = false
    @State private var confirmClose = false
    private var unsaved: Bool { model.isDirty || model.recoveredDraft != nil }

    var body: some View {
        NavigationStack {
            OCPage {
                if let err = model.errorMessage {
                    OCNotice(err, tone: .bad) {
                        if model.saved == nil {
                            Button("Try Again") { Task { await model.load() } }.ocButton(.outline).disabled(model.loading)
                        }
                    }
                }
                if model.recoveredDraft != nil {
                    OCNotice("Your unsaved draft is still available.", tone: .warn) {
                        Button("Restore Draft") { model.restoreDraft() }.ocButton(.outline)
                            .disabled(model.loading || model.saving || model.isDirty)
                    }
                }
                if let notice = model.noticeMessage { OCNotice(notice, tone: .ok) }
                OCSection(model.jobTitle, hint: hint) {
                    if model.loading {
                        MoreSkeleton(label: "Loading scratchpad…") { Task { await model.load() } }
                    } else if model.saved != nil {
                        if model.readOnly {
                            if model.content.isEmpty { OCCard { OCEmpty("No notes yet") } }
                            else { OCCard { Text(model.content).font(OCLook.mono).textSelection(.enabled) } }
                        } else {
                            editor
                        }
                    }
                }
            }
            .navigationTitle("Job Scratchpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { if unsaved { confirmClose = true } else { dismiss() } }
                        .disabled(model.saving)
                        .confirmationDialog("Discard unsaved notes?", isPresented: $confirmClose, titleVisibility: .visible) {
                            Button("Discard Changes", role: .destructive) { dismiss() }
                            Button("Keep Editing", role: .cancel) {}
                        }
                }
            }
            .interactiveDismissDisabled(unsaved || model.saving)
            .task { if model.saved == nil { await model.load() } }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: dp(12)) {
            TextEditor(text: $model.content)
                .font(OCLook.mono)
                .foregroundStyle(Color.hqLabel)
                .scrollContentBackground(.hidden)
                .padding(dp(8))
                .frame(minHeight: dp(240))
                .ocCardBack()
                .disabled(model.saving)
                .accessibilityLabel("Scratchpad")
                .accessibilityIdentifier("job.openclaw.scratchpad.text")
            if model.overLimit, let limit = model.maxBytes {
                OCNotice("Remove \((model.content.utf8.count - limit).formatted()) bytes to save.", tone: .warn)
            }
            OCChipFlow {
                Button("Save Scratchpad") { Task { await model.save() } }
                    .ocButton(.primary)
                    .disabled(!model.isDirty || model.overLimit)
                Button("Clear", role: .destructive) { confirmClear = true }
                    .ocButton(.danger)
                    .disabled(model.saved?.isEmpty == true && model.content.isEmpty)
                    .confirmationDialog("Clear the shared scratchpad for this job?", isPresented: $confirmClear, titleVisibility: .visible) {
                        Button("Clear Scratchpad", role: .destructive) { Task { await model.save(clear: true) } }
                        Button("Cancel", role: .cancel) {}
                    }
                if model.saving { ProgressView().accessibilityLabel("Saving scratchpad") }
            }
            .disabled(model.saving)
        }
    }

    private var hint: String {
        if model.readOnly { return "These notes are shared across runs. Your access is read-only." }
        var text = "These notes are shared across runs of this job."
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
    /// The job's name (All Runs); nil on the job's own page, where the run's date is the row's name.
    var jobName: String?
    var run: CronRun

    var body: some View {
        let label = JobWords.cronRunLabel(run)
        let facts = [run.ocModel, OpenClawRunWords.tokens(run)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        VStack(alignment: .leading, spacing: dp(6)) {
            HStack(alignment: .firstTextBaseline, spacing: dp(8)) {
                if let status = run.ocStatus, !status.isEmpty {
                    OCChip(OpenClawRunWords.chip(status), tone: OpenClawRunWords.tone(status))
                }
                Text(jobName ?? label.title)
                    .font(OCLook.rowTitle.weight(.medium))
                    .foregroundStyle(Color.hqLabel)
                    .lineLimit(1)
                Spacer(minLength: dp(4))
                if let dur = run.ocDurationMs {
                    Text(OpenClawRunWords.duration(dur)).font(OCLook.mono).foregroundStyle(Color.hqLabel2)
                }
            }
            if jobName != nil {
                Text(label.title).font(Font.hq(.caption)).foregroundStyle(Color.hqLabel2)
            } else if run.preview?.isEmpty != false, !label.detail.isEmpty {
                Text(label.detail).font(Font.hq(.footnote))
                    .foregroundStyle(label.detail.hasPrefix("Failed") ? Color.hqRed : Color.hqLabel2)
            }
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
