using Hermes.Core.Briefs;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;
using Xunit;

namespace Hermes.Core.Tests;

public class BriefsTests
{
    private sealed class MemoryPreferences : IPreferences
    {
        private readonly Dictionary<string, string> _values = new(StringComparer.Ordinal);
        public string? Get(string key) => _values.TryGetValue(key, out var v) ? v : null;
        public void Set(string key, string? value)
        {
            if (value == null) _values.Remove(key);
            else _values[key] = value;
        }
    }

    private static ChatMessage UserMsg(string id, string text, DateTimeOffset? at = null, long? rowId = null) =>
        new(id, Role.User, [new TextPart(text)], at, rowId);

    private static ChatMessage AssistantMsg(string id, string text, DateTimeOffset? at = null, long? rowId = null) =>
        new(id, Role.Assistant, [new TextPart(text)], at, rowId);

    private static ChatMessage SystemMsg(string id, string text, DateTimeOffset? at = null, string? job = null, PluginCard? card = null) =>
        new(id, Role.System, [new TextPart(text)], at) { Job = job, PluginCard = card };

    [Fact]
    public void ParserExtractsJobNameAndStripsMarkerHeader()
    {
        var raw = """
            [Cronjob "Echo" output — scheduled job, not the user. Review it, act on anything
            that needs action, and summarize for the chat.]

            All services healthy. 0 alerts.
            """;

        var parsed = BriefParser.TryParse(raw);
        Assert.NotNull(parsed);
        Assert.Equal("Echo", parsed!.JobName);
        Assert.Equal("All services healthy. 0 alerts.", parsed.Body);
    }

    [Fact]
    public void ParserMatchesFailureNoticesWithoutHardcodingSentences()
    {
        var raw = "[Cronjob \"Backup Sync\" failed — exit code 1]\nConnection timed out.";
        var parsed = BriefParser.TryParse(raw);
        Assert.NotNull(parsed);
        Assert.Equal("Backup Sync", parsed!.JobName);
        Assert.Equal("Connection timed out.", parsed.Body);
    }

    [Fact]
    public void ParserIgnoresRegularUserMessages()
    {
        Assert.Null(BriefParser.TryParse("Can you check my cronjobs?"));
        Assert.Null(BriefParser.TryParse("[Cronjob without quotes] hello"));
        Assert.Null(BriefParser.TryParse(""));
    }

    [Fact]
    public void WhitelistKeepsProactivityInMainChatAndRoutesOtherJobs()
    {
        var t0 = new DateTimeOffset(2026, 12, 6, 9, 0, 0, TimeSpan.Zero);
        var messages = new List<ChatMessage>
        {
            UserMsg("m1", "Good morning", t0),
            AssistantMsg("m2", "Morning!", t0.AddSeconds(2)),
            UserMsg("m3", "[Cronjob \"Echo\" output — scheduled job]\nHeartbeat OK at 09:00", t0.AddMinutes(5), rowId: 10),
            UserMsg("m4", "[Cronjob \"Proactivity\" output — scheduled job]\nDaily check-in", t0.AddMinutes(10), rowId: 11),
            AssistantMsg("m5", "Here is your task deck.", t0.AddMinutes(10).AddSeconds(2), rowId: 12),
            SystemMsg("m6", "Task deck", t0.AddMinutes(10).AddSeconds(3), card: new PluginCard("proactivity", "deck-1", "Task deck")),
        };

        var proj = TranscriptFilter.Project(messages, "otto|s1", presenceMode: false, revealSystemTurns: false);

        // Echo is routed to Briefs and NEVER appears in main chat.
        Assert.Single(proj.RoutedBriefs);
        Assert.Equal("Echo", proj.RoutedBriefs[0].Brief.JobName);
        Assert.DoesNotContain(proj.VisibleMessages, m => m.Id == "m3");

        // Proactivity and its task-deck card stay in main chat.
        Assert.Contains(proj.VisibleMessages, m => m.Id == "m4");
        Assert.Contains(proj.VisibleMessages, m => m.Id == "m5");
        Assert.Contains(proj.VisibleMessages, m => m.Id == "m6");
    }

    [Fact]
    public void DigestCollapsesConsecutiveQuietDeliveries()
    {
        var t0 = new DateTimeOffset(2026, 12, 6, 9, 0, 0, TimeSpan.Zero);
        var entries = new List<BriefEntry>
        {
            new("e5", "Echo", "Alert: disk usage reached 94% on volume 2", t0.AddMinutes(60), "otto", "s1", Sequence: 5),
            new("e4", "Echo", "Heartbeat nominal — 08:45, 0 alerts", t0.AddMinutes(45), "otto", "s1", Sequence: 4),
            new("e3", "Echo", "Heartbeat nominal — 08:30, 0 alerts", t0.AddMinutes(30), "otto", "s1", Sequence: 3),
            new("e2", "Echo", "Heartbeat nominal — 08:15, 0 alerts", t0.AddMinutes(15), "otto", "s1", Sequence: 2),
            new("e1", "Echo", "Restarted worker pool after timeout", t0, "otto", "s1", Sequence: 1),
        };

        var rows = BriefDigest.Collapse("Echo", entries);
        Assert.Equal(3, rows.Count);
        Assert.IsType<BriefSingleRow>(rows[0]);
        var digest = Assert.IsType<BriefDigestRow>(rows[1]);
        Assert.Equal("Echo · 3 ticks · quiet", digest.Summary);
        Assert.Equal(3, digest.Entries.Count);
        Assert.IsType<BriefSingleRow>(rows[2]);
    }

    [Fact]
    public void StoreGroupsNewestFirstTracksPerJobUnreadAndPersists()
    {
        var tmp = Path.Combine(Path.GetTempPath(), $"briefs-test-{Guid.NewGuid():N}.json");
        try
        {
            var t0 = new DateTimeOffset(2026, 12, 6, 8, 0, 0, TimeSpan.Zero);
            var store = new BriefsStore(tmp);

            var batch1 = new[]
            {
                (UserMsg("m1", "[Cronjob \"Echo\" output — job]\nQuiet tick 1", t0, rowId: 1), new ParsedBrief("Echo", "Quiet tick 1")),
                (UserMsg("m2", "[Cronjob \"Digest\" output — job]\n3 items", t0.AddMinutes(10), rowId: 2), new ParsedBrief("Digest", "3 items")),
            };
            Assert.Equal(2, store.Ingest("otto", "s1", batch1));
            // Re-ingesting the same messages does not duplicate.
            Assert.Equal(0, store.Ingest("otto", "s1", batch1));

            var groups = store.Groups();
            Assert.Equal(["Digest", "Echo"], groups.Select(g => g.JobName));
            Assert.Equal(1, groups[0].UnreadCount);
            Assert.Equal(1, groups[1].UnreadCount);
            Assert.Equal(2, store.TotalUnreadCount);

            store.MarkJobRead("Digest");
            Assert.Equal(1, store.TotalUnreadCount);
            Assert.Equal(0, store.Groups().First(g => g.JobName == "Digest").UnreadCount);
            Assert.Equal(1, store.Groups().First(g => g.JobName == "Echo").UnreadCount);

            // Reload from disk and verify unread state + entries survived.
            var reloaded = new BriefsStore(tmp);
            Assert.Equal(2, reloaded.Count);
            Assert.Equal(1, reloaded.TotalUnreadCount);
            Assert.Equal(0, reloaded.Groups().First(g => g.JobName == "Digest").UnreadCount);
            Assert.Equal(1, reloaded.Groups().First(g => g.JobName == "Echo").UnreadCount);

            // New entry for Digest lights up Digest's badge again.
            reloaded.Ingest("otto", "s1",
            [
                (UserMsg("m3", "[Cronjob \"Digest\" output — job]\n4 items", t0.AddMinutes(20), rowId: 3), new ParsedBrief("Digest", "4 items")),
            ]);
            Assert.Equal(1, reloaded.Groups().First(g => g.JobName == "Digest").UnreadCount);
            Assert.Equal(2, reloaded.TotalUnreadCount);
        }
        finally
        {
            if (File.Exists(tmp)) File.Delete(tmp);
        }
    }

    [Fact]
    public void PresenceModeCollapsesSystemTurnsWithoutLosingOrDuplicatingMessages()
    {
        var t0 = new DateTimeOffset(2026, 12, 6, 10, 0, 0, TimeSpan.Zero);
        var raw = new List<ChatMessage>
        {
            UserMsg("u1", "Hello", t0),
            AssistantMsg("a1", "Hi!", t0.AddSeconds(1)),
            UserMsg("c1", "[Cronjob \"Echo\" output — scheduled]\nQuiet", t0.AddMinutes(1), rowId: 20),
            AssistantMsg("a2", "Echo was quiet.", t0.AddMinutes(1).AddSeconds(2), rowId: 21),
            SystemMsg("s1", "Scheduled check", t0.AddMinutes(2), job: "Scheduled check"),
            UserMsg("u2", "What next?", t0.AddMinutes(3)),
            AssistantMsg("a3", "Let's ship it.", t0.AddMinutes(3).AddSeconds(1)),
        };

        // Presence Mode OFF: c1 routed to Briefs, everything else visible.
        var off1 = TranscriptFilter.Project(raw, "otto|s1", presenceMode: false, revealSystemTurns: false);
        Assert.Equal(["u1", "a1", "a2", "s1", "u2", "a3"], off1.VisibleMessages.Select(m => m.Id));

        // Presence Mode ON (collapsed): a2 and s1 collapse behind a single divider row.
        var onCollapsed = TranscriptFilter.Project(raw, "otto|s1", presenceMode: true, revealSystemTurns: false);
        Assert.Equal(["u1", "a1", PresenceMode.DividerMessageId, "u2", "a3"], onCollapsed.VisibleMessages.Select(m => m.Id));
        var divider = Assert.IsType<SystemTurnsDividerPart>(Assert.Single(onCollapsed.VisibleMessages[2].Parts));
        Assert.Equal("2 system turns hidden · show", divider.Label);

        // Presence Mode ON (expanded): divider stays once, hidden turns appear inline in original order.
        var onExpanded = TranscriptFilter.Project(raw, "otto|s1", presenceMode: true, revealSystemTurns: true);
        Assert.Equal(["u1", "a1", PresenceMode.DividerMessageId, "a2", "s1", "u2", "a3"], onExpanded.VisibleMessages.Select(m => m.Id));
        var expandedDivider = Assert.IsType<SystemTurnsDividerPart>(Assert.Single(onExpanded.VisibleMessages[2].Parts));
        Assert.Equal("2 system turns shown · hide", expandedDivider.Label);

        // Toggling Presence Mode back OFF restores the exact original visible list with no loss or duplicates.
        var off2 = TranscriptFilter.Project(raw, "otto|s1", presenceMode: false, revealSystemTurns: false);
        Assert.Equal(off1.VisibleMessages.Select(m => m.Id), off2.VisibleMessages.Select(m => m.Id));
    }

    [Fact]
    public void PresenceModePersistsToPreferencesStore()
    {
        var prev = PresenceMode.Store;
        try
        {
            var prefs = new MemoryPreferences();
            PresenceMode.Store = prefs;
            Assert.False(PresenceMode.IsEnabled);

            PresenceMode.IsEnabled = true;
            Assert.True(PresenceMode.IsEnabled);
            Assert.Equal("true", prefs.Get(PresenceMode.PreferenceKey));

            PresenceMode.IsEnabled = false;
            Assert.False(PresenceMode.IsEnabled);
            Assert.Null(prefs.Get(PresenceMode.PreferenceKey));
        }
        finally
        {
            PresenceMode.Store = prev;
        }
    }

    [Fact]
    public void BriefsPageIsRegisteredAndBindable()
    {
        var root = AppContext.BaseDirectory;
        for (var dir = new DirectoryInfo(root); dir != null; dir = dir.Parent)
            if (File.Exists(Path.Combine(dir.FullName, "windows", "HermesHQ.sln"))) { root = dir.FullName; break; }

        var app = Path.Combine(root, "windows", "src", "HermesHQ.Windows");
        var registry = File.ReadAllText(Path.Combine(app, "Shell", "FeatureRegistry.cs"));
        var line = "Features.Briefs.BriefsFeature.Register();";
        Assert.True(registry.IndexOf(line, StringComparison.Ordinal) is var at && at > 0 && at < registry.IndexOf("ProofWalks.Register()", StringComparison.Ordinal));

        var feature = File.ReadAllText(Path.Combine(app, "Features", "Briefs", "BriefsFeature.cs"));
        Assert.Contains("Places.Register(\"briefs\", typeof(BriefsPage));", feature);

        var page = File.ReadAllText(Path.Combine(app, "Features", "Briefs", "BriefsPage.cs"));
        Assert.Contains("[Microsoft.UI.Xaml.Data.Bindable]\npublic sealed partial class BriefsPage : Page", page.Replace("\r\n", "\n"));
    }

    [Fact]
    public void TranscriptFilterPairsAssistantBriefWithShortCronTrigger()
    {
        var t0 = new DateTimeOffset(2026, 12, 10, 12, 0, 0, TimeSpan.Zero);
        var longBrief = "Here is the midday digest:\n- PR #42 merged cleanly\n- Two follow-ups pending review";
        var messages = new List<ChatMessage>
        {
            UserMsg("u1", "Morning!", t0),
            AssistantMsg("a1", "Good morning!", t0.AddSeconds(2)),
            UserMsg("c1", "[Cronjob \"Midday Digest\" output — scheduled job, not the user.]\nCheck-in", t0.AddMinutes(5), rowId: 10),
            AssistantMsg("a2", longBrief, t0.AddMinutes(5).AddSeconds(3), rowId: 11),
            UserMsg("u2", "Thanks!", t0.AddMinutes(6)),
        };

        var proj = TranscriptFilter.Project(messages, "otto|s1", presenceMode: false, revealSystemTurns: false);

        var routed = Assert.Single(proj.RoutedBriefs);
        Assert.Equal("Midday Digest", routed.Brief.JobName);
        Assert.Equal(longBrief, routed.Brief.Body);
        Assert.DoesNotContain(proj.VisibleMessages, m => m.Id == "c1");
        Assert.Contains(proj.VisibleMessages, m => m.Id == "a2");
    }

    [Fact]
    public void BriefParserSupportsCronDeliveryAndResponseWrappers()
    {
        var delivery = BriefParser.TryParse("[Cron delivery: Daily Digest]\nDaily Digest: 3 items ready for review.");
        Assert.NotNull(delivery);
        Assert.Equal("Daily Digest", delivery!.JobName);
        Assert.Equal("3 items ready for review.", delivery.Body);

        var response = BriefParser.TryParse("Cronjob Response: Daily Digest\nAll checks passed.");
        Assert.NotNull(response);
        Assert.Equal("Daily Digest", response!.JobName);
        Assert.Equal("All checks passed.", response.Body);
    }

    [Fact]
    public void ExtractResponseFromRunDocumentPrefersResponseSection()
    {
        var doc = """
            # Daily Digest

            ## Prompt
            Check overnight updates and summarize.

            ## Response
            Three pull requests landed overnight.
            Zero errors in background workers.

            ## Metadata
            exit_code=0
            """;

        var extracted = BriefParser.ExtractResponseFromRunDocument(doc);
        Assert.Equal("Three pull requests landed overnight.\nZero errors in background workers.", extracted);

        var errorDoc = """
            # Daily Digest

            ## Prompt
            Check overnight updates.

            ## Error
            Timeout connecting to feed.
            """;

        Assert.Equal("Timeout connecting to feed.", BriefParser.ExtractResponseFromRunDocument(errorDoc));
    }

    [Fact]
    public void StoreUpsertGatewayEntriesUpgradesPreviewAndRespectsBackfillReadState()
    {
        var t0 = new DateTimeOffset(2026, 12, 10, 8, 0, 0, TimeSpan.Zero);
        var store = new BriefsStore();

        var preview = new BriefEntry(
            Id: "run|otto|j1|r1",
            JobName: "Daily Digest",
            Body: "Short preview…",
            Timestamp: t0,
            Profile: "otto",
            SessionId: "s1",
            JobId: "j1",
            IsFullBody: false);

        Assert.Equal(1, store.UpsertGatewayEntries([preview], markAsReadIfNew: true));
        Assert.Equal(0, store.TotalUnreadCount);

        var full = preview with { Body = "Full multi-line brief content from the gateway.", IsFullBody = true };
        Assert.Equal(0, store.UpsertGatewayEntries([full], markAsReadIfNew: false));
        Assert.Equal("Full multi-line brief content from the gateway.", store.SnapshotEntries().Single().Body);
        Assert.True(store.SnapshotEntries().Single().IsFullBody);

        // A later preview sync never overwrites a loaded full body.
        Assert.Equal(0, store.UpsertGatewayEntries([preview], markAsReadIfNew: false));
        Assert.Equal("Full multi-line brief content from the gateway.", store.SnapshotEntries().Single().Body);

        // New entry after initial backfill increments unread count when markAsReadIfNew is false.
        var newer = preview with { Id = "run|otto|j1|r2", Timestamp = t0.AddHours(1), Body = "Fresh update", IsFullBody = true };
        Assert.Equal(1, store.UpsertGatewayEntries([newer], markAsReadIfNew: false));
        Assert.Equal(1, store.TotalUnreadCount);
    }
}
