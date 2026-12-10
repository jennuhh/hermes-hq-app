import Foundation
import Testing
@testable import HermesHQNative

@Suite("Proactivity Beta")
struct ProactivityBetaTests {
    private static let us = Locale(identifier: "en_US")
    private static let utc = TimeZone(identifier: "UTC")!

    /// 2026-11-26 is a Thursday.
    private static func utcDate(_ text: String) -> Date {
        ISO8601DateFormatter().date(from: text)!
    }

    private static let fullPayload = """
    {
      "plugin": "hermes-hq-proactive",
      "version": "0.7.0-beta.3",
      "beta": true,
      "enabled": true,
      "autonomy_mode": "prep",
      "quiet_hours_active": false,
      "timezone": "UTC",
      "local_time": "09:30",
      "budgets": {"offers_used_24h": 4, "offers_limit_24h": 6, "messages_used_24h": 1, "messages_limit_24h": 3},
      "counts": {"pending_offers": 4, "waiting_offers": 2, "pending_tasks": 1, "open_loops": 3, "snoozed_loops": 1, "active_watches": 2},
      "last_check": {"at": "2026-11-26T09:00:00Z", "summary": "Looked at 3 chats"},
      "inbox": {"goes_to": "chat", "to_chat": true, "note": "Finds go to otto's chat."},
      "brief_job": "on",
      "midday_job": "off",
      "radar_job": "on",
      "next_checkin": {"at": "2026-11-27T08:00:00+00:00", "slot": "morning"},
      "last_checkin": {"outcome": "said"},
      "settings": {
        "enabled": true,
        "morning_checkin": true,
        "checkin_time": "07:30",
        "checkin_days": "weekdays",
        "midday_checkin": true,
        "midday_time": "12:30",
        "live_radar_hours": 3,
        "scout_tools_enabled": false,
        "daily_message_budget": 3,
        "quiet_start": "21:30",
        "quiet_end": "07:00"
      }
    }
    """

    private static let legacyPayload = """
    {
      "plugin": "hermes-hq-proactive",
      "version": "0.1.0-beta.1",
      "beta": true,
      "enabled": false,
      "autonomy_mode": "prep",
      "quiet_hours_active": false,
      "budgets": {"offers_used_24h": 0, "offers_limit_24h": 6, "interrupts_used_24h": 0, "interrupts_limit_24h": 2},
      "counts": {"pending_offers": 0, "open_loops": 0, "snoozed_loops": 0, "active_watches": 0},
      "settings": {
        "enabled": false,
        "autonomy_mode": "prep",
        "quiet_start": "22:00",
        "quiet_end": "08:00",
        "daily_brief_enabled": true,
        "brief_hour": 9
      }
    }
    """

    private static func status(_ json: String) throws -> ProactivityBeta.Status {
        try ProactivityBeta.Status.parse(Data(json.utf8))
    }

    // MARK: Decoding

    @Test func statusDecodesFull070Payload() throws {
        let s = try Self.status(Self.fullPayload)
        #expect(s.version == "0.7.0-beta.3")
        #expect(!ProactivityBeta.needsUpdate(s))
        #expect(s.enabled)
        #expect(s.timezone == "UTC")
        #expect(s.localTime == "09:30")
        #expect(s.morningCheckin)
        #expect(s.checkinTime == "07:30")
        #expect(s.checkinDays == "weekdays")
        #expect(s.middayCheckin)
        #expect(s.middayTime == "12:30")
        #expect(s.liveRadarHours == 3)
        #expect(s.scoutToolsEnabled == false)
        #expect(s.messagesUsed24h == 1)
        #expect(s.messagesLimit24h == 3)
        #expect(s.pendingOffers == 4)
        #expect(s.waitingOffers == 2)
        #expect(s.pendingTasks == 1)
        #expect(s.waiting == 3)
        #expect(s.hasNextCheckinField)
        #expect(s.inboxToChat)
        #expect(s.openLoops == 3)
        #expect(s.snoozedLoops == 1)
        #expect(s.activeWatches == 2)
        #expect(s.lastCheckAt == Self.utcDate("2026-11-26T09:00:00Z"))
        #expect(s.lastCheckSummary == "Looked at 3 chats")
        #expect(s.briefJob == "on")
        #expect(s.middayJob == "off")
        #expect(s.radarJob == "on")
        #expect(s.inboxGoesTo == "chat")
        #expect(s.inboxNote == "Finds go to otto's chat.")
        #expect(s.nextCheckinAt == Self.utcDate("2026-11-27T08:00:00Z"))
        #expect(s.nextCheckinSlot == "morning")
        #expect(s.lastCheckinOutcome == "said")
        #expect(s.checkingInNow == false)
        #expect(s.quietStart == "21:30")
        #expect(s.quietEnd == "07:00")
    }

    @Test func statusStillDecodesTheFirstBetaPayload() throws {
        let s = try Self.status(Self.legacyPayload)
        #expect(s.version == "0.1.0-beta.1")
        #expect(s.beta)
        #expect(s.enabled == false)
        #expect(s.quietStart == "22:00")
        #expect(s.quietEnd == "08:00")
        // 0.5 names: daily_brief_enabled and brief_hour stand in for morning_checkin and checkin_time.
        #expect(s.morningCheckin)
        #expect(s.checkinTime == "09:00")
        #expect(s.checkinDays == "daily")
        #expect(s.middayCheckin == false)
        #expect(s.middayTime == "13:00")
        #expect(s.liveRadarHours == 0)
        #expect(s.scoutToolsEnabled)
        // No message budget yet: the offer budget is the nearest thing.
        #expect(s.messagesUsed24h == 0)
        #expect(s.messagesLimit24h == 6)
        #expect(s.pendingTasks == 0)
        #expect(s.lastCheckAt == nil)
        #expect(s.briefJob == "")
        #expect(s.nextCheckinAt == nil)
        #expect(s.lastCheckinOutcome == nil)
    }

    @Test func statusDefaultsAnEmptyObject() throws {
        let s = try Self.status("{}")
        #expect(s.version == "0.1.0-beta.1")
        #expect(s.enabled == false)
        #expect(s.checkinTime == "08:00")
        #expect(s.messagesLimit24h == 1)
        #expect(s.morningCheckin)
    }

    @Test func runningCheckinIsSeen() throws {
        let json = #"{"enabled": true, "last_checkin": {"outcome": "running"}, "brief_job": "on"}"#
        let s = try Self.status(json)
        #expect(s.checkingInNow)
        #expect(ProactivityBeta.headline(s, locale: Self.us) == .init(words: "Checking in now…", tone: .busy))
    }

    @Test func checkInResultDecodes() throws {
        let r = try ProactivityBeta.CheckInResult.parse(Data(#"{"ok": true, "delivery_id": "d_1", "slot": "manual"}"#.utf8))
        #expect(r == .init(ok: true, deliveryID: "d_1", slot: "manual"))
    }

    // MARK: Words

    @Test func clockWordsReadAsAClock() {
        #expect(ProactivityBeta.clockWords("08:00", locale: Self.us) == "8:00 AM")
        #expect(ProactivityBeta.clockWords("22:00", locale: Self.us) == "10:00 PM")
        #expect(ProactivityBeta.clockWords("00:30", locale: Self.us) == "12:30 AM")
        #expect(ProactivityBeta.clockWords("13:00", locale: Locale(identifier: "en_GB")) == "13:00")
        #expect(ProactivityBeta.clockWords("nonsense", locale: Self.us) == "nonsense")
    }

    @Test func halfHourGridKeepsAnOffGridTime() {
        let grid = ProactivityBeta.halfHours()
        #expect(grid.count == 48)
        #expect(grid.first == "00:00")
        #expect(grid.last == "23:30")
        let withOdd = ProactivityBeta.halfHours(including: "08:15")
        #expect(withOdd.count == 49)
        #expect(withOdd.firstIndex(of: "08:15") == withOdd.firstIndex(of: "08:00").map { $0 + 1 })
        #expect(ProactivityBeta.halfHours(including: "08:00").count == 48)
    }

    @Test func nextCheckinUsesTheGatewayAnswer() throws {
        let s = try Self.status(Self.fullPayload)
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        #expect(ProactivityBeta.nextCheckinSummary(s, now: now, locale: Self.us) == "tomorrow, 8:00 AM")
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "On · Next check-in tomorrow, 8:00 AM", tone: .on))
    }

    @Test func isoDateParsesMinutesOnlySecondsAndFractionalOffsets() throws {
        // Real plugin formats: minutes-only with offset (beta.3 initial), seconds with offset, and fractional UTC.
        let minOnly = try #require(ProactivityBeta.date(.string("2026-11-29T08:00-06:00")))
        let withSec = try #require(ProactivityBeta.date(.string("2026-11-29T08:00:00-06:00")))
        #expect(minOnly == withSec)
        #expect(ProactivityBeta.date(.string("2026-11-29T08:00+00:00")) == Self.utcDate("2026-11-29T08:00:00Z"))
        #expect(ProactivityBeta.date(.string("2026-11-29T08:00:00.123456+00:00")) != nil)
        #expect(ProactivityBeta.offsetSeconds(in: "2026-11-29T08:00-06:00") == -21600)
        #expect(ProactivityBeta.offsetSeconds(in: "2026-11-29T08:00+00:00") == 0)

        // Minutes-only wire payload with an offset parses and formats on that offset even with an ambiguous tz abbreviation.
        let json = #"{"enabled": true, "timezone": "CDT", "next_checkin": {"at": "2026-11-27T08:00-06:00", "slot": "morning"}, "settings": {"morning_checkin": true}}"#
        let s = try Self.status(json)
        let now = Self.utcDate("2026-11-26T16:00:00Z")   // 10:00 AM at -06:00 on Thu Nov 26
        #expect(ProactivityBeta.nextCheckinSummary(s, now: now, locale: Self.us) == "tomorrow, 8:00 AM")
    }

    @Test func explicitNullNextCheckinAndObserveModeDoNotInventATime() throws {
        let observeJson = #"{"enabled": true, "autonomy_mode": "observe", "brief_job": "degraded", "next_checkin": null, "settings": {"morning_checkin": true}}"#
        let obs = try Self.status(observeJson)
        #expect(obs.isObserveOnly)
        #expect(obs.hasNextCheckinField)
        #expect(ProactivityBeta.scheduleTrouble(obs) == false)
        #expect(ProactivityBeta.nextCheckinSummary(obs, now: Self.utcDate("2026-11-26T10:00:00Z"), locale: Self.us) == nil)
        #expect(ProactivityBeta.headline(obs, now: Self.utcDate("2026-11-26T10:00:00Z"), locale: Self.us) == .init(words: "On · Keeping track quietly", tone: .on))

        let nullJson = #"{"enabled": true, "autonomy_mode": "prep", "next_checkin": null, "settings": {"morning_checkin": true}}"#
        let nullNext = try Self.status(nullJson)
        #expect(ProactivityBeta.nextCheckinSummary(nullNext, now: Self.utcDate("2026-11-26T10:00:00Z"), locale: Self.us) == nil)
        #expect(ProactivityBeta.headline(nullNext, now: Self.utcDate("2026-11-26T10:00:00Z"), locale: Self.us) == .init(words: "On · No check-in scheduled", tone: .warn))
    }

    @Test func nextCheckinFallsBackToTheSettings() throws {
        var s = try Self.status(Self.fullPayload)
        s.hasNextCheckinField = false
        s.nextCheckinAt = nil
        // Thursday 10:00: midday (weekdays) at 12:30 comes first.
        #expect(ProactivityBeta.nextCheckinSummary(s, now: Self.utcDate("2026-11-26T10:00:00Z"), locale: Self.us) == "today, 12:30 PM")
        // Friday 13:00: Saturday and Sunday are skipped on weekdays, so Monday morning.
        #expect(ProactivityBeta.nextCheckinSummary(s, now: Self.utcDate("2026-11-27T13:00:00Z"), locale: Self.us) == "Monday, 7:30 AM")
        // Every day, no midday: Friday 13:00 → tomorrow morning.
        s.checkinDays = "daily"
        s.middayCheckin = false
        #expect(ProactivityBeta.nextCheckinSummary(s, now: Self.utcDate("2026-11-27T13:00:00Z"), locale: Self.us) == "tomorrow, 7:30 AM")
        // Nothing on.
        s.morningCheckin = false
        #expect(ProactivityBeta.nextCheckinSummary(s, now: Self.utcDate("2026-11-27T13:00:00Z"), locale: Self.us) == nil)
        #expect(ProactivityBeta.headline(s, now: Self.utcDate("2026-11-27T13:00:00Z"), locale: Self.us) == .init(words: "On · No check-in scheduled", tone: .warn))
    }

    @Test func headlinePriority() throws {
        var s = try Self.status(Self.fullPayload)
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        s.quietHoursActive = true
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "Quiet until 7:00 AM · Next check-in tomorrow, 8:00 AM", tone: .quiet))
        s.lastCheckinOutcome = "running"
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us).tone == .busy)
        s.briefJob = "degraded"
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "Hermes refused the morning timer", tone: .warn))
        // A degraded job for a check-in that is off isn't trouble.
        s.morningCheckin = false
        s.lastCheckinOutcome = nil
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us).tone == .quiet)
        s.middayJob = "unavailable"
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "This Hermes can’t run scheduled jobs", tone: .warn))
        s.enabled = false
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "Off · Nothing is read, noted or sent", tone: .off))
    }

    @Test func summaryWords() throws {
        var s = try Self.status(Self.fullPayload)
        let empty = try Self.status(Self.legacyPayload)
        #expect(ProactivityBeta.openItemsWords(s) == "3 open · 1 snoozed")
        #expect(ProactivityBeta.openItemsWords(empty) == "None")
        #expect(ProactivityBeta.usageTodayLabel(s) == "Nudges Today")
        #expect(ProactivityBeta.messagesTodayWords(s) == "1 of 3")
        s.inboxToChat = false
        #expect(ProactivityBeta.usageTodayLabel(s) == "Suggestions Today")
        #expect(ProactivityBeta.messagesTodayWords(s) == "4 of 6")
        #expect(ProactivityBeta.messagesADayWords(0) == "None")
        #expect(ProactivityBeta.messagesADayWords(4) == "4")
        #expect(ProactivityBeta.lastLookedWords(nil) == "Not yet")
        let at = Self.utcDate("2026-11-26T09:00:00Z")
        #expect(ProactivityBeta.lastLookedWords(at, now: at.addingTimeInterval(20), locale: Self.us) == "Just now")
        #expect(ProactivityBeta.lastLookedWords(at, now: at.addingTimeInterval(300), locale: Self.us) == "5m ago")
        #expect(ProactivityBeta.lastLookedWords(at, now: at.addingTimeInterval(3600), locale: Self.us) == "1h ago")
        #expect(ProactivityBeta.lastLookedWords(at, now: at.addingTimeInterval(86400), locale: Self.us) == "Yesterday")
        #expect(ProactivityBeta.lastLookedWords(at, now: at.addingTimeInterval(86400 * 3), locale: Self.us) == "3d ago")
        #expect(ProactivityBeta.daysWords("weekdays") == "Weekdays")
        #expect(ProactivityBeta.daysWords("daily") == "Every day")
        #expect(ProactivityBeta.looksWords(0) == "Off")
        #expect(ProactivityBeta.looksWords(3) == "Every 3 hours")
    }

    /// [proactivity-080] Nothing in it goes stale: no version (the listed page has the real one), the web page's name.
    @Test func fallbackPageHoldsNothingStale() {
        let page = ProactivityBeta.fallbackPage
        #expect(page.version.isEmpty)
        #expect(page.label == "Proactivity")
        #expect(page.symbol == ProactivityBeta.symbol)
        #expect(ProactivityBeta.symbol == "sun.horizon")
        #expect(page.description == ProactivityBeta.featureSentence)
    }

    /// The words the page shows never use the first Beta's engine names.
    @Test func pageCopyHasNoOldJargon() throws {
        let banned = ["Autonomy Mode", "Tier 0", "Tier 1", "Tier 2", "In-Turn Next-Step Anticipation", "Open-Loop & Commitment Radar",
                      "Signal-Gated Idle Sweeps", "Unified Daily Brief", "Repetition Spotter", "Pending Offers", "Open Loops",
                      "24h Offer Budget", "Run Signal Check Now", "Hard safety fence", "calibration",
                      // [proactivity-080] Replaced by one name each.
                      "Dashboard Only", "Last Looked", "Last looked", "Extra Messages", "Open Proactivity Dashboard", "Sent Today",
                      "Daytime Looks", "Messages Today", "Morning check-in days"]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = ["App/Settings/ProactivityBetaPage.swift", "App/Settings/ProactivitySubpages.swift", "HermesKit/Plugins/ProactivityBeta.swift"]
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for phrase in banned { #expect(!text.contains(phrase), "\(file) says “\(phrase)”") }
        }
        let s = try Self.status(Self.fullPayload)
        let shown = [ProactivityBeta.headline(s, locale: Self.us).words, ProactivityBeta.openItemsWords(s),
                     ProactivityBeta.fallbackPage.description, ProactivityBeta.disclosure]
        for words in shown { for phrase in banned { #expect(!words.localizedCaseInsensitiveContains(phrase)) } }
    }

    // MARK: API

    @Test func checkInPostsToTheCheckinRoute() async throws {
        let client = PagesFakeClient { _ in ["ok": true, "delivery_id": "d_9", "slot": "manual"] }
        let result = try await ProactivityBetaAPI.checkIn(client, profile: "otto")
        #expect(result.deliveryID == "d_9")
        let call = try #require(client.log.first)
        #expect(call.method == "POST")
        #expect(call.path == "/api/plugins/hermes-hq-proactive/checkin")
        #expect(call.query == ["profile": "otto"])
        #expect(call.body?["slot"]?.string == "manual")
    }

    @Test func checkInSurfacesA409() async throws {
        let refusal = httpError(409, "otto is busy in another chat.")
        let client = PagesFakeClient { _ in throw refusal }
        await #expect(throws: HTTPError.self) { try await ProactivityBetaAPI.checkIn(client, profile: "default") }
        #expect(ProactivityBetaAPI.errorWords(refusal) == "otto is busy in another chat.")
        #expect(ProactivityBetaAPI.errorWords(HTTPError(status: 409, body: nil)) == "The chat is busy right now. Try again in a moment.")
        #expect(client.log.first?.query == [:])
    }

    @Test func patchSettingsReadsTheStatusItAnswers() async throws {
        let client = PagesFakeClient { _ in
            ["ok": true, "status": ["version": "0.6.0-beta.3", "enabled": true, "settings": ["checkin_time": "06:30"]]]
        }
        let s = try await ProactivityBetaAPI.patchSettings(client, profile: "wren", fields: ["checkin_time": .string("06:30")])
        #expect(s.checkinTime == "06:30")
        #expect(s.firstScanStarted == false)
        let call = try #require(client.log.first)
        #expect(call.method == "PATCH")
        #expect(call.path == "/api/plugins/hermes-hq-proactive/settings")
        #expect(call.body?["checkin_time"]?.string == "06:30")
    }

    @Test func routeMissingDetectsHermesPluginNotFoundAndFastAPI404() {
        #expect(ProactivityBetaAPI.isRouteMissing(HTTPError(status: 404, body: #"{"detail":"Plugin not found"}"#)) == true)
        #expect(ProactivityBetaAPI.isRouteMissing(HTTPError(status: 404, body: #"{"detail":"Not Found"}"#)) == true)
        #expect(ProactivityBetaAPI.isRouteMissing(HTTPError(status: 404, body: nil)) == true)
        #expect(ProactivityBetaAPI.isRouteMissing(HTTPError(status: 500, body: "boom")) == false)
    }

    @Test func errorWordsSurfacesHTTPDetailInsteadOfGenericUnreachable() {
        #expect(ProactivityBetaAPI.errorWords(HTTPError(status: 502, body: #"{"detail":"Plugin host restarting"}"#)) == "Plugin host restarting")
        #expect(ProactivityBetaAPI.errorWords(HTTPError(status: 503, body: "")) == "Hermes answered HTTP 503.")
    }

    @Test func profileQueryOmitsDefaultAndIncludesNamedBot() {
        #expect(ProactivityBetaAPI.profileQuery("default").isEmpty)
        #expect(ProactivityBetaAPI.profileQuery("otto") == [URLQueryItem(name: "profile", value: "otto")])
    }

    @Test func settingsSearchFindsProactivityBeta() {
        let entries = SettingsSearch.index(schema: [:])
        for query in ["proactive", "proactivity", "open loops", "daily brief", "morning check-in", "midday check-in",
                      "quiet hours", "open items", "daytime looks", "pace", "watch for", "leave alone",
                      "what it may read", "where it tells you", "how it speaks up",
                      // [proactivity-080]
                      "pause", "pause until tomorrow", "night-before", "heads-up", "speak up", "extra nudges", "active days"] {
            let hits = SettingsSearch.results(query, in: entries)
            #expect(hits.contains { $0.target == .root("proactivity-beta") && $0.label == "Proactivity (Beta)" }, "\(query)")
        }
    }

    /// [proactivity-080] Search lands on a subpage, and every subpage id opens (the navigator knows it).
    @Test func settingsSearchOpensProactivitySubpages() {
        let entries = SettingsSearch.index(schema: [:])
        let expected: [(String, String)] = [
            ("put overdue items first", "advanced"), ("hourly chat check", "advanced"), ("teammate bots", "advanced"),
            ("read mail and calendar directly", "advanced"), ("open items per message", "advanced"),
            ("history", "history"), ("proactivity dashboard", "history"), ("open items", "history"),
            ("quiet hours", "quiet-hours"), ("only on the proactivity page", "delivery"), ("leave alone", "guidance"),
            ("connected apps", "sources"), ("quiet morning", "morning"),
        ]
        for (query, page) in expected {
            let hits = SettingsSearch.results(query, in: entries)
            #expect(hits.contains { $0.target == .root("proactivity-beta:\(page)") && $0.context == "Proactivity (Beta)" }, "\(query)")
        }
        for entry in SettingsSearch.proactivityPages {
            guard case .root(let id) = entry.target else { Issue.record("\(entry.id)"); continue }
            #expect(ProactivitySubpage.from(rootID: id) != nil, "\(id)")
            #expect(SettingsNavigator.category(of: id) == .general, "\(id)")
            #expect(MacSettingsSection.section(forRootID: id) == .proactivity, "\(id)")
        }
        #expect(ProactivitySubpage.from(rootID: "proactivity-beta") == nil)
        #expect(ProactivitySubpage.from(rootID: "proactivity-beta:nope") == nil)
    }

    @Test func extendedSettingsDecodeAndOrganizedSummariesReadClearly() throws {
        let json = """
        {
          "version": "0.6.0-beta.7",
          "enabled": true,
          "timezone": "America/Chicago",
          "settings": {
            "enabled": true,
            "autonomy_mode": "full",
            "morning_checkin": true,
            "checkin_time": "07:30",
            "checkin_days": "weekdays",
            "morning_all_clear": false,
            "midday_checkin": true,
            "midday_time": "12:30",
            "live_radar_hours": 2,
            "scan_recent_chats": true,
            "scout_tools_enabled": true,
            "watch_all_bots": false,
            "finds_go_to": "ideas",
            "chat_lookup": false,
            "focus_note": "Invoices and renewals",
            "skip_note": "Family plans",
            "in_turn_enabled": false,
            "quiet_start": "22:00",
            "quiet_end": "08:00"
          }
        }
        """
        var s = try Self.status(json)
        #expect(s.morningAllClear == false)
        #expect(s.scanRecentChats && s.scoutToolsEnabled)
        #expect(s.watchAllBots == false)
        #expect(s.findsGoTo == "ideas" && s.chatLookup == false)
        #expect(s.focusNote == "Invoices and renewals" && s.skipNote == "Family plans")
        #expect(s.inTurnEnabled == false)
        #expect(s.overdueFirst)

        // Pace detection & application (0.6 has no night-before heads-up, so Pace matches on the other three).
        #expect(ProactivityBeta.pace(for: s) == .attentive)
        ProactivityBeta.Pace.light.apply(to: &s)
        #expect(ProactivityBeta.pace(for: s) == .light)
        ProactivityBeta.Pace.standard.apply(to: &s)
        #expect(ProactivityBeta.pace(for: s) == .standard)
        s.liveRadarHours = 4
        #expect(ProactivityBeta.pace(for: s) == .custom)

        // Summaries.
        #expect(ProactivityBeta.morningSummary(s, locale: Self.us) == "7:30 AM")
        s.middayCheckin = true
        #expect(ProactivityBeta.quietHoursSummary(s, locale: Self.us) == "10:00 PM – 8:00 AM")
        #expect(ProactivityBeta.clockZoneNote(s) == "Times use your gateway’s clock (America/Chicago).")

        // Quiet hours window & overlap detection.
        #expect(ProactivityBeta.isInQuietHours("22:00", quietStart: "22:00", quietEnd: "08:00") == true)
        #expect(ProactivityBeta.isInQuietHours("07:30", quietStart: "22:00", quietEnd: "08:00") == true)
        #expect(ProactivityBeta.isInQuietHours("08:00", quietStart: "22:00", quietEnd: "08:00") == false)
        #expect(ProactivityBeta.isInQuietHours("12:30", quietStart: "22:00", quietEnd: "08:00") == false)
        #expect(ProactivityBeta.isInQuietHours("03:00", quietStart: "01:00", quietEnd: "06:00") == true)
        #expect(ProactivityBeta.isInQuietHours("08:00", quietStart: "08:00", quietEnd: "08:00") == false)
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us) == "The morning check-in still posts at 7:30 AM, inside quiet hours.")
        s.checkinTime = "08:00"
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us) == nil)
        s.checkinTime = "07:30"
        s.autonomyMode = "observe"
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us) == nil)

        // Sources, Delivery, Guidance, Mode.
        #expect(ProactivityBeta.sourcesSummary(s, isMainBot: true) == "2 of 3 on")
        #expect(ProactivityBeta.sourcesSummary(s, isMainBot: false) == "All on")
        #expect(ProactivityBeta.sourcesList(s, isMainBot: true) == "Your chats, Connected apps")
        #expect(ProactivityBeta.placeWords("chat", botName: "Otto") == "In Otto’s Chat")
        #expect(ProactivityBeta.placeWords("ideas") == "Tasks › Ideas")
        #expect(ProactivityBeta.placeWords("page") == "Only on the Proactivity page")
        #expect(ProactivityBeta.placeChoices(botName: "Otto").map(\.title) == ["In Otto’s Chat", "Tasks › Ideas", "Only on the Proactivity page"])
        #expect(ProactivityBeta.appendStarter("Replies I owe people", to: "") == "Replies I owe people")
        #expect(ProactivityBeta.appendStarter("Replies I owe people", to: "Invoices,") == "Invoices, Replies I owe people")
        #expect(ProactivityBeta.appendStarter("invoices", to: "Invoices") == "Invoices")

        // A plugin older than the minimum asks for an update instead of showing settings it may not have.
        let legacy = try Self.status(Self.legacyPayload)
        #expect(ProactivityBeta.needsUpdate(legacy))
        #expect(!ProactivityBeta.needsUpdate(s))
    }

    @Test func overviewDecodesTasksWaitingFindsOpenLoopsAndCheckIns() throws {
        let payload = """
        {
          "status": \(Self.fullPayload),
          "deck_tasks": [
            {
              "card_id": "pt-1a2b3c4d5e",
              "title": "Draft agenda for review",
              "pitch": "Outline key blockers before Thursday's standup.",
              "action_prompt": "Draft the agenda using notes from the project doc.",
              "icon": "draft",
              "category": "prepared_draft",
              "source": "Calendar · Thu 10:00",
              "status": "pending"
            },
            {
              "card_id": "pt-9999999999",
              "title": "Already started task",
              "pitch": "Should be ignored because status is started.",
              "status": "started"
            }
          ],
          "pending_offers": [
            {
              "id": "off-1",
              "title": "Reply to vendor estimate",
              "summary": "Waiting three days for a follow-up.",
              "why": "No reply since Monday",
              "category": "followup",
              "tier": 1,
              "delivered_to": "chat",
              "said_at": "2026-11-26T08:00:00Z"
            },
            {
              "id": "off-2",
              "title": "Lease deadline tomorrow",
              "summary": "Unsigned PDF still open.",
              "category": "deadline",
              "tier": 2,
              "delivered_to": "page",
              "draft_content": "Here is the signed copy."
            },
            {
              "id": "off-ideas",
              "title": "Idea card",
              "summary": "Sent to Ideas, not waiting here.",
              "category": "suggestion",
              "tier": 1,
              "delivered_to": "ideas"
            },
            {
              "id": "off-queued",
              "title": "Queued for next check-in",
              "summary": "Not waiting yet.",
              "category": "suggestion",
              "tier": 1,
              "delivered_to": "checkin"
            }
          ],
          "loops": [
            {
              "id": "loop-1",
              "kind": "commitment",
              "title": "Send revised specs",
              "owner": "user",
              "status": "open",
              "priority": 1,
              "due_at": "2026-11-25T17:00:00Z"
            },
            {
              "id": "loop-2",
              "kind": "waiting_on",
              "title": "Hardware quote",
              "counterparty": "Acme Co",
              "owner": "user",
              "status": "open",
              "priority": 2
            },
            {
              "id": "loop-closed",
              "kind": "commitment",
              "title": "Old closed loop",
              "status": "resolved",
              "priority": 1
            }
          ],
          "checkins": [
            {
              "id": "ck-1",
              "slot": "morning",
              "outcome": "said",
              "started_at": "2026-11-26T08:00:00Z",
              "finished_at": "2026-11-26T08:01:00Z",
              "card_ids": ["pt-1a2b3c4d5e"]
            }
          ]
        }
        """

        let overview = try ProactivityBeta.Overview.parse(Data(payload.utf8))
        #expect(overview.status.enabled)
        #expect(overview.pendingTasks.count == 1)
        #expect(overview.pendingTasks[0].id == "pt-1a2b3c4d5e")
        #expect(overview.pendingTasks[0].source == "Calendar · Thu 10:00")

        // Only waiting finds kept, sorted with urgent (tier 2) first.
        #expect(overview.waitingFinds.map(\.id) == ["off-2", "off-1"])
        #expect(overview.waitingFinds[0].urgent && overview.waitingFinds[0].hasDraft)
        #expect(!overview.waitingFinds[1].urgent && overview.waitingFinds[1].isSaidInChat && !overview.waitingFinds[1].hasDraft)

        // Only open loops kept.
        #expect(overview.openLoops.map(\.id) == ["loop-1", "loop-2"])
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        #expect(overview.openLoops[0].isOverdue(now: now))
        #expect(overview.openLoops[0].subtitle(now: now, zone: Self.utc, locale: Self.us) == "Overdue")
        #expect(overview.openLoops[1].subtitle(now: now, zone: Self.utc, locale: Self.us) == "Waiting on Acme Co")

        #expect(overview.latestCheckIn?.id == "ck-1")
        #expect(overview.latestCheckIn?.taskCount == 1)
    }

    @Test func overviewAndInlineActionsHitExpectedRoutes() async throws {
        let client = PagesFakeClient { req in
            if req.path.hasSuffix("/overview") {
                return ["status": ["enabled": true, "version": "0.6.0-beta.3"], "deck_tasks": [], "pending_offers": [], "loops": []]
            }
            return ["ok": true]
        }
        let overview = try await ProactivityBetaAPI.overview(client, profile: "otto")
        #expect(overview.status.enabled)
        try await ProactivityBetaAPI.respondOffer(client, profile: "otto", offerId: "off-1", action: "accept")
        try await ProactivityBetaAPI.resolveLoop(client, profile: "otto", loopId: "loop-1")

        #expect(client.log.count == 3)
        #expect(client.log[0].method == "GET" && client.log[0].path == "/api/plugins/hermes-hq-proactive/overview")
        #expect(client.log[0].query == ["profile": "otto"])
        #expect(client.log[1].method == "POST" && client.log[1].path == "/api/plugins/hermes-hq-proactive/offers/off-1/respond")
        #expect(client.log[1].body?["action"]?.string == "accept")
        #expect(client.log[2].method == "PATCH" && client.log[2].path == "/api/plugins/hermes-hq-proactive/loops/loop-1")
        #expect(client.log[2].body?["status"]?.string == "resolved")
    }

    /// The main page asks four questions, in this order; the Windows pane holds the same words.
    @Test func mainPageSectionsAnswerOneQuestionEach() {
        #expect(ProactivityBeta.SectionTitle.all == ["Today", "When It Checks In", "How It Reaches You", "What It Watches"])
        #expect(Set(ProactivityBeta.SectionTitle.all).count == ProactivityBeta.SectionTitle.all.count)
        // [proactivity-080] Speak Up is one switch; Put Overdue Items First picks which "on" it is.
        #expect(ProactivityBeta.speakUpMode(on: false, overdueFirst: true) == "observe")
        #expect(ProactivityBeta.speakUpMode(on: true, overdueFirst: false) == "prep")
        #expect(ProactivityBeta.speakUpMode(on: true, overdueFirst: true) == "full")
    }

    // MARK: 0.8.0-beta.1 [proactivity-080]

    private static let payload080 = """
    {
      "plugin": "hermes-hq-proactive",
      "version": "0.8.0-beta.1",
      "enabled": true,
      "autonomy_mode": "prep",
      "timezone": "UTC",
      "paused_until": "2026-11-27T00:00:00+00:00",
      "nudges_paused_until": "2026-11-27T00:00:00+00:00",
      "missed_checkin": {"slot": "morning", "date": "2026-11-26", "reason": "host_offline"},
      "schedule_trouble": {"job": "evening", "kind": "refused", "message": "Hermes refused the night-before timer."},
      "evening_job": "degraded",
      "budgets": {"messages_used_today": 1, "messages_limit_today": 2, "messages_used_24h": 1, "messages_limit_24h": 2,
                  "messages_reset_at": "2026-11-27T00:00:00+00:00", "offers_used_24h": 0, "offers_limit_24h": 6},
      "inbox": {"where": "ideas", "goes_to": "ideas", "to_chat": false, "note": "No chat delivery here, so finds go to Tasks › Ideas."},
      "next_checkin": {"at": "2026-11-27T08:00:00+00:00", "slot": "morning"},
      "settings": {
        "enabled": true, "autonomy_mode": "prep", "morning_checkin": true, "checkin_time": "08:00", "checkin_days": "daily",
        "midday_checkin": false, "midday_time": "13:00", "evening_lookahead": true, "evening_time": "21:00",
        "live_radar_hours": 3, "scout_tools_enabled": true, "finds_go_to": "chat", "paused_until": "2026-11-27T00:00:00+00:00",
        "idle_sweep_enabled": false, "allow_llm_in_sweep": false, "scan_lookback_hours": 48, "max_context_loops": 5,
        "stale_waiting_days": 4, "pattern_detection_enabled": true, "cli_read_enabled": true, "watch_bots": ["ivy", " wren "],
        "quiet_start": "22:00", "quiet_end": "07:00"
      }
    }
    """

    @Test func statusDecodesEvery080Key() throws {
        let s = try Self.status(Self.payload080)
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        #expect(s.version == "0.8.0-beta.1")
        #expect(ProactivityBeta.supports(s, since: ProactivityBeta.pauseVersion))
        #expect(s.eveningLookahead && s.eveningTime == "21:00" && s.eveningJob == "degraded")
        #expect(s.pausedUntil == Self.utcDate("2026-11-27T00:00:00Z"))
        #expect(s.isPaused(now: now))
        #expect(!s.isPaused(now: Self.utcDate("2026-11-27T00:00:01Z")))
        #expect(s.nudgesPausedUntil == Self.utcDate("2026-11-27T00:00:00Z"))
        #expect(s.messagesUsed24h == 1 && s.messagesLimit24h == 2)
        #expect(s.messagesResetAt == Self.utcDate("2026-11-27T00:00:00Z"))
        #expect(s.missedCheckin == .init(slot: "morning", date: "2026-11-26", reason: "host_offline"))
        #expect(s.reportedScheduleTrouble == .init(job: "evening", kind: "refused", message: "Hermes refused the night-before timer."))
        #expect(s.inboxGoesTo == "ideas" && s.findsGoTo == "chat" && !s.inboxToChat)
        #expect(s.idleSweepEnabled == false && s.allowLLMInSweep == false)
        #expect(s.scanLookbackHours == 48 && s.maxContextLoops == 5 && s.staleWaitingDays == 4)
        #expect(s.patternDetection && s.cliReadEnabled)
        #expect(s.watchBots == ["ivy", "wren"])
        #expect(s.firstScanStarted == false)
    }

    /// Today's keys win over the 24-hour ones; a 0.7 payload (24-hour keys only) reads the same fields.
    @Test func todaysNudgeCountWinsOverTheRollingOne() throws {
        let both = try Self.status(#"{"budgets": {"messages_used_today": 0, "messages_limit_today": 1, "messages_used_24h": 2, "messages_limit_24h": 3}}"#)
        #expect(both.messagesUsed24h == 0 && both.messagesLimit24h == 1)
        let old = try Self.status(#"{"budgets": {"messages_used_24h": 2, "messages_limit_24h": 3}}"#)
        #expect(old.messagesUsed24h == 2 && old.messagesLimit24h == 3)
    }

    @Test func olderPayloadsLeaveThe080FieldsQuiet() throws {
        for json in [Self.fullPayload, Self.legacyPayload, "{}"] {
            let s = try Self.status(json)
            #expect(s.eveningLookahead == false, "no night-before heads-up before 0.7")
            #expect(s.pausedUntil == nil && s.nudgesPausedUntil == nil && s.missedCheckin == nil)
            #expect(s.reportedScheduleTrouble == nil && s.firstScanStarted == false)
            #expect(s.watchBots.isEmpty && s.scanLookbackHours == 72 && s.idleSweepEnabled && !s.cliReadEnabled)
        }
        // A null pause and an empty setting are both "not paused".
        let cleared = try Self.status(#"{"paused_until": null, "settings": {"paused_until": ""}}"#)
        #expect(cleared.pausedUntil == nil)
    }

    @Test func minimumVersionAndFeatureVersions() throws {
        var s = try Self.status("{}")
        #expect(ProactivityBeta.minimumVersion == "0.6.0-beta.6")
        for (version, outdated) in [("0.1.0-beta.1", true), ("0.6.0-beta.5", true), ("0.6.0-beta.6", false), ("0.6.0", false),
                                    ("0.7.0-beta.3", false), ("0.8.0-beta.1", false), ("dev", false)] {
            s.version = version
            #expect(ProactivityBeta.needsUpdate(s) == outdated, "\(version)")
        }
        s.version = "0.7.0-beta.3"
        #expect(ProactivityBeta.supports(s, since: ProactivityBeta.nightBeforeVersion))
        #expect(!ProactivityBeta.supports(s, since: ProactivityBeta.pauseVersion))
    }

    @Test func paceIncludesTheNightBeforeHeadsUp() throws {
        var s = try Self.status(Self.payload080)
        #expect(ProactivityBeta.pace(for: s) == .standard)
        ProactivityBeta.Pace.light.apply(to: &s)
        #expect(s.eveningLookahead == false && s.liveRadarHours == 0 && !s.middayCheckin)
        #expect(ProactivityBeta.pace(for: s) == .light)
        s.eveningLookahead = true
        #expect(ProactivityBeta.pace(for: s) == .custom, "Light has no heads-ups")
        ProactivityBeta.Pace.attentive.apply(to: &s)
        #expect(s.eveningLookahead && s.middayCheckin && s.liveRadarHours == 2)
        #expect(ProactivityBeta.pace(for: s) == .attentive)
        #expect(ProactivityBeta.Pace.light.fields?["evening_lookahead"] == .bool(false))
        #expect(ProactivityBeta.Pace.standard.fields?["evening_lookahead"] == .bool(true))
        #expect(ProactivityBeta.Pace.custom.fields == nil)
        #expect(ProactivityBeta.Pace.light.detail == "A morning check-in only. No heads-ups.")
        #expect(ProactivityBeta.Pace.standard.detail.contains("night-before heads-up"))
    }

    @Test func quietClashIncludesTheNightBeforeHeadsUpInOneSentence() throws {
        var s = try Self.status(Self.payload080)
        s.quietStart = "20:00"
        s.quietEnd = "08:30"
        let clashes = ProactivityBeta.quietClashes(s)
        #expect(clashes == .init(morning: true, midday: false, evening: true))
        // [proactivity-080] What the plugin really does: a check-in in quiet hours still posts at its time; the
        // night-before heads-up is skipped (its quiet_start setting and quiet_clash say the same).
        #expect(ProactivityBeta.quietClashWords(s, slot: "morning", locale: Self.us) == "It still posts at 8:00 AM, inside quiet hours.")
        #expect(ProactivityBeta.quietClashWords(s, slot: "evening", locale: Self.us) == "It’s skipped while quiet hours are on.")
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us)
                == "The morning check-in still posts at 8:00 AM, inside quiet hours. The night-before heads-up is skipped while quiet hours are on.")
        s.middayCheckin = true
        s.middayTime = "07:00"
        #expect(ProactivityBeta.quietClashWords(s, slot: "midday", locale: Self.us) == "It still posts at 7:00 AM, inside quiet hours.")
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us)
                == "The morning and midday check-ins still post at their times, inside quiet hours. The night-before heads-up is skipped while quiet hours are on.")
        s.morningCheckin = false
        s.eveningLookahead = false
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us) == "The midday check-in still posts at 7:00 AM, inside quiet hours.")
        #expect(!ProactivityBeta.quietHoursRuleWords.contains("waits until quiet hours end at"))
        #expect(ProactivityBeta.quietHoursRuleWords.contains("still posts at its time"))
        s.morningCheckin = true
        s.findsGoTo = "page"
        #expect(!ProactivityBeta.quietClashes(s).any, "only on the Proactivity page: nothing posts, so nothing clashes")
        s.findsGoTo = "chat"
        s.autonomyMode = "observe"
        #expect(!ProactivityBeta.quietClashes(s).any)
        // A plugin without the night-before heads-up never clashes on it.
        var old = try Self.status(Self.fullPayload)
        old.version = "0.6.0-beta.7"
        old.eveningLookahead = true
        old.eveningTime = "23:00"
        #expect(ProactivityBeta.quietClashes(old).evening == false)
    }

    @Test func scheduleTroubleCoversEveryTimerAndSaysWhich() throws {
        var s = try Self.status(Self.fullPayload)
        s.briefJob = "on"
        s.middayJob = "on"
        s.eveningLookahead = true
        s.eveningJob = "degraded"
        #expect(ProactivityBeta.scheduleProblem(s) == .init(job: "evening", kind: "refused"))
        #expect(ProactivityBeta.headline(s, locale: Self.us) == .init(words: "Hermes refused the night-before timer", tone: .warn))
        s.eveningJob = "on"
        s.scoutToolsEnabled = true
        s.radarJob = "unavailable"
        #expect(ProactivityBeta.scheduleProblem(s) == .init(job: "radar", kind: "unsupported"))
        #expect(ProactivityBeta.scheduleTroubleWords(.init(job: "radar", kind: "unsupported")) == "This Hermes can’t run scheduled jobs")
        #expect(ProactivityBeta.scheduleProblem(s)?.canRetry == false)
        s.liveRadarHours = 0
        #expect(ProactivityBeta.scheduleProblem(s) == nil, "daytime heads-ups off: their timer doesn't matter")
        // The plugin's own report wins, and is ignored while Speak Up is off or it is off.
        s.reportedScheduleTrouble = .init(job: "midday", kind: "refused")
        #expect(ProactivityBeta.scheduleTroubleWords(ProactivityBeta.scheduleProblem(s)!) == "Hermes refused the midday timer")
        s.autonomyMode = "observe"
        #expect(ProactivityBeta.scheduleProblem(s) == nil)
        s.autonomyMode = "prep"
        s.enabled = false
        #expect(!ProactivityBeta.scheduleTrouble(s))
        for (job, word) in [("morning", "morning"), ("midday", "midday"), ("evening", "night-before"), ("radar", "daytime heads-up")] {
            #expect(ProactivityBeta.jobWord(job) == word)
        }
        // [proactivity-080] The radar timer has one name everywhere: the plugin's and the web page's "daytime heads-up".
        #expect(ProactivityBeta.scheduleTroubleWords(.init(job: "radar", kind: "refused")) == "Hermes refused the daytime heads-up timer")
    }

    @Test func headlineSaysPausedAndHeadsUpsOnlyIsNotAWarning() throws {
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        var s = try Self.status(Self.payload080)
        s.reportedScheduleTrouble = nil
        s.eveningJob = "on"
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "Paused until tomorrow", tone: .quiet))
        #expect(ProactivityBeta.pausedWords(s, now: now, locale: Self.us) == "Paused until tomorrow")
        s.pausedUntil = Self.utcDate("2026-11-30T00:00:00Z")
        #expect(ProactivityBeta.pausedWords(s, now: now, locale: Self.us) == "Paused until Monday, 12:00 AM")
        // [proactivity-080] A pause that ends later today (an ISO time set on the gateway) says so, as the web page does.
        s.pausedUntil = Self.utcDate("2026-11-26T18:00:00Z")
        #expect(ProactivityBeta.pausedWords(s, now: now, locale: Self.us) == "Paused until today, 6:00 PM")
        s.pausedUntil = Self.utcDate("2026-11-27T09:00:00Z")
        #expect(ProactivityBeta.pausedWords(s, now: now, locale: Self.us) == "Paused until tomorrow, 9:00 AM")
        s.pausedUntil = nil
        // Heads-ups only: no check-in is coming, and that is what was asked for.
        s.morningCheckin = false
        s.middayCheckin = false
        s.hasNextCheckinField = true
        s.nextCheckinAt = nil
        #expect(ProactivityBeta.headsUpsOnly(s))
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "On · Heads-ups only", tone: .on))
        s.eveningLookahead = false
        s.liveRadarHours = 0
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "On · No check-in scheduled", tone: .warn))
    }

    /// [proactivity-080] "Only on the Proactivity page" is a choice, not a fault: the plugin schedules no check-in
    /// (`next_checkin` null, every job off), and the page says where things go instead of an orange warning.
    @Test func pageOnlyIsAChoiceNotAWarning() throws {
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        var s = try Self.status(Self.payload080)
        s.reportedScheduleTrouble = nil
        s.eveningJob = "off"
        s.pausedUntil = nil
        s.findsGoTo = "page"
        s.hasNextCheckinField = true
        s.nextCheckinAt = nil
        #expect(ProactivityBeta.pageOnly(s))
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "On · Only on the Proactivity page", tone: .on))
        #expect(ProactivityBeta.speakUpSubtitle(s, botName: "Otto") == "Check-ins, heads-ups and nudges stay on the Proactivity page")
        s.quietHoursActive = true
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us).words == "On · Only on the Proactivity page")
        s.quietHoursActive = false
        // An older plugin still posted check-ins with "page": nothing changes there.
        s.version = "0.7.0-beta.3"
        #expect(!ProactivityBeta.pageOnly(s))
        #expect(ProactivityBeta.speakUpSubtitle(s, botName: "Otto") == "Check-ins, heads-ups and nudges in Otto’s chat")
        s.version = "0.8.0-beta.1"
        s.findsGoTo = "chat"
        #expect(!ProactivityBeta.pageOnly(s))
        #expect(ProactivityBeta.speakUpSubtitle(s, botName: "Otto") == "Check-ins, heads-ups and nudges in Otto’s chat")
        s.autonomyMode = "observe"
        #expect(ProactivityBeta.speakUpSubtitle(s, botName: "Otto") == "Keeping track quietly")
    }

    /// [proactivity-080] "Suggestions Today" reads the count since local midnight when the plugin sends it.
    @Test func suggestionsTodayPrefersTheCountSinceMidnight() throws {
        let both = try Self.status(#"{"inbox": {"where": "ideas", "to_chat": false}, "budgets": {"offers_used_today": 1, "offers_limit_today": 6, "offers_used_24h": 4, "offers_limit_24h": 6}}"#)
        #expect(ProactivityBeta.usageTodayLabel(both) == "Suggestions Today")
        #expect(ProactivityBeta.messagesTodayWords(both) == "1 of 6")
        let old = try Self.status(#"{"inbox": {"where": "ideas", "to_chat": false}, "budgets": {"offers_used_24h": 4, "offers_limit_24h": 6}}"#)
        #expect(ProactivityBeta.messagesTodayWords(old) == "4 of 6")
    }

    @Test func notThisWords() {
        #expect(ProactivityBeta.removedFromOpenItemsWords == "Removed from open items")
        #expect(ProactivityBeta.notThisFailedWords == "Couldn’t remove it. Try again.")
    }

    @Test func settingsRootRowValue() throws {
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        #expect(ProactivityBeta.rootRowValue(nil, now: now, locale: Self.us) == nil, "blank before any status")
        var s = try Self.status(Self.fullPayload)
        #expect(ProactivityBeta.rootRowValue(.init(s), now: now, locale: Self.us) == "On · Next 8:00 AM")
        s.autonomyMode = "observe"
        #expect(ProactivityBeta.rootRowValue(.init(s), now: now, locale: Self.us) == "Paused")
        s.autonomyMode = "prep"
        s.pausedUntil = Self.utcDate("2026-11-27T00:00:00Z")
        #expect(ProactivityBeta.rootRowValue(.init(s), now: now, locale: Self.us) == "Paused")
        #expect(ProactivityBeta.rootRowValue(.init(s), now: Self.utcDate("2026-11-27T01:00:00Z"), locale: Self.us) == "On · Next 8:00 AM",
                "the pause is over")
        #expect(ProactivityBeta.rootRowValue(.init(s), now: Self.utcDate("2026-11-27T09:00:00Z"), locale: Self.us) == "On",
                "the check-in it knew of has passed too")
        s.enabled = false
        #expect(ProactivityBeta.rootRowValue(.init(s), now: now, locale: Self.us) == "Off")
        // The time is on the gateway's clock, kept with the snapshot.
        let chicago = ProactivityBeta.RowSnapshot(enabled: true, observe: false, pausedUntil: nil,
                                                  nextCheckinAt: Self.utcDate("2026-11-27T14:00:00Z"), zone: "America/Chicago")
        #expect(ProactivityBeta.rootRowValue(chicago, now: now, locale: Self.us) == "On · Next 8:00 AM")
        let data = try JSONEncoder().encode(chicago)
        #expect(try JSONDecoder().decode(ProactivityBeta.RowSnapshot.self, from: data) == chicago)
    }

    @Test func specWordsAreExact() throws {
        #expect(ProactivityBeta.featureSentence == "Proactivity lets your bot keep an eye on what you’ve left open (replies you owe, deadlines, trips) and tell you in its chat. It only reads; it never sends, books or changes anything for you.")
        #expect(ProactivityBeta.disclosure == "It reads this bot’s 1:1 chats, its connected apps (calendar, mail, Slack, Notion) and, on your main bot, your chats with your other bots and their unanswered reports — read-only. It can optionally run read-only command-line tools. What it reads goes only to the model your bot already uses.")
        #expect(ProactivityBeta.speakUpOffFooter == "Keeping track quietly. Nothing is posted until you turn Speak Up back on.")
        #expect(ProactivityBeta.pauseUntilTomorrowTitle == "Pause Until Tomorrow")
        #expect(ProactivityBeta.pausedUntilTomorrowWords == "Paused until tomorrow")
        #expect(ProactivityBeta.extraNudgesTitle == "Extra Nudges a Day" && ProactivityBeta.extraNudgesSubtitle == "Beyond scheduled check-ins")
        #expect(ProactivityBeta.nudgesTodayLabel == "Nudges Today" && ProactivityBeta.suggestionsTodayLabel == "Suggestions Today")
        #expect(ProactivityBeta.chatsScannedLabel == "Chats Scanned")
        #expect(ProactivityBeta.daytimeHeadsUpsTitle == "Daytime Heads-Ups" && ProactivityBeta.nightBeforeTitle == "Night-Before Heads-Up")
        #expect(ProactivityBeta.pageOnlyTitle == "Only on the Proactivity page")
        #expect(ProactivityBeta.openItemsHistoryTitle == "Open Items & History" && ProactivityBeta.webPageLabel == "Proactivity")
        #expect(ProactivityBeta.pageLabel == "Proactivity (Beta)")
        #expect(ProactivityBeta.updateOpenItemsTitle == "Update Open Items" && ProactivityBeta.updateOpenItemsSubtitle == "Nothing is sent")
        #expect(ProactivityBeta.activeDaysTitle == "Active Days" && ProactivityBeta.readMailCalendarTitle == "Read Mail and Calendar Directly")
        #expect(ProactivityBeta.hiddenWords == "Hidden · Fewer like this" && ProactivityBeta.undoTitle == "Undo")
        #expect(ProactivityBeta.checkInStartedWords == "Check-in started" && ProactivityBeta.openChatTitle == "Open Chat")
        #expect(ProactivityBeta.overdueFirstTitle == "Put Overdue Items First" && ProactivityBeta.speakUpTitle == "Speak Up")
        let at = Self.utcDate("2026-11-26T09:00:00Z")
        #expect(ProactivityBeta.chatsScannedWords(nil) == "No chats scanned yet")
        #expect(ProactivityBeta.chatsScannedWords(at, now: at.addingTimeInterval(10)) == "Chats scanned just now")
        #expect(ProactivityBeta.chatsScannedWords(at, now: at.addingTimeInterval(300)) == "Chats scanned 5m ago")
        #expect(ProactivityBeta.chatsScannedWords(at, now: at.addingTimeInterval(86400)) == "Chats scanned yesterday")
        #expect(ProactivityBeta.lookbackWords(24) == "1 day" && ProactivityBeta.lookbackWords(72) == "3 days")
        #expect(ProactivityBeta.lookbackWords(168) == "1 week" && ProactivityBeta.lookbackWords(36) == "36 hours")
        #expect(ProactivityBeta.lookbackChoices(including: 36) == [24, 36, 48, 72, 168, 336])
    }

    @Test func turnOnSaysTheFirstCheckinAndTheFirstScan() throws {
        let now = Self.utcDate("2026-11-26T10:00:00Z")
        var s = try Self.status(Self.fullPayload)
        #expect(ProactivityBeta.firstCheckinWords(s, now: now, locale: Self.us) == "First check-in tomorrow at 8:00 AM.")
        #expect(ProactivityBeta.turnedOnWords(s, botName: "Otto", now: now, locale: Self.us) == "First check-in tomorrow at 8:00 AM.")
        s.firstScanStarted = true
        #expect(ProactivityBeta.turnedOnWords(s, botName: "Otto", now: now, locale: Self.us)
                == "First check-in tomorrow at 8:00 AM. It’s reading your recent chats now. Nothing is sent.")
        s.nextCheckinAt = nil
        #expect(ProactivityBeta.firstCheckinWords(s, now: now, locale: Self.us) == nil)
        #expect(ProactivityBeta.turnedOnWords(s, botName: "Otto", now: now, locale: Self.us).hasPrefix("On for Otto."))
        #expect(ProactivityBeta.dayAtTime(Self.utcDate("2026-11-26T13:00:00Z"), now: now, zone: Self.utc, locale: Self.us) == "today at 1:00 PM")
    }

    @Test func patchAnswerCarriesFirstScanStarted() async throws {
        let client = PagesFakeClient { _ in
            ["ok": true, "first_scan_started": true, "status": ["version": "0.8.0-beta.1", "enabled": true]]
        }
        let s = try await ProactivityBetaAPI.patchSettings(client, profile: "default", fields: ["enabled": .bool(true)])
        #expect(s.enabled && s.firstScanStarted)
    }

    @Test func manualCheckInFailureNeverPromisesARetry() {
        let busy = httpError(409, "You were talking to the bot, so it will bring this up at the next check.")
        #expect(ProactivityBetaAPI.checkInErrorWords(busy) == "You were talking to the bot. Try Check In Now again in a moment.")
        let refused = httpError(409, "Hermes did not take the message, so it will be tried again at the next check.")
        #expect(ProactivityBetaAPI.checkInErrorWords(refused) == "Hermes did not take the message. Try Check In Now again in a moment.")
        let raw = httpError(409, "Could not start check-in (shared_chat).")
        #expect(ProactivityBetaAPI.checkInErrorWords(raw) == "Couldn’t start a check-in. Try Check In Now again in a moment.")
        let plain = httpError(409, "This Hermes cannot post to the bot's chat.")
        #expect(ProactivityBetaAPI.checkInErrorWords(plain) == "This Hermes cannot post to the bot's chat.")
        #expect(ProactivityBetaAPI.checkInErrorWords(HTTPError(status: 409, body: nil)) == "The chat is busy right now. Try Check In Now again in a moment.")
        #expect(!ProactivityBetaAPI.checkInErrorWords(HTTPError(status: 500, body: nil)).contains("next check"))
    }

    @Test func missedCheckinAndDeliveryNoteWords() throws {
        #expect(ProactivityBeta.missedCheckinWords(.init(slot: "morning", date: "2026-11-26", reason: "host_offline"))
                == "The morning check-in didn’t run because Hermes was offline.")
        #expect(ProactivityBeta.missedCheckinWords(.init(slot: "midday", date: "", reason: "schedule_refused"))
                == "The midday check-in didn’t run because Hermes refused its timer.")
        #expect(ProactivityBeta.missedCheckinWords(.init(slot: "evening", date: "", reason: "other")) == "The night-before heads-up didn’t run.")
        var s = try Self.status(Self.payload080)
        #expect(ProactivityBeta.deliveryNote(s) == "No chat delivery here, so finds go to Tasks › Ideas.")
        s.findsGoTo = "ideas"
        #expect(ProactivityBeta.deliveryNote(s) == nil, "the real place is the pick")
        let full = try Self.status(Self.fullPayload)
        #expect(ProactivityBeta.deliveryNote(full) == nil)
    }

    @Test func gbrainSourceDecodesAndSummarizes() throws {
        let off = try Self.status(#"{"version": "0.8.0-beta.3", "gbrain_available": true, "settings": {"scan_recent_chats": true, "scout_tools_enabled": true, "watch_all_bots": true, "gbrain_enabled": false}}"#)
        #expect(ProactivityBeta.supports(off, since: ProactivityBeta.gbrainVersion))
        #expect(off.gbrainAvailable && !off.gbrainEnabled)
        #expect(ProactivityBeta.sourcesSummary(off, isMainBot: true) == "3 of 4 on")
        #expect(ProactivityBeta.sourcesList(off, isMainBot: true) == "Your chats, Connected apps, Other bots")

        let on = try Self.status(#"{"version": "0.8.0-beta.3", "gbrain_available": true, "settings": {"scan_recent_chats": true, "scout_tools_enabled": true, "watch_all_bots": true, "gbrain_enabled": true}}"#)
        #expect(ProactivityBeta.sourcesSummary(on, isMainBot: true) == "All on")
        #expect(ProactivityBeta.sourcesList(on, isMainBot: true) == "Your chats, Connected apps, Other bots, GBrain")

        let older = try Self.status(#"{"version": "0.8.0-beta.2", "settings": {"scan_recent_chats": true, "scout_tools_enabled": true, "watch_all_bots": true}}"#)
        #expect(!ProactivityBeta.supports(older, since: ProactivityBeta.gbrainVersion))
        #expect(!older.gbrainAvailable && !older.gbrainEnabled)
        #expect(ProactivityBeta.sourcesSummary(older, isMainBot: true) == "All on")
    }
}
