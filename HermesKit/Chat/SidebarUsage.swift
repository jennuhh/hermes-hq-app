// [sidebar-usage] Owner 2026-11-28: "make it so that usage bars can show up on the bottom" of the Mac's sidebar. What
// is left on each signed-in plan, cut down to what fits at the sidebar's foot: one clean entry per provider (rolling
// up multi-account pools into a combined average so duplicate accounts never crowd the sidebar or leak account names),
// crisp short provider names, normalized Session/Weekly labels, and zero-polling event-driven refresh intervals.

import Foundation

/// One provider at the sidebar's foot (rolls up multi-account credential pools into one clear summary).
nonisolated struct SidebarUsageRow: Hashable, Sendable, Identifiable {
    var id: String
    /// Crisp short provider name that never truncates on the sidebar or folded rail ("Claude", "Codex", "Nous").
    var title: String
    /// Number of signed-in logins rolled into this row (1 for a single login, 2+ for a credential pool).
    var accountCount: Int
    /// The bars drawn: the provider's tightest allowances, in order.
    var gauges: [UsageGauge]
    /// What a bar can't say ("Rate limited · back in 2h"), shown when there are no bars.
    var note: String?
    /// Every allowance of the provider, for tooltips and VoiceOver.
    var all: [UsageGauge]

    /// The allowance with the least left: the folded rail's ring.
    var tightest: UsageGauge? { all.min { $0.left < $1.left } }

    /// What stands inside the folded rail's ring: the tightest percentage left ("100%", "62%", "0%"), or "!" when
    /// rate-limited with no numeric gauge.
    var ringText: String {
        if let tightest { return SidebarUsage.figure(tightest) }
        return "!"
    }
}

nonisolated enum SidebarUsage {
    /// The most providers listed: the foot is a glance, the popover has the rest.
    static let maxRows = 3
    static let gaugesPerRow = 2

    /// How a bar is coloured, as on the page: under a tenth left warns in red, under a quarter in orange.
    nonisolated enum Level: Sendable { case fine, warning, low }

    static func level(_ gauge: UsageGauge) -> Level { gauge.low ? .low : gauge.warning ? .warning : .fine }

    /// Crisp canonical short provider name for compact UI chrome (never "ChatGPT or Codex Subscription" or
    /// "Anthropic OAuth: Required Extra Usage Credits…").
    static func providerName(slug: String, fallback: String) -> String {
        switch slug.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "openai-codex", "codex": return "Codex"
        case "anthropic", "claude", "claude-code": return "Claude"
        case "nous", "nous-portal": return "Nous"
        case "openrouter": return "OpenRouter"
        case "openai", "openai-api": return "OpenAI"
        case "gemini", "google", "vertex": return "Gemini"
        case "copilot", "github-copilot", "copilot-acp": return "Copilot"
        case "xai", "xai-oauth": return "Grok"
        case "minimax", "minimax-oauth", "minimax-cn": return "MiniMax"
        case "qwen-oauth", "alibaba": return "Qwen"
        case "kimi-coding", "kimi-coding-cn": return "Kimi"
        case "deepseek": return "DeepSeek"
        case "fireworks": return "Fireworks"
        case "ollama", "ollama-cloud": return "Ollama"
        case "bedrock": return "Bedrock"
        case "cursor": return "Cursor"
        default:
            var name = fallback.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = slug.trimmingCharacters(in: .whitespacesAndNewlines) }
            // Strip verbose gateway suffixes so even unknown providers stay concise.
            for suffix in [" Subscription", " Account", " Portal", " OAuth", " Plan"] {
                if name.lowercased().hasSuffix(suffix.lowercased()), name.count > suffix.count {
                    name = String(name.dropLast(suffix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return name
        }
    }

    /// Notes that are no news at a glance: the page says them, the foot leaves the plan out.
    static let quietNotes: Set<String> = [UsageLimitsModel.notReported, UsageLimitsModel.refilledNote, "Signed out"]

    /// The providers to draw, and how many more there are than fit.
    /// Multi-account credential pools for the same provider roll up into ONE clean entry showing combined remaining
    /// capacity across the pool, so duplicate accounts never crowd out other providers or leak account labels in
    /// screenshots. Clicking opens the popover with every individual login in full.
    static func rows(_ blocks: [UsageBlock]) -> (rows: [SidebarUsageRow], more: Int) {
        let kept = blocks.compactMap { block -> (block: UsageBlock, note: String?)? in
            let note = block.notes.first { !quietNotes.contains($0) }
            guard !block.gauges.isEmpty || note != nil else { return nil }
            return (block, note)
        }
        var order: [String] = []
        var grouped: [String: [(block: UsageBlock, note: String?)]] = [:]
        for item in kept {
            let key = item.block.provider.isEmpty ? item.block.id : item.block.provider
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(item)
        }
        let all = order.compactMap { key -> SidebarUsageRow? in
            guard let items = grouped[key], let first = items.first else { return nil }
            let name = providerName(slug: first.block.provider, fallback: first.block.title)
            if items.count == 1 {
                let b = first.block
                return SidebarUsageRow(id: b.provider.isEmpty ? b.id : b.provider, title: name, accountCount: 1,
                                       gauges: tightest(b.gauges), note: first.note, all: b.gauges)
            }
            return rolledUpPool(id: key, title: name, items: items)
        }
        let ordered = all.filter { !$0.gauges.isEmpty } + all.filter { $0.gauges.isEmpty }
        return (Array(ordered.prefix(maxRows)), max(0, ordered.count - maxRows))
    }

    /// Combines multiple pooled logins of one provider into a single clear summary:
    /// averages remaining % per normalized window across all logins (counting exhausted/rate-limited logins with no
    /// windows as 0% so the combined bar reflects true remaining pool capacity).
    private static func rolledUpPool(id: String, title: String, items: [(block: UsageBlock, note: String?)]) -> SidebarUsageRow {
        var windowOrder: [String] = []
        var sums: [String: Double] = [:]
        var counts: [String: Int] = [:]
        var resets: [String: Date] = [:]
        var resetText: [String: String] = [:]
        var exhaustedWithoutWindows = 0

        for item in items {
            if item.block.gauges.isEmpty {
                exhaustedWithoutWindows += 1
                continue
            }
            var seenInBlock: Set<String> = []
            for g in item.block.gauges {
                let label = shortTitle(g)
                guard seenInBlock.insert(label).inserted else { continue }
                if sums[label] == nil { windowOrder.append(label) }
                sums[label, default: 0] += max(0, min(1, g.left))
                counts[label, default: 0] += 1
                if let at = g.resetsAt {
                    if let current = resets[label] {
                        if at < current { resets[label] = at; resetText[label] = g.reset }
                    } else {
                        resets[label] = at; resetText[label] = g.reset
                    }
                }
            }
        }

        let gauges: [UsageGauge] = windowOrder.enumerated().map { idx, label in
            let totalAccounts = (counts[label] ?? 0) + exhaustedWithoutWindows
            let avg = totalAccounts > 0 ? (sums[label] ?? 0) / Double(totalAccounts) : 0
            return UsageGauge(id: "\(id).pool.\(idx)", title: label, left: avg,
                              reset: resetText[label], resetsAt: resets[label])
        }
        let note = gauges.isEmpty ? items.compactMap(\.note).first : nil
        return SidebarUsageRow(id: id, title: title, accountCount: items.count,
                               gauges: tightest(gauges), note: note, all: gauges)
    }

    /// The `gaugesPerRow` allowances with the least left, kept in the plan's order (the session before the week).
    static func tightest(_ gauges: [UsageGauge]) -> [UsageGauge] {
        guard gauges.count > gaugesPerRow else { return gauges }
        let kept = Set(gauges.enumerated().sorted { ($0.element.left, $0.offset) < ($1.element.left, $1.offset) }
            .prefix(gaugesPerRow).map(\.offset))
        return gauges.enumerated().filter { kept.contains($0.offset) }.map(\.element)
    }

    /// Normalized allowance name so every provider matches cleanly ("Current session" / "Session" → "Session",
    /// "Current week" / "This Week" / "Week" / "Weekly" → "Weekly", "This Month" / "Month" / "Monthly" → "Monthly").
    static func shortTitle(_ gauge: UsageGauge) -> String {
        shortTitle(gauge.title)
    }

    static func shortTitle(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for lead in ["Current ", "This "] where name.lowercased().hasPrefix(lead.lowercased()) {
            name = String(name.dropFirst(lead.count))
        }
        switch name.lowercased() {
        case "session", "5-hour", "5 hour", "5h": return "Session"
        case "week", "weekly": return "Weekly"
        case "month", "monthly": return "Monthly"
        case "day", "today": return "Today"
        case "daily": return "Daily"
        default: return name.prefix(1).uppercased() + name.dropFirst()
        }
    }

    /// "62%": what is left, as the bar's own figure.
    static func figure(_ gauge: UsageGauge) -> String { UsageLimitsModel.percent(gauge.left) }

    /// Under the pointer: the provider and every allowance in full ("Session: 62% left · resets in 2h 14m").
    static func tip(_ row: SidebarUsageRow) -> String {
        let head = row.accountCount > 1 ? "\(row.title) (\(row.accountCount) accounts)" : row.title
        var lines = [head]
        lines += row.all.map { "\(shortTitle($0)): \($0.detail)" }
        if let note = row.note { lines.append(note) }
        if row.accountCount > 1 { lines.append("Click for per-account details") }
        return lines.joined(separator: "\n")
    }

    /// What VoiceOver reads for a plan: "Claude. Session, 62% left, resets in 2h 14m. Weekly, 24% left."
    static func spoken(_ row: SidebarUsageRow) -> String {
        let head = row.accountCount > 1 ? "\(row.title), \(row.accountCount) accounts" : row.title
        var parts = [head]
        parts += row.all.map { [shortTitle($0), $0.leftText, $0.reset].compactMap { $0 }.joined(separator: ", ") }
        if let note = row.note { parts.append(note) }
        return parts.joined(separator: ". ")
    }

    /// Event-driven freshness intervals (zero blind periodic polling):
    /// - `foregroundStaleAfter`: returning to the app catches CLI/mobile usage without firing on quick Alt-Tabs.
    /// - `afterTurnMinimum`: matches Hermes gateway's own 120s usage cache TTL after a chat turn completes.
    /// - `afterTurnDelay`: brief settle pause after `message.complete` so the gateway's post-turn fetch lands first.
    /// - `clickMinimum`: clicking the block refreshes if at least a minute old (popover Refresh always asks).
    static let foregroundStaleAfter: TimeInterval = 300
    static let afterTurnMinimum: TimeInterval = 120
    static let afterTurnDelay: TimeInterval = 3
    static let clickMinimum: TimeInterval = 60

    static func due(last: Date?, now: Date, every: TimeInterval) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= every
    }

    /// Soonest upcoming reset date across all active gauges, so the store can schedule a single exact wake instead
    /// of a repeating timer.
    static func nextReset(in blocks: [UsageBlock], now: Date) -> Date? {
        blocks.flatMap(\.gauges).compactMap(\.resetsAt).filter { $0 > now }.min()
    }

    /// Normalized profile cache key (`""` for default).
    static func normalizeProfile(_ value: String?) -> String {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty || trimmed == "default" ? "" : trimmed
    }

    /// True when `row` carries populated allowance data (plan gauges, single-account windows, or at least one pool
    /// account with windows).
    static func hasReportedUsage(_ row: ModelProviderRow) -> Bool {
        guard row.authenticated != false else { return false }
        if let plan = row.plan, !plan.gauges.isEmpty { return true }
        if let accounts = row.usage?.accounts, !accounts.isEmpty {
            return accounts.contains { !$0.windows.isEmpty }
        }
        return !(row.usage?.windows.isEmpty ?? true)
    }

    /// True when a signed-in provider in a catalog has models, yet no populated allowance windows/plan yet (the
    /// gateway's per-profile `account_usage_cache` is cold or >15 min stale and refreshing in the background).
    /// An account-wide live rate limit is never treated as pending (the live cooldown note is more truthful than
    /// carrying forward an older percentage bar).
    static func hasPendingUsage(_ row: ModelProviderRow) -> Bool {
        guard row.authenticated != false, !row.models.isEmpty else { return false }
        if row.limit?.account == true { return false }
        if row.plan != nil { return false }
        if let accounts = row.usage?.accounts, !accounts.isEmpty {
            return accounts.contains { $0.state == .unknown && $0.windows.isEmpty }
        }
        return row.usage?.windows.isEmpty ?? true
    }

    /// True when `incoming` leaves at least one still-signed-in provider without usage that `known` previously showed
    /// with usage (e.g., a cold `model.options` read where Nous is already populated while Codex is still warming).
    static func hasMissingKnownProvider(in incoming: ModelOptions, comparedTo known: ModelOptions?) -> Bool {
        guard let known else { return false }
        let knownSlugs = Set(known.providers.filter(hasReportedUsage).map(\.slug))
        guard !knownSlugs.isEmpty else { return false }
        return incoming.providers.contains { knownSlugs.contains($0.slug) && hasPendingUsage($0) }
    }

    /// Carries forward previously known allowance gauges for providers that are STILL signed in on `incoming` yet
    /// temporarily lack usage windows while the gateway's background fetch runs:
    /// - `sameProfile`: this bot's own last settled snapshot — preserved whenever the provider is still signed in and
    ///   came back without windows (protects against gateway's 15-min cache expiry or transient upstream hiccups).
    /// - `displayed`: what the sidebar is currently drawing (e.g. the previous bot's snapshot) — ONLY carried forward
    ///   while `isProvisional` is true (between `first` and the follow-up `again` read), so switching to a cold bot
    ///   never drops Codex for a few seconds and shifts the layout, while still settling honestly if that bot never
    ///   reports usage after the follow-up.
    static func stabilized(
        incoming: ModelOptions,
        sameProfile: ModelOptions?,
        displayed: ModelOptions?,
        isProvisional: Bool
    ) -> ModelOptions {
        var result = incoming
        for index in result.providers.indices {
            var row = result.providers[index]
            guard hasPendingUsage(row) else { continue }
            let own = sameProfile?.providers.first { $0.slug == row.slug && hasReportedUsage($0) }
            let cross = isProvisional ? displayed?.providers.first { $0.slug == row.slug && hasReportedUsage($0) } : nil
            guard let fallback = own ?? cross else { continue }

            if var usage = row.usage, var accounts = usage.accounts, !accounts.isEmpty {
                if let prevAccounts = fallback.usage?.accounts {
                    let byId = Dictionary(prevAccounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    for i in accounts.indices where accounts[i].state == .unknown && accounts[i].windows.isEmpty {
                        if let prev = byId[accounts[i].id], !prev.windows.isEmpty {
                            var updated = prev
                            if !accounts[i].label.isEmpty { updated.label = accounts[i].label }
                            accounts[i] = updated
                        }
                    }
                }
                if accounts.contains(where: { !$0.windows.isEmpty }) {
                    usage.accounts = accounts
                    row.usage = usage
                } else if isProvisional {
                    if let plan = fallback.plan, !plan.gauges.isEmpty { row.plan = plan }
                    if let prevUsage = fallback.usage { row.usage = prevUsage }
                }
            } else {
                if let plan = fallback.plan, !plan.gauges.isEmpty {
                    row.plan = plan
                    if let usage = fallback.usage { row.usage = usage }
                } else if let usage = fallback.usage {
                    row.usage = usage
                }
            }
            result.providers[index] = row
        }
        return result
    }
}

/// Platform-agnostic state machine backing `SidebarUsageStore` on Mac Catalyst so profile switching, caching,
/// `ModelCatalogCache` piggybacking, and gateway warm-up retries are directly testable in `HermesHQNativeTests`.
@MainActor
final class SidebarUsageEngine {
    enum RefreshReason: Sendable {
        case initial
        case foreground
        case afterTurn
        case click
        case manual
    }

    private struct ProfileSnapshot {
        var options: ModelOptions
        var askedAt: Date
        var updatedAt: Date
    }

    var now: () -> Date = { Date() }
    var sleep: (Duration) async -> Void = { duration in try? await Task.sleep(for: duration) }
    var followUpDelay: Duration = .seconds(4)
    var afterTurnDelay: Duration = .seconds(SidebarUsage.afterTurnDelay)
    var isShown: () -> Bool = { true }
    var isAppActive: () -> Bool = { true }
    var currentAccount: () -> String? = { nil }
    var cachedCatalog: (_ account: String, _ normalizedProfile: String) -> ModelOptions? = { _, _ in nil }
    /// Dynamic gateway fetcher provider (returns `nil` while signed out). Defaults to `fetchCatalog`.
    var fetcher: (() -> ((_ profile: String?) async throws -> ModelOptions)?)?
    var fetchCatalog: ((_ profile: String?) async throws -> ModelOptions)?
    var onChange: () -> Void = {}
    var onLog: (String) -> Void = { _ in }

    private func activeFetcher() -> ((_ profile: String?) async throws -> ModelOptions)? {
        if let fetcher { return fetcher() }
        return fetchCatalog
    }

    private var options: ModelOptions?
    private var account: String?
    private(set) var activeProfile: String?
    private var lastAsked: Date?
    /// Settled snapshots per normalized profile (`""` for default). Provisional cold reads never overwrite this cache.
    private var cacheByProfile: [String: ProfileSnapshot] = [:]
    private var visible = true
    private var reading: Task<Void, Never>?
    private var pendingTurnRefresh: Task<Void, Never>?
    private var resetTask: Task<Void, Never>?
    private var generation = 0
    private(set) var blocks: [UsageBlock] = []
    private(set) var updatedAt: Date?
    private(set) var isRefreshing = false

    var rows: (rows: [SidebarUsageRow], more: Int) { SidebarUsage.rows(blocks) }
    var profileKey: String { SidebarUsage.normalizeProfile(activeProfile) }

    func waitForIdle() async {
        await reading?.value
    }

    @discardableResult
    private func syncAccount() -> String? {
        let id = currentAccount()
        if id != account {
            let hadPrevious = account != nil
            account = id
            if hadPrevious || id == nil {
                forget()
            }
        }
        return id
    }

    func setVisible(_ isVisible: Bool) {
        guard isVisible != visible else { return }
        visible = isVisible
        if isVisible {
            refresh(reason: .foreground)
        } else {
            pendingTurnRefresh?.cancel()
            pendingTurnRefresh = nil
        }
    }

    func setProfile(_ profile: String?) {
        let nextKey = SidebarUsage.normalizeProfile(profile)
        guard nextKey != profileKey else { return }
        _ = syncAccount()
        activeProfile = nextKey.isEmpty ? nil : nextKey
        pendingTurnRefresh?.cancel()
        pendingTurnRefresh = nil
        reading?.cancel()
        reading = nil
        isRefreshing = false
        generation += 1

        // 1. Reuse our settled in-memory snapshot for this profile if we already loaded it.
        if let snap = cacheByProfile[nextKey] {
            options = snap.options
            lastAsked = snap.askedAt
            updatedAt = snap.updatedAt
            show(snap.options)
            scheduleNextReset()
            refresh(reason: .foreground)
            return
        }

        // 2. Otherwise piggyback on ModelCatalogCache if a chat under this bot already read a complete `model.options`.
        if let acc = account, let cached = cachedCatalog(acc, nextKey) {
            let complete = adoptExternalCatalog(cached, forProfile: nextKey, scheduleFollowUpIfIncomplete: false)
            if complete { return }
            // Incomplete cached copy (e.g. Nous present, Codex still cold): we kept Codex stabilized on screen;
            // still refresh immediately because this cache entry may predate any active gateway warm-up.
        }

        // 3. First time seeing this profile (or incomplete external cache): load once while keeping current bars stable.
        lastAsked = nil
        refresh(reason: .initial)
    }

    func catalogStored(account acc: String?, profile prof: String?, loaded: ModelOptions) {
        guard isShown(), let acc else { return }
        let current = syncAccount()
        guard acc == current else { return }
        let normalized = SidebarUsage.normalizeProfile(prof)
        _ = adoptExternalCatalog(loaded, forProfile: normalized, scheduleFollowUpIfIncomplete: true)
    }

    /// Applies an externally-fetched catalog (`ModelCatalogCache.didStore` or sibling lookup).
    /// Returns `true` when the catalog settled cleanly (no follow-up read needed).
    @discardableResult
    private func adoptExternalCatalog(
        _ loaded: ModelOptions,
        forProfile key: String,
        scheduleFollowUpIfIncomplete: Bool
    ) -> Bool {
        let ts = now()
        let existingOwn = cacheByProfile[key]?.options
        let isActive = key == profileKey
        let displayed = isActive ? options : nil
        let missingKnown = SidebarUsage.hasMissingKnownProvider(in: loaded, comparedTo: existingOwn ?? displayed)
        let needsFollowUp = missingKnown || (existingOwn == nil && UsageLimitsModel.worthAskingAgain(loaded))

        let merged = SidebarUsage.stabilized(
            incoming: loaded,
            sameProfile: existingOwn,
            displayed: displayed,
            isProvisional: needsFollowUp
        )

        if !needsFollowUp {
            cacheByProfile[key] = ProfileSnapshot(options: merged, askedAt: ts, updatedAt: ts)
        }

        guard isActive else { return !needsFollowUp }
        options = merged
        if !needsFollowUp {
            lastAsked = ts
            updatedAt = ts
        } else if updatedAt == nil {
            updatedAt = ts
        }
        show(merged)
        scheduleNextReset()

        if scheduleFollowUpIfIncomplete, needsFollowUp, reading == nil {
            startFollowUpOnly(forProfile: key)
        }
        return !needsFollowUp
    }

    func turnCompleted(account acc: String?, profile prof: String?) {
        guard isShown(), visible else { return }
        guard acc == nil || acc == currentAccount() else { return }
        guard isAppActive() else { return }
        if let prof, SidebarUsage.normalizeProfile(prof) != profileKey { return }
        pendingTurnRefresh?.cancel()
        pendingTurnRefresh = Task { [weak self] in
            guard let self else { return }
            await self.sleep(self.afterTurnDelay)
            guard !Task.isCancelled else { return }
            self.pendingTurnRefresh = nil
            self.refresh(reason: .afterTurn)
        }
    }

    func refresh(reason: RefreshReason = .foreground) {
        guard isShown() else { return }
        if !visible, reason != .click, reason != .manual { return }
        guard let fetch = activeFetcher() else { forget(); return }
        let id = syncAccount()
        if reason != .manual, reason != .afterTurn, lastAsked == nil, let id,
           let cached = cachedCatalog(id, profileKey) {
            if adoptExternalCatalog(cached, forProfile: profileKey, scheduleFollowUpIfIncomplete: false) {
                return
            }
        }
        guard reading == nil else { return }
        let ts = now()
        let interval: TimeInterval = switch reason {
        case .initial: SidebarUsage.foregroundStaleAfter
        case .foreground: SidebarUsage.foregroundStaleAfter
        case .afterTurn: SidebarUsage.afterTurnMinimum
        case .click: SidebarUsage.clickMinimum
        case .manual: 0
        }
        if interval > 0, !SidebarUsage.due(last: lastAsked, now: ts, every: interval) { return }
        lastAsked = ts
        generation += 1
        let mine = generation
        let targetProfile = activeProfile
        let targetKey = profileKey
        isRefreshing = true
        onChange()
        reading = Task { [weak self] in
            defer {
                if let self, self.generation == mine {
                    self.reading = nil
                    if self.isRefreshing {
                        self.isRefreshing = false
                        self.onChange()
                    }
                }
            }
            let first: ModelOptions
            do { first = try await fetch(targetProfile) } catch {
                self?.onLog("sidebar usage: the catalog read failed (\(error))")
                return
            }
            guard !Task.isCancelled, let self, self.generation == mine else { return }
            let worthRetry = UsageLimitsModel.worthAskingAgain(first)
            self.heard(first, forProfile: targetKey, read: mine, settled: !worthRetry)
            guard worthRetry else { return }
            await self.sleep(self.followUpDelay)
            guard !Task.isCancelled, self.generation == mine else { return }
            guard let again = try? await fetch(targetProfile) else { return }
            guard !Task.isCancelled, self.generation == mine else { return }
            self.heard(again, forProfile: targetKey, read: mine, settled: true)
        }
    }

    /// Waits one follow-up interval after an external `model.options` read already kicked off the gateway's
    /// background usage fetch, then reads once to settle any providers that were still warming.
    private func startFollowUpOnly(forProfile targetKey: String) {
        guard isShown(), visible, let fetch = activeFetcher(), reading == nil else { return }
        generation += 1
        let mine = generation
        let targetProfile = activeProfile
        isRefreshing = true
        onChange()
        reading = Task { [weak self] in
            defer {
                if let self, self.generation == mine {
                    self.reading = nil
                    if self.isRefreshing {
                        self.isRefreshing = false
                        self.onChange()
                    }
                }
            }
            guard let self else { return }
            await self.sleep(self.followUpDelay)
            guard !Task.isCancelled, self.generation == mine else { return }
            guard let again = try? await fetch(targetProfile) else { return }
            guard !Task.isCancelled, self.generation == mine else { return }
            self.heard(again, forProfile: targetKey, read: mine, settled: true)
        }
    }

    private func scheduleNextReset() {
        resetTask?.cancel()
        resetTask = nil
        let ts = now()
        guard isShown(), let next = SidebarUsage.nextReset(in: blocks, now: ts) else { return }
        let delay = max(2, next.timeIntervalSince(ts) + 2)
        guard delay <= 86_400 else { return }
        resetTask = Task { [weak self] in
            guard let self else { return }
            await self.sleep(.seconds(delay))
            guard !Task.isCancelled else { return }
            self.resetTask = nil
            if let options = self.options { self.show(options) }
            self.scheduleNextReset()
            if self.visible, self.isAppActive() {
                self.refresh(reason: .click)
            }
        }
    }

    private func heard(_ incoming: ModelOptions, forProfile key: String, read: Int, settled: Bool) {
        guard read == generation else { return }
        let ts = now()
        let existingOwn = cacheByProfile[key]?.options
        let merged = SidebarUsage.stabilized(
            incoming: incoming,
            sameProfile: existingOwn,
            displayed: settled ? nil : options,
            isProvisional: !settled
        )
        if settled {
            cacheByProfile[key] = ProfileSnapshot(options: merged, askedAt: ts, updatedAt: ts)
            lastAsked = ts
            isRefreshing = false
        }
        options = merged
        updatedAt = ts
        show(merged)
        scheduleNextReset()
        let signedIn = merged.providers.filter { $0.authenticated != false }.count
        onLog("sidebar usage: \(signedIn) signed-in providers, \(blocks.count) report a plan, \(rows.rows.count) at the foot")
    }

    private func show(_ options: ModelOptions) {
        let next = UsageLimitsModel.blocks(options, currentProvider: "", now: now())
        let changed = next != blocks
        blocks = next
        if changed || isRefreshing == false { onChange() }
    }

    func forget() {
        generation += 1
        reading?.cancel()
        reading = nil
        pendingTurnRefresh?.cancel()
        pendingTurnRefresh = nil
        resetTask?.cancel()
        resetTask = nil
        options = nil
        cacheByProfile = [:]
        lastAsked = nil
        updatedAt = nil
        isRefreshing = false
        guard !blocks.isEmpty else { return }
        blocks = []
        onChange()
    }
}
