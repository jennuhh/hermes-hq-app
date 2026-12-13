using Hermes.Core.Briefs;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

public class SinceYouWereHereTests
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

    private static BriefEntry Entry(string id, string job, string body, DateTimeOffset ts, long seq = 1, string profile = "otto") =>
        new(id, job, body, ts, profile, "s-1", RowId: seq, Sequence: seq);

    [Fact]
    public void BuildFiltersByLastSeenDismissalAndProfileAndFormatsLines()
    {
        var now = new DateTimeOffset(2026, 12, 7, 13, 0, 0, TimeSpan.Zero);
        var lastSeen = now.AddHours(-8);

        var oldEntry = Entry("b0", "Old Job", "Old news", lastSeen.AddMinutes(-5), seq: 1);
        var brief1 = Entry("b1", "Morning Brief", "Launch check green\nMore details", lastSeen.AddHours(2), seq: 2);
        var brief2 = Entry("b2", "Flood Watch", "Window closed cleanly", lastSeen.AddHours(4), seq: 3);
        var otherBot = Entry("b-ivy", "Ivy Digest", "Other bot summary", lastSeen.AddHours(5), seq: 4, profile: "ivy");

        // Single unread item for otto -> excludes ivy's brief and includes snippet
        var single = SinceYouWereHere.Build([oldEntry, brief1, otherBot], lastSeen, dismissedThroughUtc: null, nowUtc: now, profile: "otto", sessionId: "s-1");
        Assert.NotNull(single);
        Assert.Equal(1, single!.Count);
        Assert.Contains("Morning Brief", single.Line);
        Assert.Contains("Launch check green", single.Line);
        Assert.DoesNotContain("Ivy Digest", single.Line);

        // Multi-item -> count + job names
        var multi = SinceYouWereHere.Build([oldEntry, brief1, brief2, otherBot], lastSeen, dismissedThroughUtc: null, nowUtc: now, profile: "otto", sessionId: "s-1");
        Assert.NotNull(multi);
        Assert.Equal(2, multi!.Count);
        Assert.Contains("2 updates", multi.Line);
        Assert.Contains("Flood Watch", multi.Line);
        Assert.Contains("Morning Brief", multi.Line);

        // Dismissed through brief2 -> null until a newer entry arrives
        Assert.Null(SinceYouWereHere.Build([oldEntry, brief1, brief2, otherBot], lastSeen, dismissedThroughUtc: brief2.Timestamp, nowUtc: now, profile: "otto", sessionId: "s-1"));

        var brief3 = Entry("b3", "Calendar Watch", "Meeting in 1h", brief2.Timestamp.AddMinutes(30), seq: 5);
        var afterDismiss = SinceYouWereHere.Build([oldEntry, brief1, brief2, brief3, otherBot], lastSeen, dismissedThroughUtc: brief2.Timestamp, nowUtc: now, profile: "otto", sessionId: "s-1");
        Assert.NotNull(afterDismiss);
        Assert.Equal(1, afterDismiss!.Count);
        Assert.Contains("Calendar Watch", afterDismiss.Line);
    }

    [Fact]
    public void PreferencesPersistLastSeenAndDismissalTimestamps()
    {
        var prefs = new MemoryPreferences();
        var at = new DateTimeOffset(2026, 12, 7, 12, 0, 0, TimeSpan.Zero);
        using var state = new MainChatDeclutter(prefs, "gateway");
        var scope = state.Scope("otto", "main");
        var seen = at.AddTicks(32);
        state.RecordSeen(scope, seen);
        state.RecordSeen(scope, at);  // a delayed close cannot move time backwards
        Assert.Equal(seen, state.Get(scope).LastSeen);

        var dismissAt = seen.AddMinutes(15);
        state.Dismiss(scope, dismissAt);
        state.Dismiss(scope, at);
        using var loaded = new MainChatDeclutter(prefs, "gateway");
        Assert.Equal(dismissAt, loaded.Get(scope).DismissedThrough);
        var same = Entry("b1", "Updates", "Ready", dismissAt);
        var another = same with { Id = "b2", SessionId = "other", Timestamp = dismissAt.AddMinutes(1) };
        Assert.Null(SinceYouWereHere.Build([same, another], null, loaded.Get(scope).DismissedThrough,
            dismissAt.AddHours(1), "otto", "s-1"));
    }
}
