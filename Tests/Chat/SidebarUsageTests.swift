import Foundation
import Testing
@testable import HermesHQNative

/// [sidebar-usage] Owner 2026-11-28: "make it so that usage bars can show up on the bottom" of the Mac's sidebar. What
/// the foot lists (`SidebarUsage`): one clean entry per provider (rolling up pooled logins), crisp short provider names,
/// normalized labels, clear ring text, and event-driven refresh gating.
@Suite struct SidebarUsageTests {
    private func gauge(_ title: String, _ left: Double, reset: String? = nil, resetsAt: Date? = nil) -> UsageGauge {
        UsageGauge(id: title, title: title, left: left, reset: reset, resetsAt: resetsAt)
    }

    private func block(_ id: String, provider: String? = nil, title: String? = nil, account: String? = nil, gauges: [UsageGauge] = [], notes: [String] = []) -> UsageBlock {
        UsageBlock(id: id, provider: provider ?? id, title: title ?? id.capitalized, account: account, current: false, gauges: gauges, notes: notes)
    }

    @Test func aPlanWithBarsComesBeforeOneWithOnlyANote() {
        let listed = SidebarUsage.rows([
            block("gamma", notes: ["Rate limited · back in 2h"]),
            block("alpha", gauges: [gauge("Session", 0.6)]),
            block("beta", gauges: [gauge("Weekly", 0.3)]),
        ])
        #expect(listed.rows.map(\.id) == ["alpha", "beta", "gamma"])
        #expect(listed.more == 0)
        #expect(listed.rows[2].note == "Rate limited · back in 2h")
        #expect(listed.rows[2].gauges.isEmpty)
        #expect(listed.rows[2].ringText == "!")
    }

    @Test func aPlanWithNothingToSayIsLeftOut() {
        let listed = SidebarUsage.rows([block("alpha"), block("beta", gauges: [gauge("Session", 0.5)])])
        #expect(listed.rows.map(\.id) == ["beta"])
    }

    @Test func aLoginWithNoNewsIsLeftOut() {
        let listed = SidebarUsage.rows([
            block("alpha", notes: [UsageLimitsModel.notReported]),
            block("beta", notes: ["Signed out"]),
            block("gamma", notes: [UsageLimitsModel.refilledNote]),
            block("delta", notes: [UsageLimitsModel.notReported, "Used up · resets in 2h"]),
        ])
        #expect(listed.rows.map(\.id) == ["delta"])
        #expect(listed.rows.first?.note == "Used up · resets in 2h")
    }

    @Test func noMoreThanThreePlansAndTheRestAreCounted() {
        let blocks = (1...5).map { block("plan\($0)", gauges: [gauge("Session", 0.5)]) }
        let listed = SidebarUsage.rows(blocks)
        #expect(listed.rows.map(\.id) == ["plan1", "plan2", "plan3"])
        #expect(listed.more == 2)
    }

    @Test func nothingReportedIsNothingListed() {
        let listed = SidebarUsage.rows([])
        #expect(listed.rows.isEmpty)
        #expect(listed.more == 0)
    }

    @Test func verboseGatewayProviderNamesBecomeCrispShortNames() {
        #expect(SidebarUsage.providerName(slug: "openai-codex", fallback: "ChatGPT or Codex Subscription") == "Codex")
        #expect(SidebarUsage.providerName(slug: "anthropic", fallback: "Anthropic Account") == "Claude")
        #expect(SidebarUsage.providerName(slug: "claude-code", fallback: "Anthropic OAuth: Required Extra Usage Credits") == "Claude")
        #expect(SidebarUsage.providerName(slug: "nous", fallback: "Nous Portal") == "Nous")
        #expect(SidebarUsage.providerName(slug: "openrouter", fallback: "OpenRouter") == "OpenRouter")
        #expect(SidebarUsage.providerName(slug: "custom-acme", fallback: "Acme Subscription") == "Acme")
    }

    @Test func pooledAccountsRollUpIntoOneCleanProviderRow() throws {
        let listed = SidebarUsage.rows([
            block("openai-codex.1", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: "alice@acme.com",
                  gauges: [gauge("Session", 0.0), gauge("Weekly", 0.30)]),
            block("openai-codex.2", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: "Personal",
                  gauges: [gauge("Session", 1.0), gauge("Weekly", 0.90)]),
            block("anthropic", provider: "anthropic", title: "Anthropic Account", account: nil,
                  gauges: [gauge("Current session", 1.0), gauge("Current week", 0.80)]),
        ])
        #expect(listed.rows.count == 2)
        #expect(listed.rows.map(\.title) == ["Codex", "Claude"])
        let codex = try #require(listed.rows.first)
        #expect(codex.accountCount == 2)
        #expect(codex.gauges.map(SidebarUsage.shortTitle) == ["Session", "Weekly"])
        #expect(codex.gauges.map(SidebarUsage.figure) == ["50%", "60%"])
        #expect(codex.ringText == "50%")
        #expect(!SidebarUsage.tip(codex).contains("alice@acme.com"))
        #expect(SidebarUsage.tip(codex).contains("Codex (2 accounts)"))
    }

    @Test func pooledAccountExhaustedWithoutWindowsCountsAsZero() throws {
        let listed = SidebarUsage.rows([
            block("openai-codex.1", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: "Account 1",
                  gauges: [], notes: ["Used up · resets in 2h"]),
            block("openai-codex.2", provider: "openai-codex", title: "ChatGPT or Codex Subscription", account: "Account 2",
                  gauges: [gauge("Session", 1.0)]),
        ])
        let codex = try #require(listed.rows.first)
        #expect(codex.accountCount == 2)
        #expect(codex.ringText == "50%")
    }

    @Test func theTightestTwoAllowancesKeepThePlansOrder() {
        let all = [gauge("Session", 0.9), gauge("Weekly", 0.2), gauge("Opus week", 0.5)]
        #expect(SidebarUsage.tightest(all).map(\.title) == ["Weekly", "Opus week"])
        // Two or fewer: as they are.
        #expect(SidebarUsage.tightest(Array(all.prefix(2))).map(\.title) == ["Session", "Weekly"])
        // A tie keeps the earlier one.
        let tied = [gauge("A", 0.5), gauge("B", 0.5), gauge("C", 0.5)]
        #expect(SidebarUsage.tightest(tied).map(\.title) == ["A", "B"])
    }

    @Test func theRowKeepsEveryAllowanceForThePointersNote() {
        let all = [gauge("Current session", 0.9), gauge("Current week", 0.2, reset: "resets in 3d"), gauge("Opus week", 0.5)]
        let row = SidebarUsage.rows([block("claude", provider: "anthropic", title: "Anthropic Account", gauges: all)]).rows[0]
        #expect(row.gauges.count == 2)
        #expect(row.all.count == 3)
        #expect(row.tightest?.title == "Current week")
        #expect(row.ringText == "20%")
        #expect(SidebarUsage.tip(row) == "Claude\nSession: 90% left\nWeekly: 20% left · resets in 3d\nOpus week: 50% left")
        #expect(SidebarUsage.spoken(row) == "Claude. Session, 90% left. Weekly, 20% left, resets in 3d. Opus week, 50% left")
    }

    @Test func providerWindowNamesMatchAcrossClaudeCodexAndNous() {
        #expect(SidebarUsage.shortTitle(gauge("Current session", 1)) == "Session")
        #expect(SidebarUsage.shortTitle(gauge("Session", 1)) == "Session")
        #expect(SidebarUsage.shortTitle(gauge("5-hour", 1)) == "Session")
        #expect(SidebarUsage.shortTitle(gauge("Current week", 1)) == "Weekly")
        #expect(SidebarUsage.shortTitle(gauge("This Week", 1)) == "Weekly")
        #expect(SidebarUsage.shortTitle(gauge("Week", 1)) == "Weekly")
        #expect(SidebarUsage.shortTitle(gauge("Weekly", 1)) == "Weekly")
        #expect(SidebarUsage.shortTitle(gauge("This Month", 1)) == "Monthly")
        #expect(SidebarUsage.shortTitle(gauge("Monthly", 1)) == "Monthly")
        #expect(SidebarUsage.shortTitle(gauge("Today", 1)) == "Today")
        #expect(SidebarUsage.shortTitle(gauge(" opus week ", 1)) == "Opus week")
    }

    @Test func theBarWarnsAsThePageDoes() {
        #expect(SidebarUsage.level(gauge("a", 0.62)) == .fine)
        #expect(SidebarUsage.level(gauge("a", 0.25)) == .fine)
        #expect(SidebarUsage.level(gauge("a", 0.24)) == .warning)
        #expect(SidebarUsage.level(gauge("a", 0.1)) == .warning)
        #expect(SidebarUsage.level(gauge("a", 0.09)) == .low)
        #expect(SidebarUsage.figure(gauge("a", 0.624)) == "62%")
        #expect(SidebarUsage.figure(gauge("a", 1.0)) == "100%")
        #expect(SidebarUsage.figure(gauge("a", 0.0)) == "0%")
    }

    @Test func eventDrivenIntervalsGateRedundantReads() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SidebarUsage.due(last: nil, now: now, every: SidebarUsage.foregroundStaleAfter))
        #expect(!SidebarUsage.due(last: now.addingTimeInterval(-299), now: now, every: SidebarUsage.foregroundStaleAfter))
        #expect(SidebarUsage.due(last: now.addingTimeInterval(-300), now: now, every: SidebarUsage.foregroundStaleAfter))
        #expect(!SidebarUsage.due(last: now.addingTimeInterval(-119), now: now, every: SidebarUsage.afterTurnMinimum))
        #expect(SidebarUsage.due(last: now.addingTimeInterval(-120), now: now, every: SidebarUsage.afterTurnMinimum))
        #expect(!SidebarUsage.due(last: now.addingTimeInterval(-59), now: now, every: SidebarUsage.clickMinimum))
        #expect(SidebarUsage.due(last: now.addingTimeInterval(-60), now: now, every: SidebarUsage.clickMinimum))
    }

    @Test func nextResetFindsSoonestFutureWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let past = now.addingTimeInterval(-60)
        let soon = now.addingTimeInterval(3600)
        let later = now.addingTimeInterval(86_400)
        let blocks = [
            block("a", gauges: [gauge("Session", 0.5, resetsAt: past), gauge("Weekly", 0.4, resetsAt: later)]),
            block("b", gauges: [gauge("Session", 0.8, resetsAt: soon)]),
        ]
        #expect(SidebarUsage.nextReset(in: blocks, now: now) == soon)
        #expect(SidebarUsage.nextReset(in: [block("c", gauges: [gauge("Session", 0.5, resetsAt: past)])], now: now) == nil)
    }

    /// The gateway's catalog as the sidebar reads it (`GET /api/model/options`): real gateway names map to crisp titles.
    @Test func theCatalogsUsageRowsBecomeTheFootsPlans() throws {
        let reset = "2030-01-01T00:00:00+00:00"
        let json: JSONValue = [
            "providers": [
                ["slug": "openai-codex", "name": "ChatGPT or Codex Subscription", "authenticated": true, "models": [],
                 "usage": ["windows": [["label": "Session", "used_percent": 0, "resets_at": .string(reset)],
                                       ["label": "Weekly", "used_percent": 100, "resets_at": .string(reset)]]]],
                ["slug": "anthropic", "name": "Anthropic Account", "authenticated": true, "models": [],
                 "usage": ["windows": [["label": "Current session", "used_percent": 38, "resets_at": .string(reset)],
                                       ["label": "Current week", "used_percent": 59, "resets_at": .string(reset)]]]],
                ["slug": "plain", "name": "Plain", "authenticated": true, "models": []],
            ],
        ]
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let listed = SidebarUsage.rows(UsageLimitsModel.blocks(ModelOptions(json: json), currentProvider: "", now: now))
        #expect(listed.rows.count == 2)
        #expect(listed.rows.map(\.title) == ["Codex", "Claude"])
        let claude = try #require(listed.rows.last)
        #expect(claude.gauges.map(SidebarUsage.shortTitle) == ["Session", "Weekly"])
        #expect(claude.gauges.map(SidebarUsage.figure) == ["62%", "41%"])
        #expect(claude.ringText == "41%")
    }

    // MARK: - Bot switching & cold gateway stabilization

    private func catalogJSON(codexSessionUsed: Double? = 20, codexWeeklyUsed: Double? = 35,
                             codexAuthenticated: Bool = true, includeCodex: Bool = true,
                             nousLeft: Double? = 0.80, extraProviders: [JSONValue] = []) -> ModelOptions {
        let reset = "2030-01-01T00:00:00+00:00"
        let resetMs = 1_893_456_000_000.0
        var providers: [JSONValue] = []
        if includeCodex {
            var codex: [String: JSONValue] = [
                "slug": "openai-codex",
                "name": "ChatGPT or Codex Subscription",
                "authenticated": .bool(codexAuthenticated),
                "models": ["gpt-5.5"],
            ]
            if let s = codexSessionUsed, let w = codexWeeklyUsed {
                codex["usage"] = ["windows": [
                    ["label": "Session", "used_percent": .number(s), "resets_at": .string(reset)],
                    ["label": "Weekly", "used_percent": .number(w), "resets_at": .string(reset)],
                ]]
            }
            providers.append(.object(codex))
        }
        if let nousLeft {
            providers.append([
                "slug": "nous",
                "name": "Nous Portal",
                "authenticated": true,
                "models": ["hermes-4"],
                "plan_usage": [
                    "plan": "Pro",
                    "gauges": [["label": "week", "title": "This Week", "left_fraction": .number(nousLeft), "resets_at_ms": .number(resetMs)]],
                ],
            ])
        }
        providers.append(contentsOf: extraProviders)
        return ModelOptions(json: ["providers": .array(providers)])
    }

    /// Reproduces the desktop bot-switch regression: the user has Codex + Nous, switches from default to `otto`,
    /// gateway's first `/api/model/options?profile=otto` returns Nous immediately (from `any_age=True`) while Codex's
    /// per-profile `account_usage_cache` is cold (`usage: nil`), and the 4s follow-up returns both Codex and Nous.
    /// Codex must never disappear between the two reads.
    @MainActor @Test func switchingBotsWithColdCodexCacheDoesNotDropCodex() async {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }

        var readsByProfile: [String: Int] = [:]
        engine.fetchCatalog = { profile in
            let key = SidebarUsage.normalizeProfile(profile)
            let count = (readsByProfile[key] ?? 0) + 1
            readsByProfile[key] = count
            if key == "" {
                return catalogJSON(codexSessionUsed: 20, codexWeeklyUsed: 35, nousLeft: 0.80)
            }
            // First read for `otto`: Nous is warm, Codex is cold (`usage == nil`) until the follow-up read.
            if count == 1 {
                return catalogJSON(codexSessionUsed: nil, codexWeeklyUsed: nil, nousLeft: 0.78)
            }
            return catalogJSON(codexSessionUsed: 40, codexWeeklyUsed: 50, nousLeft: 0.78)
        }

        var timeline: [[String]] = []
        engine.onChange = {
            let titles = engine.rows.rows.map(\.title)
            if timeline.last != titles { timeline.append(titles) }
        }

        // Initial load on default bot settles on [Codex, Nous].
        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
        timeline = [engine.rows.rows.map(\.title)]

        // Switch to `otto` whose gateway Codex usage cache is cold.
        engine.setProfile("otto")
        await engine.waitForIdle()

        // Codex must stay present through the entire switch (never dropping to ["Nous"]).
        #expect(!timeline.contains(["Nous"]), "Codex disappeared during switch: \(timeline)")
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
        // And after the follow-up lands, `otto`'s own Codex percentages replace the provisional ones.
        let codex = engine.rows.rows.first { $0.title == "Codex" }
        #expect(codex?.gauges.map(SidebarUsage.figure) == ["60%", "50%"])

        // Switching back to default and back to `otto` within 5 minutes hits cache with zero extra reads.
        let readsBeforeBounce = readsByProfile
        engine.setProfile("default")
        await engine.waitForIdle()
        engine.setProfile("otto")
        await engine.waitForIdle()
        #expect(readsByProfile == readsBeforeBounce)
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
    }

    /// Switching back to an already-visited bot after >15 minutes (gateway `SNAPSHOT_STALE_AFTER_S`) must not wipe
    /// its cached Codex bars while the gateway refreshes Codex in the background.
    @MainActor @Test func staleGatewayRefreshOnRevisitedBotKeepsCodexVisible() async {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }

        var reads = 0
        engine.fetchCatalog = { _ in
            reads += 1
            switch reads {
            case 1: return catalogJSON(codexSessionUsed: 25, codexWeeklyUsed: 40, nousLeft: 0.90)
            case 2: return catalogJSON(codexSessionUsed: nil, codexWeeklyUsed: nil, nousLeft: 0.85) // 16 min later, cold
            default: return catalogJSON(codexSessionUsed: 30, codexWeeklyUsed: 45, nousLeft: 0.85)
            }
        }

        var timeline: [[String]] = []
        engine.onChange = {
            let titles = engine.rows.rows.map(\.title)
            if timeline.last != titles { timeline.append(titles) }
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        timeline = [engine.rows.rows.map(\.title)]

        // Advance 16 minutes (> 5 min foregroundStaleAfter and > 15 min gateway stale TTL).
        clock = clock.addingTimeInterval(16 * 60)
        engine.refresh(reason: .foreground)
        await engine.waitForIdle()

        #expect(!timeline.contains(["Nous"]), "Codex disappeared during stale refresh: \(timeline)")
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
        #expect(engine.rows.rows.first?.gauges.map(SidebarUsage.figure) == ["70%", "55%"])
    }

    /// Switching away from `otto` during its 4s follow-up wait must not poison `otto`'s cache with a Nous-only snapshot.
    @MainActor @Test func switchingAwayDuringFollowUpDoesNotPoisonProfileCache() async {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }

        var holdFollowUp: CheckedContinuation<Void, Never>?
        engine.sleep = { _ in
            await withCheckedContinuation { cont in
                holdFollowUp = cont
            }
        }

        var ottoReads = 0
        engine.fetchCatalog = { profile in
            let key = SidebarUsage.normalizeProfile(profile)
            if key == "" {
                return catalogJSON(codexSessionUsed: 20, codexWeeklyUsed: 30, nousLeft: 0.80)
            }
            ottoReads += 1
            if ottoReads == 1 {
                return catalogJSON(codexSessionUsed: nil, codexWeeklyUsed: nil, nousLeft: 0.75)
            }
            return catalogJSON(codexSessionUsed: 50, codexWeeklyUsed: 60, nousLeft: 0.75)
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])

        // Switch to `otto`: first read lands cold, follow-up sleeps on `holdFollowUp`.
        engine.setProfile("otto")
        for _ in 0..<20 where holdFollowUp == nil { await Task.yield() }
        #expect(ottoReads == 1)
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])

        // Switch back to default before `otto`'s 4s follow-up finishes.
        engine.setProfile("default")
        holdFollowUp?.resume()
        holdFollowUp = nil
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])

        // Switch back to `otto`: must NOT serve a poisoned Nous-only cache; should fetch warmed Codex cleanly.
        engine.sleep = { _ in await Task.yield() }
        engine.setProfile("otto")
        await engine.waitForIdle()
        #expect(ottoReads == 2)
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
        #expect(engine.rows.rows.first?.gauges.map(SidebarUsage.figure) == ["50%", "40%"])
    }

    /// A cold `ModelCatalogCache.didStore` event (e.g. from opening a chat's ⋯ menu) must not erase Codex and must
    /// follow up to load Codex's warmed usage.
    @MainActor @Test func coldCatalogCacheStorePreservesCodexAndFollowsUp() async {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }

        var followUps = 0
        engine.fetchCatalog = { _ in
            followUps += 1
            if followUps == 1 {
                return catalogJSON(codexSessionUsed: 20, codexWeeklyUsed: 30, nousLeft: 0.90)
            }
            return catalogJSON(codexSessionUsed: 35, codexWeeklyUsed: 45, nousLeft: 0.82)
        }

        var timeline: [[String]] = []
        engine.onChange = {
            let titles = engine.rows.rows.map(\.title)
            if timeline.last != titles { timeline.append(titles) }
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        timeline = [engine.rows.rows.map(\.title)]

        // Simulate `ModelMenuModel` storing a cold `model.options` where Nous is present and Codex has `usage == nil`.
        let cold = catalogJSON(codexSessionUsed: nil, codexWeeklyUsed: nil, nousLeft: 0.82)
        engine.catalogStored(account: "acc-1", profile: "default", loaded: cold)
        await engine.waitForIdle()

        #expect(!timeline.contains(["Nous"]), "Codex disappeared on cold catalogStored: \(timeline)")
        #expect(followUps == 2)
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
        #expect(engine.rows.rows.first?.gauges.map(SidebarUsage.figure) == ["65%", "55%"])
    }

    /// Switching to a bot that is NOT signed in to Codex honestly drops Codex immediately without waiting.
    @MainActor @Test func switchingToBotWithoutCodexDropsCodexHonestly() async {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }

        var wrenReads = 0
        engine.fetchCatalog = { profile in
            let key = SidebarUsage.normalizeProfile(profile)
            if key == "" {
                return catalogJSON(codexSessionUsed: 20, codexWeeklyUsed: 30, nousLeft: 0.90)
            }
            wrenReads += 1
            return catalogJSON(includeCodex: false, nousLeft: 0.70)
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])

        engine.setProfile("wren")
        await engine.waitForIdle()
        #expect(wrenReads == 1) // no unnecessary follow-up
        #expect(engine.rows.rows.map(\.title) == ["Nous"])
    }

    /// If a brand-new bot's Codex still returns no usage even after the 4s follow-up, provisional cross-profile Codex
    /// settles away cleanly so we never permanently show another bot's quota.
    @MainActor @Test func provisionalCrossProfileCodexSettlesWhenFollowUpStillHasNone() async {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }

        engine.fetchCatalog = { profile in
            let key = SidebarUsage.normalizeProfile(profile)
            if key == "" {
                return catalogJSON(codexSessionUsed: 20, codexWeeklyUsed: 30, nousLeft: 0.90)
            }
            return catalogJSON(codexSessionUsed: nil, codexWeeklyUsed: nil, nousLeft: 0.65)
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])

        engine.setProfile("herald")
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Nous"])
    }

    /// Pooled Codex accounts returning `state: "unknown"` with empty windows on a cold switch stay visible until the
    /// follow-up populates their windows.
    @MainActor @Test func pooledCodexAccountsStayVisibleDuringColdSwitch() async {
        let reset = "2030-01-01T00:00:00+00:00"
        let resetMs = 1_893_456_000_000.0
        func pooledCatalog(acc1Used: Double?, acc2Used: Double?, nousLeft: Double) -> ModelOptions {
            func account(_ id: String, _ used: Double?) -> JSONValue {
                if let used {
                    return ["id": .string(id), "label": .string(id), "state": "ready",
                            "windows": [["label": "Session", "used_percent": .number(used), "resets_at": .string(reset)]]]
                }
                return ["id": .string(id), "label": .string(id), "state": "unknown", "windows": []]
            }
            return ModelOptions(json: [
                "providers": [
                    ["slug": "openai-codex", "name": "ChatGPT or Codex Subscription", "authenticated": true, "models": ["gpt-5.5"],
                     "usage": ["accounts": [account("codex:1", acc1Used), account("codex:2", acc2Used)]]],
                    ["slug": "nous", "name": "Nous Portal", "authenticated": true, "models": ["hermes-4"],
                     "plan_usage": ["plan": "Pro", "gauges": [["label": "week", "title": "This Week",
                                                               "left_fraction": .number(nousLeft), "resets_at_ms": .number(resetMs)]]]],
                ],
            ])
        }

        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }

        var ottoReads = 0
        engine.fetchCatalog = { profile in
            let key = SidebarUsage.normalizeProfile(profile)
            if key == "" {
                return pooledCatalog(acc1Used: 20, acc2Used: 40, nousLeft: 0.90) // avg left: 70%
            }
            ottoReads += 1
            if ottoReads == 1 {
                return pooledCatalog(acc1Used: nil, acc2Used: nil, nousLeft: 0.85) // both unknown on cold first read
            }
            return pooledCatalog(acc1Used: 10, acc2Used: 30, nousLeft: 0.85) // avg left: 80%
        }

        var timeline: [[String]] = []
        engine.onChange = {
            let titles = engine.rows.rows.map(\.title)
            if timeline.last != titles { timeline.append(titles) }
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        timeline = [engine.rows.rows.map(\.title)]

        engine.setProfile("otto")
        await engine.waitForIdle()

        #expect(!timeline.contains(["Nous"]), "Pooled Codex disappeared during switch: \(timeline)")
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])
        #expect(engine.rows.rows.first?.gauges.map(SidebarUsage.figure) == ["80%"])
    }

    /// `ModelCatalogCache.latest(account:normalizedProfile:)` matches chats stored under `"default"` when queried
    /// with the sidebar's normalized `""` key, and a settled profile with an API-key provider (like OpenRouter)
    /// updates from `didStore` with zero redundant HTTP calls.
    @MainActor @Test func catalogCacheMatchesDefaultProfileAndAvoidsRedundantHttpForApiKeyProviders() async {
        let cache = ModelCatalogCache()
        let withOpenRouter = catalogJSON(
            codexSessionUsed: 20, codexWeeklyUsed: 30, nousLeft: 0.88,
            extraProviders: [["slug": "openrouter", "name": "OpenRouter", "authenticated": true, "models": ["openrouter/auto"]]]
        )
        cache.store(withOpenRouter, for: .init(account: "acc-1", profile: "default", scope: "sess-1"))
        #expect(cache.latest(account: "acc-1", normalizedProfile: "") != nil)

        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "acc-1" }
        engine.sleep = { _ in await Task.yield() }
        engine.cachedCatalog = { acc, prof in cache.latest(account: acc, normalizedProfile: prof) }

        var reads = 0
        engine.fetchCatalog = { _ in
            reads += 1
            return withOpenRouter
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        // First load settles from the gateway (once + follow-up because OpenRouter has no usage windows).
        let settledReads = reads

        // Subsequent `catalogStored` with fresh Codex + Nous + OpenRouter updates in place with ZERO extra HTTP.
        let fresher = catalogJSON(
            codexSessionUsed: 25, codexWeeklyUsed: 35, nousLeft: 0.84,
            extraProviders: [["slug": "openrouter", "name": "OpenRouter", "authenticated": true, "models": ["openrouter/auto"]]]
        )
        engine.catalogStored(account: "acc-1", profile: "default", loaded: fresher)
        await engine.waitForIdle()
        #expect(reads == settledReads)
        #expect(engine.rows.rows.first?.gauges.map(SidebarUsage.figure) == ["75%", "65%"])
    }

    /// Switching gateways still clears cached profiles from the previous gateway, and a live account-wide rate limit
    /// is never masked by stale percentage windows.
    @MainActor @Test func gatewaySwitchClearsCacheAndLiveAccountLimitIsNotMasked() async {
        let reset = "2030-01-01T00:00:00+00:00"
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        var currentAcc: String? = "acc-1"
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { currentAcc }
        engine.sleep = { _ in await Task.yield() }

        engine.fetchCatalog = { _ in
            if currentAcc == "acc-1" {
                return catalogJSON(codexSessionUsed: 20, codexWeeklyUsed: 30, nousLeft: 0.90)
            }
            return catalogJSON(includeCodex: false, nousLeft: 0.50)
        }

        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Codex", "Nous"])

        // Live account-wide rate limit must not be masked by stale percentage windows.
        let limited = ModelOptions(json: [
            "providers": [
                ["slug": "openai-codex", "name": "ChatGPT or Codex Subscription", "authenticated": true, "models": ["gpt-5.5"],
                 "limit": ["scope": "account", "resets_at": .string(reset)]],
            ],
        ])
        let merged = SidebarUsage.stabilized(incoming: limited, sameProfile: catalogJSON(), displayed: catalogJSON(), isProvisional: true)
        #expect(merged.providers.first?.usage == nil)
        #expect(merged.providers.first?.limit?.account == true)

        // Switching gateways clears old gateway's cache and blocks.
        currentAcc = "acc-2"
        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Nous"])
    }
}
