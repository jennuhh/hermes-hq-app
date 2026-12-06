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
      "version": "0.6.0-beta.3",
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

    @Test func statusDecodesFull060Payload() throws {
        let s = try Self.status(Self.fullPayload)
        #expect(s.version == "0.6.0-beta.3")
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
        #expect(s.hasScheduleSettings)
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
        #expect(ProactivityBeta.headline(obs, now: Self.utcDate("2026-11-26T10:00:00Z"), locale: Self.us) == .init(words: "On · Keeping track only", tone: .on))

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
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "Check-in couldn’t be scheduled", tone: .warn))
        // A degraded job for a check-in that is off isn't trouble.
        s.morningCheckin = false
        s.lastCheckinOutcome = nil
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us).tone == .quiet)
        s.middayJob = "unavailable"
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us).tone == .warn)
        s.enabled = false
        #expect(ProactivityBeta.headline(s, now: now, locale: Self.us) == .init(words: "Off · Nothing is read, noted or sent", tone: .off))
    }

    @Test func summaryWords() throws {
        var s = try Self.status(Self.fullPayload)
        #expect(ProactivityBeta.bridgeSummary(s) == "3 waiting · 3 open")
        #expect(ProactivityBeta.bridgeSummary(nil) == "Overview & settings")
        let empty = try Self.status(Self.legacyPayload)
        #expect(ProactivityBeta.bridgeSummary(empty) == "Overview & settings")
        #expect(ProactivityBeta.openItemsWords(s) == "3 open · 1 snoozed")
        #expect(ProactivityBeta.openItemsWords(empty) == "None")
        #expect(ProactivityBeta.usageTodayLabel(s) == "Messages Today")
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

    @Test func fallbackPageIsThe060Page() {
        let page = ProactivityBeta.fallbackPage
        #expect(page.version == "0.6.0-beta.3")
        #expect(page.symbol == ProactivityBeta.symbol)
        #expect(ProactivityBeta.symbol == "sun.horizon")
        #expect(page.description == "Keeps track of what's left open in your chats and checks in each morning.")
    }

    /// The words the page shows never use the first Beta's engine names.
    @Test func pageCopyHasNoOldJargon() throws {
        let banned = ["Autonomy Mode", "Tier 0", "Tier 1", "Tier 2", "In-Turn Next-Step Anticipation", "Open-Loop & Commitment Radar",
                      "Signal-Gated Idle Sweeps", "Unified Daily Brief", "Repetition Spotter", "Pending Offers", "Open Loops",
                      "24h Offer Budget", "Run Signal Check Now", "Hard safety fence", "calibration"]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let files = ["App/Settings/ProactivityBetaPage.swift", "App/Settings/ProactivitySubpages.swift", "HermesKit/Plugins/ProactivityBeta.swift"]
        for file in files {
            let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
            for phrase in banned { #expect(!text.contains(phrase), "\(file) says “\(phrase)”") }
        }
        let s = try Self.status(Self.fullPayload)
        let shown = [ProactivityBeta.headline(s, locale: Self.us).words, ProactivityBeta.bridgeSummary(s),
                     ProactivityBeta.openItemsWords(s), ProactivityBeta.fallbackPage.description]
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
                      "what it may read", "where it tells you", "how it speaks up"] {
            let hits = SettingsSearch.results(query, in: entries)
            #expect(hits.contains { $0.target == .root("proactivity-beta") && $0.label == "Proactivity (Beta)" }, "\(query)")
        }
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
        #expect(s.hasMorningAllClear && s.morningAllClear == false)
        #expect(s.hasSourcesSettings && s.scanRecentChats && s.scoutToolsEnabled)
        #expect(s.hasWatchAllBots && s.watchAllBots == false)
        #expect(s.hasFindsGoTo && s.findsGoTo == "ideas" && s.chatLookup == false)
        #expect(s.hasGuidanceNotes && s.focusNote == "Invoices and renewals" && s.skipNote == "Family plans")
        #expect(s.hasInTurnEnabled && s.inTurnEnabled == false)

        // Pace detection & application.
        #expect(ProactivityBeta.pace(for: s) == .attentive)
        ProactivityBeta.Pace.light.apply(to: &s)
        #expect(ProactivityBeta.pace(for: s) == .light)
        ProactivityBeta.Pace.standard.apply(to: &s)
        #expect(ProactivityBeta.pace(for: s) == .standard)
        s.liveRadarHours = 4
        #expect(ProactivityBeta.pace(for: s) == .custom)

        // Summaries.
        #expect(ProactivityBeta.morningSummary(s, locale: Self.us) == "7:30 AM · Weekdays")
        #expect(ProactivityBeta.middaySummary(s, locale: Self.us) == "Off")
        s.middayCheckin = true
        #expect(ProactivityBeta.middaySummary(s, locale: Self.us) == "12:30 PM · Weekdays")
        #expect(ProactivityBeta.quietHoursSummary(s, locale: Self.us) == "10:00 PM – 8:00 AM")
        #expect(ProactivityBeta.clockZoneNote(s) == "Times use your gateway’s clock (America/Chicago).")

        // Quiet hours window & overlap detection.
        #expect(ProactivityBeta.isInQuietHours("22:00", quietStart: "22:00", quietEnd: "08:00") == true)
        #expect(ProactivityBeta.isInQuietHours("07:30", quietStart: "22:00", quietEnd: "08:00") == true)
        #expect(ProactivityBeta.isInQuietHours("08:00", quietStart: "22:00", quietEnd: "08:00") == false)
        #expect(ProactivityBeta.isInQuietHours("12:30", quietStart: "22:00", quietEnd: "08:00") == false)
        #expect(ProactivityBeta.isInQuietHours("03:00", quietStart: "01:00", quietEnd: "06:00") == true)
        #expect(ProactivityBeta.isInQuietHours("08:00", quietStart: "08:00", quietEnd: "08:00") == false)
        #expect(ProactivityBeta.quietOverlapNote(s, locale: Self.us)?.contains("7:30 AM") == true)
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
        #expect(ProactivityBeta.placeWords("page") == "Dashboard Only")
        #expect(ProactivityBeta.guidanceSummary(s) == "Both set")
        #expect(ProactivityBeta.appendStarter("Replies I owe people", to: "") == "Replies I owe people")
        #expect(ProactivityBeta.appendStarter("Replies I owe people", to: "Invoices,") == "Invoices, Replies I owe people")
        #expect(ProactivityBeta.appendStarter("invoices", to: "Invoices") == "Invoices")
        #expect(ProactivityBeta.modeWords("observe") == "Keep Track Only")
        #expect(ProactivityBeta.modeWords("prep") == "Check In & Speak Up")
        #expect(ProactivityBeta.modeWords("full") == "Speak Up, Urgent First")

        // Legacy payload keeps optional feature flags false.
        let legacy = try Self.status(Self.legacyPayload)
        #expect(!legacy.hasMorningAllClear && !legacy.hasSourcesSettings && !legacy.hasWatchAllBots && !legacy.hasFindsGoTo && !legacy.hasGuidanceNotes)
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
        #expect(ProactivityBeta.modeShortWords("observe") == "Track Only")
        #expect(ProactivityBeta.modeShortWords("PREP") == "Speak Up")
        #expect(ProactivityBeta.modeShortWords("full") == "Urgent First")
        #expect(ProactivityBeta.modeShortWords("") == "Speak Up")
    }
}
