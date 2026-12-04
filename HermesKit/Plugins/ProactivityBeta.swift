// [proactivity-beta] Wire contract and REST client for the optional hermes-hq-proactive Beta plugin
// (mrcharlesiv/hermes-hq-plugins/hermes-hq-proactive). Off by default on the gateway; toggling it on or off
// calls PATCH /api/plugins/hermes-hq-proactive/settings for the chosen bot profile.
//
// [proactivity-settings] 0.6.0: the status carries the everyday check-in settings (morning check-in, time, days,
// daytime looks, quiet hours, messages a day), what is waiting, and the schedule's health. Every new field is
// optional, so a 0.1.0-beta.1 gateway still decodes. The words the Settings page shows are made here, in one place
// both platforms copy (windows/src/Hermes.Core/Settings/ProactivityBeta.cs), so the tests hold them.

import Foundation

nonisolated enum ProactivityBeta {
    static let pluginName = "hermes-hq-proactive"
    static let pluginSource = "mrcharlesiv/hermes-hq-plugins/hermes-hq-proactive"
    static let pageLabel = "Proactivity (Beta)"
    static let route = "/api/plugins/hermes-hq-proactive"
    /// The SF Symbol for Proactivity everywhere in Settings (a sunrise: it checks in each morning).
    static let symbol = "sun.horizon"

    /// The main page's section headers, one question each (the Windows pane uses the same words).
    enum SectionTitle {
        static let today = "Today"
        static let when = "When It Checks In"
        static let reach = "How It Reaches You"
        static let watch = "What It Watches"
        static let all = [today, when, reach, watch]
    }

    struct Status: Equatable, Sendable {
        var version: String
        var beta: Bool
        var enabled: Bool
        /// "observe" (keep track only), "prep" or "full".
        var autonomyMode: String
        var quietHoursActive: Bool
        var quietStart: String
        var quietEnd: String
        /// The gateway's time zone name ("Europe/London"), when it says.
        var timezone: String?
        /// The gateway's clock now, "HH:MM".
        var localTime: String?
        /// True when the gateway reports 0.6.0 check-in settings (`morning_checkin`).
        var hasScheduleSettings: Bool
        var morningCheckin: Bool
        var checkinTime: String
        /// "daily" or "weekdays".
        var checkinDays: String
        var middayCheckin: Bool
        var middayTime: String
        /// 0 (off), 2, 3 or 4.
        var liveRadarHours: Int
        var scoutToolsEnabled: Bool
        var hasMorningAllClear: Bool = false
        var morningAllClear: Bool = true
        var hasSourcesSettings: Bool = false
        var scanRecentChats: Bool = true
        var hasWatchAllBots: Bool = false
        var watchAllBots: Bool = true
        var hasFindsGoTo: Bool = false
        var findsGoTo: String = "chat"
        var chatLookup: Bool = true
        var hasGuidanceNotes: Bool = false
        var focusNote: String = ""
        var skipNote: String = ""
        var hasInTurnEnabled: Bool = false
        var inTurnEnabled: Bool = true
        var messagesUsed24h: Int
        var messagesLimit24h: Int
        var offersUsed24h: Int
        var offersLimit24h: Int
        var pendingOffers: Int
        var waitingOffers: Int
        var pendingTasks: Int
        var openLoops: Int
        var snoozedLoops: Int
        var activeWatches: Int
        var lastCheckAt: Date?
        var lastCheckSummary: String?
        /// The morning job's state: "on", "off", "degraded", "unavailable" or "" (not set up yet).
        var briefJob: String
        var middayJob: String
        var radarJob: String
        /// Where finds land ("chat", "ideas", "page").
        var inboxGoesTo: String?
        var inboxToChat: Bool
        var inboxNote: String?
        /// True when the gateway explicitly sent a `next_checkin` key (including `null`).
        var hasNextCheckinField: Bool
        var nextCheckinAt: Date?
        var nextCheckinOffsetSeconds: Int?
        var nextCheckinSlot: String?
        /// The last check-in's outcome ("running" while one is under way).
        var lastCheckinOutcome: String?

        var waiting: Int { waitingOffers + pendingTasks }
        var checkingInNow: Bool { lastCheckinOutcome?.lowercased() == "running" }
        var isObserveOnly: Bool { autonomyMode.lowercased() == "observe" }

        static func parse(_ data: Data) throws -> Status {
            let root = try JSONValue.parse(data)
            return decode(root)
        }

        static func decode(_ root: JSONValue) -> Status {
            let budgets = root["budgets"]
            let counts = root["counts"]
            let settings = root["settings"]
            let inbox = root["inbox"]
            let lastCheck = root["last_check"] ?? root["last_sweep"]
            let checkinTime = RosterText.trimmed(settings?["checkin_time"])
                ?? settings?["brief_hour"]?.int.map { String(format: "%02d:00", max(0, min(23, $0))) }
                ?? "08:00"
            let pendingOffers = counts?["pending_offers"]?.int ?? 0
            let waitingOffers = counts?["waiting_offers"]?.int ?? pendingOffers
            let offersUsed = budgets?["offers_used_24h"]?.int ?? 0
            let rawOffersLimit = budgets?["offers_limit_24h"]?.int
            let offersLimit = rawOffersLimit ?? 6
            let inboxGoesTo = RosterText.trimmed(inbox?["goes_to"])
            let inboxToChat = inbox?["to_chat"]?.bool ?? (inboxGoesTo == nil || inboxGoesTo == "chat")
            let hasNextField: Bool
            if case .object(let dict) = root { hasNextField = dict["next_checkin"] != nil } else { hasNextField = false }
            let hasSchedule: Bool
            let hasMorningAllClear: Bool
            let hasSourcesSettings: Bool
            let hasWatchAllBots: Bool
            let hasFindsGoTo: Bool
            let hasGuidanceNotes: Bool
            let hasInTurnEnabled: Bool
            if case .object(let dict)? = settings {
                hasSchedule = dict["morning_checkin"] != nil
                hasMorningAllClear = dict["morning_all_clear"] != nil
                hasSourcesSettings = dict["scan_recent_chats"] != nil || dict["scout_tools_enabled"] != nil
                hasWatchAllBots = dict["watch_all_bots"] != nil
                hasFindsGoTo = dict["finds_go_to"] != nil
                hasGuidanceNotes = dict["focus_note"] != nil || dict["skip_note"] != nil
                hasInTurnEnabled = dict["in_turn_enabled"] != nil
            } else {
                hasSchedule = false
                hasMorningAllClear = false
                hasSourcesSettings = false
                hasWatchAllBots = false
                hasFindsGoTo = false
                hasGuidanceNotes = false
                hasInTurnEnabled = false
            }
            let findsGoTo = (RosterText.trimmed(settings?["finds_go_to"]) ?? inboxGoesTo ?? "chat").lowercased()
            let focusNote = RosterText.trimmed(settings?["focus_note"]) ?? ""
            let skipNote = RosterText.trimmed(settings?["skip_note"]) ?? ""
            let nextAtRaw = RosterText.trimmed(root["next_checkin"]?["at"])
            return Status(
                version: RosterText.trimmed(root["version"]) ?? "0.1.0-beta.1",
                beta: root["beta"]?.bool ?? true,
                enabled: root["enabled"]?.bool ?? settings?["enabled"]?.bool ?? false,
                autonomyMode: (RosterText.trimmed(root["autonomy_mode"]) ?? RosterText.trimmed(settings?["autonomy_mode"]) ?? "prep").lowercased(),
                quietHoursActive: root["quiet_hours_active"]?.bool ?? false,
                quietStart: RosterText.trimmed(settings?["quiet_start"]) ?? "22:00",
                quietEnd: RosterText.trimmed(settings?["quiet_end"]) ?? "08:00",
                timezone: RosterText.trimmed(root["timezone"]),
                localTime: RosterText.trimmed(root["local_time"]),
                hasScheduleSettings: hasSchedule,
                morningCheckin: settings?["morning_checkin"]?.bool ?? settings?["daily_brief_enabled"]?.bool ?? true,
                checkinTime: checkinTime,
                checkinDays: RosterText.trimmed(settings?["checkin_days"])?.lowercased() ?? "daily",
                middayCheckin: settings?["midday_checkin"]?.bool ?? false,
                middayTime: RosterText.trimmed(settings?["midday_time"]) ?? "13:00",
                liveRadarHours: settings?["live_radar_hours"]?.int ?? 0,
                scoutToolsEnabled: settings?["scout_tools_enabled"]?.bool ?? true,
                hasMorningAllClear: hasMorningAllClear,
                morningAllClear: settings?["morning_all_clear"]?.bool ?? true,
                hasSourcesSettings: hasSourcesSettings,
                scanRecentChats: settings?["scan_recent_chats"]?.bool ?? true,
                hasWatchAllBots: hasWatchAllBots,
                watchAllBots: settings?["watch_all_bots"]?.bool ?? true,
                hasFindsGoTo: hasFindsGoTo,
                findsGoTo: findsGoTo,
                chatLookup: settings?["chat_lookup"]?.bool ?? true,
                hasGuidanceNotes: hasGuidanceNotes,
                focusNote: focusNote,
                skipNote: skipNote,
                hasInTurnEnabled: hasInTurnEnabled,
                inTurnEnabled: settings?["in_turn_enabled"]?.bool ?? true,
                messagesUsed24h: budgets?["messages_used_24h"]?.int ?? offersUsed,
                messagesLimit24h: budgets?["messages_limit_24h"]?.int ?? settings?["daily_message_budget"]?.int ?? rawOffersLimit ?? 1,
                offersUsed24h: offersUsed,
                offersLimit24h: offersLimit,
                pendingOffers: pendingOffers,
                waitingOffers: waitingOffers,
                pendingTasks: counts?["pending_tasks"]?.int ?? 0,
                openLoops: counts?["open_loops"]?.int ?? 0,
                snoozedLoops: counts?["snoozed_loops"]?.int ?? 0,
                activeWatches: counts?["active_watches"]?.int ?? 0,
                lastCheckAt: ProactivityBeta.date(lastCheck?["at"]),
                lastCheckSummary: RosterText.trimmed(lastCheck?["summary"]),
                briefJob: RosterText.trimmed(root["brief_job"])?.lowercased() ?? "",
                middayJob: RosterText.trimmed(root["midday_job"])?.lowercased() ?? "",
                radarJob: RosterText.trimmed(root["radar_job"])?.lowercased() ?? "",
                inboxGoesTo: inboxGoesTo,
                inboxToChat: inboxToChat,
                inboxNote: RosterText.trimmed(inbox?["note"]),
                hasNextCheckinField: hasNextField,
                nextCheckinAt: ProactivityBeta.date(root["next_checkin"]?["at"]),
                nextCheckinOffsetSeconds: nextAtRaw.flatMap(ProactivityBeta.offsetSeconds(in:)),
                nextCheckinSlot: RosterText.trimmed(root["next_checkin"]?["slot"]),
                lastCheckinOutcome: RosterText.trimmed(root["last_checkin"]?["outcome"])
            )
        }
    }

    /// The answer to `POST /checkin`.
    struct CheckInResult: Equatable, Sendable {
        var ok: Bool
        var deliveryID: String?
        var slot: String

        static func parse(_ data: Data) throws -> CheckInResult {
            let root = try JSONValue.parse(data)
            return CheckInResult(
                ok: root["ok"]?.bool ?? true,
                deliveryID: RosterText.trimmed(root["delivery_id"]),
                slot: RosterText.trimmed(root["slot"]) ?? "manual"
            )
        }
    }

    /// One pending find from `GET /overview` (`pending_offers`), matching the plugin page's `sortFinds` split.
    struct Find: Identifiable, Equatable, Sendable {
        var id: String
        var title: String
        var summary: String
        var why: String?
        var category: String
        var tier: Int
        var deliveredTo: String?
        var saidAt: Date?
        var hasDraft: Bool
        var createdAt: Date?

        var urgent: Bool { tier >= 2 }
        var isSaidInChat: Bool { deliveredTo == "chat" && saidAt != nil }

        /// Matches `waiting_offers` on the gateway and `sortFinds().waiting` on the plugin page.
        var isWaitingOnUser: Bool {
            deliveredTo != "ideas" && deliveredTo != "checkin" && !(deliveredTo == "chat" && saidAt == nil)
        }

        var symbol: String {
            switch category.lowercased() {
            case "deadline", "calendar", "meeting_prep": return "calendar"
            case "followup", "waiting_on", "stale_waiting": return "bubble.left.and.text.bubble.right"
            case "prepared_draft", "draft": return "doc.text"
            case "research", "compare": return "magnifyingglass"
            default: return "lightbulb"
            }
        }

        static func decode(_ value: JSONValue) -> Find? {
            guard let id = RosterText.trimmed(value["id"]),
                  let title = RosterText.trimmed(value["title"]) else { return nil }
            let draft = RosterText.trimmed(value["draft_content"]) ?? ""
            return Find(
                id: id,
                title: title,
                summary: RosterText.trimmed(value["summary"]) ?? "",
                why: RosterText.trimmed(value["why"]),
                category: RosterText.trimmed(value["category"]) ?? "suggestion",
                tier: value["tier"]?.int ?? 1,
                deliveredTo: RosterText.trimmed(value["delivered_to"])?.lowercased(),
                saidAt: ProactivityBeta.date(value["said_at"]),
                hasDraft: !draft.isEmpty,
                createdAt: ProactivityBeta.date(value["created_at"])
            )
        }
    }

    /// One open item tracked by Proactivity (`GET /overview` `loops` with `status == "open"`).
    struct OpenLoop: Identifiable, Equatable, Sendable {
        var id: String
        var kind: String
        var title: String
        var detail: String?
        var owner: String
        var counterparty: String?
        var priority: Int
        var dueAt: Date?
        var updatedAt: Date?

        func isOverdue(now: Date = Date()) -> Bool {
            dueAt.map { $0 < now } ?? false
        }

        func subtitle(now: Date = Date(), zone: TimeZone = .current, locale: Locale = .current) -> String? {
            if let dueAt {
                if dueAt < now { return "Overdue" }
                return "Due \(ProactivityBeta.dayAndTime(dueAt, now: now, zone: zone, locale: locale))"
            }
            if let counterparty, !counterparty.isEmpty {
                return kind == "waiting_on" ? "Waiting on \(counterparty)" : counterparty
            }
            switch kind.lowercased() {
            case "waiting_on": return "Waiting on someone"
            case "followup": return "Follow-up"
            case "commitment": return owner == "bot" ? "Bot follow-up" : "Open promise"
            default: return detail
            }
        }

        static func decode(_ value: JSONValue) -> OpenLoop? {
            guard RosterText.trimmed(value["status"])?.lowercased() ?? "open" == "open",
                  let id = RosterText.trimmed(value["id"]),
                  let title = RosterText.trimmed(value["title"]) else { return nil }
            return OpenLoop(
                id: id,
                kind: RosterText.trimmed(value["kind"])?.lowercased() ?? "commitment",
                title: title,
                detail: RosterText.trimmed(value["detail"]),
                owner: RosterText.trimmed(value["owner"])?.lowercased() ?? "user",
                counterparty: RosterText.trimmed(value["counterparty"]),
                priority: value["priority"]?.int ?? 2,
                dueAt: ProactivityBeta.date(value["due_at"]),
                updatedAt: ProactivityBeta.date(value["updated_at"])
            )
        }
    }

    /// One recent check-in entry from `GET /overview` (`checkins`).
    struct CheckIn: Identifiable, Equatable, Sendable {
        var id: String
        var slot: String
        var outcome: String
        var startedAt: Date?
        var finishedAt: Date?
        var taskCount: Int

        static func decode(_ value: JSONValue) -> CheckIn? {
            guard let id = RosterText.trimmed(value["id"]) else { return nil }
            return CheckIn(
                id: id,
                slot: RosterText.trimmed(value["slot"])?.lowercased() ?? "manual",
                outcome: RosterText.trimmed(value["outcome"])?.lowercased() ?? "",
                startedAt: ProactivityBeta.date(value["started_at"]),
                finishedAt: ProactivityBeta.date(value["finished_at"]),
                taskCount: value["card_ids"]?.array?.count ?? 0
            )
        }
    }

    /// Full live snapshot from `GET /overview` for the Favorites Proactivity live card.
    struct Overview: Equatable, Sendable {
        var status: Status
        var pendingTasks: [ProactiveDeckCards.Task]
        var waitingFinds: [Find]
        var openLoops: [OpenLoop]
        var latestCheckIn: CheckIn?

        static func parse(_ data: Data) throws -> Overview {
            let root = try JSONValue.parse(data)
            return decode(root)
        }

        static func decode(_ root: JSONValue) -> Overview {
            let status = Status.decode(root["status"] ?? root)
            let pendingTasks: [ProactiveDeckCards.Task] = (root["deck_tasks"]?.array ?? []).compactMap { row in
                guard RosterText.trimmed(row["status"])?.lowercased() == "pending",
                      let id = RosterText.trimmed(row["card_id"]),
                      ProactiveDeckCards.isCardId(id),
                      let title = RosterText.trimmed(row["title"]) else { return nil }
                let pitch = RosterText.trimmed(row["pitch"]) ?? ""
                let plan = RosterText.trimmed(row["action_prompt"]) ?? ""
                let icon = RosterText.trimmed(row["icon"])?.lowercased() ?? "lightbulb"
                let category = RosterText.trimmed(row["category"])?.lowercased() ?? "prepared_draft"
                return ProactiveDeckCards.Task(
                    id: id,
                    title: title,
                    pitch: pitch,
                    actionPrompt: plan.isEmpty ? "\(title). Context: \(pitch)" : plan,
                    icon: icon,
                    category: category,
                    source: RosterText.trimmed(row["source"]),
                    loopId: RosterText.trimmed(row["loop_id"])
                )
            }
            let waitingFinds = (root["pending_offers"]?.array ?? [])
                .compactMap(Find.decode)
                .filter(\.isWaitingOnUser)
                .sorted { $0.tier > $1.tier }
            let openLoops = (root["loops"]?.array ?? []).compactMap(OpenLoop.decode)
            let latestCheckIn = (root["checkins"]?.array ?? []).compactMap(CheckIn.decode).first
            return Overview(
                status: status,
                pendingTasks: pendingTasks,
                waitingFinds: waitingFinds,
                openLoops: openLoops,
                latestCheckIn: latestCheckIn
            )
        }
    }

    /// Fallback page metadata when opening the plugin web page directly before a rescan lists it.
    static let fallbackPage = PluginDashboardPage(
        name: pluginName,
        label: pageLabel,
        description: "Keeps track of what's left open in your chats and checks in each morning.",
        icon: "Sunrise",
        tabPath: "/proactive",
        entry: "dist/index.js",
        css: "dist/style.css",
        hasAPI: true,
        source: "plugin",
        version: "0.6.0-beta.3"
    )

    // MARK: - Words

    /// The page's state at a glance, by priority: off, a check-in that couldn't be scheduled, one under way, quiet
    /// hours, on with the next check-in, on with none.
    enum Tone: Equatable, Sendable { case on, quiet, busy, warn, off }

    struct Headline: Equatable, Sendable {
        var words: String
        var tone: Tone
    }

    /// The schedule couldn't be made for a check-in that is on ("degraded": Hermes's cron refused it;
    /// "unavailable": this Hermes has no cron the plugin can use). Ignored in keep-track-only mode.
    static func scheduleTrouble(_ status: Status) -> Bool {
        guard !status.isObserveOnly else { return false }
        let bad: Set<String> = ["degraded", "unavailable"]
        return (status.morningCheckin && bad.contains(status.briefJob))
            || (status.middayCheckin && bad.contains(status.middayJob))
    }

    static func headline(_ status: Status, now: Date = Date(), locale: Locale = .current) -> Headline {
        if !status.enabled { return Headline(words: "Off · Nothing is read, noted or sent", tone: .off) }
        if scheduleTrouble(status) { return Headline(words: "Check-in couldn’t be scheduled", tone: .warn) }
        if status.checkingInNow { return Headline(words: "Checking in now…", tone: .busy) }
        if status.isObserveOnly { return Headline(words: "On · Keeping track only", tone: .on) }
        let next = nextCheckinSummary(status, now: now, locale: locale)
        if status.quietHoursActive {
            let until = "Quiet until \(clockWords(status.quietEnd, locale: locale))"
            return Headline(words: next.map { "\(until) · Next check-in \($0)" } ?? until, tone: .quiet)
        }
        if let next {
            return Headline(words: "On · Next check-in \(next)", tone: .on)
        }
        return Headline(words: "On · No check-in scheduled", tone: .warn)
    }

    /// Resolves the Hermes clock zone cleanly: prefers an IANA identifier ("America/Chicago"), else an explicit UTC
    /// offset from `next_checkin.at`, else the device's own zone (never trusting ambiguous abbreviations like "BST").
    static func gatewayZone(_ status: Status) -> TimeZone {
        if let name = status.timezone, name.contains("/"), let named = TimeZone(identifier: name) {
            return named
        }
        if status.timezone?.uppercased() == "UTC" || status.timezone?.uppercased() == "GMT" {
            return TimeZone(secondsFromGMT: 0)!
        }
        if let secs = status.nextCheckinOffsetSeconds, let fixed = TimeZone(secondsFromGMT: secs) {
            return fixed
        }
        return .current
    }

    /// "tomorrow, 8:00 AM": the next check-in, from the gateway's `next_checkin` or, from an older gateway that omits
    /// the key, worked out from the morning (and midday) settings on the gateway's clock. Nil when none is due.
    static func nextCheckinSummary(_ status: Status, now: Date = Date(), locale: Locale = .current) -> String? {
        if status.isObserveOnly { return nil }
        let zone = gatewayZone(status)
        if status.hasNextCheckinField {
            guard let at = status.nextCheckinAt, at > now.addingTimeInterval(-60) else { return nil }
            return dayAndTime(at, now: now, zone: zone, locale: locale)
        }
        if let at = status.nextCheckinAt, at > now.addingTimeInterval(-60) {
            return dayAndTime(at, now: now, zone: zone, locale: locale)
        }
        guard let next = nextCheckin(status, now: now, zone: zone) else { return nil }
        return dayAndTime(next, now: now, zone: zone, locale: locale)
    }

    /// The next morning (daily or weekdays) or midday (weekdays) check-in after `now`, on `zone`'s clock.
    static func nextCheckin(_ status: Status, now: Date, zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var slots: [(time: String, weekdaysOnly: Bool)] = []
        if status.morningCheckin { slots.append((status.checkinTime, status.checkinDays == "weekdays")) }
        if status.middayCheckin { slots.append((status.middayTime, true)) }
        guard !slots.isEmpty else { return nil }
        let today = calendar.startOfDay(for: now)
        var best: Date?
        for offset in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let weekday = calendar.component(.weekday, from: day)
            let isWeekend = weekday == 1 || weekday == 7
            for slot in slots where !(slot.weekdaysOnly && isWeekend) {
                guard let (h, m) = hourMinute(slot.time),
                      let at = calendar.date(bySettingHour: h, minute: m, second: 0, of: day), at > now else { continue }
                if best == nil || at < best! { best = at }
            }
            if best != nil { return best }
        }
        return best
    }

    /// "today, 1:00 PM", "tomorrow, 8:00 AM", "Monday, 8:00 AM".
    static func dayAndTime(_ date: Date, now: Date, zone: TimeZone, locale: Locale = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let time = clockWords(String(format: "%02d:%02d", comps.hour ?? 0, comps.minute ?? 0), locale: locale)
        switch days {
        case ...0: return "today, \(time)"
        case 1: return "tomorrow, \(time)"
        default:
            let f = DateFormatter()
            f.locale = locale
            f.timeZone = zone
            f.setLocalizedDateFormatFromTemplate("EEEE")
            return "\(f.string(from: date)), \(time)"
        }
    }

    /// "08:00" → "8:00 AM" (or "08:00" where the locale reads a 24-hour clock). Never shows the wire's "22:00".
    static func clockWords(_ hhmm: String, locale: Locale = .current) -> String {
        guard let (h, m) = hourMinute(hhmm) else { return hhmm }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: h, minute: m)) else { return hhmm }
        let f = DateFormatter()
        f.locale = locale
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate("jmm")
        // ICU puts a narrow no-break space before AM/PM; one plain space reads the same and matches the plugin page.
        return f.string(from: date).replacingOccurrences(of: "\u{202F}", with: " ")
    }

    static func hourMinute(_ hhmm: String) -> (Int, Int)? {
        let parts = hhmm.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return (h, m)
    }

    /// The times a time picker offers: every half hour, plus `current` when it is off the grid ("08:15").
    static func halfHours(including current: String? = nil) -> [String] {
        var times = (0..<48).map { String(format: "%02d:%02d", $0 / 2, ($0 % 2) * 30) }
        if let current, let (h, m) = hourMinute(current) {
            let clean = String(format: "%02d:%02d", h, m)
            if !times.contains(clean) { times.append(clean); times.sort() }
        }
        return times
    }

    /// The Open Proactivity row's value: "2 waiting · 3 open", or "Overview & settings" with nothing in hand.
    static func bridgeSummary(_ status: Status?) -> String {
        guard let status else { return "Overview & settings" }
        var parts: [String] = []
        if status.waiting > 0 { parts.append("\(status.waiting) waiting") }
        if status.openLoops > 0 { parts.append("\(status.openLoops) open") }
        return parts.isEmpty ? "Overview & settings" : parts.joined(separator: " · ")
    }

    /// "3 open · 1 snoozed", "3 open", "1 snoozed", "None".
    static func openItemsWords(_ status: Status) -> String {
        var parts: [String] = []
        if status.openLoops > 0 { parts.append("\(status.openLoops) open") }
        if status.snoozedLoops > 0 { parts.append("\(status.snoozedLoops) snoozed") }
        return parts.isEmpty ? "None" : parts.joined(separator: " · ")
    }

    static func usageTodayLabel(_ status: Status) -> String {
        status.inboxToChat ? "Messages Today" : "Suggestions Today"
    }

    static func messagesTodayWords(_ status: Status) -> String {
        if status.inboxToChat {
            return "\(status.messagesUsed24h) of \(status.messagesLimit24h)"
        }
        return "\(status.offersUsed24h) of \(status.offersLimit24h)"
    }

    static func messagesADayWords(_ count: Int) -> String {
        count <= 0 ? "None" : "\(count)"
    }

    /// Crisp hand-written relative time ("Just now", "5m ago", "2h ago", "Yesterday", "3d ago", "Not yet") matching
    /// Windows and the Proactivity plugin page.
    static func lastLookedWords(_ at: Date?, now: Date = Date(), locale: Locale = .current) -> String {
        _ = locale
        guard let at else { return "Not yet" }
        let seconds = Int(now.timeIntervalSince(at))
        if seconds < 60 { return "Just now" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86400 { return "\(seconds / 3600)h ago" }
        let days = seconds / 86400
        return days == 1 ? "Yesterday" : "\(days)d ago"
    }

    static let dayChoices: [(value: String, title: String)] = [("daily", "Every day"), ("weekdays", "Weekdays")]
    static let lookChoices: [(value: Int, title: String)] = [
        (0, "Off"), (2, "Every 2 hours"), (3, "Every 3 hours"), (4, "Every 4 hours"),
    ]

    static func daysWords(_ days: String) -> String {
        dayChoices.first { $0.value == days }?.title ?? "Every day"
    }

    static func looksWords(_ hours: Int) -> String {
        lookChoices.first { $0.value == hours }?.title ?? "Every \(hours) hours"
    }

    // MARK: - Organized Settings Summaries & Choices

    /// Quick schedule presets matching the plugin's Light / Standard / Attentive cadence options.
    enum Pace: String, CaseIterable, Hashable, Sendable {
        case light
        case standard
        case attentive
        case custom

        static let presets: [Pace] = [.light, .standard, .attentive]

        var title: String {
            switch self {
            case .light: return "Light"
            case .standard: return "Standard"
            case .attentive: return "Attentive"
            case .custom: return "Custom"
            }
        }

        var detail: String {
            switch self {
            case .light: return "One check-in each morning."
            case .standard: return "Morning check-in and quiet looks every 3 hours."
            case .attentive: return "Morning and midday check-ins, looks every 2 hours."
            case .custom: return "Using your custom check-in schedule."
            }
        }

        var fields: [String: JSONValue]? {
            switch self {
            case .light:
                return ["morning_checkin": .bool(true), "midday_checkin": .bool(false), "live_radar_hours": .number(0)]
            case .standard:
                return ["morning_checkin": .bool(true), "midday_checkin": .bool(false), "live_radar_hours": .number(3)]
            case .attentive:
                return ["morning_checkin": .bool(true), "midday_checkin": .bool(true), "live_radar_hours": .number(2)]
            case .custom:
                return nil
            }
        }

        func apply(to status: inout Status) {
            switch self {
            case .light:
                status.morningCheckin = true
                status.middayCheckin = false
                status.liveRadarHours = 0
            case .standard:
                status.morningCheckin = true
                status.middayCheckin = false
                status.liveRadarHours = 3
            case .attentive:
                status.morningCheckin = true
                status.middayCheckin = true
                status.liveRadarHours = 2
            case .custom:
                break
            }
        }
    }

    static func pace(for status: Status) -> Pace {
        if status.morningCheckin && !status.middayCheckin && status.liveRadarHours == 0 { return .light }
        if status.morningCheckin && !status.middayCheckin && status.liveRadarHours == 3 { return .standard }
        if status.morningCheckin && status.middayCheckin && status.liveRadarHours == 2 { return .attentive }
        return .custom
    }

    struct Choice: Equatable, Hashable, Sendable {
        var value: String
        var title: String
        var detail: String
    }

    static func morningSummary(_ status: Status, locale: Locale = .current) -> String {
        guard status.morningCheckin else { return "Off" }
        let cadence = status.checkinDays == "weekdays" ? "Weekdays" : "Daily"
        return "\(clockWords(status.checkinTime, locale: locale)) · \(cadence)"
    }

    static func middaySummary(_ status: Status, locale: Locale = .current) -> String {
        guard status.middayCheckin else { return "Off" }
        return "\(clockWords(status.middayTime, locale: locale)) · Weekdays"
    }

    static func quietHoursSummary(_ status: Status, locale: Locale = .current) -> String {
        "\(clockWords(status.quietStart, locale: locale)) – \(clockWords(status.quietEnd, locale: locale))"
    }

    /// True when `hhmm` falls inside the half-open quiet window `[quietStart, quietEnd)`. Handles overnight windows
    /// like `22:00`–`08:00` as well as same-day windows. Exact `quietEnd` is outside quiet hours.
    static func isInQuietHours(_ hhmm: String, quietStart: String, quietEnd: String) -> Bool {
        guard let (th, tm) = hourMinute(hhmm),
              let (sh, sm) = hourMinute(quietStart),
              let (eh, em) = hourMinute(quietEnd) else { return false }
        let t = th * 60 + tm
        let s = sh * 60 + sm
        let e = eh * 60 + em
        guard s != e else { return false }
        return s < e ? (t >= s && t < e) : (t >= s || t < e)
    }

    /// Plain-English warning when an enabled check-in time falls inside quiet hours, else `nil`.
    static func quietOverlapNote(_ status: Status, locale: Locale = .current) -> String? {
        guard !status.isObserveOnly else { return nil }
        let morningClash = status.morningCheckin && isInQuietHours(status.checkinTime, quietStart: status.quietStart, quietEnd: status.quietEnd)
        let middayClash = status.middayCheckin && isInQuietHours(status.middayTime, quietStart: status.quietStart, quietEnd: status.quietEnd)
        let window = quietHoursSummary(status, locale: locale)
        if morningClash && middayClash {
            return "Morning (\(clockWords(status.checkinTime, locale: locale))) and midday (\(clockWords(status.middayTime, locale: locale))) check-ins fall during quiet hours (\(window))."
        }
        if morningClash {
            return "Morning check-in (\(clockWords(status.checkinTime, locale: locale))) falls during quiet hours (\(window))."
        }
        if middayClash {
            return "Midday check-in (\(clockWords(status.middayTime, locale: locale))) falls during quiet hours (\(window))."
        }
        return nil
    }

    static func clockZoneNote(_ status: Status) -> String {
        if let tz = status.timezone, !tz.isEmpty {
            return "Times use your gateway’s clock (\(tz))."
        }
        return "Times use your gateway’s clock."
    }

    static func sourcesSummary(_ status: Status, isMainBot: Bool) -> String {
        let includeBots = isMainBot && status.hasWatchAllBots
        let total = includeBots ? 3 : 2
        let active = (status.scanRecentChats ? 1 : 0)
            + (status.scoutToolsEnabled ? 1 : 0)
            + (includeBots && status.watchAllBots ? 1 : 0)
        if active == 0 { return "Off" }
        if active == total { return "All on" }
        return "\(active) of \(total) on"
    }

    static func sourcesList(_ status: Status, isMainBot: Bool) -> String {
        var names: [String] = []
        if status.scanRecentChats { names.append("Your chats") }
        if status.scoutToolsEnabled { names.append("Connected apps") }
        if isMainBot && status.hasWatchAllBots && status.watchAllBots { names.append("Other bots") }
        return names.isEmpty ? "Not reading any sources" : names.joined(separator: ", ")
    }

    static func placeChoices(botName: String) -> [Choice] {
        [
            Choice(value: "chat", title: "In \(botName)’s Chat", detail: "Messages you right in chat when something needs you."),
            Choice(value: "ideas", title: "Tasks › Ideas", detail: "Saves cards in Tasks › Ideas to review on your own time."),
            Choice(value: "page", title: "Dashboard Only", detail: "Nothing is sent. Check the Proactivity dashboard whenever you like."),
        ]
    }

    static func placeWords(_ place: String, botName: String? = nil) -> String {
        switch place.lowercased() {
        case "ideas": return "Tasks › Ideas"
        case "page": return "Dashboard Only"
        default:
            if let botName, !botName.isEmpty { return "In \(botName)’s Chat" }
            return "Bot Chat"
        }
    }

    static let watchForStarters: [String] = [
        "Replies I owe people",
        "Anything with a date this week",
        "Invoices and renewals",
    ]

    static let leaveAloneStarters: [String] = [
        "Family plans",
        "Passing ideas",
        "Routine updates",
    ]

    static func guidanceSummary(_ status: Status) -> String {
        let hasFocus = !status.focusNote.isEmpty
        let hasSkip = !status.skipNote.isEmpty
        if hasFocus && hasSkip { return "Both set" }
        if hasFocus { return "Watch for" }
        if hasSkip { return "Leave alone" }
        return "Not set"
    }

    static func guidanceSubtitle(_ status: Status, botName: String) -> String {
        if !status.focusNote.isEmpty { return "Watch for: \(status.focusNote)" }
        if !status.skipNote.isEmpty { return "Leave alone: \(status.skipNote)" }
        return "Tell \(botName) what to highlight or ignore"
    }

    static func appendStarter(_ starter: String, to current: String) -> String {
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return starter }
        if trimmed.localizedCaseInsensitiveContains(starter) { return trimmed }
        let clean = trimmed.hasSuffix(",") || trimmed.hasSuffix(".") ? String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces) : trimmed
        return clean.isEmpty ? starter : "\(clean), \(starter)"
    }

    static let modeChoices: [Choice] = [
        Choice(value: "observe", title: "Keep Track Only", detail: "Notes what’s left open. No check-ins and no messages."),
        Choice(value: "prep", title: "Check In & Speak Up", detail: "Posts check-ins and speaks up when something needs you."),
        Choice(value: "full", title: "Speak Up, Urgent First", detail: "Same as above, and flags overdue items as time-sensitive."),
    ]

    static func modeWords(_ mode: String) -> String {
        modeChoices.first { $0.value == mode.lowercased() }?.title ?? "Check In & Speak Up"
    }

    /// The mode in a word or two, for the main page's row value (the full title is on the How It Speaks Up page).
    static func modeShortWords(_ mode: String) -> String {
        switch mode.lowercased() {
        case "observe": return "Track Only"
        case "full": return "Urgent First"
        default: return "Speak Up"
        }
    }

    /// Extracts an explicit UTC offset ("+02:00", "-06:00", "Z") from an ISO 8601 timestamp string.
    static func offsetSeconds(in text: String) -> Int? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix("Z") || s.hasSuffix("z") { return 0 }
        guard let tIdx = s.firstIndex(of: "T") ?? s.firstIndex(of: "t") else { return nil }
        let timePart = s[s.index(after: tIdx)...]
        guard let signIdx = timePart.lastIndex(where: { $0 == "+" || $0 == "-" }) else { return nil }
        let sign = timePart[signIdx] == "-" ? -1 : 1
        let tail = String(timePart[timePart.index(after: signIdx)...]).replacingOccurrences(of: ":", with: "")
        guard tail.count == 4, let hh = Int(tail.prefix(2)), let mm = Int(tail.suffix(2)) else { return nil }
        return sign * (hh * 3600 + mm * 60)
    }

    /// ISO 8601 from the plugin: accepts seconds ("2026-11-28T08:00:00-06:00"), minutes-only ("2026-11-28T08:00-06:00"),
    /// fractional seconds ("2026-11-28T08:00:00.123456+00:00"), and "Z".
    static func date(_ value: JSONValue?) -> Date? {
        guard let raw = RosterText.trimmed(value) else { return nil }
        // Insert ":00" seconds when given minutes-only ISO ("YYYY-MM-DDTHH:MM[Z|±HH:MM]").
        let normalized: String = {
            let pattern = #"^(\d{4}-\d{2}-\d{2}[Tt]\d{2}:\d{2})(Z|z|[+-]\d{2}:?\d{2})?$"#
            if let regex = try? NSRegularExpression(pattern: pattern),
               let m = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let headRange = Range(m.range(at: 1), in: raw) {
                let tail = m.range(at: 2).location != NSNotFound ? String(raw[Range(m.range(at: 2), in: raw)!]) : "Z"
                return "\(raw[headRange]):00\(tail)"
            }
            return raw
        }()
        let plain = ISO8601DateFormatter()
        if let d = plain.date(from: normalized) { return d }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: normalized)
    }
}

nonisolated enum ProactivityBetaAPI {
    static func profileQuery(_ profile: String) -> [URLQueryItem] {
        DashboardPagesAPI.profileQuery(profile)
    }

    static func status(_ client: any GatewayClient, profile: String) async throws -> ProactivityBeta.Status {
        let data = try await client.rest("GET", "\(ProactivityBeta.route)/status", query: profileQuery(profile), body: nil)
        return try ProactivityBeta.Status.parse(data)
    }

    static func overview(_ client: any GatewayClient, profile: String) async throws -> ProactivityBeta.Overview {
        let data = try await client.rest("GET", "\(ProactivityBeta.route)/overview", query: profileQuery(profile), body: nil)
        return try ProactivityBeta.Overview.parse(data)
    }

    static func patchSettings(_ client: any GatewayClient, profile: String, fields: [String: JSONValue]) async throws -> ProactivityBeta.Status {
        let encoded = try JSONValue.object(fields).encoded()
        let data = try await client.rest("PATCH", "\(ProactivityBeta.route)/settings", query: profileQuery(profile), body: encoded)
        let root = try JSONValue.parse(data)
        if let statusObj = root["status"], case .object = statusObj {
            return ProactivityBeta.Status.decode(statusObj)
        }
        return try await status(client, profile: profile)
    }

    /// Posts a check-in in the bot's chat now (`POST /checkin`). A 409 means the chat couldn't take it (busy, or no
    /// chat to post in): `errorWords` gives the plugin's own sentence.
    static func checkIn(_ client: any GatewayClient, profile: String) async throws -> ProactivityBeta.CheckInResult {
        let encoded = try JSONValue.object(["slot": .string("manual")]).encoded()
        let data = try await client.rest("POST", "\(ProactivityBeta.route)/checkin", query: profileQuery(profile), body: encoded)
        return try ProactivityBeta.CheckInResult.parse(data)
    }

    static func respondOffer(_ client: any GatewayClient, profile: String, offerId: String, action: String) async throws {
        let encodedId = offerId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? offerId
        let encoded = try JSONValue.object(["action": .string(action)]).encoded()
        _ = try await client.rest("POST", "\(ProactivityBeta.route)/offers/\(encodedId)/respond", query: profileQuery(profile), body: encoded)
    }

    static func resolveLoop(_ client: any GatewayClient, profile: String, loopId: String) async throws {
        let encodedId = loopId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? loopId
        let encoded = try JSONValue.object(["status": .string("resolved")]).encoded()
        _ = try await client.rest("PATCH", "\(ProactivityBeta.route)/loops/\(encodedId)", query: profileQuery(profile), body: encoded)
    }

    /// True when the gateway answered 404 on `/status` (plugin not installed, disabled, or routes not mounted yet).
    /// Hermes's runtime gate answers `404 {"detail":"Plugin not found"}` and FastAPI's fallback answers
    /// `404 {"detail":"Not Found"}`; `/status` itself never returns a domain 404.
    static func isRouteMissing(_ error: Error) -> Bool {
        guard let http = error as? HTTPError else { return false }
        return http.status == 404
    }

    static func errorWords(_ error: Error, fallback: String = "Couldn’t reach Hermes.") -> String {
        if let http = error as? HTTPError {
            if let body = http.body, let data = body.data(using: .utf8), let parsed = try? JSONValue.parse(data),
               let detail = RosterText.trimmed(parsed["detail"]) ?? RosterText.trimmed(parsed["error"]) ?? RosterText.trimmed(parsed["message"]),
               !detail.isEmpty {
                return detail
            }
            if http.status == 409 { return "The chat is busy right now. Try again in a moment." }
            return "Hermes answered HTTP \(http.status)."
        }
        return (error as? LocalizedError)?.errorDescription ?? fallback
    }
}
