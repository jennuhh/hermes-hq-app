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
}
