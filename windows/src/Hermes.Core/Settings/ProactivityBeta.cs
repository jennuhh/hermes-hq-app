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
    string? LastCheckinOutcome)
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
        var hasSchedule = settings is JsonObject settingsObj && settingsObj.ContainsKey("morning_checkin");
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
            LastCheckinOutcome: root.Get("last_checkin").Text("outcome"));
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
