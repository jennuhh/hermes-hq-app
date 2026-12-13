// [jobs-badge] The Jobs tab's count: the jobs under Needs Attention (a failed last run, an overdue run or the error
// state; `JobWords.section`). A paused job never counts: its own section wins over a failure from an older run. Settings
// › Appearance › Tabs › Jobs Badge chooses when the count clears: when the jobs are fixed, or once the Jobs list has
// been seen (a job that needs attention again, for a new reason, counts again).

import CryptoKit
import Foundation

/// The specific run shown when a dismissal action was offered. A menu can outlive a list refresh.
nonisolated struct JobFailure: Hashable, Sendable {
    let key: String
    let run: String

    init(_ job: CronJob) {
        key = job.key
        if let last = job.lastRunAt?.pgTrim, !last.isEmpty {
            run = last
        } else if let claim = job.latestRunClaimedAt?.pgTrim, !claim.isEmpty {
            run = "claim " + claim
        } else {
            // Older gateways can omit both timestamps. Never copy the error text into preferences.
            let evidence = [job.nextRunAt, job.lastStatus, job.lastError].map { $0 ?? "" }.joined(separator: "\0")
            run = "unstamped " + Data(SHA256.hash(data: Data(evidence.utf8))).base64EncodedString()
        }
    }
}

/// The list, its badge and Quick Actions share this view of a job. History keeps the gateway's actual result.
nonisolated struct JobAttention: Sendable {
    let state: String
    let failure: JobFailure?
    let dismissed: Bool
    let overdue: TimeInterval?

    init(_ job: CronJob, now: Date, dismissedFailures: [String: String] = [:]) {
        state = JobWords.jobState(job)
        failure = (state == "scheduled" || state == "enabled") && JobWords.hasFailedResult(job) ? JobFailure(job) : nil
        dismissed = failure.map { dismissedFailures[$0.key] == $0.run } ?? false
        overdue = JobWords.nextRunOverdue(job, now: now)
    }

    var failed: Bool { failure != nil && !dismissed }
    var section: JobWords.Section { JobWords.jobSection(state: state, overdue: overdue, failed: failed) }
}

/// When the Jobs tab's count clears.
nonisolated enum JobsBadgeClear: String, CaseIterable, Identifiable, Sendable {
    /// While a job needs attention it counts: the count goes when the job runs fine, is paused, edited or deleted.
    case whenFixed
    /// A job counts until the Jobs list has shown it; a new failure or a new overdue run counts again.
    case whenSeen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .whenFixed: "When Fixed"
        case .whenSeen: "When Seen"
        }
    }
}

nonisolated enum JobsBadge {
    /// Where an account's seen marks are kept on this device (gone at sign-out with the page's other choices).
    static func seenKey(_ account: GatewayAccount) -> String { "pages.jobsBadge.seen.\(account.id)" }
    static func dismissedKey(_ account: GatewayAccount) -> String { "pages.jobs.dismissedFailures.\(account.id)" }

    /// At most this many seen marks are kept per account; the oldest go first.
    static let seenLimit = 500

    /// What a job needs attention for, as one string, or nil when it doesn't: its key, its state, the run that failed
    /// and the run that is overdue. A later failure or a new overdue run reads differently, so "When Seen" counts it again.
    static func mark(_ job: CronJob, now: Date, dismissedFailures: [String: String] = [:]) -> String? {
        let attention = JobAttention(job, now: now, dismissedFailures: dismissedFailures)
        guard attention.section == .needsAttention else { return nil }
        var parts = [job.key, attention.state]
        // Dismissing a failure on an already overdue job doesn't make the same overdue run unseen.
        if let failure = attention.failure { parts.append("failed " + failure.run) }
        if attention.overdue != nil { parts.append("overdue " + (job.nextRunAt ?? "")) }
        return parts.joined(separator: "|")
    }

    static func marks(_ jobs: [CronJob], now: Date, dismissedFailures: [String: String] = [:]) -> Set<String> {
        Set(jobs.compactMap { mark($0, now: now, dismissedFailures: dismissedFailures) })
    }

    /// The tab's count: every job under Needs Attention, or with "When Seen" those the list hasn't shown yet.
    static func count(_ jobs: [CronJob], now: Date, clear: JobsBadgeClear, seen: Set<String>,
                      dismissedFailures: [String: String] = [:]) -> Int {
        let marks = jobs.compactMap { mark($0, now: now, dismissedFailures: dismissedFailures) }
        return clear == .whenSeen ? marks.count(where: { !seen.contains($0) }) : marks.count
    }

    /// The next moment a job turns overdue with no read to say so (its next run plus the grace), or nil: the count is
    /// asked again then.
    static func nextChange(_ jobs: [CronJob], now: Date, dismissedFailures: [String: String] = [:]) -> Date? {
        jobs.compactMap { job -> Date? in
            let attention = JobAttention(job, now: now, dismissedFailures: dismissedFailures)
            guard attention.section == .scheduled || attention.section == .running,
                  let next = PagesDate.parse(job.nextRunAt) else { return nil }
            // `nextRunOverdue` says overdue only past the grace: a second after it.
            let at = next.addingTimeInterval(JobWords.overdueGrace + 1)
            return at > now ? at : nil
        }.min()
    }
}
