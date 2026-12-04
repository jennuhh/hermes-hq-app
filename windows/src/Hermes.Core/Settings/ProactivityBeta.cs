using System.Globalization;
using System.Text.Json.Nodes;
using Hermes.Core.Capabilities;
using Hermes.Core.Net;

namespace Hermes.Core.Settings;

/// [proactivity-beta] Wire contract and constants for the optional `hermes-hq-proactive` Beta plugin
/// (HermesKit/Plugins/ProactivityBeta.swift). Off by default on the gateway; toggling it calls
/// `PATCH /api/plugins/hermes-hq-proactive/settings`.
/// [proactivity-settings] 0.6.0: the everyday check-in settings, what is waiting, the schedule's health, and the words
/// the Settings page shows, made here as the Swift side makes them so the tests hold both.
public static class ProactivityBeta
{
    public const string PluginName = "hermes-hq-proactive";
    public const string PluginSource = "mrcharlesiv/hermes-hq-plugins/hermes-hq-proactive";
    public const string PageLabel = "Proactivity (Beta)";
    public const string Route = "/api/plugins/hermes-hq-proactive";

    /// The main pane's section headers, one question each (Apple uses the same words).
    public static class SectionTitle
    {
        public const string Today = "Today";
        public const string When = "When It Checks In";
        public const string Reach = "How It Reaches You";
        public const string Watch = "What It Watches";
        public static readonly string[] All = [Today, When, Reach, Watch];
    }
    public const string FallbackVersion = "0.6.0-beta.3";
    public const string Description = "Keeps track of what's left open in your chats and checks in each morning.";

    public static readonly PluginDashboardPage FallbackPage = new(
        Name: PluginName,
        Label: PageLabel,
        Description: Description,
        Icon: "Sunrise",
        TabPath: "/proactive",
        Entry: "dist/index.js",
        Css: "dist/style.css",
        HasApi: true,
        Source: "plugin",
        Version: FallbackVersion);

    public static readonly IReadOnlyList<(string Value, string Title)> DayChoices = [("daily", "Every day"), ("weekdays", "Weekdays")];

    public static readonly IReadOnlyList<(int Value, string Title)> LookChoices =
        [(0, "Off"), (2, "Every 2 hours"), (3, "Every 3 hours"), (4, "Every 4 hours")];

    public static string DaysWords(string days)
    {
        foreach (var (value, title) in DayChoices) if (value == days) return title;
        return "Every day";
    }

    public static string LooksWords(int hours)
    {
        foreach (var (value, title) in LookChoices) if (value == hours) return title;
        return $"Every {hours} hours";
    }

    // ---------------------------------------------------------------- Organized Settings Summaries & Choices

    public static readonly IReadOnlyList<ProactivityPace> PacePresets =
        [ProactivityPace.Light, ProactivityPace.Standard, ProactivityPace.Attentive];

    public static string PaceTitle(ProactivityPace pace) => pace switch
    {
        ProactivityPace.Light => "Light",
        ProactivityPace.Standard => "Standard",
        ProactivityPace.Attentive => "Attentive",
        _ => "Custom",
    };

    public static string PaceDetail(ProactivityPace pace) => pace switch
    {
        ProactivityPace.Light => "One check-in each morning.",
        ProactivityPace.Standard => "Morning check-in and quiet looks every 3 hours.",
        ProactivityPace.Attentive => "Morning and midday check-ins, looks every 2 hours.",
        _ => "Using your custom check-in schedule.",
    };

    public static JsonObject? PaceFields(ProactivityPace pace) => pace switch
    {
        ProactivityPace.Light => new JsonObject { ["morning_checkin"] = true, ["midday_checkin"] = false, ["live_radar_hours"] = 0 },
        ProactivityPace.Standard => new JsonObject { ["morning_checkin"] = true, ["midday_checkin"] = false, ["live_radar_hours"] = 3 },
        ProactivityPace.Attentive => new JsonObject { ["morning_checkin"] = true, ["midday_checkin"] = true, ["live_radar_hours"] = 2 },
        _ => null,
    };

    public static ProactivityStatus ApplyPace(ProactivityStatus s, ProactivityPace pace) => pace switch
    {
        ProactivityPace.Light => s with { MorningCheckin = true, MiddayCheckin = false, LiveRadarHours = 0 },
        ProactivityPace.Standard => s with { MorningCheckin = true, MiddayCheckin = false, LiveRadarHours = 3 },
        ProactivityPace.Attentive => s with { MorningCheckin = true, MiddayCheckin = true, LiveRadarHours = 2 },
        _ => s,
    };

    public static ProactivityPace PaceFor(ProactivityStatus s)
    {
        if (s.MorningCheckin && !s.MiddayCheckin && s.LiveRadarHours == 0) return ProactivityPace.Light;
        if (s.MorningCheckin && !s.MiddayCheckin && s.LiveRadarHours == 3) return ProactivityPace.Standard;
        if (s.MorningCheckin && s.MiddayCheckin && s.LiveRadarHours == 2) return ProactivityPace.Attentive;
        return ProactivityPace.Custom;
    }

    public static string MorningSummary(ProactivityStatus s, CultureInfo? culture = null) =>
        !s.MorningCheckin ? "Off" : $"{ClockWords(s.CheckinTime, culture)} · {(s.CheckinDays == "weekdays" ? "Weekdays" : "Daily")}";

    public static string MiddaySummary(ProactivityStatus s, CultureInfo? culture = null) =>
        !s.MiddayCheckin ? "Off" : $"{ClockWords(s.MiddayTime, culture)} · Weekdays";

    public static string QuietHoursSummary(ProactivityStatus s, CultureInfo? culture = null) =>
        $"{ClockWords(s.QuietStart, culture)} – {ClockWords(s.QuietEnd, culture)}";

    /// True when `hhmm` falls inside the half-open quiet window `[quietStart, quietEnd)`.
    public static bool IsInQuietHours(string hhmm, string quietStart, string quietEnd)
    {
        if (HourMinute(hhmm) is not { } tm || HourMinute(quietStart) is not { } sm || HourMinute(quietEnd) is not { } em)
            return false;
        var t = tm.Hour * 60 + tm.Minute;
        var s = sm.Hour * 60 + sm.Minute;
        var e = em.Hour * 60 + em.Minute;
        if (s == e) return false;
        return s < e ? (t >= s && t < e) : (t >= s || t < e);
    }

    public static string? QuietOverlapNote(ProactivityStatus s, CultureInfo? culture = null)
    {
        if (s.IsObserveOnly) return null;
        var morningClash = s.MorningCheckin && IsInQuietHours(s.CheckinTime, s.QuietStart, s.QuietEnd);
        var middayClash = s.MiddayCheckin && IsInQuietHours(s.MiddayTime, s.QuietStart, s.QuietEnd);
        var window = QuietHoursSummary(s, culture);
        if (morningClash && middayClash)
            return $"Morning ({ClockWords(s.CheckinTime, culture)}) and midday ({ClockWords(s.MiddayTime, culture)}) check-ins fall during quiet hours ({window}).";
        if (morningClash)
            return $"Morning check-in ({ClockWords(s.CheckinTime, culture)}) falls during quiet hours ({window}).";
        if (middayClash)
            return $"Midday check-in ({ClockWords(s.MiddayTime, culture)}) falls during quiet hours ({window}).";
        return null;
    }

    public static string ClockZoneNote(ProactivityStatus s) =>
        !string.IsNullOrWhiteSpace(s.Timezone)
            ? $"Times use your gateway’s clock ({s.Timezone})."
            : "Times use your gateway’s clock.";

    public static string SourcesSummary(ProactivityStatus s, bool isMainBot)
    {
        var includeBots = isMainBot && s.HasWatchAllBots;
        var total = includeBots ? 3 : 2;
        var active = (s.ScanRecentChats ? 1 : 0) + (s.ScoutToolsEnabled ? 1 : 0) + (includeBots && s.WatchAllBots ? 1 : 0);
        if (active == 0) return "Off";
        if (active == total) return "All on";
        return $"{active} of {total} on";
    }

    public static string SourcesList(ProactivityStatus s, bool isMainBot)
    {
        var names = new List<string>();
        if (s.ScanRecentChats) names.Add("Your chats");
        if (s.ScoutToolsEnabled) names.Add("Connected apps");
        if (isMainBot && s.HasWatchAllBots && s.WatchAllBots) names.Add("Other bots");
        return names.Count == 0 ? "Not reading any sources" : string.Join(", ", names);
    }

    public static IReadOnlyList<ProactivityChoice> PlaceChoices(string botName) =>
    [
        new("chat", $"In {botName}’s Chat", "Messages you right in chat when something needs you."),
        new("ideas", "Tasks › Ideas", "Saves cards in Tasks › Ideas to review on your own time."),
        new("page", "Dashboard Only", "Nothing is sent. Check the Proactivity dashboard whenever you like."),
    ];

    public static string PlaceWords(string place, string? botName = null) => place.ToLowerInvariant() switch
    {
        "ideas" => "Tasks › Ideas",
        "page" => "Dashboard Only",
        _ => !string.IsNullOrWhiteSpace(botName) ? $"In {botName}’s Chat" : "Bot Chat",
    };

    public static readonly IReadOnlyList<string> WatchForStarters =
        ["Replies I owe people", "Anything with a date this week", "Invoices and renewals"];

    public static readonly IReadOnlyList<string> LeaveAloneStarters =
        ["Family plans", "Passing ideas", "Routine updates"];

    public static string GuidanceSummary(ProactivityStatus s)
    {
        var hasFocus = !string.IsNullOrWhiteSpace(s.FocusNote);
        var hasSkip = !string.IsNullOrWhiteSpace(s.SkipNote);
        if (hasFocus && hasSkip) return "Both set";
        if (hasFocus) return "Watch for";
        if (hasSkip) return "Leave alone";
        return "Not set";
    }

    public static string GuidanceSubtitle(ProactivityStatus s, string botName)
    {
        if (!string.IsNullOrWhiteSpace(s.FocusNote)) return $"Watch for: {s.FocusNote}";
        if (!string.IsNullOrWhiteSpace(s.SkipNote)) return $"Leave alone: {s.SkipNote}";
        return $"Tell {botName} what to highlight or ignore";
    }

    public static string AppendStarter(string starter, string current)
    {
        var trimmed = (current ?? "").Trim();
        if (trimmed.Length == 0) return starter;
        if (trimmed.Contains(starter, StringComparison.OrdinalIgnoreCase)) return trimmed;
        var clean = trimmed.TrimEnd(',', '.').Trim();
        return clean.Length == 0 ? starter : $"{clean}, {starter}";
    }

    public static readonly IReadOnlyList<ProactivityChoice> ModeChoices =
    [
        new("observe", "Keep Track Only", "Notes what’s left open. No check-ins and no messages."),
        new("prep", "Check In & Speak Up", "Posts check-ins and speaks up when something needs you."),
        new("full", "Speak Up, Urgent First", "Same as above, and flags overdue items as time-sensitive."),
    ];

    public static string ModeWords(string mode)
    {
        var lower = (mode ?? "").ToLowerInvariant();
        foreach (var c in ModeChoices) if (c.Value == lower) return c.Title;
        return "Check In & Speak Up";
    }

    /// The mode in a word or two, for the main pane's row value (the full title is on the How It Speaks Up page).
    public static string ModeShortWords(string mode) => (mode ?? "").ToLowerInvariant() switch
    {
        "observe" => "Track Only",
        "full" => "Urgent First",
        _ => "Speak Up",
    };

    /// "08:00" → "8:00 AM" (or "08:00" in a 24-hour culture). Never shows the wire's "22:00".
    public static string ClockWords(string hhmm, CultureInfo? culture = null)
    {
        if (HourMinute(hhmm) is not { } hm) return hhmm;
        var (h, m) = hm;
        var at = new DateTime(2026, 1, 5, h, m, 0, DateTimeKind.Unspecified);
        return at.ToString("t", culture ?? CultureInfo.CurrentCulture).Replace(' ', ' ');
    }

    public static (int Hour, int Minute)? HourMinute(string? hhmm)
    {
        var parts = (hhmm ?? "").Trim().Split(':');
        if (parts.Length != 2 || !int.TryParse(parts[0], out var h) || !int.TryParse(parts[1], out var m)) return null;
        return h is >= 0 and < 24 && m is >= 0 and < 60 ? (h, m) : null;
    }

    /// Every half hour, plus `current` when it is off the grid ("08:15").
    public static List<string> HalfHours(string? current = null)
    {
        var times = Enumerable.Range(0, 48).Select(i => $"{i / 2:00}:{i % 2 * 30:00}").ToList();
        if (HourMinute(current) is { } hm)
        {
            var clean = $"{hm.Hour:00}:{hm.Minute:00}";
            if (!times.Contains(clean)) { times.Add(clean); times.Sort(StringComparer.Ordinal); }
        }
        return times;
    }

    /// The Open Proactivity row's value: "2 waiting · 3 open", or "Overview & settings" with nothing in hand.
    public static string BridgeSummary(ProactivityStatus? status)
    {
        if (status == null) return "Overview & settings";
        var parts = new List<string>();
        if (status.Waiting > 0) parts.Add($"{status.Waiting} waiting");
        if (status.OpenLoops > 0) parts.Add($"{status.OpenLoops} open");
        return parts.Count == 0 ? "Overview & settings" : string.Join(" · ", parts);
    }

    public static string OpenItemsWords(ProactivityStatus status)
    {
        var parts = new List<string>();
        if (status.OpenLoops > 0) parts.Add($"{status.OpenLoops} open");
        if (status.SnoozedLoops > 0) parts.Add($"{status.SnoozedLoops} snoozed");
        return parts.Count == 0 ? "None" : string.Join(" · ", parts);
    }

    public static string UsageTodayLabel(ProactivityStatus status) => status.InboxToChat ? "Messages Today" : "Suggestions Today";

    public static string MessagesTodayWords(ProactivityStatus status) =>
        status.InboxToChat
            ? $"{status.MessagesUsed24h} of {status.MessagesLimit24h}"
            : $"{status.OffersUsed24h} of {status.OffersLimit24h}";

    public static string MessagesADayWords(int count) => count <= 0 ? "None" : count.ToString(CultureInfo.InvariantCulture);

    public static string LastLookedWords(DateTimeOffset? at, DateTimeOffset? now = null)
    {
        if (at is not { } when) return "Not yet";
        var ago = (now ?? DateTimeOffset.UtcNow) - when;
        if (ago < TimeSpan.FromMinutes(1)) return "Just now";
        if (ago < TimeSpan.FromHours(1)) return $"{(int)ago.TotalMinutes}m ago";
        if (ago < TimeSpan.FromDays(1)) return $"{(int)ago.TotalHours}h ago";
        var days = (int)ago.TotalDays;
        return days == 1 ? "Yesterday" : $"{days}d ago";
    }

    /// A check-in that is on couldn't be scheduled ("degraded": Hermes's cron refused it; "unavailable": no cron).
    public static bool ScheduleTrouble(ProactivityStatus s)
    {
        if (s.IsObserveOnly) return false;
        static bool Bad(string job) => job is "degraded" or "unavailable";
        return (s.MorningCheckin && Bad(s.BriefJob)) || (s.MiddayCheckin && Bad(s.MiddayJob));
    }

    /// By priority: off, a check-in that couldn't be scheduled, one under way, keeping track only, quiet hours, on with
    /// the next check-in, on with none.
    public static ProactivityHeadline Headline(ProactivityStatus s, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        if (!s.Enabled) return new("Off · Nothing is read, noted or sent", ProactivityTone.Off);
        if (ScheduleTrouble(s)) return new("Check-in couldn’t be scheduled", ProactivityTone.Warn);
        if (s.CheckingInNow) return new("Checking in now…", ProactivityTone.Busy);
        if (s.IsObserveOnly) return new("On · Keeping track only", ProactivityTone.On);
        var next = NextCheckinSummary(s, now, culture);
        if (s.QuietHoursActive)
        {
            var until = $"Quiet until {ClockWords(s.QuietEnd, culture)}";
            return new(next != null ? $"{until} · Next check-in {next}" : until, ProactivityTone.Quiet);
        }
        if (next != null) return new($"On · Next check-in {next}", ProactivityTone.On);
        return new("On · No check-in scheduled", ProactivityTone.Warn);
    }

    /// "tomorrow, 8:00 AM": from the gateway's `next_checkin`, or worked out from the settings on the gateway's clock
    /// when an older gateway omits the key.
    public static string? NextCheckinSummary(ProactivityStatus s, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        if (s.IsObserveOnly) return null;
        var clock = now ?? DateTimeOffset.UtcNow;
        var zone = Zone(s.Timezone, s.NextCheckinAt);
        if (s.HasNextCheckinField)
            return s.NextCheckinAt is { } explicitAt && explicitAt > clock.AddMinutes(-1) ? DayAndTime(explicitAt, clock, zone, culture) : null;
        if (s.NextCheckinAt is { } at && at > clock.AddMinutes(-1)) return DayAndTime(at, clock, zone, culture);
        return NextCheckin(s, clock, zone) is { } next ? DayAndTime(next, clock, zone, culture) : null;
    }

    public static DateTimeOffset? NextCheckin(ProactivityStatus s, DateTimeOffset now, TimeZoneInfo zone)
    {
        var slots = new List<(string Time, bool WeekdaysOnly)>();
        if (s.MorningCheckin) slots.Add((s.CheckinTime, s.CheckinDays == "weekdays"));
        if (s.MiddayCheckin) slots.Add((s.MiddayTime, true));
        if (slots.Count == 0) return null;
        var localNow = TimeZoneInfo.ConvertTime(now, zone);
        var today = localNow.Date;
        for (var offset = 0; offset < 8; offset++)
        {
            var day = today.AddDays(offset);
            var weekend = day.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday;
            DateTimeOffset? best = null;
            foreach (var (time, weekdaysOnly) in slots)
            {
                if (weekdaysOnly && weekend) continue;
                if (HourMinute(time) is not { } hm) continue;
                var local = day.AddHours(hm.Hour).AddMinutes(hm.Minute);
                var at = new DateTimeOffset(local, zone.GetUtcOffset(local));
                if (at <= now) continue;
                if (best == null || at < best) best = at;
            }
            if (best != null) return best;
        }
        return null;
    }

    public static string DayAndTime(DateTimeOffset at, DateTimeOffset now, TimeZoneInfo zone, CultureInfo? culture = null)
    {
        var local = TimeZoneInfo.ConvertTime(at, zone);
        var days = (local.Date - TimeZoneInfo.ConvertTime(now, zone).Date).Days;
        var time = ClockWords($"{local.Hour:00}:{local.Minute:00}", culture);
        return days switch
        {
            <= 0 => $"today, {time}",
            1 => $"tomorrow, {time}",
            _ => $"{local.ToString("dddd", culture ?? CultureInfo.CurrentCulture)}, {time}",
        };
    }

    private static TimeZoneInfo Zone(string? name, DateTimeOffset? reference = null)
    {
        if (!string.IsNullOrWhiteSpace(name) && (name.Contains('/') || string.Equals(name, "UTC", StringComparison.OrdinalIgnoreCase)))
        {
            try { return TimeZoneInfo.FindSystemTimeZoneById(name); }
            catch (Exception) { /* fall through */ }
        }
        if (reference is { } at)
            return TimeZoneInfo.CreateCustomTimeZone("Gateway", at.Offset, "Gateway", "Gateway");
        return TimeZoneInfo.Local;
    }

    internal static DateTimeOffset? Date(string? text) =>
        DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var d) ? d : null;
}

public enum ProactivityTone { On, Quiet, Busy, Warn, Off }

public enum ProactivityPace { Light, Standard, Attentive, Custom }

public sealed record ProactivityChoice(string Value, string Title, string Detail);

public sealed record ProactivityHeadline(string Words, ProactivityTone Tone);

/// Live status payload from `GET /api/plugins/hermes-hq-proactive/status` (`ProactivityBeta.Status`). Every 0.6.0
/// field is optional, so a 0.1.0-beta.1 gateway still decodes.
public sealed record ProactivityStatus(
    string Version,
    bool Beta,
    bool Enabled,
    string AutonomyMode,
    bool QuietHoursActive,
    string QuietStart,
    string QuietEnd,
    string? Timezone,
    string? LocalTime,
    bool HasScheduleSettings,
    bool MorningCheckin,
    string CheckinTime,
    string CheckinDays,
    bool MiddayCheckin,
    string MiddayTime,
    int LiveRadarHours,
    bool ScoutToolsEnabled,
    int MessagesUsed24h,
    int MessagesLimit24h,
    int OffersUsed24h,
    int OffersLimit24h,
    int PendingOffers,
    int WaitingOffers,
    int PendingTasks,
    int OpenLoops,
    int SnoozedLoops,
    int ActiveWatches,
    DateTimeOffset? LastCheckAt,
    string? LastCheckSummary,
    string BriefJob,
    string MiddayJob,
    string RadarJob,
    string? InboxGoesTo,
    bool InboxToChat,
    string? InboxNote,
    bool HasNextCheckinField,
    DateTimeOffset? NextCheckinAt,
    string? NextCheckinSlot,
    string? LastCheckinOutcome,
    bool HasMorningAllClear = false,
    bool MorningAllClear = true,
    bool HasSourcesSettings = false,
    bool ScanRecentChats = true,
    bool HasWatchAllBots = false,
    bool WatchAllBots = true,
    bool HasFindsGoTo = false,
    string FindsGoTo = "chat",
    bool ChatLookup = true,
    bool HasGuidanceNotes = false,
    string FocusNote = "",
    string SkipNote = "",
    bool HasInTurnEnabled = false,
    bool InTurnEnabled = true)
{
    public int Waiting => WaitingOffers + PendingTasks;
    public bool CheckingInNow => string.Equals(LastCheckinOutcome, "running", StringComparison.OrdinalIgnoreCase);
    public bool IsObserveOnly => string.Equals(AutonomyMode, "observe", StringComparison.OrdinalIgnoreCase);

    public static ProactivityStatus Parse(string json) => Parse(J.Parse(json));

    public static ProactivityStatus Parse(JsonNode? root)
    {
        var budgets = root.Get("budgets");
        var counts = root.Get("counts");
        var settings = root.Get("settings");
        var inbox = root.Get("inbox");
        var lastCheck = root.Obj("last_check") ?? root.Obj("last_sweep");
        var checkinTime = settings.Text("checkin_time")
            ?? (settings.Int("brief_hour") is { } hour ? $"{Math.Clamp(hour, 0, 23):00}:00" : null)
            ?? "08:00";
        var pendingOffers = (int)(counts.Int("pending_offers") ?? 0);
        var waitingOffers = (int)(counts.Int("waiting_offers") ?? pendingOffers);
        var offersUsed = (int)(budgets.Int("offers_used_24h") ?? 0);
        var rawOffersLimit = budgets.Int("offers_limit_24h");
        var offersLimit = (int)(rawOffersLimit ?? 6);
        var inboxGoesTo = inbox.Text("goes_to");
        var inboxToChat = inbox.Bool("to_chat") ?? (inboxGoesTo == null || inboxGoesTo == "chat");
        var hasNextField = root is JsonObject rootObj && rootObj.ContainsKey("next_checkin");
        var settingsObj = settings as JsonObject;
        var hasSchedule = settingsObj?.ContainsKey("morning_checkin") == true;
        var hasMorningAllClear = settingsObj?.ContainsKey("morning_all_clear") == true;
        var hasSourcesSettings = settingsObj != null && (settingsObj.ContainsKey("scan_recent_chats") || settingsObj.ContainsKey("scout_tools_enabled"));
        var hasWatchAllBots = settingsObj?.ContainsKey("watch_all_bots") == true;
        var hasFindsGoTo = settingsObj?.ContainsKey("finds_go_to") == true;
        var hasGuidanceNotes = settingsObj != null && (settingsObj.ContainsKey("focus_note") || settingsObj.ContainsKey("skip_note"));
        var hasInTurnEnabled = settingsObj?.ContainsKey("in_turn_enabled") == true;
        var findsGoTo = (settings.Text("finds_go_to") ?? inboxGoesTo ?? "chat").ToLowerInvariant();
        return new ProactivityStatus(
            Version: root.Text("version") ?? "0.1.0-beta.1",
            Beta: root.Bool("beta") ?? true,
            Enabled: root.Bool("enabled") ?? settings.Bool("enabled") ?? false,
            AutonomyMode: (root.Text("autonomy_mode") ?? settings.Text("autonomy_mode") ?? "prep").ToLowerInvariant(),
            QuietHoursActive: root.Bool("quiet_hours_active") ?? false,
            QuietStart: settings.Text("quiet_start") ?? "22:00",
            QuietEnd: settings.Text("quiet_end") ?? "08:00",
            Timezone: root.Text("timezone"),
            LocalTime: root.Text("local_time"),
            HasScheduleSettings: hasSchedule,
            MorningCheckin: settings.Bool("morning_checkin") ?? settings.Bool("daily_brief_enabled") ?? true,
            CheckinTime: checkinTime,
            CheckinDays: settings.Text("checkin_days")?.ToLowerInvariant() ?? "daily",
            MiddayCheckin: settings.Bool("midday_checkin") ?? false,
            MiddayTime: settings.Text("midday_time") ?? "13:00",
            LiveRadarHours: (int)(settings.Int("live_radar_hours") ?? 0),
            ScoutToolsEnabled: settings.Bool("scout_tools_enabled") ?? true,
            MessagesUsed24h: (int)(budgets.Int("messages_used_24h") ?? offersUsed),
            MessagesLimit24h: (int)(budgets.Int("messages_limit_24h") ?? settings.Int("daily_message_budget") ?? rawOffersLimit ?? 1),
            OffersUsed24h: offersUsed,
            OffersLimit24h: offersLimit,
            PendingOffers: pendingOffers,
            WaitingOffers: waitingOffers,
            PendingTasks: (int)(counts.Int("pending_tasks") ?? 0),
            OpenLoops: (int)(counts.Int("open_loops") ?? 0),
            SnoozedLoops: (int)(counts.Int("snoozed_loops") ?? 0),
            ActiveWatches: (int)(counts.Int("active_watches") ?? 0),
            LastCheckAt: ProactivityBeta.Date(lastCheck.Text("at")),
            LastCheckSummary: lastCheck.Text("summary"),
            BriefJob: root.Text("brief_job")?.ToLowerInvariant() ?? "",
            MiddayJob: root.Text("midday_job")?.ToLowerInvariant() ?? "",
            RadarJob: root.Text("radar_job")?.ToLowerInvariant() ?? "",
            InboxGoesTo: inboxGoesTo,
            InboxToChat: inboxToChat,
            InboxNote: inbox.Text("note"),
            HasNextCheckinField: hasNextField,
            NextCheckinAt: ProactivityBeta.Date(root.Get("next_checkin").Text("at")),
            NextCheckinSlot: root.Get("next_checkin").Text("slot"),
            LastCheckinOutcome: root.Get("last_checkin").Text("outcome"),
            HasMorningAllClear: hasMorningAllClear,
            MorningAllClear: settings.Bool("morning_all_clear") ?? true,
            HasSourcesSettings: hasSourcesSettings,
            ScanRecentChats: settings.Bool("scan_recent_chats") ?? true,
            HasWatchAllBots: hasWatchAllBots,
            WatchAllBots: settings.Bool("watch_all_bots") ?? true,
            HasFindsGoTo: hasFindsGoTo,
            FindsGoTo: findsGoTo,
            ChatLookup: settings.Bool("chat_lookup") ?? true,
            HasGuidanceNotes: hasGuidanceNotes,
            FocusNote: settings.Text("focus_note") ?? "",
            SkipNote: settings.Text("skip_note") ?? "",
            HasInTurnEnabled: hasInTurnEnabled,
            InTurnEnabled: settings.Bool("in_turn_enabled") ?? true);
    }
}

/// The answer to `POST /api/plugins/hermes-hq-proactive/checkin`.
public sealed record CheckInResult(bool Ok, string? DeliveryId, string Slot)
{
    public static CheckInResult Parse(JsonNode? root) => new(
        Ok: root.Bool("ok") ?? true,
        DeliveryId: root.Text("delivery_id"),
        Slot: root.Text("slot") ?? "manual");
}

/// Classification after a 404 on `/api/plugins/hermes-hq-proactive/status` (commit `6bedd2ea3`).
public enum ProactivityMissingState
{
    NotInstalled,
    NeedsRestart,
}

/// REST client for `hermes-hq-proactive` (HermesKit/Plugins/ProactivityBeta.swift `ProactivityBetaAPI`).
public sealed class ProactivityBetaApi(GatewaySession session)
{
    /// Omits `default` or empty profiles, includes `?profile=<bot>` for named bot profiles.
    public static IReadOnlyList<KeyValuePair<string, string>> ProfileQuery(string? profile)
    {
        var trimmed = profile?.Trim() ?? "";
        return trimmed.Length == 0 || trimmed == "default" ? [] : [new("profile", trimmed)];
    }

    public async Task<ProactivityStatus> StatusAsync(string profile = "default", CancellationToken ct = default)
    {
        var answer = await session.SendAsync(HttpMethod.Get, $"{ProactivityBeta.Route}/status", ProfileQuery(profile), ct: ct);
        return ProactivityStatus.Parse(GatewaySession.Require(answer));
    }

    public async Task<ProactivityStatus> UpdateSettingsAsync(JsonObject fields, string profile = "default", CancellationToken ct = default)
    {
        var answer = await session.SendAsync(HttpMethod.Patch, $"{ProactivityBeta.Route}/settings", ProfileQuery(profile), fields.DeepClone(), ct: ct);
        var root = GatewaySession.Require(answer);
        if (root.Obj("status") is { } statusObj) return ProactivityStatus.Parse(statusObj);
        return await StatusAsync(profile, ct);
    }

    /// Posts a check-in in the bot's chat now. A 409 means the chat couldn't take it: `ErrorWords` gives the plugin's
    /// own sentence.
    public async Task<CheckInResult> CheckInAsync(string profile = "default", CancellationToken ct = default)
    {
        var body = new JsonObject { ["slot"] = "manual" };
        var answer = await session.SendAsync(HttpMethod.Post, $"{ProactivityBeta.Route}/checkin", ProfileQuery(profile), body, ct: ct);
        return CheckInResult.Parse(GatewaySession.Require(answer));
    }

    /// True when the gateway answered 404 on `/status` (plugin not installed, disabled, or routes not mounted yet).
    /// Hermes's runtime gate answers `404 {"detail":"Plugin not found"}` and FastAPI's fallback answers
    /// `404 {"detail":"Not Found"}`; `/status` itself never returns a domain 404 (commit `6bedd2ea3`).
    public static bool IsRouteMissing(Exception error) =>
        error is GatewayException { Code: "http", Status: 404 };

    /// Distinguishes an already-installed plugin whose routes haven't mounted yet (`NeedsRestart`) from an absent one.
    public static ProactivityMissingState ClassifyMissingRoute(IReadOnlyList<PluginInfo>? installedPlugins)
    {
        if (installedPlugins != null && installedPlugins.Any(IsProactivityPlugin))
            return ProactivityMissingState.NeedsRestart;
        return ProactivityMissingState.NotInstalled;
    }

    public static bool IsProactivityPlugin(PluginInfo plugin) =>
        plugin.Name == ProactivityBeta.PluginName || plugin.CatalogName == ProactivityBeta.PluginName;

    public static string ErrorWords(Exception error, string fallback = "Couldn’t reach Hermes.")
    {
        if (error is GatewayException { Code: "http" } http)
        {
            if (http.Body is { Length: > 0 } body && J.Parse(body) is JsonObject parsed)
            {
                var detail = parsed.Text("detail") ?? parsed.Text("error") ?? parsed.Text("message");
                if (!string.IsNullOrEmpty(detail)) return detail;
            }
            if (http.Status == 409) return "The chat is busy right now. Try again in a moment.";
            return $"Hermes answered HTTP {http.Status}.";
        }
        return string.IsNullOrWhiteSpace(error.Message) ? fallback : error.Message;
    }

    public static string RestartPrompt(string botName) =>
        $"Please restart Hermes so the {ProactivityBeta.PageLabel} ({ProactivityBeta.PluginName}) plugin web routes finish loading for {botName}.";
}
