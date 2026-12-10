using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Capabilities;
using Hermes.Core.Net;
using Hermes.Core.Settings;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

/// Wave 2B unit tests: 7-category Settings reorganization (`e27566897`), Proactivity (Beta) (`b446e2abf`, `6bedd2ea3`),
/// Discord Community Invite (`dcf89ffb1`), and Settings › Models & Auxiliary Models (`517927687`).
public sealed class SettingsReorgAndProactivityTests
{
    private sealed class MemPrefs : IPreferences
    {
        private readonly Dictionary<string, string> _data = [];
        public string? Get(string key) => _data.GetValueOrDefault(key);
        public void Set(string key, string? value) { if (value == null) _data.Remove(key); else _data[key] = value; }
    }

    private sealed class StubHandler(Func<HttpRequestMessage, string?, HttpResponseMessage> respond) : HttpMessageHandler
    {
        public List<(HttpMethod Method, string Path, string Query, string? Body)> Requests { get; } = [];

        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            var body = request.Content == null ? null : await request.Content.ReadAsStringAsync(ct);
            Requests.Add((request.Method, request.RequestUri!.AbsolutePath, request.RequestUri.Query, body));
            return respond(request, body);
        }
    }

    private static HttpResponseMessage JsonResponse(HttpStatusCode status, string json) =>
        new(status) { Content = new StringContent(json, Encoding.UTF8, "application/json") };

    private static GatewaySession MakeSession(StubHandler handler)
    {
        var addr = GatewayAddress.Validated("http://127.0.0.1:9119");
        var account = new StoredAccount(addr.ToString(), "tester");
        return new GatewaySession(addr, account, new MemoryTokenStore(), handler);
    }

    // ---------------------------------------------------------------- 7-Category Layout (`e27566897`)

    [Fact]
    public void SevenMacCategoriesInExactOrderAndNames()
    {
        Assert.Equal(
            [
                SettingsCategory.General,
                SettingsCategory.Appearance,
                SettingsCategory.Chat,
                SettingsCategory.Gateway,
                SettingsCategory.Accounts,
                SettingsCategory.Tools,
                SettingsCategory.About,
            ],
            SettingsCategories.All);
        Assert.Equal(
            ["General", "Appearance", "Chat", "Hermes", "Accounts & Keys", "Bots & Tools", "About"],
            SettingsCategories.All.Select(c => c.Title()));
        Assert.Equal(SettingsCategory.Accounts, SettingsCategories.Parse("accounts"));
        Assert.Equal(SettingsCategory.Tools, SettingsCategories.Parse("tools"));
        // Legacy persisted "sounds" folds cleanly into General.
        Assert.Equal(SettingsCategory.General, SettingsCategories.Parse("sounds"));
        Assert.Null(SettingsCategories.Parse("nonexistent"));
    }

    // ---------------------------------------------------------------- SettingsSearch Routing

    [Theory]
    [InlineData("row:window-transparency", SettingsCategory.Appearance)]
    [InlineData("row:hermes-corners", SettingsCategory.Appearance)]
    [InlineData("row:reply-bubbles", SettingsCategory.Appearance)]
    [InlineData("row:bot-chats-style", SettingsCategory.Appearance)]
    [InlineData("row:desktop-look", SettingsCategory.Appearance)]
    [InlineData("row:session-strip", SettingsCategory.Chat)]
    [InlineData("row:send-while-busy", SettingsCategory.Chat)]
    [InlineData("row:new-chat-asks-project", SettingsCategory.Chat)]
    [InlineData("action:clear-models", SettingsCategory.Chat)]
    [InlineData("proactivity-beta", SettingsCategory.General)]
    [InlineData("row:completion-sound", SettingsCategory.General)]
    [InlineData("row:sound", SettingsCategory.General)]
    [InlineData("row:resume-last-chat", SettingsCategory.General)]
    [InlineData("row:tips", SettingsCategory.General)]
    [InlineData("models", SettingsCategory.Gateway)]
    [InlineData("auxiliary-models", SettingsCategory.Gateway)]
    [InlineData("fallback-models", SettingsCategory.Gateway)]
    [InlineData("action:export", SettingsCategory.Gateway)]
    [InlineData("action:import", SettingsCategory.Gateway)]
    [InlineData("action:reset", SettingsCategory.Gateway)]
    [InlineData("vault", SettingsCategory.Accounts)]
    [InlineData("providers", SettingsCategory.Accounts)]
    [InlineData("keys", SettingsCategory.Accounts)]
    [InlineData("billing", SettingsCategory.Accounts)]
    [InlineData("capabilities", SettingsCategory.Tools)]
    [InlineData("more:profiles", SettingsCategory.Tools)]
    [InlineData("more:messaging", SettingsCategory.Tools)]
    [InlineData("more:webhooks", SettingsCategory.Tools)]
    [InlineData("more:import-sessions", SettingsCategory.Tools)]
    [InlineData("about", SettingsCategory.About)]
    [InlineData("diagnostics", SettingsCategory.About)]
    [InlineData("licenses", SettingsCategory.About)]
    [InlineData("about:detailed-log", SettingsCategory.About)]
    [InlineData("discord", SettingsCategory.About)]
    public void SearchCategoryRoutesTargetsToSevenMacCategories(string target, SettingsCategory expected)
    {
        Assert.Equal(expected, SettingsSearch.Category(target));
    }

    [Fact]
    public void SearchIndexContainsNewEntriesUniqueIdsAndDesktopLookAlias()
    {
        var index = SettingsSearch.Index;
        Assert.Equal(index.Count, index.Select(e => e.Id).Distinct().Count());
        foreach (var e in index)
            Assert.True(SettingsSearch.Category(e.Target) != null, $"Unmapped target for {e.Id}: {e.Target}");

        // "desktop look" remains a search keyword alias for "Hermes Look".
        var desktopHits = SettingsSearch.Results("desktop look", index);
        Assert.Contains(desktopHits, h => h.Target == "row:desktop-look" && h.Label == SettingsWords.HermesLookTitle);

        Assert.Contains(SettingsSearch.Results("window transparency", index), h => h.Target == "row:window-transparency");
        Assert.Contains(SettingsSearch.Results("frosted", index), h => h.Target == "row:window-transparency");
        Assert.Contains(SettingsSearch.Results("hermes corners", index), h => h.Target == "row:hermes-corners");
        Assert.Contains(SettingsSearch.Results("reply bubbles", index), h => h.Target == "row:reply-bubbles");
        Assert.Contains(SettingsSearch.Results("other chats", index), h => h.Target == "row:session-strip");
        Assert.Contains(SettingsSearch.Results("session strip", index), h => h.Target == "row:session-strip");
        Assert.Contains(SettingsSearch.Results("proactivity", index), h => h.Target == "proactivity-beta" && h.Label == ProactivityBeta.PageLabel);
        Assert.Contains(SettingsSearch.Results("open loops", index), h => h.Target == "proactivity-beta");
        foreach (var q in new[] { "morning check-in", "midday check-in", "quiet hours", "open items", "daytime looks", "daily brief", "proactive", "pace", "watch for", "leave alone", "what it may read", "where it tells you", "how it speaks up",
            // [proactivity-080]
            "pause", "pause until tomorrow", "night-before", "heads-up", "speak up", "extra nudges", "active days" })
            Assert.Contains(SettingsSearch.Results(q, index), h => h.Target == "proactivity-beta");
        Assert.Contains(SettingsSearch.Results("auxiliary models", index), h => h.Target == "auxiliary-models");
        Assert.Contains(SettingsSearch.Results("fallback models", index), h => h.Target == "models");
        Assert.Contains(SettingsSearch.Results("discord", index), h => h.Target == "discord");
        Assert.Contains(SettingsSearch.Results("webhooks", index), h => h.Target == "more:webhooks");
        Assert.Contains(SettingsSearch.Results("passwords", index), h => h.Target == "vault");
    }

    // ---------------------------------------------------------------- Proactivity (Beta) (`b446e2abf`, `6bedd2ea3`)

    private const string ProactivityFullJson = """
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
        "enabled": true, "morning_checkin": true, "checkin_time": "07:30", "checkin_days": "weekdays",
        "midday_checkin": true, "midday_time": "12:30", "live_radar_hours": 3, "scout_tools_enabled": false,
        "daily_message_budget": 3, "quiet_start": "21:30", "quiet_end": "07:00"
      }
    }
    """;

    private const string ProactivityLegacyJson = """
    {
      "plugin": "hermes-hq-proactive",
      "version": "0.1.0-beta.1",
      "beta": true,
      "enabled": false,
      "autonomy_mode": "prep",
      "quiet_hours_active": false,
      "budgets": {"offers_used_24h": 0, "offers_limit_24h": 6, "interrupts_used_24h": 0, "interrupts_limit_24h": 2},
      "counts": {"pending_offers": 0, "open_loops": 0, "snoozed_loops": 0, "active_watches": 0},
      "settings": {"enabled": false, "quiet_start": "22:00", "quiet_end": "08:00", "daily_brief_enabled": true, "brief_hour": 9}
    }
    """;

    private static readonly CultureInfo Us = CultureInfo.GetCultureInfo("en-US");

    [Fact]
    public void ProactivityStatusParsesThe070PayloadAndTheFirstBeta()
    {
        Assert.Equal("hermes-hq-proactive", ProactivityBeta.PluginName);
        Assert.Equal("mrcharlesiv/hermes-hq-plugins/hermes-hq-proactive", ProactivityBeta.PluginSource);
        Assert.Equal("/api/plugins/hermes-hq-proactive", ProactivityBeta.Route);

        var s = ProactivityStatus.Parse(ProactivityFullJson);
        Assert.Equal("0.7.0-beta.3", s.Version);
        Assert.False(ProactivityBeta.NeedsUpdate(s));
        Assert.True(s.Enabled);
        Assert.Equal("UTC", s.Timezone);
        Assert.Equal("07:30", s.CheckinTime);
        Assert.Equal("weekdays", s.CheckinDays);
        Assert.True(s.MiddayCheckin);
        Assert.Equal("12:30", s.MiddayTime);
        Assert.Equal(3, s.LiveRadarHours);
        Assert.False(s.ScoutToolsEnabled);
        Assert.Equal(1, s.MessagesUsed24h);
        Assert.Equal(3, s.MessagesLimit24h);
        Assert.Equal(3, s.Waiting);
        Assert.Equal(3, s.OpenLoops);
        Assert.Equal(1, s.SnoozedLoops);
        Assert.Equal(2, s.ActiveWatches);
        Assert.Equal(DateTimeOffset.Parse("2026-11-26T09:00:00Z", CultureInfo.InvariantCulture), s.LastCheckAt);
        Assert.Equal("Looked at 3 chats", s.LastCheckSummary);
        Assert.Equal("on", s.BriefJob);
        Assert.Equal("chat", s.InboxGoesTo);
        Assert.Equal(DateTimeOffset.Parse("2026-11-27T08:00:00Z", CultureInfo.InvariantCulture), s.NextCheckinAt);
        Assert.Equal("morning", s.NextCheckinSlot);
        Assert.False(s.CheckingInNow);
        Assert.Equal("21:30", s.QuietStart);

        var old = ProactivityStatus.Parse(ProactivityLegacyJson);
        Assert.Equal("0.1.0-beta.1", old.Version);
        Assert.False(old.Enabled);
        Assert.True(old.MorningCheckin);
        Assert.Equal("09:00", old.CheckinTime);
        Assert.Equal("daily", old.CheckinDays);
        Assert.Equal(0, old.LiveRadarHours);
        Assert.Equal(6, old.MessagesLimit24h);
        Assert.Null(old.LastCheckAt);
        Assert.Null(old.NextCheckinAt);
        Assert.Equal("", old.BriefJob);

        var empty = ProactivityStatus.Parse("{}");
        Assert.Equal("08:00", empty.CheckinTime);
        Assert.Equal(1, empty.MessagesLimit24h);
        Assert.True(ProactivityStatus.Parse("""{"last_checkin":{"outcome":"running"}}""").CheckingInNow);
    }

    [Fact]
    public void ProactivityWordsReadPlainly()
    {
        Assert.Equal("8:00 AM", ProactivityBeta.ClockWords("08:00", Us));
        Assert.Equal("10:00 PM", ProactivityBeta.ClockWords("22:00", Us));
        Assert.Equal("nonsense", ProactivityBeta.ClockWords("nonsense", Us));
        Assert.Equal(48, ProactivityBeta.HalfHours().Count);
        Assert.Equal(49, ProactivityBeta.HalfHours("08:15").Count);

        var s = ProactivityStatus.Parse(ProactivityFullJson);
        var thursday = DateTimeOffset.Parse("2026-11-26T10:00:00Z", CultureInfo.InvariantCulture);
        Assert.Equal("tomorrow, 8:00 AM", ProactivityBeta.NextCheckinSummary(s, thursday, Us));
        Assert.Equal(new ProactivityHeadline("On · Next check-in tomorrow, 8:00 AM", ProactivityTone.On), ProactivityBeta.Headline(s, thursday, Us));

        var fallback = s with { HasNextCheckinField = false, NextCheckinAt = null };
        Assert.Equal("today, 12:30 PM", ProactivityBeta.NextCheckinSummary(fallback, thursday, Us));
        var friday = DateTimeOffset.Parse("2026-11-27T13:00:00Z", CultureInfo.InvariantCulture);
        Assert.Equal("Monday, 7:30 AM", ProactivityBeta.NextCheckinSummary(fallback, friday, Us));
        Assert.Equal("tomorrow, 7:30 AM", ProactivityBeta.NextCheckinSummary(fallback with { CheckinDays = "daily", MiddayCheckin = false }, friday, Us));
        var none = fallback with { MorningCheckin = false, MiddayCheckin = false };
        Assert.Null(ProactivityBeta.NextCheckinSummary(none, friday, Us));
        Assert.Equal(new ProactivityHeadline("On · No check-in scheduled", ProactivityTone.Warn), ProactivityBeta.Headline(none, friday, Us));

        // Explicit null next_checkin or observe mode never invents a check-in time.
        var observe = ProactivityStatus.Parse("""{"enabled":true,"autonomy_mode":"observe","brief_job":"degraded","next_checkin":null,"settings":{"morning_checkin":true}}""");
        Assert.True(observe.IsObserveOnly);
        Assert.False(ProactivityBeta.ScheduleTrouble(observe));
        Assert.Equal(new ProactivityHeadline("On · Keeping track quietly", ProactivityTone.On), ProactivityBeta.Headline(observe, thursday, Us));
        var explicitNull = ProactivityStatus.Parse("""{"enabled":true,"autonomy_mode":"prep","next_checkin":null,"settings":{"morning_checkin":true}}""");
        Assert.Null(ProactivityBeta.NextCheckinSummary(explicitNull, thursday, Us));
        Assert.Equal(new ProactivityHeadline("On · No check-in scheduled", ProactivityTone.Warn), ProactivityBeta.Headline(explicitNull, thursday, Us));
        // Minutes-only and fractional ISO timestamps parse cleanly.
        Assert.NotNull(ProactivityBeta.Date("2026-11-29T08:00-06:00"));
        Assert.NotNull(ProactivityBeta.Date("2026-11-29T08:00:00.123456+00:00"));
        // [proactivity-080] Nothing in the fallback page goes stale: no version (the listed page has the real one).
        Assert.Equal("", ProactivityBeta.FallbackPage.Version);
        Assert.Equal("Proactivity", ProactivityBeta.FallbackPage.Label);
        Assert.Equal(ProactivityBeta.FeatureSentence, ProactivityBeta.FallbackPage.Description);

        Assert.Equal(new ProactivityHeadline("Quiet until 7:00 AM · Next check-in tomorrow, 8:00 AM", ProactivityTone.Quiet), ProactivityBeta.Headline(s with { QuietHoursActive = true }, thursday, Us));
        Assert.Equal(ProactivityTone.Busy, ProactivityBeta.Headline(s with { LastCheckinOutcome = "running" }, thursday, Us).Tone);
        Assert.Equal(new ProactivityHeadline("Hermes refused the morning timer", ProactivityTone.Warn), ProactivityBeta.Headline(s with { BriefJob = "degraded" }, thursday, Us));
        // A degraded job for a check-in that is off isn't trouble; a Hermes with no scheduler says so.
        Assert.Equal(ProactivityTone.On, ProactivityBeta.Headline(s with { MorningCheckin = false, MiddayJob = "degraded", MiddayCheckin = false }, thursday, Us).Tone);
        Assert.Equal(new ProactivityHeadline("This Hermes can’t run scheduled jobs", ProactivityTone.Warn),
            ProactivityBeta.Headline(s with { MorningCheckin = false, MiddayJob = "unavailable" }, thursday, Us));
        Assert.Equal(new ProactivityHeadline("Off · Nothing is read, noted or sent", ProactivityTone.Off), ProactivityBeta.Headline(s with { Enabled = false }, thursday, Us));

        Assert.Equal("3 open · 1 snoozed", ProactivityBeta.OpenItemsWords(s));
        Assert.Equal("None", ProactivityBeta.OpenItemsWords(ProactivityStatus.Parse("{}")));
        Assert.Equal("Nudges Today", ProactivityBeta.UsageTodayLabel(s));
        Assert.Equal("1 of 3", ProactivityBeta.MessagesTodayWords(s));
        Assert.Equal("Suggestions Today", ProactivityBeta.UsageTodayLabel(s with { InboxToChat = false }));
        Assert.Equal("4 of 6", ProactivityBeta.MessagesTodayWords(s with { InboxToChat = false }));
        Assert.Equal("None", ProactivityBeta.MessagesADayWords(0));
        Assert.Equal("Not yet", ProactivityBeta.LastLookedWords(null));
        Assert.Equal("Just now", ProactivityBeta.LastLookedWords(thursday, thursday.AddSeconds(20)));
        Assert.Equal("5m ago", ProactivityBeta.LastLookedWords(thursday, thursday.AddMinutes(5)));
        Assert.Equal("1h ago", ProactivityBeta.LastLookedWords(thursday, thursday.AddHours(1)));
        Assert.Equal("Yesterday", ProactivityBeta.LastLookedWords(thursday, thursday.AddDays(1)));
        Assert.Equal("3d ago", ProactivityBeta.LastLookedWords(thursday, thursday.AddDays(3)));
        Assert.Equal("Weekdays", ProactivityBeta.DaysWords("weekdays"));
        Assert.Equal("Every 3 hours", ProactivityBeta.LooksWords(3));
        Assert.Equal("Off", ProactivityBeta.LooksWords(0));
    }

    [Fact]
    public void ProactivityOrganizedSettingsAndQuietOverlapMatchApple()
    {
        const string extendedJson = """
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
        """;
        var s = ProactivityStatus.Parse(extendedJson);
        Assert.False(s.MorningAllClear);
        Assert.True(s.ScanRecentChats && s.ScoutToolsEnabled);
        Assert.False(s.WatchAllBots);
        Assert.True(s.FindsGoTo == "ideas" && !s.ChatLookup);
        Assert.True(s.FocusNote == "Invoices and renewals" && s.SkipNote == "Family plans");
        Assert.False(s.InTurnEnabled);
        Assert.True(s.OverdueFirst);

        // Pace detection & application (0.6 has no night-before heads-up, so Pace matches on the other three).
        Assert.Equal(ProactivityPace.Attentive, ProactivityBeta.PaceFor(s));
        s = ProactivityBeta.ApplyPace(s, ProactivityPace.Light);
        Assert.Equal(ProactivityPace.Light, ProactivityBeta.PaceFor(s));
        s = ProactivityBeta.ApplyPace(s, ProactivityPace.Standard);
        Assert.Equal(ProactivityPace.Standard, ProactivityBeta.PaceFor(s));
        s = s with { LiveRadarHours = 4 };
        Assert.Equal(ProactivityPace.Custom, ProactivityBeta.PaceFor(s));

        Assert.Equal("7:30 AM", ProactivityBeta.MorningSummary(s, Us));
        s = s with { MiddayCheckin = true };
        Assert.Equal("10:00 PM – 8:00 AM", ProactivityBeta.QuietHoursSummary(s, Us));
        Assert.Equal("Times use your gateway’s clock (America/Chicago).", ProactivityBeta.ClockZoneNote(s));

        Assert.True(ProactivityBeta.IsInQuietHours("22:00", "22:00", "08:00"));
        Assert.True(ProactivityBeta.IsInQuietHours("07:30", "22:00", "08:00"));
        Assert.False(ProactivityBeta.IsInQuietHours("08:00", "22:00", "08:00"));
        Assert.False(ProactivityBeta.IsInQuietHours("12:30", "22:00", "08:00"));
        Assert.True(ProactivityBeta.IsInQuietHours("03:00", "01:00", "06:00"));
        Assert.False(ProactivityBeta.IsInQuietHours("08:00", "08:00", "08:00"));
        Assert.Equal("The morning check-in still posts at 7:30 AM, inside quiet hours.", ProactivityBeta.QuietOverlapNote(s, Us));
        Assert.Null(ProactivityBeta.QuietOverlapNote(s with { CheckinTime = "08:00" }, Us));
        Assert.Null(ProactivityBeta.QuietOverlapNote(s with { AutonomyMode = "observe" }, Us));

        Assert.Equal("2 of 3 on", ProactivityBeta.SourcesSummary(s, isMainBot: true));
        Assert.Equal("All on", ProactivityBeta.SourcesSummary(s, isMainBot: false));
        Assert.Equal("Your chats, Connected apps", ProactivityBeta.SourcesList(s, isMainBot: true));
        Assert.Equal("In Otto’s Chat", ProactivityBeta.PlaceWords("chat", "Otto"));
        Assert.Equal("Tasks › Ideas", ProactivityBeta.PlaceWords("ideas"));
        Assert.Equal("Only on the Proactivity page", ProactivityBeta.PlaceWords("page"));
        Assert.Equal(["In Otto’s Chat", "Tasks › Ideas", "Only on the Proactivity page"], ProactivityBeta.PlaceChoices("Otto").Select(c => c.Title));
        Assert.Equal("Replies I owe people", ProactivityBeta.AppendStarter("Replies I owe people", ""));
        Assert.Equal("Invoices, Replies I owe people", ProactivityBeta.AppendStarter("Replies I owe people", "Invoices,"));
        Assert.Equal("Invoices", ProactivityBeta.AppendStarter("invoices", "Invoices"));

        // A plugin older than the minimum asks for an update instead of showing settings it may not have.
        var legacy = ProactivityStatus.Parse(ProactivityLegacyJson);
        Assert.True(ProactivityBeta.NeedsUpdate(legacy));
        Assert.False(ProactivityBeta.NeedsUpdate(s));
    }

    [Fact]
    public void ProactivityPaneCopyHasNoOldJargon()
    {
        string[] banned = ["Autonomy Mode", "Tier 0", "In-Turn Next-Step Anticipation", "Open-Loop & Commitment Radar", "Signal-Gated Idle Sweeps",
            "Unified Daily Brief", "Repetition Spotter", "Pending Offers", "Open Loops", "24h Offer Budget", "Run Signal Check Now",
            "Hard safety fence", "calibration",
            // [proactivity-080] Replaced by one name each.
            "Dashboard Only", "Last Looked", "Last looked", "Extra Messages", "Open Proactivity Dashboard", "Sent Today",
            "Daytime Looks", "Messages Today", "Morning check-in days"];
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null && !Directory.Exists(Path.Combine(dir.FullName, "src", "HermesHQ.Windows"))) dir = dir.Parent;
        Assert.NotNull(dir);
        foreach (var file in new[] { "src/HermesHQ.Windows/Features/Settings/ProactivityBetaPane.cs", "src/Hermes.Core/Settings/ProactivityBeta.cs" })
        {
            var text = File.ReadAllText(Path.Combine(dir!.FullName, file));
            foreach (var phrase in banned) Assert.DoesNotContain(phrase, text);
        }
    }

    [Fact]
    public async Task ProactivityApiHandlesStatusUpdateCheckInAnd404NotFound()
    {
        var handler = new StubHandler((req, _) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (req.Method == HttpMethod.Get && path == "/api/plugins/hermes-hq-proactive/status")
            {
                if (req.RequestUri.Query.Contains("profile=missing"))
                    return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Plugin not found"}""");
                return JsonResponse(HttpStatusCode.OK, """{"version":"0.6.0-beta.3","enabled":true,"counts":{"open_loops":2}}""");
            }
            if (req.Method == HttpMethod.Patch && path == "/api/plugins/hermes-hq-proactive/settings")
            {
                return JsonResponse(HttpStatusCode.OK, """{"status":{"version":"0.6.0-beta.3","enabled":true,"settings":{"checkin_time":"06:30"}}}""");
            }
            if (req.Method == HttpMethod.Post && path == "/api/plugins/hermes-hq-proactive/checkin")
            {
                if (req.RequestUri.Query.Contains("profile=wren"))
                    return JsonResponse(HttpStatusCode.Conflict, """{"detail":"wren is busy in another chat."}""");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true,"delivery_id":"d_9","slot":"manual"}""");
            }
            return JsonResponse(HttpStatusCode.InternalServerError, """{"detail":"unexpected"}""");
        });

        using var session = MakeSession(handler);
        var api = new ProactivityBetaApi(session);

        // Default profile omits ?profile=; named profile includes ?profile=otto.
        Assert.Empty(ProactivityBetaApi.ProfileQuery("default"));
        Assert.Equal([new KeyValuePair<string, string>("profile", "otto")], ProactivityBetaApi.ProfileQuery("otto"));

        var st = await api.StatusAsync("default");
        Assert.True(st.Enabled);
        Assert.Equal(2, st.OpenLoops);
        Assert.DoesNotContain("profile=", handler.Requests[^1].Query);

        var updated = await api.UpdateSettingsAsync(new JsonObject { ["checkin_time"] = "06:30" }, "otto");
        Assert.Equal("06:30", updated.CheckinTime);
        Assert.False(updated.FirstScanStarted);
        Assert.Contains("profile=otto", handler.Requests[^1].Query);
        Assert.Contains("\"checkin_time\":\"06:30\"", handler.Requests[^1].Body);

        var checkIn = await api.CheckInAsync("otto");
        Assert.Equal("d_9", checkIn.DeliveryId);
        Assert.Equal(HttpMethod.Post, handler.Requests[^1].Method);
        Assert.Equal("/api/plugins/hermes-hq-proactive/checkin", handler.Requests[^1].Path);
        Assert.Contains("\"slot\":\"manual\"", handler.Requests[^1].Body);

        var busy = await Assert.ThrowsAsync<GatewayException>(() => api.CheckInAsync("wren"));
        Assert.Equal(409, busy.Status);
        Assert.Equal("wren is busy in another chat.", ProactivityBetaApi.ErrorWords(busy));
        Assert.Equal("The chat is busy right now. Try again in a moment.", ProactivityBetaApi.ErrorWords(new GatewayException("http", "409", 409, "")));

        // 404 Plugin not found is classified cleanly as route missing -> NeedsRestart vs NotInstalled.
        var ex = await Assert.ThrowsAsync<GatewayException>(() => api.StatusAsync("missing"));
        Assert.True(ProactivityBetaApi.IsRouteMissing(ex));
        Assert.Equal("Plugin not found", ProactivityBetaApi.ErrorWords(ex));
        Assert.False(ProactivityBetaApi.IsRouteMissing(new GatewayException("http", "500", 500, "boom")));
        Assert.Equal("Hermes answered HTTP 503.", ProactivityBetaApi.ErrorWords(new GatewayException("http", "503", 503, "")));

        var plugin = new PluginInfo(ProactivityBeta.PluginName, ProactivityBeta.PluginName, "0.1.0", "", "git", true, false, [], false, null, null, []);
        Assert.Equal(ProactivityMissingState.NeedsRestart, ProactivityBetaApi.ClassifyMissingRoute([plugin]));
        Assert.Equal(ProactivityMissingState.NotInstalled, ProactivityBetaApi.ClassifyMissingRoute([]));
    }

    // ---------------------------------------------------------------- Discord Community Invite (`dcf89ffb1`)

    [Fact]
    public void CommunityInviteConstantsAndDismissPersistence()
    {
        Assert.Equal("https://discord.gg/KP9cDXD6ET", CommunityInvite.DiscordUrl);
        Assert.Equal("#5865F2", CommunityInvite.BlurpleHex);
        Assert.Equal(0x5865F2u, CommunityInvite.BlurpleRgb);
        Assert.Equal("https://gethermeshq.com", CommunityInvite.WebsiteUrl);
        Assert.Equal("https://github.com/mrcharlesiv/hermes-hq-app", CommunityInvite.GitHubUrl);
        Assert.Equal("hqn.more.discordInvite.closed", CommunityInvite.DismissedKey);
        Assert.Equal("Join the Hermes HQ Discord", CommunityInvite.BannerTitle);
        Assert.Equal("Join the Discord", CommunityInvite.BannerJoinLabel);

        var prefs = new MemPrefs();
        Assert.False(CommunityInvite.IsDismissed(prefs));
        CommunityInvite.Dismiss(prefs);
        Assert.True(CommunityInvite.IsDismissed(prefs));
        Assert.Equal("true", prefs.Get(CommunityInvite.DismissedKey));
        CommunityInvite.Reset(prefs);
        Assert.False(CommunityInvite.IsDismissed(prefs));
    }

    // ---------------------------------------------------------------- Settings › Models & Auxiliary Models (`517927687`)

    [Fact]
    public void FallbackAndAuxiliaryModelsParseAndFormatCleanly()
    {
        var parsedFallbacks = FallbackModel.ParseList(JsonNode.Parse("""[{"provider":"anthropic","model":"claude-sonnet-4-5"},"openai:gpt-5"]"""));
        Assert.Equal(2, parsedFallbacks.Count);
        Assert.Equal(new FallbackModel("anthropic", "claude-sonnet-4-5"), parsedFallbacks[0]);
        Assert.Equal(new FallbackModel("openai", "gpt-5"), parsedFallbacks[1]);

        var roundTrip = FallbackModel.ParseList(FallbackModel.ToJson(parsedFallbacks));
        Assert.Equal(parsedFallbacks, roundTrip);

        Assert.Equal("Compression", AuxiliaryAssignment.Label("compression"));
        Assert.Equal("Connectors", AuxiliaryAssignment.Label("mcp"));
        Assert.Equal("Chat Titles", AuxiliaryAssignment.Label("title_generation"));
        Assert.Equal("Custom Helper", AuxiliaryAssignment.Label("custom_helper"));

        var mainFollow = new AuxiliaryAssignment("vision", "auto", "");
        Assert.True(mainFollow.FollowsMain);
        var customAux = new AuxiliaryAssignment("review", "openai", "gpt-5-mini");
        Assert.False(customAux.FollowsMain);
        Assert.Equal($"{Hermes.Core.Composer.ModelNames.DisplayModelName("gpt-5-mini")} · {Hermes.Core.Composer.ModelNames.PlainProviderName("openai")}",
            ModelSettingsWords.Describe("openai", "gpt-5-mini"));
        Assert.Equal("None", ModelSettingsWords.Describe("openai", ""));
    }

    [Fact]
    public async Task ModelSettingsApiCoversSetModelConfirmAuxiliaryAndMoa()
    {
        var handler = new StubHandler((req, body) =>
        {
            var path = req.RequestUri!.AbsolutePath;
            if (req.Method == HttpMethod.Get && path == "/api/model/info")
                return JsonResponse(HttpStatusCode.OK, """{"provider":"anthropic","model":"claude-opus-4-5"}""");
            if (req.Method == HttpMethod.Get && path == "/api/model/options")
                return JsonResponse(HttpStatusCode.OK, """{"providers":[{"slug":"anthropic","name":"Anthropic","models":["claude-opus-4-5"],"authenticated":true}]}""");
            if (req.Method == HttpMethod.Get && path == "/api/model/auxiliary")
                return JsonResponse(HttpStatusCode.OK, """{"tasks":[{"task":"compression","provider":"openai-codex","model":"gpt-6.1-terra"}]}""");
            if (req.Method == HttpMethod.Post && path == "/api/model/set")
            {
                var parsed = J.Parse(body ?? "");
                if (parsed.Str("model") == "expensive-model" && parsed.Bool("confirm_expensive_model") != true)
                    return JsonResponse(HttpStatusCode.OK, """{"confirm_required":true,"confirm_message":"Costs $50/Mtok."}""");
                return JsonResponse(HttpStatusCode.OK, """{"ok":true}""");
            }
            if (req.Method == HttpMethod.Get && path == "/api/model/moa")
                return JsonResponse(HttpStatusCode.OK, """{"default_preset":"balanced","presets":{"balanced":{"aggregator":{"provider":"anthropic","model":"claude-opus-4-5"},"reference_models":[{"provider":"openai","model":"gpt-5"}],"fanout":"every_n:3"}}}""");
            if (req.Method == HttpMethod.Put && path == "/api/model/moa")
                return JsonResponse(HttpStatusCode.OK, """{"ok":true,"default_preset":"balanced","presets":{"balanced":{"aggregator":{"provider":"anthropic","model":"claude-opus-4-5"},"reference_models":[{"provider":"openai","model":"gpt-5"}]}}}""");
            return JsonResponse(HttpStatusCode.NotFound, """{"detail":"Not Found"}""");
        });

        using var session = MakeSession(handler);
        var api = new ModelSettingsApi(session);

        var info = await api.GetModelInfoAsync();
        Assert.Equal("anthropic", info.Provider);
        Assert.Equal("claude-opus-4-5", info.Model);

        var options = await api.GetModelOptionsAsync();
        var anth = Assert.Single(options);
        Assert.True(anth.IsReady);
        Assert.Contains("explicit_only=1", handler.Requests[^1].Query);

        var aux = await api.GetAuxiliaryModelsAsync();
        var comp = Assert.Single(aux);
        Assert.Equal("compression", comp.Task);
        Assert.Equal("openai-codex", comp.Provider);

        // Expensive model asks for confirmation before saving.
        var confirmEx = await Assert.ThrowsAsync<ModelConfirmRequiredException>(() =>
            api.SetModelAsync("main", "anthropic", "expensive-model"));
        Assert.Equal("Costs $50/Mtok.", confirmEx.Message);
        await api.SetModelAsync("main", "anthropic", "expensive-model", confirmExpensive: true);
        Assert.Contains("\"confirm_expensive_model\":true", handler.Requests[^1].Body);

        // Auxiliary scope sends task field.
        await api.SetModelAsync("auxiliary", "openai", "gpt-5-mini", task: "compression");
        Assert.Contains("\"scope\":\"auxiliary\"", handler.Requests[^1].Body);
        Assert.Contains("\"task\":\"compression\"", handler.Requests[^1].Body);

        // MoA GET/PUT and helpers.
        var moa = await api.GetMoaAsync();
        Assert.True(MixtureRecord.Complete(moa));
        Assert.Equal(["balanced"], MixtureRecord.PresetNames(moa));
        Assert.Equal("balanced", MixtureRecord.DefaultPreset(moa));
        Assert.Contains("every 3 steps", MixtureRecord.AdviceLine(MixtureRecord.Presets(moa).Get("balanced")));
        var saved = await api.SetMoaAsync(MixtureRecord.Mirrored(moa));
        Assert.Equal("balanced", saved.Str("default_preset"));
    }

    [Fact]
    public void ProactivityMainSectionsMatchApple()
    {
        Assert.Equal(["Today", "When It Checks In", "How It Reaches You", "What It Watches"], ProactivityBeta.SectionTitle.All);
        // [proactivity-080] Speak Up is one switch; Put Overdue Items First picks which "on" it is.
        Assert.Equal("observe", ProactivityBeta.SpeakUpMode(on: false, overdueFirst: true));
        Assert.Equal("prep", ProactivityBeta.SpeakUpMode(on: true, overdueFirst: false));
        Assert.Equal("full", ProactivityBeta.SpeakUpMode(on: true, overdueFirst: true));
    }

    // ---------------------------------------------------------------- 0.8.0-beta.1 [proactivity-080] (ProactivityBetaTests.swift)

    private const string Proactivity080Json = """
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
    """;

    private static DateTimeOffset Utc(string text) => DateTimeOffset.Parse(text, CultureInfo.InvariantCulture);

    [Fact]
    public void ProactivityStatusDecodesEvery080Key()
    {
        var s = ProactivityStatus.Parse(Proactivity080Json);
        var now = Utc("2026-11-26T10:00:00Z");
        Assert.Equal("0.8.0-beta.1", s.Version);
        Assert.True(ProactivityBeta.Supports(s, ProactivityBeta.PauseVersion));
        Assert.True(s.EveningLookahead && s.EveningTime == "21:00" && s.EveningJob == "degraded");
        Assert.Equal(Utc("2026-11-27T00:00:00Z"), s.PausedUntil);
        Assert.True(s.IsPaused(now));
        Assert.False(s.IsPaused(Utc("2026-11-27T00:00:01Z")));
        Assert.Equal(Utc("2026-11-27T00:00:00Z"), s.NudgesPausedUntil);
        Assert.True(s.MessagesUsed24h == 1 && s.MessagesLimit24h == 2);
        Assert.Equal(Utc("2026-11-27T00:00:00Z"), s.MessagesResetAt);
        Assert.Equal(new ProactivityMissedCheckin("morning", "2026-11-26", "host_offline"), s.MissedCheckin);
        Assert.Equal(new ProactivityScheduleProblem("evening", "refused", "Hermes refused the night-before timer."), s.ReportedScheduleTrouble);
        Assert.True(s.InboxGoesTo == "ideas" && s.FindsGoTo == "chat" && !s.InboxToChat);
        Assert.False(s.IdleSweepEnabled || s.AllowLlmInSweep);
        Assert.True(s.ScanLookbackHours == 48 && s.MaxContextLoops == 5 && s.StaleWaitingDays == 4);
        Assert.True(s.PatternDetection && s.CliReadEnabled);
        Assert.Equal(["ivy", "wren"], s.WatchBots);
        Assert.False(s.FirstScanStarted);
    }

    /// Today's keys win over the 24-hour ones; a 0.7 payload (24-hour keys only) reads the same fields.
    [Fact]
    public void ProactivityTodaysNudgeCountWinsOverTheRollingOne()
    {
        var both = ProactivityStatus.Parse("""{"budgets": {"messages_used_today": 0, "messages_limit_today": 1, "messages_used_24h": 2, "messages_limit_24h": 3}}""");
        Assert.True(both.MessagesUsed24h == 0 && both.MessagesLimit24h == 1);
        var old = ProactivityStatus.Parse("""{"budgets": {"messages_used_24h": 2, "messages_limit_24h": 3}}""");
        Assert.True(old.MessagesUsed24h == 2 && old.MessagesLimit24h == 3);
    }

    [Fact]
    public void ProactivityOlderPayloadsLeaveThe080FieldsQuiet()
    {
        foreach (var json in new[] { ProactivityFullJson, ProactivityLegacyJson, "{}" })
        {
            var s = ProactivityStatus.Parse(json);
            Assert.False(s.EveningLookahead);
            Assert.True(s.PausedUntil == null && s.NudgesPausedUntil == null && s.MissedCheckin == null);
            Assert.True(s.ReportedScheduleTrouble == null && !s.FirstScanStarted);
            Assert.True(s.WatchBots.Count == 0 && s.ScanLookbackHours == 72 && s.IdleSweepEnabled && !s.CliReadEnabled);
        }
        // A null pause and an empty setting are both "not paused".
        Assert.Null(ProactivityStatus.Parse("""{"paused_until": null, "settings": {"paused_until": ""}}""").PausedUntil);
    }

    [Fact]
    public void ProactivityMinimumVersionAndFeatureVersions()
    {
        var s = ProactivityStatus.Parse("{}");
        Assert.Equal("0.6.0-beta.6", ProactivityBeta.MinimumVersion);
        foreach (var (version, outdated) in new[] { ("0.1.0-beta.1", true), ("0.6.0-beta.5", true), ("0.6.0-beta.6", false), ("0.6.0", false),
                     ("0.7.0-beta.3", false), ("0.8.0-beta.1", false), ("dev", false) })
            Assert.True(ProactivityBeta.NeedsUpdate(s with { Version = version }) == outdated, version);
        s = s with { Version = "0.7.0-beta.3" };
        Assert.True(ProactivityBeta.Supports(s, ProactivityBeta.NightBeforeVersion));
        Assert.False(ProactivityBeta.Supports(s, ProactivityBeta.PauseVersion));
    }

    [Fact]
    public void ProactivityPaceIncludesTheNightBeforeHeadsUp()
    {
        var s = ProactivityStatus.Parse(Proactivity080Json);
        Assert.Equal(ProactivityPace.Standard, ProactivityBeta.PaceFor(s));
        s = ProactivityBeta.ApplyPace(s, ProactivityPace.Light);
        Assert.True(!s.EveningLookahead && s.LiveRadarHours == 0 && !s.MiddayCheckin);
        Assert.Equal(ProactivityPace.Light, ProactivityBeta.PaceFor(s));
        Assert.Equal(ProactivityPace.Custom, ProactivityBeta.PaceFor(s with { EveningLookahead = true }));
        s = ProactivityBeta.ApplyPace(s with { EveningLookahead = true }, ProactivityPace.Attentive);
        Assert.True(s.EveningLookahead && s.MiddayCheckin && s.LiveRadarHours == 2);
        Assert.Equal(ProactivityPace.Attentive, ProactivityBeta.PaceFor(s));
        Assert.False(ProactivityBeta.PaceFields(ProactivityPace.Light)!["evening_lookahead"]!.GetValue<bool>());
        Assert.True(ProactivityBeta.PaceFields(ProactivityPace.Standard)!["evening_lookahead"]!.GetValue<bool>());
        Assert.Null(ProactivityBeta.PaceFields(ProactivityPace.Custom));
        Assert.Equal("A morning check-in only. No heads-ups.", ProactivityBeta.PaceDetail(ProactivityPace.Light));
        Assert.Contains("night-before heads-up", ProactivityBeta.PaceDetail(ProactivityPace.Standard));
    }

    [Fact]
    public void ProactivityQuietClashIncludesTheNightBeforeHeadsUpInOneSentence()
    {
        var s = ProactivityStatus.Parse(Proactivity080Json) with { QuietStart = "20:00", QuietEnd = "08:30" };
        Assert.Equal(new ProactivityQuietClashes(Morning: true, Midday: false, Evening: true), ProactivityBeta.QuietClashes(s));
        // [proactivity-080] What the plugin really does: a check-in in quiet hours still posts at its time; the
        // night-before heads-up is skipped (its quiet_start setting and quiet_clash say the same).
        Assert.Equal("It still posts at 8:00 AM, inside quiet hours.", ProactivityBeta.QuietClashWords(s, "morning", Us));
        Assert.Equal("It’s skipped while quiet hours are on.", ProactivityBeta.QuietClashWords(s, "evening", Us));
        Assert.Equal("The morning check-in still posts at 8:00 AM, inside quiet hours. The night-before heads-up is skipped while quiet hours are on.",
            ProactivityBeta.QuietOverlapNote(s, Us));
        s = s with { MiddayCheckin = true, MiddayTime = "07:00" };
        Assert.Equal("It still posts at 7:00 AM, inside quiet hours.", ProactivityBeta.QuietClashWords(s, "midday", Us));
        Assert.Equal("The morning and midday check-ins still post at their times, inside quiet hours. The night-before heads-up is skipped while quiet hours are on.",
            ProactivityBeta.QuietOverlapNote(s, Us));
        Assert.Equal("The midday check-in still posts at 7:00 AM, inside quiet hours.",
            ProactivityBeta.QuietOverlapNote(s with { MorningCheckin = false, EveningLookahead = false }, Us));
        Assert.DoesNotContain("waits until quiet hours end at", ProactivityBeta.QuietHoursRuleWords);
        Assert.Contains("still posts at its time", ProactivityBeta.QuietHoursRuleWords);
        Assert.False(ProactivityBeta.QuietClashes(s with { FindsGoTo = "page" }).Any);
        Assert.False(ProactivityBeta.QuietClashes(s with { AutonomyMode = "observe" }).Any);
        // A plugin without the night-before heads-up never clashes on it.
        var old = ProactivityStatus.Parse(ProactivityFullJson) with { Version = "0.6.0-beta.7", EveningLookahead = true, EveningTime = "23:00" };
        Assert.False(ProactivityBeta.QuietClashes(old).Evening);
    }

    [Fact]
    public void ProactivityScheduleTroubleCoversEveryTimerAndSaysWhich()
    {
        var s = ProactivityStatus.Parse(ProactivityFullJson) with
        {
            BriefJob = "on", MiddayJob = "on", EveningLookahead = true, EveningJob = "degraded",
        };
        Assert.Equal(new ProactivityScheduleProblem("evening", "refused"), ProactivityBeta.ScheduleProblem(s));
        Assert.Equal(new ProactivityHeadline("Hermes refused the night-before timer", ProactivityTone.Warn), ProactivityBeta.Headline(s, null, Us));
        s = s with { EveningJob = "on", ScoutToolsEnabled = true, RadarJob = "unavailable" };
        Assert.Equal(new ProactivityScheduleProblem("radar", "unsupported"), ProactivityBeta.ScheduleProblem(s));
        Assert.Equal("This Hermes can’t run scheduled jobs", ProactivityBeta.ScheduleTroubleWords(new ProactivityScheduleProblem("radar", "unsupported")));
        Assert.False(ProactivityBeta.ScheduleProblem(s)!.CanRetry);
        Assert.Null(ProactivityBeta.ScheduleProblem(s with { LiveRadarHours = 0 }));
        // The plugin's own report wins, and is ignored while Speak Up is off or it is off.
        s = s with { LiveRadarHours = 0, ReportedScheduleTrouble = new ProactivityScheduleProblem("midday", "refused") };
        Assert.Equal("Hermes refused the midday timer", ProactivityBeta.ScheduleTroubleWords(ProactivityBeta.ScheduleProblem(s)!));
        Assert.Null(ProactivityBeta.ScheduleProblem(s with { AutonomyMode = "observe" }));
        Assert.False(ProactivityBeta.ScheduleTrouble(s with { Enabled = false }));
        foreach (var (job, word) in new[] { ("morning", "morning"), ("midday", "midday"), ("evening", "night-before"), ("radar", "daytime heads-up") })
            Assert.Equal(word, ProactivityBeta.JobWord(job));
        // [proactivity-080] The radar timer has one name everywhere: the plugin's and the web page's "daytime heads-up".
        Assert.Equal("Hermes refused the daytime heads-up timer", ProactivityBeta.ScheduleTroubleWords(new ProactivityScheduleProblem("radar", "refused")));
    }

    [Fact]
    public void ProactivityHeadlineSaysPausedAndHeadsUpsOnlyIsNotAWarning()
    {
        var now = Utc("2026-11-26T10:00:00Z");
        var s = ProactivityStatus.Parse(Proactivity080Json) with { ReportedScheduleTrouble = null, EveningJob = "on" };
        Assert.Equal(new ProactivityHeadline("Paused until tomorrow", ProactivityTone.Quiet), ProactivityBeta.Headline(s, now, Us));
        Assert.Equal("Paused until tomorrow", ProactivityBeta.PausedWords(s, now, Us));
        Assert.Equal("Paused until Monday, 12:00 AM", ProactivityBeta.PausedWords(s with { PausedUntil = Utc("2026-11-30T00:00:00Z") }, now, Us));
        // [proactivity-080] A pause that ends later today (an ISO time set on the gateway) says so, as the web page does.
        Assert.Equal("Paused until today, 6:00 PM", ProactivityBeta.PausedWords(s with { PausedUntil = Utc("2026-11-26T18:00:00Z") }, now, Us));
        Assert.Equal("Paused until tomorrow, 9:00 AM", ProactivityBeta.PausedWords(s with { PausedUntil = Utc("2026-11-27T09:00:00Z") }, now, Us));
        // Heads-ups only: no check-in is coming, and that is what was asked for.
        s = s with { PausedUntil = null, MorningCheckin = false, MiddayCheckin = false, HasNextCheckinField = true, NextCheckinAt = null };
        Assert.True(ProactivityBeta.HeadsUpsOnly(s));
        Assert.Equal(new ProactivityHeadline("On · Heads-ups only", ProactivityTone.On), ProactivityBeta.Headline(s, now, Us));
        Assert.Equal(new ProactivityHeadline("On · No check-in scheduled", ProactivityTone.Warn),
            ProactivityBeta.Headline(s with { EveningLookahead = false, LiveRadarHours = 0 }, now, Us));
    }

    /// [proactivity-080] "Only on the Proactivity page" is a choice, not a fault: the plugin schedules no check-in
    /// (`next_checkin` null, every job off), and the pane says where things go instead of an orange warning.
    [Fact]
    public void ProactivityPageOnlyIsAChoiceNotAWarning()
    {
        var now = Utc("2026-11-26T10:00:00Z");
        var s = ProactivityStatus.Parse(Proactivity080Json) with
        {
            ReportedScheduleTrouble = null, EveningJob = "off", PausedUntil = null, FindsGoTo = "page",
            HasNextCheckinField = true, NextCheckinAt = null,
        };
        Assert.True(ProactivityBeta.PageOnly(s));
        Assert.Equal(new ProactivityHeadline("On · Only on the Proactivity page", ProactivityTone.On), ProactivityBeta.Headline(s, now, Us));
        Assert.Equal("Check-ins, heads-ups and nudges stay on the Proactivity page", ProactivityBeta.SpeakUpSubtitle(s, "Otto"));
        Assert.Equal("On · Only on the Proactivity page", ProactivityBeta.Headline(s with { QuietHoursActive = true }, now, Us).Words);
        // An older plugin still posted check-ins with "page": nothing changes there.
        Assert.False(ProactivityBeta.PageOnly(s with { Version = "0.7.0-beta.3" }));
        Assert.Equal("Check-ins, heads-ups and nudges in Otto’s chat", ProactivityBeta.SpeakUpSubtitle(s with { Version = "0.7.0-beta.3" }, "Otto"));
        Assert.False(ProactivityBeta.PageOnly(s with { FindsGoTo = "chat" }));
        Assert.Equal("Keeping track quietly", ProactivityBeta.SpeakUpSubtitle(s with { AutonomyMode = "observe" }, "Otto"));
    }

    /// [proactivity-080] "Suggestions Today" reads the count since local midnight when the plugin sends it.
    [Fact]
    public void ProactivitySuggestionsTodayPrefersTheCountSinceMidnight()
    {
        var both = ProactivityStatus.Parse("""{"inbox": {"where": "ideas", "to_chat": false}, "budgets": {"offers_used_today": 1, "offers_limit_today": 6, "offers_used_24h": 4, "offers_limit_24h": 6}}""");
        Assert.Equal("Suggestions Today", ProactivityBeta.UsageTodayLabel(both));
        Assert.Equal("1 of 6", ProactivityBeta.MessagesTodayWords(both));
        var old = ProactivityStatus.Parse("""{"inbox": {"where": "ideas", "to_chat": false}, "budgets": {"offers_used_24h": 4, "offers_limit_24h": 6}}""");
        Assert.Equal("4 of 6", ProactivityBeta.MessagesTodayWords(old));
    }

    [Fact]
    public void ProactivitySettingsRootRowValue()
    {
        var now = Utc("2026-11-26T10:00:00Z");
        Assert.Null(ProactivityBeta.RootRowValue(null, now, Us));
        var s = ProactivityStatus.Parse(ProactivityFullJson);
        Assert.Equal("On · Next 8:00 AM", ProactivityBeta.RootRowValue(ProactivityRowSnapshot.From(s), now, Us));
        Assert.Equal("Paused", ProactivityBeta.RootRowValue(ProactivityRowSnapshot.From(s with { AutonomyMode = "observe" }), now, Us));
        var paused = ProactivityRowSnapshot.From(s with { PausedUntil = Utc("2026-11-27T00:00:00Z") });
        Assert.Equal("Paused", ProactivityBeta.RootRowValue(paused, now, Us));
        Assert.Equal("On · Next 8:00 AM", ProactivityBeta.RootRowValue(paused, Utc("2026-11-27T01:00:00Z"), Us));   // the pause is over
        Assert.Equal("On", ProactivityBeta.RootRowValue(paused, Utc("2026-11-27T09:00:00Z"), Us));   // the check-in it knew of has passed too
        Assert.Equal("Off", ProactivityBeta.RootRowValue(ProactivityRowSnapshot.From(s with { Enabled = false }), now, Us));
        // The time is on the gateway's clock, kept with the snapshot.
        var chicago = new ProactivityRowSnapshot(true, false, null, Utc("2026-11-27T14:00:00Z"), "America/Chicago");
        Assert.Equal("On · Next 8:00 AM", ProactivityBeta.RootRowValue(chicago, now, Us));

        // Kept in the app's preferences between launches, per gateway and bot.
        var prefs = new MemPrefs();
        ProactivityRowCache.Store = prefs;
        ProactivityRowCache.Reset();
        try
        {
            Assert.Null(ProactivityRowCache.Value("acct", "otto"));
            ProactivityRowCache.Note(s with { Enabled = false }, "acct", "otto");
            Assert.Equal("Off", ProactivityRowCache.Value("acct", "otto"));
            Assert.Null(ProactivityRowCache.Value("acct", "wren"));
            Assert.NotNull(prefs.Get(ProactivityRowCache.StoreKey));
            ProactivityRowCache.Reset();
            Assert.Equal("Off", ProactivityRowCache.Value("acct", "otto"));
        }
        finally
        {
            ProactivityRowCache.Store = null;
            ProactivityRowCache.Reset();
        }
    }

    [Fact]
    public void ProactivitySpecWordsAreExact()
    {
        Assert.Equal("Proactivity lets your bot keep an eye on what you’ve left open (replies you owe, deadlines, trips) and tell you in its chat. It only reads; it never sends, books or changes anything for you.", ProactivityBeta.FeatureSentence);
        Assert.Equal("It reads this bot’s 1:1 chats, its connected apps (calendar, mail, Slack, Notion) and, on your main bot, your chats with your other bots and their unanswered reports — read-only. It can optionally run read-only command-line tools. What it reads goes only to the model your bot already uses.", ProactivityBeta.Disclosure);
        Assert.Equal("Keeping track quietly. Nothing is posted until you turn Speak Up back on.", ProactivityBeta.SpeakUpOffFooter);
        Assert.Equal("Pause Until Tomorrow", ProactivityBeta.PauseUntilTomorrowTitle);
        Assert.Equal("Paused until tomorrow", ProactivityBeta.PausedUntilTomorrowWords);
        Assert.Equal(("Extra Nudges a Day", "Beyond scheduled check-ins"), (ProactivityBeta.ExtraNudgesTitle, ProactivityBeta.ExtraNudgesSubtitle));
        Assert.Equal(("Nudges Today", "Suggestions Today"), (ProactivityBeta.NudgesTodayLabel, ProactivityBeta.SuggestionsTodayLabel));
        Assert.Equal("Chats Scanned", ProactivityBeta.ChatsScannedLabel);
        Assert.Equal(("Daytime Heads-Ups", "Night-Before Heads-Up"), (ProactivityBeta.DaytimeHeadsUpsTitle, ProactivityBeta.NightBeforeTitle));
        Assert.Equal("Only on the Proactivity page", ProactivityBeta.PageOnlyTitle);
        Assert.Equal(("Open Items & History", "Proactivity"), (ProactivityBeta.OpenItemsHistoryTitle, ProactivityBeta.WebPageLabel));
        Assert.Equal("Proactivity (Beta)", ProactivityBeta.PageLabel);
        Assert.Equal(("Update Open Items", "Nothing is sent"), (ProactivityBeta.UpdateOpenItemsTitle, ProactivityBeta.UpdateOpenItemsSubtitle));
        Assert.Equal(("Active Days", "Read Mail and Calendar Directly"), (ProactivityBeta.ActiveDaysTitle, ProactivityBeta.ReadMailCalendarTitle));
        Assert.Equal(("Hidden · Fewer like this", "Undo"), (ProactivityBeta.HiddenWords, ProactivityBeta.UndoTitle));
        Assert.Equal(("Check-in started", "Open Chat"), (ProactivityBeta.CheckInStartedWords, ProactivityBeta.OpenChatTitle));
        Assert.Equal(("Put Overdue Items First", "Speak Up"), (ProactivityBeta.OverdueFirstTitle, ProactivityBeta.SpeakUpTitle));
        var at = Utc("2026-11-26T09:00:00Z");
        Assert.Equal("No chats scanned yet", ProactivityBeta.ChatsScannedWords(null));
        Assert.Equal("Chats scanned just now", ProactivityBeta.ChatsScannedWords(at, at.AddSeconds(10)));
        Assert.Equal("Chats scanned 5m ago", ProactivityBeta.ChatsScannedWords(at, at.AddMinutes(5)));
        Assert.Equal("Chats scanned yesterday", ProactivityBeta.ChatsScannedWords(at, at.AddDays(1)));
        Assert.Equal(("1 day", "3 days"), (ProactivityBeta.LookbackWords(24), ProactivityBeta.LookbackWords(72)));
        Assert.Equal(("1 week", "36 hours"), (ProactivityBeta.LookbackWords(168), ProactivityBeta.LookbackWords(36)));
        Assert.Equal([24, 36, 48, 72, 168, 336], ProactivityBeta.LookbackChoices(36));
    }

    [Fact]
    public void ProactivityTurnOnSaysTheFirstCheckinAndTheFirstScan()
    {
        var now = Utc("2026-11-26T10:00:00Z");
        var s = ProactivityStatus.Parse(ProactivityFullJson);
        Assert.Equal("First check-in tomorrow at 8:00 AM.", ProactivityBeta.FirstCheckinWords(s, now, Us));
        Assert.Equal("First check-in tomorrow at 8:00 AM.", ProactivityBeta.TurnedOnWords(s, "Otto", now, Us));
        Assert.Equal("First check-in tomorrow at 8:00 AM. It’s reading your recent chats now. Nothing is sent.",
            ProactivityBeta.TurnedOnWords(s with { FirstScanStarted = true }, "Otto", now, Us));
        var none = s with { FirstScanStarted = true, NextCheckinAt = null };
        Assert.Null(ProactivityBeta.FirstCheckinWords(none, now, Us));
        Assert.StartsWith("On for Otto.", ProactivityBeta.TurnedOnWords(none, "Otto", now, Us));
        Assert.Equal("today at 1:00 PM", ProactivityBeta.DayAtTime(Utc("2026-11-26T13:00:00Z"), now, TimeZoneInfo.Utc, Us));
    }

    [Fact]
    public async Task ProactivityPatchAnswerCarriesFirstScanStarted()
    {
        var handler = new StubHandler((_, _) => JsonResponse(HttpStatusCode.OK,
            """{"ok": true, "first_scan_started": true, "status": {"version": "0.8.0-beta.1", "enabled": true}}"""));
        using var session = MakeSession(handler);
        var s = await new ProactivityBetaApi(session).UpdateSettingsAsync(new JsonObject { ["enabled"] = true });
        Assert.True(s.Enabled && s.FirstScanStarted);
    }

    [Fact]
    public void ProactivityManualCheckInFailureNeverPromisesARetry()
    {
        static GatewayException Http(int status, string? detail) =>
            new("http", status.ToString(CultureInfo.InvariantCulture), status,
                detail == null ? "" : new JsonObject { ["detail"] = detail }.ToJsonString());
        Assert.Equal("You were talking to the bot. Try Check In Now again in a moment.",
            ProactivityBetaApi.CheckInErrorWords(Http(409, "You were talking to the bot, so it will bring this up at the next check.")));
        Assert.Equal("Hermes did not take the message. Try Check In Now again in a moment.",
            ProactivityBetaApi.CheckInErrorWords(Http(409, "Hermes did not take the message, so it will be tried again at the next check.")));
        Assert.Equal("Couldn’t start a check-in. Try Check In Now again in a moment.",
            ProactivityBetaApi.CheckInErrorWords(Http(409, "Could not start check-in (shared_chat).")));
        Assert.Equal("This Hermes cannot post to the bot's chat.", ProactivityBetaApi.CheckInErrorWords(Http(409, "This Hermes cannot post to the bot's chat.")));
        Assert.Equal("The chat is busy right now. Try Check In Now again in a moment.", ProactivityBetaApi.CheckInErrorWords(Http(409, null)));
        Assert.DoesNotContain("next check", ProactivityBetaApi.CheckInErrorWords(Http(500, null)));
    }

    [Fact]
    public void ProactivityMissedCheckinAndDeliveryNoteWords()
    {
        Assert.Equal("The morning check-in didn’t run because Hermes was offline.",
            ProactivityBeta.MissedCheckinWords(new ProactivityMissedCheckin("morning", "2026-11-26", "host_offline")));
        Assert.Equal("The midday check-in didn’t run because Hermes refused its timer.",
            ProactivityBeta.MissedCheckinWords(new ProactivityMissedCheckin("midday", "", "schedule_refused")));
        Assert.Equal("The night-before heads-up didn’t run.", ProactivityBeta.MissedCheckinWords(new ProactivityMissedCheckin("evening", "", "other")));
        var s = ProactivityStatus.Parse(Proactivity080Json);
        Assert.Equal("No chat delivery here, so finds go to Tasks › Ideas.", ProactivityBeta.DeliveryNote(s));
        Assert.Null(ProactivityBeta.DeliveryNote(s with { FindsGoTo = "ideas" }));   // the real place is the pick
        Assert.Null(ProactivityBeta.DeliveryNote(ProactivityStatus.Parse(ProactivityFullJson)));
    }

    /// Search lands on a subpage, and every subpage id routes to General and names a subpage the pane opens.
    [Fact]
    public void ProactivitySettingsSearchOpensSubpages()
    {
        var index = SettingsSearch.Index;
        (string Query, string Page)[] expected =
        [
            ("put overdue items first", "advanced"), ("hourly chat check", "advanced"), ("teammate bots", "advanced"),
            ("read mail and calendar directly", "advanced"), ("open items per message", "advanced"),
            ("history", "history"), ("proactivity dashboard", "history"), ("open items", "history"),
            ("quiet hours", "quiet-hours"), ("only on the proactivity page", "delivery"), ("leave alone", "guidance"),
            ("connected apps", "sources"), ("quiet morning", "morning"),
        ];
        foreach (var (query, page) in expected)
            Assert.Contains(SettingsSearch.Results(query, index), h => h.Target == $"proactivity-beta:{page}" && h.Context == ProactivityBeta.PageLabel);
        foreach (var entry in index.Where(e => e.Target.StartsWith(ProactivityBeta.SubpagePrefix, StringComparison.Ordinal)))
        {
            Assert.NotNull(ProactivityBeta.SubpageFrom(entry.Target));
            Assert.Equal(SettingsCategory.General, SettingsSearch.Category(entry.Target));
        }
        Assert.Equal(ProactivityBeta.Subpages.Count, index.Count(e => e.Target.StartsWith(ProactivityBeta.SubpagePrefix, StringComparison.Ordinal)));
        Assert.Null(ProactivityBeta.SubpageFrom("proactivity-beta"));
        Assert.Null(ProactivityBeta.SubpageFrom("proactivity-beta:nope"));
    }

    [Fact]
    public void ProactivityGBrainSourceDecodesAndSummarizes()
    {
        var off = ProactivityStatus.Parse("""{"version":"0.8.0-beta.3","gbrain_available":true,"settings":{"scan_recent_chats":true,"scout_tools_enabled":true,"watch_all_bots":true,"gbrain_enabled":false}}""");
        Assert.True(ProactivityBeta.Supports(off, ProactivityBeta.GBrainVersion));
        Assert.True(off.GBrainAvailable);
        Assert.False(off.GBrainEnabled);
        Assert.Equal("3 of 4 on", ProactivityBeta.SourcesSummary(off, isMainBot: true));
        Assert.Equal("Your chats, Connected apps, Other bots", ProactivityBeta.SourcesList(off, isMainBot: true));

        var on = ProactivityStatus.Parse("""{"version":"0.8.0-beta.3","gbrain_available":true,"settings":{"scan_recent_chats":true,"scout_tools_enabled":true,"watch_all_bots":true,"gbrain_enabled":true}}""");
        Assert.Equal("All on", ProactivityBeta.SourcesSummary(on, isMainBot: true));
        Assert.Equal("Your chats, Connected apps, Other bots, GBrain", ProactivityBeta.SourcesList(on, isMainBot: true));

        var older = ProactivityStatus.Parse("""{"version":"0.8.0-beta.2","settings":{"scan_recent_chats":true,"scout_tools_enabled":true,"watch_all_bots":true}}""");
        Assert.False(ProactivityBeta.Supports(older, ProactivityBeta.GBrainVersion));
        Assert.Equal("All on", ProactivityBeta.SourcesSummary(older, isMainBot: true));
    }
}
