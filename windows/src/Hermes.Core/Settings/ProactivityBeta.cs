using System.Globalization;
using System.Text.Json;
using System.Text.Json.Nodes;
using Hermes.Core.Capabilities;
using Hermes.Core.Net;
using Hermes.Core.Notifications;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Settings;

/// [proactivity-beta] Wire contract and constants for the optional `hermes-hq-proactive` Beta plugin
/// (HermesKit/Plugins/ProactivityBeta.swift). Off by default on the gateway; toggling it calls
/// `PATCH /api/plugins/hermes-hq-proactive/settings`.
/// [proactivity-settings] 0.6.0: the everyday check-in settings, what is waiting, the schedule's health, and the words
/// the Settings page shows, made here as the Swift side makes them so the tests hold both.
/// [proactivity-080] Plugin 0.8.0-beta.1 adds keys, never renames one: the night-before heads-up, Pause Until
/// Tomorrow (`paused_until`), today's nudge count (reset at local midnight), a missed morning, plain schedule trouble
/// and the first scan on turning it on. An older plugin's status still decodes; what it lacks reads as off. The seven
/// `Has…` flags are gone: a plugin older than `MinimumVersion` gets one "Update Proactivity" state instead, and the two
/// newer features check the version that brought them (`Supports`). Every phrase a person reads is one helper below,
/// word for word as the Swift side says it.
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

    /// Fallback page metadata when opening the plugin web page before a rescan lists it.
    /// [proactivity-080] Only what doesn't go stale: the version is left blank (the listed page has the real one) and
    /// the label is the web page's own name, "Proactivity".
    public static readonly PluginDashboardPage FallbackPage = new(
        Name: PluginName,
        Label: WebPageLabel,
        Description: FeatureSentence,
        Icon: "Sunrise",
        TabPath: "/proactive",
        Entry: "dist/index.js",
        Css: "dist/style.css",
        HasApi: true,
        Source: "plugin",
        Version: "");

    // ---------------------------------------------------------------- Versions [proactivity-080]

    /// The oldest plugin this pane works with. An older one decodes as before but the pane asks for an update instead
    /// of showing settings it may not have (this replaced seven per-setting `Has…` flags).
    public const string MinimumVersion = "0.6.0-beta.6";
    /// The night-before heads-up arrived in 0.7.0.
    public const string NightBeforeVersion = "0.7.0-beta.1";
    /// Pause Until Tomorrow (`paused_until`) arrived in 0.8.0.
    public const string PauseVersion = "0.8.0-beta.1";
    /// "Only on the Proactivity page" posts nothing in chat (no check-in, heads-up or nudge) since 0.8.0. An older
    /// plugin still posted check-ins with it.
    public const string PageOnlyVersion = "0.8.0-beta.1";
    /// Read-only GBrain knowledge base context arrived in 0.8.0-beta.3.
    public const string GBrainVersion = "0.8.0-beta.3";

    /// True when the plugin is older than `MinimumVersion`. A version string that isn't a version is taken as new
    /// enough, so a development build never locks the pane.
    public static bool NeedsUpdate(ProactivityStatus s) => (AddOnChanges.CompareVersions(s.Version, MinimumVersion) ?? 0) < 0;

    /// True when the plugin is at least `version` (or reports something that isn't a version).
    public static bool Supports(ProactivityStatus s, string version) => (AddOnChanges.CompareVersions(s.Version, version) ?? 0) >= 0;

    // ---------------------------------------------------------------- Words (one helper per phrase; Apple and the plugin's page use the same words)

    /// The one sentence that says what Proactivity is.
    public const string FeatureSentence = "Proactivity lets your bot keep an eye on what you’ve left open (replies you owe, deadlines, trips) and tell you in its chat. It only reads; it never sends, books or changes anything for you.";
    /// What it reads and where that goes: every screen that turns it on.
    public const string Disclosure = "It reads this bot’s 1:1 chats, its connected apps (calendar, mail, Slack, Notion) and, on your main bot, your chats with your other bots and their unanswered reports — read-only. It can optionally run read-only command-line tools. What it reads goes only to the model your bot already uses.";
    /// The plugin's web page (records only); the native Settings page keeps "Proactivity (Beta)".
    public const string WebPageLabel = "Proactivity";
    public const string OpenItemsHistoryTitle = "Open Items & History";

    public const string SpeakUpTitle = "Speak Up";
    public const string SpeakUpOffFooter = "Keeping track quietly. Nothing is posted until you turn Speak Up back on.";
    public const string PauseUntilTomorrowTitle = "Pause Until Tomorrow";
    public const string PausedUntilTomorrowWords = "Paused until tomorrow";
    public const string ResumeTitle = "Resume";
    public const string OverdueFirstTitle = "Put Overdue Items First";

    public const string ExtraNudgesTitle = "Extra Nudges a Day";
    public const string ExtraNudgesSubtitle = "Beyond scheduled check-ins";
    public const string NudgesTodayLabel = "Nudges Today";
    public const string SuggestionsTodayLabel = "Suggestions Today";
    public const string ChatsScannedLabel = "Chats Scanned";

    public const string DaytimeHeadsUpsTitle = "Daytime Heads-Ups";
    public const string NightBeforeTitle = "Night-Before Heads-Up";
    public const string ActiveDaysTitle = "Active Days";
    public const string PageOnlyTitle = "Only on the Proactivity page";
    public const string UpdateOpenItemsTitle = "Update Open Items";
    public const string UpdateOpenItemsSubtitle = "Nothing is sent";
    public const string ReadMailCalendarTitle = "Read Mail and Calendar Directly";
    public const string GBrainSourceTitle = "GBrain Knowledge Base";
    public const string UpdateProactivityTitle = "Update Proactivity";

    public static string GBrainSourceSubtitle(bool available) => available
        ? "Read-only background on people, companies, and projects from your local GBrain."
        : "GBrain is unavailable on the computer running Hermes. Open GBrain in HQ for setup instructions.";

    /// Hide on a card: the five-second line and its button.
    public const string HiddenWords = "Hidden · Fewer like this";
    public const string UndoTitle = "Undo";

    public const string CheckInStartedWords = "Check-in started";
    public const string OpenChatTitle = "Open Chat";
    public const string CheckInNowTitle = "Check In Now";
    public const string TryAgainTitle = "Try Again";

    /// [proactivity-080] Said under a check-in or heads-up whose time is in quiet hours, as the plugin really does it:
    /// a check-in still posts at its time ("It still posts at 7:00 AM, inside quiet hours."); the night-before
    /// heads-up is skipped. `slot` is "morning", "midday" or "evening".
    public static string QuietClashWords(ProactivityStatus s, string slot, CultureInfo? culture = null) => slot switch
    {
        "evening" => QuietSkipWords,
        "midday" => $"It still posts at {ClockWords(s.MiddayTime, culture)}, inside quiet hours.",
        _ => $"It still posts at {ClockWords(s.CheckinTime, culture)}, inside quiet hours.",
    };

    public const string QuietSkipWords = "It’s skipped while quiet hours are on.";
    /// What quiet hours hold back, in the plugin's own terms (its `quiet_start` setting says the same).
    public const string QuietHoursRuleWords = "During quiet hours extra nudges wait until they end and heads-ups are skipped. A check-in set inside quiet hours still posts at its time.";

    /// "This Hermes can’t run scheduled jobs" or "Hermes refused the morning timer".
    public static string ScheduleTroubleWords(ProactivityScheduleProblem problem) =>
        !problem.CanRetry ? "This Hermes can’t run scheduled jobs" : $"Hermes refused the {JobWord(problem.Job)} timer";

    /// The timer's name in "Hermes refused the … timer".
    public static string JobWord(string job) => (job ?? "").ToLowerInvariant() switch
    {
        "midday" => "midday",
        "evening" => "night-before",
        "radar" => "daytime heads-up",
        _ => "morning",
    };

    /// "First check-in tomorrow at 8:00 AM." from the plugin's `next_checkin`; null when none is coming.
    public static string? FirstCheckinWords(ProactivityStatus s, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        var clock = now ?? DateTimeOffset.UtcNow;
        if (s.IsObserveOnly || s.NextCheckinAt is not { } at || at <= clock) return null;
        return $"First check-in {DayAtTime(at, clock, Zone(s.Timezone, s.NextCheckinAt), culture)}.";
    }

    public const string FirstScanWords = "It’s reading your recent chats now. Nothing is sent.";

    /// What the switch says once it is on: the first check-in, and the first scan when the plugin started one.
    public static string TurnedOnWords(ProactivityStatus s, string botName, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        var parts = new List<string> { FirstCheckinWords(s, now, culture) ?? $"On for {botName}." };
        if (s.FirstScanStarted) parts.Add(FirstScanWords);
        return string.Join(" ", parts);
    }

    /// "The morning check-in didn’t run because Hermes was offline."
    public static string MissedCheckinWords(ProactivityMissedCheckin missed)
    {
        var what = missed.Slot switch
        {
            "midday" => "The midday check-in",
            "evening" => "The night-before heads-up",
            _ => "The morning check-in",
        };
        return missed.Reason switch
        {
            "host_offline" => $"{what} didn’t run because Hermes was offline.",
            "schedule_refused" => $"{what} didn’t run because Hermes refused its timer.",
            _ => $"{what} didn’t run.",
        };
    }

    /// A failed Check In Now in plain words. It never promises a retry: a manual check-in is not tried again.
    public static string CheckInFailureWords(string? detail)
    {
        const string fallback = "Couldn’t start a check-in. Try Check In Now again in a moment.";
        var text = detail?.Trim() ?? "";
        if (text.Length == 0) return fallback;
        // A raw code from an older plugin ("Could not start check-in (shared_chat).").
        if (text.StartsWith("Could not start check-in (", StringComparison.Ordinal)) return fallback;
        var lower = text.ToLowerInvariant();
        string[] promises = ["next check", "tried again", "reconciled", "try again later"];
        if (!promises.Any(lower.Contains)) return text;
        // Keep the cause ("You were talking to the bot"), drop the promise.
        var cut = text.IndexOf(", so ", StringComparison.Ordinal);
        var cause = (cut >= 0 ? text[..cut] : text).Trim(' ', '.');
        return cause.Length == 0 ? fallback : $"{cause}. Try Check In Now again in a moment.";
    }

    /// The real place differs from the pick (no chat delivery, no Ideas…): the plugin's own words for why.
    public static string? DeliveryNote(ProactivityStatus s) =>
        s.InboxGoesTo is { } real && real != s.FindsGoTo && !string.IsNullOrEmpty(s.InboxNote) ? s.InboxNote : null;

    /// "Paused until tomorrow", or "Paused until Monday, 12:00 AM" for a longer pause; null when not paused.
    public static string? PausedWords(ProactivityStatus s, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        var clock = now ?? DateTimeOffset.UtcNow;
        if (s.PausedUntil is not { } until || until <= clock) return null;
        var zone = Zone(s.Timezone, s.NextCheckinAt);
        var localUntil = TimeZoneInfo.ConvertTime(until, zone);
        var days = (localUntil.Date - TimeZoneInfo.ConvertTime(clock, zone).Date).Days;
        var atMidnight = localUntil.Hour == 0 && localUntil.Minute == 0;
        // Only a pause that ends at the next midnight is "until tomorrow"; one that ends later today says so.
        if (days == 1 && atMidnight) return PausedUntilTomorrowWords;
        return $"Paused until {DayAndTime(until, clock, zone, culture)}";
    }

    /// The next local midnight on the gateway's clock: what Pause Until Tomorrow shows until the plugin answers (the
    /// plugin itself turns "tomorrow" into its own midnight).
    public static DateTimeOffset NextMidnight(ProactivityStatus s, DateTimeOffset now)
    {
        var zone = Zone(s.Timezone, s.NextCheckinAt);
        var midnight = TimeZoneInfo.ConvertTime(now, zone).Date.AddDays(1);
        return new DateTimeOffset(midnight, zone.GetUtcOffset(midnight));
    }

    // ---------------------------------------------------------------- Settings root row [proactivity-080]

    /// The Settings root row's value: "On · Next 8:00 AM", "On", "Paused" (paused, or Speak Up off), "Off"; null
    /// (blank) before any status has been seen.
    public static string? RootRowValue(ProactivityRowSnapshot? snapshot, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        if (snapshot == null) return null;
        var clock = now ?? DateTimeOffset.UtcNow;
        if (!snapshot.Enabled) return "Off";
        if (snapshot.Observe || (snapshot.PausedUntil is { } until && until > clock)) return "Paused";
        if (snapshot.NextCheckinAt is not { } next || next <= clock) return "On";
        var local = TimeZoneInfo.ConvertTime(next, Zone(snapshot.Zone, next));
        return $"On · Next {ClockWords($"{local.Hour:00}:{local.Minute:00}", culture)}";
    }

    // ---------------------------------------------------------------- Headline

    /// The timer Hermes would not set for something that is on, or null. The plugin's own `schedule_trouble` (0.8)
    /// wins; an older plugin's job states say the same ("degraded": Hermes refused it; "unavailable": this Hermes has
    /// no scheduler). Covers the morning and midday check-ins, the night-before heads-up and daytime heads-ups.
    /// Ignored while Speak Up is off, when nothing is meant to run.
    public static ProactivityScheduleProblem? ScheduleProblem(ProactivityStatus s)
    {
        if (!s.Enabled || s.IsObserveOnly) return null;
        if (s.ReportedScheduleTrouble is { } reported) return reported;
        (string Job, bool On, string State)[] jobs =
        [
            ("morning", s.MorningCheckin, s.BriefJob),
            ("midday", s.MiddayCheckin, s.MiddayJob),
            ("evening", s.EveningLookahead, s.EveningJob),
            ("radar", s.LiveRadarHours > 0 && s.ScoutToolsEnabled, s.RadarJob),
        ];
        var on = jobs.Where(j => j.On).ToList();
        foreach (var j in on) if (j.State == "unavailable") return new ProactivityScheduleProblem(j.Job, "unsupported");
        foreach (var j in on) if (j.State == "degraded") return new ProactivityScheduleProblem(j.Job, "refused");
        return null;
    }

    public static bool ScheduleTrouble(ProactivityStatus s) => ScheduleProblem(s) != null;

    /// [proactivity-080] "Only on the Proactivity page" on a plugin that honours it: nothing is posted in chat, so no
    /// check-in is scheduled (`next_checkin` is null) and that is the choice made, not a fault.
    public static bool PageOnly(ProactivityStatus s) =>
        string.Equals(s.FindsGoTo, "page", StringComparison.OrdinalIgnoreCase) && Supports(s, PageOnlyVersion);

    /// The Speak Up switch's subtitle: where check-ins, heads-ups and nudges go, or that it keeps track quietly.
    public static string SpeakUpSubtitle(ProactivityStatus s, string botName)
    {
        if (s.IsObserveOnly) return "Keeping track quietly";
        if (PageOnly(s)) return "Check-ins, heads-ups and nudges stay on the Proactivity page";
        return $"Check-ins, heads-ups and nudges in {botName}’s chat";
    }

    /// True when only heads-ups are on (no morning or midday check-in): a deliberate setup, not a warning.
    public static bool HeadsUpsOnly(ProactivityStatus s) =>
        !s.MorningCheckin && !s.MiddayCheckin && (s.EveningLookahead || (s.LiveRadarHours > 0 && s.ScoutToolsEnabled));

    /// By priority: off, a timer Hermes would not set, a check-in under way, paused, keeping track quietly, only on the
    /// Proactivity page, quiet hours, on with the next check-in, heads-ups only, on with nothing at all.
    public static ProactivityHeadline Headline(ProactivityStatus s, DateTimeOffset? now = null, CultureInfo? culture = null)
    {
        if (!s.Enabled) return new("Off · Nothing is read, noted or sent", ProactivityTone.Off);
        if (ScheduleProblem(s) is { } problem) return new(ScheduleTroubleWords(problem), ProactivityTone.Warn);
        if (s.CheckingInNow) return new("Checking in now…", ProactivityTone.Busy);
        if (PausedWords(s, now, culture) is { } paused) return new(paused, ProactivityTone.Quiet);
        if (s.IsObserveOnly) return new("On · Keeping track quietly", ProactivityTone.On);
        if (PageOnly(s)) return new($"On · {PageOnlyTitle}", ProactivityTone.On);
        var next = NextCheckinSummary(s, now, culture);
        if (s.QuietHoursActive)
        {
            var until = $"Quiet until {ClockWords(s.QuietEnd, culture)}";
            return new(next != null ? $"{until} · Next check-in {next}" : until, ProactivityTone.Quiet);
        }
        if (next != null) return new($"On · Next check-in {next}", ProactivityTone.On);
        if (HeadsUpsOnly(s)) return new("On · Heads-ups only", ProactivityTone.On);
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

    /// The next morning or midday check-in after `now`, on `zone`'s clock. [proactivity-080] Both follow Active Days.
    public static DateTimeOffset? NextCheckin(ProactivityStatus s, DateTimeOffset now, TimeZoneInfo zone)
    {
        var slots = new List<(string Time, bool WeekdaysOnly)>();
        if (s.MorningCheckin) slots.Add((s.CheckinTime, s.CheckinDays == "weekdays"));
        if (s.MiddayCheckin) slots.Add((s.MiddayTime, s.CheckinDays == "weekdays"));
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

    /// "today, 1:00 PM", "tomorrow, 8:00 AM", "Monday, 8:00 AM".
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

    /// "today at 1:00 PM", "tomorrow at 8:00 AM", "Monday at 8:00 AM" (for a sentence: "First check-in tomorrow at…").
    public static string DayAtTime(DateTimeOffset at, DateTimeOffset now, TimeZoneInfo zone, CultureInfo? culture = null) =>
        DayAndTime(at, now, zone, culture).Replace(", ", " at ", StringComparison.Ordinal);

    /// The gateway's clock: an IANA name ("America/Chicago") or UTC, else the offset `reference` carries (from
    /// `next_checkin.at`), else this computer's own zone.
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

    // ---------------------------------------------------------------- Times, counts and choices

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

    /// "3 open · 1 snoozed", "3 open", "1 snoozed", "None".
    public static string OpenItemsWords(ProactivityStatus status)
    {
        var parts = new List<string>();
        if (status.OpenLoops > 0) parts.Add($"{status.OpenLoops} open");
        if (status.SnoozedLoops > 0) parts.Add($"{status.SnoozedLoops} snoozed");
        return parts.Count == 0 ? "None" : string.Join(" · ", parts);
    }

    /// The metric's label, the same shown and spoken: "Nudges Today", or "Suggestions Today" when finds don't go to chat.
    public static string UsageTodayLabel(ProactivityStatus status) => status.InboxToChat ? NudgesTodayLabel : SuggestionsTodayLabel;

    public static string MessagesTodayWords(ProactivityStatus status) =>
        status.InboxToChat
            ? $"{status.MessagesUsed24h} of {status.MessagesLimit24h}"
            : $"{status.OffersUsed24h} of {status.OffersLimit24h}";

    public static string MessagesADayWords(int count) => count <= 0 ? "None" : count.ToString(CultureInfo.InvariantCulture);

    /// Crisp relative time ("Just now", "5m ago", "2h ago", "Yesterday", "3d ago", "Not yet"), matching Apple and the
    /// plugin page. Shown as "Chats Scanned" (`ChatsScannedLabel`).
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

    /// The quiet line under the numbers: "Chats scanned 5m ago", "Chats scanned just now", "No chats scanned yet".
    public static string ChatsScannedWords(DateTimeOffset? at, DateTimeOffset? now = null)
    {
        if (at == null) return "No chats scanned yet";
        var when = LastLookedWords(at, now);
        var lowered = when is "Just now" or "Yesterday" ? char.ToLowerInvariant(when[0]) + when[1..] : when;
        return $"Chats scanned {lowered}";
    }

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

    /// The first scan's reach (`scan_lookback_hours`), with the current value kept when it is off the list.
    public static List<int> LookbackChoices(int current)
    {
        var hours = new List<int> { 24, 48, 72, 168, 336 };
        if (current > 0 && !hours.Contains(current)) { hours.Add(current); hours.Sort(); }
        return hours;
    }

    /// "1 day", "3 days", "1 week", "2 weeks", "36 hours".
    public static string LookbackWords(int hours) => hours switch
    {
        168 => "1 week",
        336 => "2 weeks",
        > 0 when hours % 24 == 0 => hours == 24 ? "1 day" : $"{hours / 24} days",
        _ => hours == 1 ? "1 hour" : $"{hours} hours",
    };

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

    /// What runs, shown under the Pace row. [proactivity-080] Pace sets the night-before heads-up too: off in Light,
    /// on in Standard and Attentive.
    public static string PaceDetail(ProactivityPace pace) => pace switch
    {
        ProactivityPace.Light => "A morning check-in only. No heads-ups.",
        ProactivityPace.Standard => "A morning check-in, daytime heads-ups every 3 hours and a night-before heads-up.",
        ProactivityPace.Attentive => "Morning and midday check-ins, daytime heads-ups every 2 hours and a night-before heads-up.",
        _ => "Your own mix of check-ins and heads-ups.",
    };

    private static (bool Midday, int Hours, bool Evening)? PaceSettings(ProactivityPace pace) => pace switch
    {
        ProactivityPace.Light => (false, 0, false),
        ProactivityPace.Standard => (false, 3, true),
        ProactivityPace.Attentive => (true, 2, true),
        _ => null,
    };

    public static JsonObject? PaceFields(ProactivityPace pace) => PaceSettings(pace) is { } p
        ? new JsonObject
        {
            ["morning_checkin"] = true, ["midday_checkin"] = p.Midday, ["live_radar_hours"] = p.Hours, ["evening_lookahead"] = p.Evening,
        }
        : null;

    public static ProactivityStatus ApplyPace(ProactivityStatus s, ProactivityPace pace)
    {
        if (PaceSettings(pace) is not { } p) return s;
        var next = s with { MorningCheckin = true, MiddayCheckin = p.Midday, LiveRadarHours = p.Hours };
        return Supports(s, NightBeforeVersion) ? next with { EveningLookahead = p.Evening } : next;
    }

    public static bool PaceMatches(ProactivityPace pace, ProactivityStatus s)
    {
        if (PaceSettings(pace) is not { } p) return false;
        // A plugin without the night-before heads-up matches on the other three.
        var evening = Supports(s, NightBeforeVersion) ? s.EveningLookahead : p.Evening;
        return s.MorningCheckin && s.MiddayCheckin == p.Midday && s.LiveRadarHours == p.Hours && evening == p.Evening;
    }

    public static ProactivityPace PaceFor(ProactivityStatus s)
    {
        foreach (var pace in PacePresets) if (PaceMatches(pace, s)) return pace;
        return ProactivityPace.Custom;
    }

    /// The Morning Check-In row's value: its time, or "Off" (the days are the Active Days row's).
    public static string MorningSummary(ProactivityStatus s, CultureInfo? culture = null) =>
        !s.MorningCheckin ? "Off" : ClockWords(s.CheckinTime, culture);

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

    /// [proactivity-080] Which scheduled times fall inside quiet hours: the morning and midday check-ins and the
    /// night-before heads-up. Daytime heads-ups never do: the plugin plans them only between quiet hours. None while
    /// nothing is posted (Speak Up off, or only on the Proactivity page).
    public static ProactivityQuietClashes QuietClashes(ProactivityStatus s)
    {
        if (s.IsObserveOnly || PageOnly(s)) return new ProactivityQuietClashes();
        bool InQuiet(string time) => IsInQuietHours(time, s.QuietStart, s.QuietEnd);
        return new ProactivityQuietClashes(
            Morning: s.MorningCheckin && InQuiet(s.CheckinTime),
            Midday: s.MiddayCheckin && InQuiet(s.MiddayTime),
            Evening: s.EveningLookahead && Supports(s, NightBeforeVersion) && InQuiet(s.EveningTime));
    }

    /// What happens to the times in quiet hours, as the plugin does it: "The morning check-in still posts at 7:00 AM,
    /// inside quiet hours. The night-before heads-up is skipped while quiet hours are on." Null without a clash.
    public static string? QuietOverlapNote(ProactivityStatus s, CultureInfo? culture = null)
    {
        var clashes = QuietClashes(s);
        var sentences = new List<string>();
        if (clashes.Morning && clashes.Midday)
            sentences.Add("The morning and midday check-ins still post at their times, inside quiet hours.");
        else if (clashes.Morning)
            sentences.Add($"The morning check-in still posts at {ClockWords(s.CheckinTime, culture)}, inside quiet hours.");
        else if (clashes.Midday)
            sentences.Add($"The midday check-in still posts at {ClockWords(s.MiddayTime, culture)}, inside quiet hours.");
        if (clashes.Evening) sentences.Add("The night-before heads-up is skipped while quiet hours are on.");
        return sentences.Count == 0 ? null : string.Join(" ", sentences);
    }

    public static string ClockZoneNote(ProactivityStatus s) =>
        !string.IsNullOrWhiteSpace(s.Timezone)
            ? $"Times use your gateway’s clock ({s.Timezone})."
            : "Times use your gateway’s clock.";

    public static string SourcesSummary(ProactivityStatus s, bool isMainBot)
    {
        var includeGBrain = s.GBrainAvailable || s.GBrainEnabled;
        var total = (isMainBot ? 3 : 2) + (includeGBrain ? 1 : 0);
        var active = (s.ScanRecentChats ? 1 : 0)
            + (s.ScoutToolsEnabled ? 1 : 0)
            + (isMainBot && s.WatchAllBots ? 1 : 0)
            + (includeGBrain && s.GBrainEnabled ? 1 : 0);
        if (active == 0) return "Off";
        if (active == total) return "All on";
        return $"{active} of {total} on";
    }

    public static string SourcesList(ProactivityStatus s, bool isMainBot)
    {
        var names = new List<string>();
        if (s.ScanRecentChats) names.Add("Your chats");
        if (s.ScoutToolsEnabled) names.Add("Connected apps");
        if (isMainBot && s.WatchAllBots) names.Add("Other bots");
        if (s.GBrainEnabled) names.Add("GBrain");
        return names.Count == 0 ? "Not reading any sources" : string.Join(", ", names);
    }

    public static IReadOnlyList<ProactivityChoice> PlaceChoices(string botName) =>
    [
        new("chat", $"In {botName}’s Chat", "Messages you right in chat when something needs you."),
        new("ideas", "Tasks › Ideas", "Saves cards in Tasks › Ideas to review on your own time."),
        new("page", PageOnlyTitle, "Nothing is posted in chat: check-ins, heads-ups and nudges all wait on the Proactivity page."),
    ];

    public static string PlaceWords(string place, string? botName = null) => place.ToLowerInvariant() switch
    {
        "ideas" => "Tasks › Ideas",
        "page" => PageOnlyTitle,
        _ => !string.IsNullOrWhiteSpace(botName) ? $"In {botName}’s Chat" : "Bot Chat",
    };

    public static readonly IReadOnlyList<string> WatchForStarters =
        ["Replies I owe people", "Anything with a date this week", "Invoices and renewals"];

    public static readonly IReadOnlyList<string> LeaveAloneStarters =
        ["Family plans", "Passing ideas", "Routine updates"];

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

    /// [proactivity-080] Speak Up on puts back the mode it had before ("prep", or "full" with Put Overdue Items First);
    /// off is "observe" (keeps track quietly).
    public static string SpeakUpMode(bool on, bool overdueFirst) => on ? (overdueFirst ? "full" : "prep") : "observe";

    // ---------------------------------------------------------------- Subpages Settings search opens [proactivity-080]

    /// "proactivity-beta:<subpage>": the subpages Settings search can open over the pane (`history` is the web page).
    public const string SubpagePrefix = "proactivity-beta:";
    public static readonly IReadOnlyList<string> Subpages = ["morning", "quiet-hours", "sources", "delivery", "guidance", "advanced", "history"];

    /// "proactivity-beta:advanced" → "advanced"; null for anything else (the pane itself included).
    public static string? SubpageFrom(string? target)
    {
        if (target == null || !target.StartsWith(SubpagePrefix, StringComparison.Ordinal)) return null;
        var sub = target[SubpagePrefix.Length..];
        return Subpages.Contains(sub) ? sub : null;
    }

    internal static DateTimeOffset? Date(string? text) =>
        DateTimeOffset.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var d) ? d : null;
}

public enum ProactivityTone { On, Quiet, Busy, Warn, Off }

public enum ProactivityPace { Light, Standard, Attentive, Custom }

public sealed record ProactivityChoice(string Value, string Title, string Detail);

public sealed record ProactivityHeadline(string Words, ProactivityTone Tone);

/// [proactivity-080] Which scheduled times fall inside quiet hours (`ProactivityBeta.QuietClashes`).
public sealed record ProactivityQuietClashes(bool Morning = false, bool Midday = false, bool Evening = false)
{
    public bool Any => Morning || Midday || Evening;
}

/// [proactivity-080] A scheduled check-in that did not run (`missed_checkin`), e.g. the host was asleep.
/// `Reason`: "host_offline", "schedule_refused", or another plain code.
public sealed record ProactivityMissedCheckin(string Slot, string Date, string Reason)
{
    public static ProactivityMissedCheckin? Parse(JsonNode? node) => node is JsonObject
        ? new ProactivityMissedCheckin(
            Slot: node.Text("slot")?.ToLowerInvariant() ?? "morning",
            Date: node.Text("date") ?? "",
            Reason: node.Text("reason")?.ToLowerInvariant() ?? "")
        : null;
}

/// [proactivity-080] A timer Hermes would not set: `Job` is "morning", "midday", "evening" or "radar"; `Kind` is
/// "refused" (try again) or "unsupported" (this Hermes can't run scheduled jobs at all).
public sealed record ProactivityScheduleProblem(string Job, string Kind, string? Message = null)
{
    public bool CanRetry => Kind != "unsupported";

    public static ProactivityScheduleProblem? Parse(JsonNode? node) => node is JsonObject
        ? new ProactivityScheduleProblem(
            Job: node.Text("job")?.ToLowerInvariant() ?? "morning",
            Kind: node.Text("kind")?.ToLowerInvariant() ?? "refused",
            Message: node.Text("message"))
        : null;
}

/// [proactivity-080] What the Settings root row needs from the last status seen, kept on this computer between
/// launches. `Zone` is the gateway's own time zone name, as `/status` sends it.
public sealed record ProactivityRowSnapshot(bool Enabled, bool Observe, DateTimeOffset? PausedUntil, DateTimeOffset? NextCheckinAt, string? Zone)
{
    public static ProactivityRowSnapshot From(ProactivityStatus s) =>
        new(s.Enabled, s.IsObserveOnly, s.PausedUntil, s.NextCheckinAt, s.Timezone);
}

/// [proactivity-080] The last status seen per gateway and bot, for the Settings root row ("On · Next 8:00 AM",
/// "Paused", "Off"). Kept in the app's preferences so the row reads right after a relaunch; blank until a status is seen.
public static class ProactivityRowCache
{
    public const string StoreKey = "proactivity.rowSnapshots";

    public static IPreferences? Store { get; set; }

    private static readonly object Gate = new();
    private static Dictionary<string, ProactivityRowSnapshot>? s_snapshots;

    public static string Key(string? account, string profile) => $"{account ?? ""}|{profile}";

    private static Dictionary<string, ProactivityRowSnapshot> Snapshots()
    {
        if (s_snapshots != null) return s_snapshots;
        Dictionary<string, ProactivityRowSnapshot>? saved = null;
        if (Store?.Get(StoreKey) is { Length: > 0 } json)
        {
            try { saved = JsonSerializer.Deserialize<Dictionary<string, ProactivityRowSnapshot>>(json); }
            catch (Exception x) when (x is JsonException or NotSupportedException) { saved = null; }
        }
        s_snapshots = saved ?? [];
        return s_snapshots;
    }

    public static void Note(ProactivityStatus s, string? account, string profile)
    {
        var snapshot = ProactivityRowSnapshot.From(s);
        lock (Gate)
        {
            var all = Snapshots();
            var key = Key(account, profile);
            if (all.TryGetValue(key, out var old) && old == snapshot) return;
            all[key] = snapshot;
            try { Store?.Set(StoreKey, JsonSerializer.Serialize(all)); }
            catch (NotSupportedException) { /* the row reads from memory until the next save */ }
        }
    }

    public static string? Value(string? account, string profile)
    {
        lock (Gate)
            return ProactivityBeta.RootRowValue(Snapshots().GetValueOrDefault(Key(account, profile)));
    }

    /// Forgets what was read from the store (tests, or a new store).
    public static void Reset()
    {
        lock (Gate) s_snapshots = null;
    }
}

/// Live status payload from `GET /api/plugins/hermes-hq-proactive/status` (`ProactivityBeta.Status`). Every field is
/// optional, so a 0.1.0-beta.1 gateway still decodes.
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
    bool MorningAllClear = true,
    bool ScanRecentChats = true,
    bool WatchAllBots = true,
    string FindsGoTo = "chat",
    bool ChatLookup = true,
    string FocusNote = "",
    string SkipNote = "",
    bool InTurnEnabled = true)
{
    // [proactivity-080] Added in 0.7 / 0.8; an older plugin leaves them at these values.
    /// The night-before heads-up (0.7+). Absent reads as off: that plugin has none.
    public bool EveningLookahead { get; init; }
    public string EveningTime { get; init; } = "20:30";
    public string EveningJob { get; init; } = "";
    /// Pause Until Tomorrow: no check-in, heads-up or nudge is posted before this (tracking goes on).
    public DateTimeOffset? PausedUntil { get; init; }
    /// When today's extra nudges start again (the next local midnight).
    public DateTimeOffset? MessagesResetAt { get; init; }
    /// Set while today's extra nudges are used up: daytime heads-ups are held until then.
    public DateTimeOffset? NudgesPausedUntil { get; init; }
    public ProactivityMissedCheckin? MissedCheckin { get; init; }
    /// The plugin's own account of a timer it could not set (0.8). Older plugins: worked out from the job states.
    public ProactivityScheduleProblem? ReportedScheduleTrouble { get; init; }
    /// True on the PATCH answer that turned it on and started the first chat scan.
    public bool FirstScanStarted { get; init; }
    // Advanced (all in the plugin since 0.6).
    public bool IdleSweepEnabled { get; init; } = true;
    public bool AllowLlmInSweep { get; init; } = true;
    public int ScanLookbackHours { get; init; } = 72;
    public int MaxContextLoops { get; init; } = 3;
    public int StaleWaitingDays { get; init; } = 3;
    public bool PatternDetection { get; init; }
    public bool CliReadEnabled { get; init; }
    public bool GBrainEnabled { get; init; }
    public bool GBrainAvailable { get; init; }
    /// Teammate bots picked by name; empty means the plugin's own rule (the main bot reads every other bot).
    public IReadOnlyList<string> WatchBots { get; init; } = [];

    public int Waiting => WaitingOffers + PendingTasks;
    public bool CheckingInNow => string.Equals(LastCheckinOutcome, "running", StringComparison.OrdinalIgnoreCase);
    public bool IsObserveOnly => string.Equals(AutonomyMode, "observe", StringComparison.OrdinalIgnoreCase);
    /// "Put Overdue Items First" (autonomy mode `full`).
    public bool OverdueFirst => string.Equals(AutonomyMode, "full", StringComparison.OrdinalIgnoreCase);

    public bool IsPaused(DateTimeOffset? now = null) => PausedUntil is { } until && until > (now ?? DateTimeOffset.UtcNow);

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
        // [proactivity-080] `inbox.where` is what really happens; 0.7 calls it `goes_to`.
        var inboxGoesTo = (inbox.Text("where") ?? inbox.Text("goes_to"))?.ToLowerInvariant();
        var inboxToChat = inbox.Bool("to_chat") ?? (inboxGoesTo == null || inboxGoesTo == "chat");
        var hasNextField = root is JsonObject rootObj && rootObj.ContainsKey("next_checkin");
        var findsGoTo = (settings.Text("finds_go_to") ?? inboxGoesTo ?? "chat").ToLowerInvariant();
        var watchBots = settings.Arr("watch_bots")?
            .Select(n => J.AsString(n)?.Trim())
            .Where(n => !string.IsNullOrEmpty(n))
            .Select(n => n!)
            .ToList() ?? [];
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
            MorningCheckin: settings.Bool("morning_checkin") ?? settings.Bool("daily_brief_enabled") ?? true,
            CheckinTime: checkinTime,
            CheckinDays: settings.Text("checkin_days")?.ToLowerInvariant() ?? "daily",
            MiddayCheckin: settings.Bool("midday_checkin") ?? false,
            MiddayTime: settings.Text("midday_time") ?? "13:00",
            LiveRadarHours: (int)(settings.Int("live_radar_hours") ?? 0),
            ScoutToolsEnabled: settings.Bool("scout_tools_enabled") ?? true,
            // [proactivity-080] Today's count (since local midnight) wins; a 0.7 plugin sends only the 24-hour one.
            MessagesUsed24h: (int)(budgets.Int("messages_used_today") ?? budgets.Int("messages_used_24h") ?? offersUsed),
            MessagesLimit24h: (int)(budgets.Int("messages_limit_today") ?? budgets.Int("messages_limit_24h")
                ?? settings.Int("daily_message_budget") ?? rawOffersLimit ?? 1),
            // [proactivity-080] "Suggestions Today": the count since local midnight when the plugin sends it; an
            // older plugin sends only the rolling 24-hour one.
            OffersUsed24h: (int)(budgets.Int("offers_used_today") ?? offersUsed),
            OffersLimit24h: (int)(budgets.Int("offers_limit_today") ?? offersLimit),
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
            MorningAllClear: settings.Bool("morning_all_clear") ?? true,
            ScanRecentChats: settings.Bool("scan_recent_chats") ?? true,
            WatchAllBots: settings.Bool("watch_all_bots") ?? true,
            FindsGoTo: findsGoTo,
            ChatLookup: settings.Bool("chat_lookup") ?? true,
            FocusNote: settings.Text("focus_note") ?? "",
            SkipNote: settings.Text("skip_note") ?? "",
            InTurnEnabled: settings.Bool("in_turn_enabled") ?? true)
        {
            EveningLookahead = settings.Bool("evening_lookahead") ?? false,
            EveningTime = settings.Text("evening_time") ?? "20:30",
            EveningJob = root.Text("evening_job")?.ToLowerInvariant() ?? "",
            // Top level is null when not paused; the setting is "" then. An expired time reads as not paused.
            PausedUntil = ProactivityBeta.Date(root.Text("paused_until")) ?? ProactivityBeta.Date(settings.Text("paused_until")),
            MessagesResetAt = ProactivityBeta.Date(budgets.Text("messages_reset_at")),
            NudgesPausedUntil = ProactivityBeta.Date(root.Text("nudges_paused_until")),
            MissedCheckin = ProactivityMissedCheckin.Parse(root.Get("missed_checkin")),
            ReportedScheduleTrouble = ProactivityScheduleProblem.Parse(root.Get("schedule_trouble")),
            FirstScanStarted = root.Bool("first_scan_started") ?? false,
            IdleSweepEnabled = settings.Bool("idle_sweep_enabled") ?? true,
            AllowLlmInSweep = settings.Bool("allow_llm_in_sweep") ?? true,
            ScanLookbackHours = (int)(settings.Int("scan_lookback_hours") ?? 72),
            MaxContextLoops = (int)(settings.Int("max_context_loops") ?? 3),
            StaleWaitingDays = (int)(settings.Int("stale_waiting_days") ?? 3),
            PatternDetection = settings.Bool("pattern_detection_enabled") ?? false,
            CliReadEnabled = settings.Bool("cli_read_enabled") ?? false,
            GBrainEnabled = settings.Bool("gbrain_enabled") ?? false,
            GBrainAvailable = root.Bool("gbrain_available") ?? false,
            WatchBots = watchBots,
        };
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
        if (root.Obj("status") is { } statusObj)
        {
            var decoded = ProactivityStatus.Parse(statusObj);
            // [proactivity-080] Turning it on starts the first chat scan; the answer says so at its top level.
            return root.Bool("first_scan_started") == true ? decoded with { FirstScanStarted = true } : decoded;
        }
        return await StatusAsync(profile, ct);
    }

    /// Posts a check-in in the bot's chat now. A 409 means the chat couldn't take it: `CheckInErrorWords` gives the
    /// plugin's own sentence, without any promise of a retry.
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

    /// [proactivity-080] A failed Check In Now: the plugin's reason without any promise of a retry.
    public static string CheckInErrorWords(Exception error)
    {
        if (error is GatewayException { Code: "http" } http)
        {
            if (http.Body is { Length: > 0 } body && J.Parse(body) is JsonObject parsed)
                return ProactivityBeta.CheckInFailureWords(parsed.Text("detail") ?? parsed.Text("error") ?? parsed.Text("message"));
            if (http.Status == 409) return "The chat is busy right now. Try Check In Now again in a moment.";
            return ProactivityBeta.CheckInFailureWords(null);
        }
        return string.IsNullOrWhiteSpace(error.Message) ? ProactivityBeta.CheckInFailureWords(null) : error.Message;
    }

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
