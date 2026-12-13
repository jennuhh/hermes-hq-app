// [proactivity-beta] Wire contract and REST client for the optional hermes-hq-proactive Beta plugin
// (mrcharlesiv/hermes-hq-plugins/hermes-hq-proactive). Off by default on the gateway; toggling it on or off
// calls PATCH /api/plugins/hermes-hq-proactive/settings for the chosen bot profile.
//
// [proactivity-settings] 0.6.0: the status carries the everyday check-in settings (morning check-in, time, days,
// daytime looks, quiet hours, messages a day), what is waiting, and the schedule's health. Every new field is
// optional, so a 0.1.0-beta.1 gateway still decodes. The words the Settings page shows are made here, in one place
// both platforms copy (windows/src/Hermes.Core/Settings/ProactivityBeta.cs), so the tests hold them.
//
// [proactivity-080] Plugin 0.8.0-beta.1 adds keys, never renames one: the night-before heads-up, Pause Until
// Tomorrow (`paused_until`), today's nudge count (reset at local midnight), a missed morning, plain schedule
// trouble and the first scan on turning it on. An older plugin's status still decodes; what it lacks reads as off.
// The seven `has…` flags are gone: a plugin older than `minimumVersion` gets one "Update Proactivity" state
// instead, and the two newer features check the version that brought them (`supports`). Every phrase a person
// reads is one helper below, so Windows copies it word for word.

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
        var morningCheckin: Bool
        var checkinTime: String
        /// "daily" or "weekdays".
        var checkinDays: String
        var middayCheckin: Bool
        var middayTime: String
        /// 0 (off), 2, 3 or 4.
        var liveRadarHours: Int
        var scoutToolsEnabled: Bool
        var gbrainEnabled: Bool = false
        var gbrainAvailable: Bool = false
        var morningAllClear: Bool = true
        var scanRecentChats: Bool = true
        var watchAllBots: Bool = true
        var findsGoTo: String = "chat"
        var chatLookup: Bool = true
        var focusNote: String = ""
        var skipNote: String = ""
        var inTurnEnabled: Bool = true
        /// Today's extra nudges (0.8: since local midnight on the Hermes clock; older plugins: the last 24 hours).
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

        // [proactivity-080] Added in 0.7 / 0.8; an older plugin leaves them at these values.
        /// The night-before heads-up (0.7+). Absent reads as off: that plugin has none.
        var eveningLookahead: Bool = false
        var eveningTime: String = "20:30"
        var eveningJob: String = ""
        /// Pause Until Tomorrow: no check-in, heads-up or nudge is posted before this (tracking goes on).
        var pausedUntil: Date? = nil
        /// When today's extra nudges start again (the next local midnight).
        var messagesResetAt: Date? = nil
        /// Set while today's extra nudges are used up: daytime heads-ups are held until then.
        var nudgesPausedUntil: Date? = nil
        var missedCheckin: MissedCheckin? = nil
        /// The plugin's own account of a timer it could not set (0.8). Older plugins: worked out from the job states.
        var reportedScheduleTrouble: ScheduleProblem? = nil
        /// True on the PATCH answer that turned it on and started the first chat scan.
        var firstScanStarted: Bool = false
        // Advanced (all in the plugin since 0.6).
        var idleSweepEnabled: Bool = true
        var allowLLMInSweep: Bool = true
        var scanLookbackHours: Int = 72
        var maxContextLoops: Int = 3
        var staleWaitingDays: Int = 3
        var patternDetection: Bool = false
        var cliReadEnabled: Bool = false
        /// Teammate bots picked by name; empty means the plugin's own rule (the main bot reads every other bot).
        var watchBots: [String] = []

        var waiting: Int { waitingOffers + pendingTasks }
        var checkingInNow: Bool { lastCheckinOutcome?.lowercased() == "running" }
        var isObserveOnly: Bool { autonomyMode.lowercased() == "observe" }
        /// "Put Overdue Items First" (autonomy mode `full`).
        var overdueFirst: Bool { autonomyMode.lowercased() == "full" }

        func isPaused(now: Date = Date()) -> Bool {
            pausedUntil.map { $0 > now } ?? false
        }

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
            // [proactivity-080] `inbox.where` is what really happens; 0.7 calls it `goes_to`.
            let inboxGoesTo = (RosterText.trimmed(inbox?["where"]) ?? RosterText.trimmed(inbox?["goes_to"]))?.lowercased()
            let inboxToChat = inbox?["to_chat"]?.bool ?? (inboxGoesTo == nil || inboxGoesTo == "chat")
            let hasNextField: Bool
            if case .object(let dict) = root { hasNextField = dict["next_checkin"] != nil } else { hasNextField = false }
            let findsGoTo = (RosterText.trimmed(settings?["finds_go_to"]) ?? inboxGoesTo ?? "chat").lowercased()
            let focusNote = RosterText.trimmed(settings?["focus_note"]) ?? ""
            let skipNote = RosterText.trimmed(settings?["skip_note"]) ?? ""
            let nextAtRaw = RosterText.trimmed(root["next_checkin"]?["at"])
            let offersUsedForMessages = budgets?["messages_used_today"]?.int ?? budgets?["messages_used_24h"]?.int ?? offersUsed
            var status = Status(
                version: RosterText.trimmed(root["version"]) ?? "0.1.0-beta.1",
                beta: root["beta"]?.bool ?? true,
                enabled: root["enabled"]?.bool ?? settings?["enabled"]?.bool ?? false,
                autonomyMode: (RosterText.trimmed(root["autonomy_mode"]) ?? RosterText.trimmed(settings?["autonomy_mode"]) ?? "prep").lowercased(),
                quietHoursActive: root["quiet_hours_active"]?.bool ?? false,
                quietStart: RosterText.trimmed(settings?["quiet_start"]) ?? "22:00",
                quietEnd: RosterText.trimmed(settings?["quiet_end"]) ?? "08:00",
                timezone: RosterText.trimmed(root["timezone"]),
                localTime: RosterText.trimmed(root["local_time"]),
                morningCheckin: settings?["morning_checkin"]?.bool ?? settings?["daily_brief_enabled"]?.bool ?? true,
                checkinTime: checkinTime,
                checkinDays: RosterText.trimmed(settings?["checkin_days"])?.lowercased() ?? "daily",
                middayCheckin: settings?["midday_checkin"]?.bool ?? false,
                middayTime: RosterText.trimmed(settings?["midday_time"]) ?? "13:00",
                liveRadarHours: settings?["live_radar_hours"]?.int ?? 0,
                scoutToolsEnabled: settings?["scout_tools_enabled"]?.bool ?? true,
                morningAllClear: settings?["morning_all_clear"]?.bool ?? true,
                scanRecentChats: settings?["scan_recent_chats"]?.bool ?? true,
                watchAllBots: settings?["watch_all_bots"]?.bool ?? true,
                findsGoTo: findsGoTo,
                chatLookup: settings?["chat_lookup"]?.bool ?? true,
                focusNote: focusNote,
                skipNote: skipNote,
                inTurnEnabled: settings?["in_turn_enabled"]?.bool ?? true,
                messagesUsed24h: offersUsedForMessages,
                messagesLimit24h: budgets?["messages_limit_today"]?.int ?? budgets?["messages_limit_24h"]?.int
                    ?? settings?["daily_message_budget"]?.int ?? rawOffersLimit ?? 1,
                // [proactivity-080] "Suggestions Today": the count since local midnight when the plugin sends it;
                // an older plugin sends only the rolling 24-hour one.
                offersUsed24h: budgets?["offers_used_today"]?.int ?? offersUsed,
                offersLimit24h: budgets?["offers_limit_today"]?.int ?? offersLimit,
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
            status.eveningLookahead = settings?["evening_lookahead"]?.bool ?? false
            status.eveningTime = RosterText.trimmed(settings?["evening_time"]) ?? "20:30"
            status.eveningJob = RosterText.trimmed(root["evening_job"])?.lowercased() ?? ""
            // Top level is null when not paused; the setting is "" then. An expired time reads as not paused.
            status.pausedUntil = ProactivityBeta.date(root["paused_until"]) ?? ProactivityBeta.date(settings?["paused_until"])
            status.messagesResetAt = ProactivityBeta.date(budgets?["messages_reset_at"])
            status.nudgesPausedUntil = ProactivityBeta.date(root["nudges_paused_until"])
            status.missedCheckin = MissedCheckin.decode(root["missed_checkin"])
            status.reportedScheduleTrouble = ScheduleProblem.decode(root["schedule_trouble"])
            status.firstScanStarted = root["first_scan_started"]?.bool ?? false
            status.idleSweepEnabled = settings?["idle_sweep_enabled"]?.bool ?? true
            status.allowLLMInSweep = settings?["allow_llm_in_sweep"]?.bool ?? true
            status.scanLookbackHours = settings?["scan_lookback_hours"]?.int ?? 72
            status.maxContextLoops = settings?["max_context_loops"]?.int ?? 3
            status.staleWaitingDays = settings?["stale_waiting_days"]?.int ?? 3
            status.patternDetection = settings?["pattern_detection_enabled"]?.bool ?? false
            status.cliReadEnabled = settings?["cli_read_enabled"]?.bool ?? false
            status.gbrainEnabled = settings?["gbrain_enabled"]?.bool ?? false
            status.gbrainAvailable = root["gbrain_available"]?.bool ?? false
            status.watchBots = (settings?["watch_bots"]?.array ?? []).compactMap { RosterText.trimmed($0) }
            return status
        }
    }

    /// [proactivity-080] A scheduled check-in that did not run (`missed_checkin`), e.g. the host was asleep.
    struct MissedCheckin: Equatable, Sendable {
        var slot: String
        var date: String
        /// "host_offline", "schedule_refused", or another plain code.
        var reason: String

        static func decode(_ value: JSONValue?) -> MissedCheckin? {
            guard let value, case .object = value else { return nil }
            return MissedCheckin(
                slot: RosterText.trimmed(value["slot"])?.lowercased() ?? "morning",
                date: RosterText.trimmed(value["date"]) ?? "",
                reason: RosterText.trimmed(value["reason"])?.lowercased() ?? ""
            )
        }
    }

    /// [proactivity-080] A timer Hermes would not set: `job` is "morning", "midday", "evening" or "radar"; `kind` is
    /// "refused" (try again) or "unsupported" (this Hermes can't run scheduled jobs at all).
    struct ScheduleProblem: Equatable, Sendable {
        var job: String
        var kind: String
        var message: String? = nil

        var canRetry: Bool { kind != "unsupported" }

        static func decode(_ value: JSONValue?) -> ScheduleProblem? {
            guard let value, case .object = value else { return nil }
            return ScheduleProblem(
                job: RosterText.trimmed(value["job"])?.lowercased() ?? "morning",
                kind: RosterText.trimmed(value["kind"])?.lowercased() ?? "refused",
                message: RosterText.trimmed(value["message"])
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
    /// [proactivity-080] Only what doesn't go stale: the version is left blank (the listed page has the real one) and
    /// the label is the web page's own name, "Proactivity".
    static let fallbackPage = PluginDashboardPage(
        name: pluginName,
        label: webPageLabel,
        description: featureSentence,
        icon: "Sunrise",
        tabPath: "/proactive",
        entry: "dist/index.js",
        css: "dist/style.css",
        hasAPI: true,
        source: "plugin",
        version: ""
    )

    // MARK: - Versions

    /// [proactivity-080] The oldest plugin this page works with. An older one decodes as before but the page asks for
    /// an update instead of showing settings it may not have (this replaced seven per-setting `has…` flags).
    static let minimumVersion = "0.6.0-beta.6"
    /// The night-before heads-up arrived in 0.7.0.
    static let nightBeforeVersion = "0.7.0-beta.1"
    /// Pause Until Tomorrow (`paused_until`) arrived in 0.8.0.
    static let pauseVersion = "0.8.0-beta.1"
    /// Undo after a Hide (`POST /tasks/<id>/unhide`) arrived in 0.8.0 too. The deck and the Live Card check it with
    /// `ProactiveDeckCards.supportsUnhide(version:)`, which leaves Undo out when the version is unknown.
    static let undoHideVersion = "0.8.0-beta.1"
    /// "Only on the Proactivity page" posts nothing in chat (no check-in, heads-up or nudge) since 0.8.0. An older
    /// plugin still posted check-ins with it.
    static let pageOnlyVersion = "0.8.0-beta.1"
    /// Read-only GBrain knowledge base context arrived in 0.8.0-beta.3.
    static let gbrainVersion = "0.8.0-beta.3"

    /// True when the plugin is older than `minimumVersion`. A version string that isn't a version is taken as new
    /// enough, so a development build never locks the page.
    static func needsUpdate(_ status: Status) -> Bool {
        (AddOnChanges.compareVersions(status.version, minimumVersion) ?? 0) < 0
    }

    /// True when the plugin is at least `version` (or reports something that isn't a version).
    static func supports(_ status: Status, since version: String) -> Bool {
        (AddOnChanges.compareVersions(status.version, version) ?? 0) >= 0
    }

    // MARK: - Words (one helper per phrase; the Windows pane and the plugin's page use the same words)

    /// The one sentence that says what Proactivity is.
    static let featureSentence = "Proactivity lets your bot keep an eye on what you’ve left open (replies you owe, deadlines, trips) and tell you in its chat. It only reads; it never sends, books or changes anything for you."
    /// What it reads and where that goes: the catalog entry and every screen that turns it on.
    static let disclosure = "It reads this bot’s 1:1 chats, its connected apps (calendar, mail, Slack, Notion) and, on your main bot, your chats with your other bots and their unanswered reports — read-only. It can optionally run read-only command-line tools. What it reads goes only to the model your bot already uses."
    /// The plugin's web page (records only); the native Settings page keeps "Proactivity (Beta)".
    static let webPageLabel = "Proactivity"
    static let openItemsHistoryTitle = "Open Items & History"

    static let speakUpTitle = "Speak Up"
    static let speakUpOffFooter = "Keeping track quietly. Nothing is posted until you turn Speak Up back on."
    static let pauseUntilTomorrowTitle = "Pause Until Tomorrow"
    static let pausedUntilTomorrowWords = "Paused until tomorrow"
    static let resumeTitle = "Resume"
    static let overdueFirstTitle = "Put Overdue Items First"

    static let extraNudgesTitle = "Extra Nudges a Day"
    static let extraNudgesSubtitle = "Beyond scheduled check-ins"
    static let nudgesTodayLabel = "Nudges Today"
    static let suggestionsTodayLabel = "Suggestions Today"
    static let chatsScannedLabel = "Chats Scanned"

    static let daytimeHeadsUpsTitle = "Daytime Heads-Ups"
    static let nightBeforeTitle = "Night-Before Heads-Up"
    static let activeDaysTitle = "Active Days"
    static let pageOnlyTitle = "Only on the Proactivity page"
    static let updateOpenItemsTitle = "Update Open Items"
    static let updateOpenItemsSubtitle = "Nothing is sent"
    static let readMailCalendarTitle = "Read Mail and Calendar Directly"
    static let gbrainSourceTitle = "GBrain Knowledge Base"
    static let updateProactivityTitle = "Update Proactivity"

    static func gbrainSourceSubtitle(available: Bool) -> String {
        available
            ? "Read-only background on people, companies, and projects from your local GBrain."
            : "GBrain is unavailable on the computer running Hermes. Open GBrain in HQ for setup instructions."
    }

    /// Hide on a card: the five-second line and its button.
    static let hiddenWords = "Hidden · Fewer like this"
    static let undoTitle = "Undo"
    /// The plugin would not take the Hide back, so the card stays hidden.
    static let undoFailedWords = "Couldn’t undo. It stays hidden."
    /// Not This on an open item, once the plugin has dropped it.
    static let removedFromOpenItemsWords = "Removed from open items"
    /// Not This on a find or an open item that the plugin did not take: it is still there.
    static let notThisFailedWords = "Couldn’t remove it. Try again."

    static let checkInStartedWords = "Check-in started"
    static let openChatTitle = "Open Chat"
    static let checkInNowTitle = "Check In Now"
    static let tryAgainTitle = "Try Again"

    /// [proactivity-080] Said under a check-in or heads-up whose time is in quiet hours, as the plugin really does it:
    /// a check-in still posts at its time ("It still posts at 7:00 AM, inside quiet hours."); the night-before
    /// heads-up is skipped. `slot` is "morning", "midday" or "evening".
    static func quietClashWords(_ status: Status, slot: String, locale: Locale = .current) -> String {
        switch slot {
        case "evening": return quietSkipWords
        case "midday": return "It still posts at \(clockWords(status.middayTime, locale: locale)), inside quiet hours."
        default: return "It still posts at \(clockWords(status.checkinTime, locale: locale)), inside quiet hours."
        }
    }

    static let quietSkipWords = "It’s skipped while quiet hours are on."
    /// What quiet hours hold back, in the plugin's own terms (its `quiet_start` setting says the same).
    static let quietHoursRuleWords = "During quiet hours extra nudges wait until they end and heads-ups are skipped. A check-in set inside quiet hours still posts at its time."

    /// "This Hermes can’t run scheduled jobs" or "Hermes refused the morning timer".
    static func scheduleTroubleWords(_ problem: ScheduleProblem) -> String {
        if !problem.canRetry { return "This Hermes can’t run scheduled jobs" }
        return "Hermes refused the \(jobWord(problem.job)) timer"
    }

    /// The timer's name in "Hermes refused the … timer".
    static func jobWord(_ job: String) -> String {
        switch job.lowercased() {
        case "midday": return "midday"
        case "evening": return "night-before"
        case "radar": return "daytime heads-up"
        default: return "morning"
        }
    }

    /// "First check-in tomorrow at 8:00 AM." from the plugin's `next_checkin`; nil when none is coming.
    static func firstCheckinWords(_ status: Status, now: Date = Date(), locale: Locale = .current) -> String? {
        guard !status.isObserveOnly, let at = status.nextCheckinAt, at > now else { return nil }
        return "First check-in \(dayAtTime(at, now: now, zone: gatewayZone(status), locale: locale))."
    }

    static let firstScanWords = "It’s reading your recent chats now. Nothing is sent."

    /// What the switch says once it is on: the first check-in, and the first scan when the plugin started one.
    static func turnedOnWords(_ status: Status, botName: String, now: Date = Date(), locale: Locale = .current) -> String {
        var parts = [firstCheckinWords(status, now: now, locale: locale) ?? "On for \(botName)."]
        if status.firstScanStarted { parts.append(firstScanWords) }
        return parts.joined(separator: " ")
    }

    /// "The morning check-in didn’t run because Hermes was offline."
    static func missedCheckinWords(_ missed: MissedCheckin) -> String {
        let what: String
        switch missed.slot {
        case "midday": what = "The midday check-in"
        case "evening": what = "The night-before heads-up"
        default: what = "The morning check-in"
        }
        switch missed.reason {
        case "host_offline": return "\(what) didn’t run because Hermes was offline."
        case "schedule_refused": return "\(what) didn’t run because Hermes refused its timer."
        default: return "\(what) didn’t run."
        }
    }

    /// A failed Check In Now in plain words. It never promises a retry: a manual check-in is not tried again.
    static func checkInFailureWords(_ detail: String?) -> String {
        let fallback = "Couldn’t start a check-in. Try Check In Now again in a moment."
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return fallback }
        // A raw code from an older plugin ("Could not start check-in (shared_chat).").
        if detail.hasPrefix("Could not start check-in (") { return fallback }
        let lower = detail.lowercased()
        let promises = ["next check", "tried again", "reconciled", "try again later"]
        guard promises.contains(where: lower.contains) else { return detail }
        // Keep the cause ("You were talking to the bot"), drop the promise.
        let cause = detail.components(separatedBy: ", so ").first?.trimmingCharacters(in: CharacterSet(charactersIn: " .")) ?? ""
        return cause.isEmpty ? fallback : "\(cause). Try Check In Now again in a moment."
    }

    /// The real place differs from the pick (no chat delivery, no Ideas…): the plugin's own words for why.
    static func deliveryNote(_ status: Status) -> String? {
        guard let real = status.inboxGoesTo, real != status.findsGoTo,
              let note = status.inboxNote, !note.isEmpty else { return nil }
        return note
    }

    /// "Paused until tomorrow", or "Paused until Monday, 12:00 AM" for a longer pause; nil when not paused.
    static func pausedWords(_ status: Status, now: Date = Date(), locale: Locale = .current) -> String? {
        guard let until = status.pausedUntil, until > now else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = gatewayZone(status)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: until)).day ?? 0
        let atMidnight = calendar.component(.hour, from: until) == 0 && calendar.component(.minute, from: until) == 0
        // Only a pause that ends at the next midnight is "until tomorrow"; one that ends later today says so.
        if days == 1 && atMidnight { return pausedUntilTomorrowWords }
        return "Paused until \(dayAndTime(until, now: now, zone: calendar.timeZone, locale: locale))"
    }

    // MARK: Settings root row

    /// What the Settings root row needs from the last status seen, kept on the device between launches.
    struct RowSnapshot: Codable, Equatable, Sendable {
        var enabled: Bool
        var observe: Bool
        var pausedUntil: Date?
        var nextCheckinAt: Date?
        /// The gateway clock's zone, as `TimeZone.identifier` ("America/Chicago", "GMT-0600").
        var zone: String?

        init(enabled: Bool, observe: Bool, pausedUntil: Date?, nextCheckinAt: Date?, zone: String?) {
            self.enabled = enabled
            self.observe = observe
            self.pausedUntil = pausedUntil
            self.nextCheckinAt = nextCheckinAt
            self.zone = zone
        }

        init(_ status: Status) {
            self.init(enabled: status.enabled, observe: status.isObserveOnly, pausedUntil: status.pausedUntil,
                      nextCheckinAt: status.nextCheckinAt, zone: gatewayZone(status).identifier)
        }
    }

    /// The Settings root row's value: "On · Next 8:00 AM", "On", "Paused" (paused, or Speak Up off), "Off";
    /// nil (blank) before any status has been seen.
    static func rootRowValue(_ snapshot: RowSnapshot?, now: Date = Date(), locale: Locale = .current) -> String? {
        guard let snapshot else { return nil }
        if !snapshot.enabled { return "Off" }
        if snapshot.observe || (snapshot.pausedUntil.map { $0 > now } ?? false) { return "Paused" }
        guard let next = snapshot.nextCheckinAt, next > now else { return "On" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = snapshot.zone.flatMap(TimeZone.init(identifier:)) ?? .current
        let parts = calendar.dateComponents([.hour, .minute], from: next)
        return "On · Next \(clockWords(String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0), locale: locale))"
    }

    // MARK: Headline

    /// The page's state at a glance, by priority: off, a timer Hermes would not set, a check-in under way, paused,
    /// keeping track quietly, only on the Proactivity page, quiet hours, on with the next check-in, heads-ups only, on
    /// with nothing at all.
    enum Tone: Equatable, Sendable { case on, quiet, busy, warn, off }

    struct Headline: Equatable, Sendable {
        var words: String
        var tone: Tone
    }

    /// The timer Hermes would not set for something that is on, or nil. The plugin's own `schedule_trouble` (0.8)
    /// wins; an older plugin's job states say the same ("degraded": Hermes refused it; "unavailable": this Hermes has
    /// no scheduler). Covers the morning and midday check-ins, the night-before heads-up and daytime heads-ups.
    /// Ignored while Speak Up is off, when nothing is meant to run.
    static func scheduleProblem(_ status: Status) -> ScheduleProblem? {
        guard status.enabled, !status.isObserveOnly else { return nil }
        if let reported = status.reportedScheduleTrouble { return reported }
        let jobs: [(job: String, on: Bool, state: String)] = [
            ("morning", status.morningCheckin, status.briefJob),
            ("midday", status.middayCheckin, status.middayJob),
            ("evening", status.eveningLookahead, status.eveningJob),
            ("radar", status.liveRadarHours > 0 && status.scoutToolsEnabled, status.radarJob),
        ]
        let on = jobs.filter(\.on)
        if let none = on.first(where: { $0.state == "unavailable" }) { return ScheduleProblem(job: none.job, kind: "unsupported") }
        if let refused = on.first(where: { $0.state == "degraded" }) { return ScheduleProblem(job: refused.job, kind: "refused") }
        return nil
    }

    static func scheduleTrouble(_ status: Status) -> Bool {
        scheduleProblem(status) != nil
    }

    /// [proactivity-080] "Only on the Proactivity page" on a plugin that honours it: nothing is posted in chat, so no
    /// check-in is scheduled (`next_checkin` is null) and that is the choice made, not a fault.
    static func pageOnly(_ status: Status) -> Bool {
        status.findsGoTo.lowercased() == "page" && supports(status, since: pageOnlyVersion)
    }

    /// The Speak Up switch's subtitle: where check-ins, heads-ups and nudges go, or that it keeps track quietly.
    static func speakUpSubtitle(_ status: Status, botName: String) -> String {
        if status.isObserveOnly { return "Keeping track quietly" }
        if pageOnly(status) { return "Check-ins, heads-ups and nudges stay on the Proactivity page" }
        return "Check-ins, heads-ups and nudges in \(botName)’s chat"
    }

    /// True when only heads-ups are on (no morning or midday check-in): a deliberate setup, not a warning.
    static func headsUpsOnly(_ status: Status) -> Bool {
        !status.morningCheckin && !status.middayCheckin
            && (status.eveningLookahead || (status.liveRadarHours > 0 && status.scoutToolsEnabled))
    }

    static func headline(_ status: Status, now: Date = Date(), locale: Locale = .current) -> Headline {
        if !status.enabled { return Headline(words: "Off · Nothing is read, noted or sent", tone: .off) }
        if let problem = scheduleProblem(status) { return Headline(words: scheduleTroubleWords(problem), tone: .warn) }
        if status.checkingInNow { return Headline(words: "Checking in now…", tone: .busy) }
        if let paused = pausedWords(status, now: now, locale: locale) { return Headline(words: paused, tone: .quiet) }
        if status.isObserveOnly { return Headline(words: "On · Keeping track quietly", tone: .on) }
        if pageOnly(status) { return Headline(words: "On · \(pageOnlyTitle)", tone: .on) }
        let next = nextCheckinSummary(status, now: now, locale: locale)
        if status.quietHoursActive {
            let until = "Quiet until \(clockWords(status.quietEnd, locale: locale))"
            return Headline(words: next.map { "\(until) · Next check-in \($0)" } ?? until, tone: .quiet)
        }
        if let next {
            return Headline(words: "On · Next check-in \(next)", tone: .on)
        }
        if headsUpsOnly(status) { return Headline(words: "On · Heads-ups only", tone: .on) }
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

    /// The next morning or midday check-in after `now`, on `zone`'s clock. [proactivity-080] Both follow Active Days.
    static func nextCheckin(_ status: Status, now: Date, zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        var slots: [(time: String, weekdaysOnly: Bool)] = []
        if status.morningCheckin { slots.append((status.checkinTime, status.checkinDays == "weekdays")) }
        if status.middayCheckin { slots.append((status.middayTime, status.checkinDays == "weekdays")) }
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

    /// "today at 1:00 PM", "tomorrow at 8:00 AM", "Monday at 8:00 AM" (for a sentence: "First check-in tomorrow at…").
    static func dayAtTime(_ date: Date, now: Date, zone: TimeZone, locale: Locale = .current) -> String {
        dayAndTime(date, now: now, zone: zone, locale: locale).replacingOccurrences(of: ", ", with: " at ")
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

    /// "3 open · 1 snoozed", "3 open", "1 snoozed", "None".
    static func openItemsWords(_ status: Status) -> String {
        var parts: [String] = []
        if status.openLoops > 0 { parts.append("\(status.openLoops) open") }
        if status.snoozedLoops > 0 { parts.append("\(status.snoozedLoops) snoozed") }
        return parts.isEmpty ? "None" : parts.joined(separator: " · ")
    }

    /// The metric's label, the same shown and spoken: "Nudges Today", or "Suggestions Today" when finds don't go to chat.
    static func usageTodayLabel(_ status: Status) -> String {
        status.inboxToChat ? nudgesTodayLabel : suggestionsTodayLabel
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
    /// Windows and the Proactivity plugin page. Shown as "Chats Scanned" (`chatsScannedLabel`).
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

    /// The quiet line under the numbers: "Chats scanned 5m ago", "Chats scanned just now", "No chats scanned yet".
    static func chatsScannedWords(_ at: Date?, now: Date = Date()) -> String {
        guard at != nil else { return "No chats scanned yet" }
        let when = lastLookedWords(at, now: now)
        let lowered = when == "Just now" || when == "Yesterday" ? when.prefix(1).lowercased() + when.dropFirst() : when
        return "Chats scanned \(lowered)"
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

    /// The first scan's reach (`scan_lookback_hours`), with the current value kept when it is off the list.
    static func lookbackChoices(including current: Int) -> [Int] {
        var hours = [24, 48, 72, 168, 336]
        if current > 0, !hours.contains(current) { hours.append(current); hours.sort() }
        return hours
    }

    /// "1 day", "3 days", "1 week", "2 weeks", "36 hours".
    static func lookbackWords(_ hours: Int) -> String {
        switch hours {
        case 168: return "1 week"
        case 336: return "2 weeks"
        case let h where h > 0 && h % 24 == 0: return h == 24 ? "1 day" : "\(h / 24) days"
        default: return hours == 1 ? "1 hour" : "\(hours) hours"
        }
    }

    // MARK: - Organized Settings Summaries & Choices

    /// Quick schedule presets matching the plugin's Light / Standard / Attentive cadence options.
    /// [proactivity-080] Pace sets the night-before heads-up too: off in Light, on in Standard and Attentive.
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

        /// What runs, shown under the Pace row.
        var detail: String {
            switch self {
            case .light: return "A morning check-in only. No heads-ups."
            case .standard: return "A morning check-in, daytime heads-ups every 3 hours and a night-before heads-up."
            case .attentive: return "Morning and midday check-ins, daytime heads-ups every 2 hours and a night-before heads-up."
            case .custom: return "Your own mix of check-ins and heads-ups."
            }
        }

        private var settings: (midday: Bool, hours: Int, evening: Bool)? {
            switch self {
            case .light: return (false, 0, false)
            case .standard: return (false, 3, true)
            case .attentive: return (true, 2, true)
            case .custom: return nil
            }
        }

        var fields: [String: JSONValue]? {
            guard let settings else { return nil }
            return ["morning_checkin": .bool(true), "midday_checkin": .bool(settings.midday),
                    "live_radar_hours": .number(Double(settings.hours)), "evening_lookahead": .bool(settings.evening)]
        }

        func apply(to status: inout Status) {
            guard let settings else { return }
            status.morningCheckin = true
            status.middayCheckin = settings.midday
            status.liveRadarHours = settings.hours
            if ProactivityBeta.supports(status, since: ProactivityBeta.nightBeforeVersion) { status.eveningLookahead = settings.evening }
        }

        func matches(_ status: Status) -> Bool {
            guard let settings else { return false }
            // A plugin without the night-before heads-up matches on the other three.
            let evening = ProactivityBeta.supports(status, since: ProactivityBeta.nightBeforeVersion) ? status.eveningLookahead : settings.evening
            return status.morningCheckin && status.middayCheckin == settings.midday
                && status.liveRadarHours == settings.hours && evening == settings.evening
        }
    }

    static func pace(for status: Status) -> Pace {
        Pace.presets.first { $0.matches(status) } ?? .custom
    }

    struct Choice: Equatable, Hashable, Sendable {
        var value: String
        var title: String
        var detail: String
    }

    /// The Morning Check-In row's value: its time, or "Off" (the days are the Active Days row's).
    static func morningSummary(_ status: Status, locale: Locale = .current) -> String {
        guard status.morningCheckin else { return "Off" }
        return clockWords(status.checkinTime, locale: locale)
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

    /// [proactivity-080] Which scheduled times fall inside quiet hours: the morning and midday check-ins and the
    /// night-before heads-up. Daytime heads-ups never do: the plugin plans them only between quiet hours. None while
    /// nothing is posted (Speak Up off, or only on the Proactivity page).
    struct QuietClashes: Equatable, Sendable {
        var morning = false
        var midday = false
        var evening = false
        var any: Bool { morning || midday || evening }
    }

    static func quietClashes(_ status: Status) -> QuietClashes {
        guard !status.isObserveOnly, !pageOnly(status) else { return QuietClashes() }
        func inQuiet(_ time: String) -> Bool { isInQuietHours(time, quietStart: status.quietStart, quietEnd: status.quietEnd) }
        return QuietClashes(
            morning: status.morningCheckin && inQuiet(status.checkinTime),
            midday: status.middayCheckin && inQuiet(status.middayTime),
            evening: status.eveningLookahead && supports(status, since: nightBeforeVersion) && inQuiet(status.eveningTime)
        )
    }

    /// What happens to the times in quiet hours, as the plugin does it: "The morning check-in still posts at 7:00 AM,
    /// inside quiet hours. The night-before heads-up is skipped while quiet hours are on." Nil without a clash.
    static func quietOverlapNote(_ status: Status, locale: Locale = .current) -> String? {
        let clashes = quietClashes(status)
        var sentences: [String] = []
        switch (clashes.morning, clashes.midday) {
        case (true, true):
            sentences.append("The morning and midday check-ins still post at their times, inside quiet hours.")
        case (true, false):
            sentences.append("The morning check-in still posts at \(clockWords(status.checkinTime, locale: locale)), inside quiet hours.")
        case (false, true):
            sentences.append("The midday check-in still posts at \(clockWords(status.middayTime, locale: locale)), inside quiet hours.")
        case (false, false):
            break
        }
        if clashes.evening { sentences.append("The night-before heads-up is skipped while quiet hours are on.") }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    static func clockZoneNote(_ status: Status) -> String {
        if let tz = status.timezone, !tz.isEmpty {
            return "Times use your gateway’s clock (\(tz))."
        }
        return "Times use your gateway’s clock."
    }

    static func sourcesSummary(_ status: Status, isMainBot: Bool) -> String {
        let includeBots = isMainBot
        let includeGBrain = status.gbrainAvailable || status.gbrainEnabled
        let total = (includeBots ? 3 : 2) + (includeGBrain ? 1 : 0)
        let active = (status.scanRecentChats ? 1 : 0)
            + (status.scoutToolsEnabled ? 1 : 0)
            + (includeBots && status.watchAllBots ? 1 : 0)
            + (includeGBrain && status.gbrainEnabled ? 1 : 0)
        if active == 0 { return "Off" }
        if active == total { return "All on" }
        return "\(active) of \(total) on"
    }

    static func sourcesList(_ status: Status, isMainBot: Bool) -> String {
        var names: [String] = []
        if status.scanRecentChats { names.append("Your chats") }
        if status.scoutToolsEnabled { names.append("Connected apps") }
        if isMainBot && status.watchAllBots { names.append("Other bots") }
        if status.gbrainEnabled { names.append("GBrain") }
        return names.isEmpty ? "Not reading any sources" : names.joined(separator: ", ")
    }

    static func placeChoices(botName: String) -> [Choice] {
        [
            Choice(value: "chat", title: "In \(botName)’s Chat", detail: "Messages you right in chat when something needs you."),
            Choice(value: "ideas", title: "Tasks › Ideas", detail: "Saves cards in Tasks › Ideas to review on your own time."),
            Choice(value: "page", title: pageOnlyTitle, detail: "Nothing is posted in chat: check-ins, heads-ups and nudges all wait on the Proactivity page."),
        ]
    }

    static func placeWords(_ place: String, botName: String? = nil) -> String {
        switch place.lowercased() {
        case "ideas": return "Tasks › Ideas"
        case "page": return pageOnlyTitle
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

    /// [proactivity-080] Speak Up on puts back the mode it had before ("prep", or "full" with Put Overdue Items
    /// First); off is "observe" (keeps track quietly).
    static func speakUpMode(on: Bool, overdueFirst: Bool) -> String {
        on ? (overdueFirst ? "full" : "prep") : "observe"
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
            var decoded = ProactivityBeta.Status.decode(statusObj)
            // [proactivity-080] Turning it on starts the first chat scan; the answer says so at its top level.
            if root["first_scan_started"]?.bool == true { decoded.firstScanStarted = true }
            return decoded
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

    /// Closes an open item: "resolved" (Done) or, [proactivity-080] for Not This, "dropped" (no longer tracked).
    static func resolveLoop(_ client: any GatewayClient, profile: String, loopId: String, status: String = "resolved") async throws {
        let encodedId = loopId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? loopId
        let encoded = try JSONValue.object(["status": .string(status)]).encoded()
        _ = try await client.rest("PATCH", "\(ProactivityBeta.route)/loops/\(encodedId)", query: profileQuery(profile), body: encoded)
    }

    /// True when the gateway answered 404 on `/status` (plugin not installed, disabled, or routes not mounted yet).
    /// Hermes's runtime gate answers `404 {"detail":"Plugin not found"}` and FastAPI's fallback answers
    /// `404 {"detail":"Not Found"}`; `/status` itself never returns a domain 404.
    static func isRouteMissing(_ error: Error) -> Bool {
        guard let http = error as? HTTPError else { return false }
        return http.status == 404
    }

    /// [proactivity-080] A failed Check In Now: the plugin's reason without any promise of a retry.
    static func checkInErrorWords(_ error: Error) -> String {
        if let http = error as? HTTPError {
            if let body = http.body, let data = body.data(using: .utf8), let parsed = try? JSONValue.parse(data) {
                let detail = RosterText.trimmed(parsed["detail"]) ?? RosterText.trimmed(parsed["error"]) ?? RosterText.trimmed(parsed["message"])
                return ProactivityBeta.checkInFailureWords(detail)
            }
            if http.status == 409 { return "The chat is busy right now. Try Check In Now again in a moment." }
            return ProactivityBeta.checkInFailureWords(nil)
        }
        return (error as? LocalizedError)?.errorDescription ?? ProactivityBeta.checkInFailureWords(nil)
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
