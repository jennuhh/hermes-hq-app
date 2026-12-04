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
        foreach (var q in new[] { "morning check-in", "midday check-in", "quiet hours", "open items", "daytime looks", "daily brief", "proactive", "pace", "watch for", "leave alone", "what it may read", "where it tells you", "how it speaks up" })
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
      "version": "0.6.0-beta.3",
      "beta": true,
      "enabled": true,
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
    public void ProactivityStatusParsesThe060PayloadAndTheFirstBeta()
    {
        Assert.Equal("hermes-hq-proactive", ProactivityBeta.PluginName);
        Assert.Equal("mrcharlesiv/hermes-hq-plugins/hermes-hq-proactive", ProactivityBeta.PluginSource);
        Assert.Equal("/api/plugins/hermes-hq-proactive", ProactivityBeta.Route);
        Assert.Equal("0.6.0-beta.3", ProactivityBeta.FallbackVersion);

        var s = ProactivityStatus.Parse(ProactivityFullJson);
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
        Assert.Equal(new ProactivityHeadline("On · Keeping track only", ProactivityTone.On), ProactivityBeta.Headline(observe, thursday, Us));
        var explicitNull = ProactivityStatus.Parse("""{"enabled":true,"autonomy_mode":"prep","next_checkin":null,"settings":{"morning_checkin":true}}""");
        Assert.Null(ProactivityBeta.NextCheckinSummary(explicitNull, thursday, Us));
        Assert.Equal(new ProactivityHeadline("On · No check-in scheduled", ProactivityTone.Warn), ProactivityBeta.Headline(explicitNull, thursday, Us));
        // Minutes-only and fractional ISO timestamps parse cleanly.
        Assert.NotNull(ProactivityBeta.Date("2026-11-29T08:00-06:00"));
        Assert.NotNull(ProactivityBeta.Date("2026-11-29T08:00:00.123456+00:00"));
        Assert.Equal("0.6.0-beta.3", ProactivityBeta.FallbackPage.Version);

        Assert.Equal(new ProactivityHeadline("Quiet until 7:00 AM · Next check-in tomorrow, 8:00 AM", ProactivityTone.Quiet), ProactivityBeta.Headline(s with { QuietHoursActive = true }, thursday, Us));
        Assert.Equal(ProactivityTone.Busy, ProactivityBeta.Headline(s with { LastCheckinOutcome = "running" }, thursday, Us).Tone);
        Assert.Equal(new ProactivityHeadline("Check-in couldn’t be scheduled", ProactivityTone.Warn), ProactivityBeta.Headline(s with { BriefJob = "degraded" }, thursday, Us));
        Assert.Equal(new ProactivityHeadline("Off · Nothing is read, noted or sent", ProactivityTone.Off), ProactivityBeta.Headline(s with { Enabled = false }, thursday, Us));

        Assert.Equal("3 waiting · 3 open", ProactivityBeta.BridgeSummary(s));
        Assert.Equal("Overview & settings", ProactivityBeta.BridgeSummary(null));
        Assert.Equal("Overview & settings", ProactivityBeta.BridgeSummary(ProactivityStatus.Parse(ProactivityLegacyJson)));
        Assert.Equal("3 open · 1 snoozed", ProactivityBeta.OpenItemsWords(s));
        Assert.Equal("None", ProactivityBeta.OpenItemsWords(ProactivityStatus.Parse("{}")));
        Assert.Equal("Messages Today", ProactivityBeta.UsageTodayLabel(s));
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
        Assert.True(s.HasMorningAllClear && !s.MorningAllClear);
        Assert.True(s.HasSourcesSettings && s.ScanRecentChats && s.ScoutToolsEnabled);
        Assert.True(s.HasWatchAllBots && !s.WatchAllBots);
        Assert.True(s.HasFindsGoTo && s.FindsGoTo == "ideas" && !s.ChatLookup);
        Assert.True(s.HasGuidanceNotes && s.FocusNote == "Invoices and renewals" && s.SkipNote == "Family plans");
        Assert.True(s.HasInTurnEnabled && !s.InTurnEnabled);

        Assert.Equal(ProactivityPace.Attentive, ProactivityBeta.PaceFor(s));
        s = ProactivityBeta.ApplyPace(s, ProactivityPace.Light);
        Assert.Equal(ProactivityPace.Light, ProactivityBeta.PaceFor(s));
        s = ProactivityBeta.ApplyPace(s, ProactivityPace.Standard);
        Assert.Equal(ProactivityPace.Standard, ProactivityBeta.PaceFor(s));
        s = s with { LiveRadarHours = 4 };
        Assert.Equal(ProactivityPace.Custom, ProactivityBeta.PaceFor(s));

        Assert.Equal("7:30 AM · Weekdays", ProactivityBeta.MorningSummary(s, Us));
        Assert.Equal("Off", ProactivityBeta.MiddaySummary(s, Us));
        s = s with { MiddayCheckin = true };
        Assert.Equal("12:30 PM · Weekdays", ProactivityBeta.MiddaySummary(s, Us));
        Assert.Equal("10:00 PM – 8:00 AM", ProactivityBeta.QuietHoursSummary(s, Us));
        Assert.Equal("Times use your gateway’s clock (America/Chicago).", ProactivityBeta.ClockZoneNote(s));

        Assert.True(ProactivityBeta.IsInQuietHours("22:00", "22:00", "08:00"));
        Assert.True(ProactivityBeta.IsInQuietHours("07:30", "22:00", "08:00"));
        Assert.False(ProactivityBeta.IsInQuietHours("08:00", "22:00", "08:00"));
        Assert.False(ProactivityBeta.IsInQuietHours("12:30", "22:00", "08:00"));
        Assert.True(ProactivityBeta.IsInQuietHours("03:00", "01:00", "06:00"));
        Assert.False(ProactivityBeta.IsInQuietHours("08:00", "08:00", "08:00"));
        Assert.Contains("7:30 AM", ProactivityBeta.QuietOverlapNote(s, Us));
        Assert.Null(ProactivityBeta.QuietOverlapNote(s with { CheckinTime = "08:00" }, Us));
        Assert.Null(ProactivityBeta.QuietOverlapNote(s with { AutonomyMode = "observe" }, Us));

        Assert.Equal("2 of 3 on", ProactivityBeta.SourcesSummary(s, isMainBot: true));
        Assert.Equal("All on", ProactivityBeta.SourcesSummary(s, isMainBot: false));
        Assert.Equal("Your chats, Connected apps", ProactivityBeta.SourcesList(s, isMainBot: true));
        Assert.Equal("In Otto’s Chat", ProactivityBeta.PlaceWords("chat", "Otto"));
        Assert.Equal("Tasks › Ideas", ProactivityBeta.PlaceWords("ideas"));
        Assert.Equal("Dashboard Only", ProactivityBeta.PlaceWords("page"));
        Assert.Equal("Both set", ProactivityBeta.GuidanceSummary(s));
        Assert.Equal("Replies I owe people", ProactivityBeta.AppendStarter("Replies I owe people", ""));
        Assert.Equal("Invoices, Replies I owe people", ProactivityBeta.AppendStarter("Replies I owe people", "Invoices,"));
        Assert.Equal("Invoices", ProactivityBeta.AppendStarter("invoices", "Invoices"));
        Assert.Equal("Keep Track Only", ProactivityBeta.ModeWords("observe"));
        Assert.Equal("Check In & Speak Up", ProactivityBeta.ModeWords("prep"));
        Assert.Equal("Speak Up, Urgent First", ProactivityBeta.ModeWords("full"));

        var legacy = ProactivityStatus.Parse(ProactivityLegacyJson);
        Assert.False(legacy.HasMorningAllClear || legacy.HasSourcesSettings || legacy.HasWatchAllBots || legacy.HasFindsGoTo || legacy.HasGuidanceNotes);
    }

    [Fact]
    public void ProactivityPaneCopyHasNoOldJargon()
    {
        string[] banned = ["Autonomy Mode", "Tier 0", "In-Turn Next-Step Anticipation", "Open-Loop & Commitment Radar", "Signal-Gated Idle Sweeps",
            "Unified Daily Brief", "Repetition Spotter", "Pending Offers", "Open Loops", "24h Offer Budget", "Run Signal Check Now",
            "Hard safety fence", "calibration"];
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
        Assert.Equal("Track Only", ProactivityBeta.ModeShortWords("observe"));
        Assert.Equal("Speak Up", ProactivityBeta.ModeShortWords("PREP"));
        Assert.Equal("Urgent First", ProactivityBeta.ModeShortWords("full"));
        Assert.Equal("Speak Up", ProactivityBeta.ModeShortWords(""));
    }
}
