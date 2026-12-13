using Hermes.Core.Briefs;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.Tasks;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

public class MainChatDeclutterTests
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

    private sealed class MemoryKeyValueStore : IKeyValueStore
    {
        private readonly Dictionary<string, string> _data = new(StringComparer.Ordinal);
        public string? Get(string key) => _data.TryGetValue(key, out var v) ? v : null;
        public void Set(string key, string? value)
        {
            if (value == null) _data.Remove(key);
            else _data[key] = value;
        }
    }

    private static ChatMessage UserMsg(string id, string text, long? rowId = null, DateTimeOffset? ts = null) =>
        new(id, Role.User, [new TextPart(text)], Timestamp: ts, RowId: rowId);
    private static ChatMessage BotMsg(string id, string text, long? rowId = null, DateTimeOffset? ts = null) =>
        new(id, Role.Assistant, [new TextPart(text)], Timestamp: ts, RowId: rowId);
    private static ChatMessage SysMsg(string id, string text) => new(id, Role.System, [new TextPart(text)]);

    [Fact]
    public void ArchiveDividerCollapsesMessagesThroughCutoffAndExpandsWithoutMutation()
    {
        List<ChatMessage> raw =
        [
            UserMsg("u1", "Old question"),
            BotMsg("a1", "Old answer"),
            UserMsg("u2", "New question"),
            BotMsg("a2", "New answer"),
        ];

        var collapsed = TranscriptFilter.Project(
            raw,
            "otto|s1",
            presenceMode: false,
            revealSystemTurns: false,
            tidyBeforeMessageId: "a1",
            tidyCutoffLabel: "Dec 6",
            revealArchived: false);

        Assert.Equal(3, collapsed.VisibleMessages.Count);
        var divider = Assert.IsType<ArchiveDividerPart>(Assert.Single(collapsed.VisibleMessages[0].Parts));
        Assert.Equal(2, divider.HiddenCount);
        Assert.Equal("2 messages before Dec 6 · expand", divider.Label);
        Assert.Equal("u2", collapsed.VisibleMessages[1].Id);
        Assert.Equal("a2", collapsed.VisibleMessages[2].Id);

        var expanded = TranscriptFilter.Project(
            raw,
            "otto|s1",
            presenceMode: false,
            revealSystemTurns: false,
            tidyBeforeMessageId: "a1",
            tidyCutoffLabel: "Dec 6",
            revealArchived: true);

        Assert.Equal(5, expanded.VisibleMessages.Count);
        Assert.Equal(["u1", "a1", MainChatDeclutter.ArchiveDividerMessageId, "u2", "a2"],
            expanded.VisibleMessages.Select(m => m.Id).ToArray());
        var expandedPart = Assert.IsType<ArchiveDividerPart>(Assert.Single(expanded.VisibleMessages[2].Parts));
        Assert.Equal("2 messages before Dec 6 · collapse", expandedPart.Label);
        Assert.Equal(4, raw.Count);
    }

    [Fact]
    public void ConsecutiveSystemNoticesAndTaskNotificationsFoldIntoChipsAndExpandInline()
    {
        List<ChatMessage> raw =
        [
            UserMsg("u1", "Hey"),
            SysMsg("s1", "Gateway resumed"),
            SysMsg("s2", "Model changed to GLM 5.3"),
            UserMsg("t1", "Task opened: Ship Windows build") with { Job = "Tasks" },
            BotMsg("a1", "Ready."),
        ];

        var folded = TranscriptFilter.Project(raw, "otto|s1", presenceMode: false, revealSystemTurns: false);
        Assert.Equal(3, folded.VisibleMessages.Count);
        var chip = Assert.IsType<FoldedRunPart>(Assert.Single(folded.VisibleMessages[1].Parts));
        Assert.Equal(3, chip.Count);
        Assert.Equal("3 system & task notices · expand", chip.Label);
        Assert.Equal("a1", folded.VisibleMessages[2].Id);

        var expanded = TranscriptFilter.Project(
            raw,
            "otto|s1",
            presenceMode: false,
            revealSystemTurns: false,
            expandedFoldRuns: new HashSet<string>([chip.RunKey]));

        Assert.Equal(["u1", chip.RunKey, "s1", "s2", "t1", "a1"],
            expanded.VisibleMessages.Select(m => m.Id).ToArray());
    }

    [Fact]
    public void TaskChatLinksHelpersDetectTitlesBuildContinuePromptAndLookupCache()
    {
        Assert.True(TaskChatLinks.IsTaskOrGoalTitle("Task: Final paper"));
        Assert.True(TaskChatLinks.IsTaskOrGoalTitle("goal: Ship build"));
        Assert.False(TaskChatLinks.IsTaskOrGoalTitle("New Chat"));

        var prompt = TaskChatLinks.ContinuePrompt("Draft intro", "  Multiple\nlines   here  ");
        Assert.Equal("Continuing task: Draft intro\n\nContext: Multiple lines here", prompt);

        TaskChatLinkCache.ConfigureStore(new MemoryKeyValueStore());
        var acct = $"acct-{Guid.NewGuid():N}";
        TaskChatLinkCache.Remember(acct, "task:abc", new TodoChat("otto", "sess-99"));
        Assert.True(TaskChatLinkCache.HasSession(acct, "sess-99"));
        Assert.Equal("task:abc", TaskChatLinkCache.FindKeyForSession(acct, "sess-99"));
        Assert.False(TaskChatLinkCache.HasSession(acct, "sess-other"));
    }

    [Fact]
    public void SlashOutputsSideResultsProviderWaitsAndHumanTaskBracketMessagesAreNeverFolded()
    {
        List<ChatMessage> raw =
        [
            new("slash-1", Role.System, [new SlashOutputPart("/status", "Gateway OK")]),
            new("side-1", Role.System, [new SideResultPart("btw", "Side note", "All green")]),
            new($"{ProviderWait.NoticeIdPrefix}1", Role.System, [new TextPart("Retrying backup model…")]),
            UserMsg("human-task", "[Task 1] Check build"),
            BotMsg("a1", "Looking into Task 1 now."),
        ];

        var off = TranscriptFilter.Project(raw, "otto|s1", presenceMode: false, revealSystemTurns: false);
        Assert.Equal(["slash-1", "side-1", $"{ProviderWait.NoticeIdPrefix}1", "human-task", "a1"],
            off.VisibleMessages.Select(m => m.Id).ToArray());

        var on = TranscriptFilter.Project(raw, "otto|s1", presenceMode: true, revealSystemTurns: false);
        Assert.Equal(["slash-1", "side-1", $"{ProviderWait.NoticeIdPrefix}1", "human-task", "a1"],
            on.VisibleMessages.Select(m => m.Id).ToArray());
        Assert.Equal(0, on.HiddenSystemTurnCount);
    }

    [Fact]
    public void TidyCutoffFallsBackToRowIdAndTimestampWhenLocalIdResolvesOrScrollsOff()
    {
        var t0 = new DateTimeOffset(2026, 12, 6, 10, 0, 0, TimeSpan.Zero);
        List<ChatMessage> stored =
        [
            UserMsg("stored-row-10", "First", rowId: 10, ts: t0),
            BotMsg("stored-row-11", "Second", rowId: 11, ts: t0.AddMinutes(5)),
            UserMsg("stored-row-12", "Third", rowId: 12, ts: t0.AddMinutes(10)),
        ];

        // Pending/local message ID resolved to stored-row-11 -> RowId fallback keeps the cut at row 11.
        var byRow = TranscriptFilter.Project(
            stored,
            "otto|s1",
            presenceMode: false,
            revealSystemTurns: false,
            tidyBeforeMessageId: "local-pending-99",
            tidyCutoffLabel: "Dec 6",
            tidyRowId: 11,
            tidyCutoffUtc: t0.AddMinutes(5));

        Assert.Equal(2, byRow.VisibleMessages.Count);
        var divByRow = Assert.IsType<ArchiveDividerPart>(Assert.Single(byRow.VisibleMessages[0].Parts));
        Assert.Equal(2, divByRow.HiddenCount);
        Assert.Equal("stored-row-12", byRow.VisibleMessages[1].Id);

        // No ID or RowId match -> timestamp fallback hides messages at or before cutoff timestamp.
        List<ChatMessage> noRows =
        [
            UserMsg("m1", "Old", ts: t0),
            BotMsg("m2", "Newer", ts: t0.AddHours(2)),
        ];
        var byTime = TranscriptFilter.Project(
            noRows,
            "otto|s1",
            presenceMode: false,
            revealSystemTurns: false,
            tidyBeforeMessageId: "gone-id",
            tidyCutoffLabel: "Dec 6",
            tidyCutoffUtc: t0.AddMinutes(30));

        Assert.Equal(2, byTime.VisibleMessages.Count);
        var divByTime = Assert.IsType<ArchiveDividerPart>(Assert.Single(byTime.VisibleMessages[0].Parts));
        Assert.Equal(1, divByTime.HiddenCount);
        Assert.Equal("m2", byTime.VisibleMessages[1].Id);

        // All messages newer than cutoff -> no-op.
        var noneOlder = TranscriptFilter.Project(
            noRows,
            "otto|s1",
            presenceMode: false,
            revealSystemTurns: false,
            tidyBeforeMessageId: "gone-id",
            tidyCutoffLabel: "Dec 6",
            tidyCutoffUtc: t0.AddMinutes(-10));

        Assert.Equal(["m1", "m2"], noneOlder.VisibleMessages.Select(m => m.Id).ToArray());
    }

    [Fact]
    public void TidyMarkPersistsRowIdTimestampAndClearsPerScope()
    {
        var prefs = new MemoryPreferences();
        var cutoff = new DateTimeOffset(2026, 12, 7, 15, 30, 0, TimeSpan.Zero);
        var mark = new TidyMark("m-42", "Dec 7", 42, cutoff);
        using (var first = new MainChatDeclutter(prefs, "gateway-a"))
        {
            first.SetTidyMark(first.Scope("otto", "main"), mark);
        }
        using var current = new MainChatDeclutter(prefs, "gateway-a");
        var scope = current.Scope("otto", "main");
        Assert.Equal(mark, current.Get(scope).Tidy);
        Assert.Null(current.Get(current.Scope("ivy", "main")).Tidy);
        Assert.Null(current.Get(current.Scope("otto", "other")).Tidy);
        Assert.NotEqual(current.Scope("a|b", "c"), current.Scope("a", "b|c"));
        current.RecordSeen(scope, cutoff);
        current.SetTidyMark(scope, null);
        Assert.Null(current.Get(scope).Tidy);
        Assert.Equal(cutoff, current.Get(scope).LastSeen);
    }

    [Fact]
    public void GatewaySwitchAndRemovalIsolateAllMarkersAndRejectLateWrites()
    {
        var prefs = new MemoryPreferences();
        const string account = "https://one-two.example.com\notto";
        const string other = "https://one.two.example.com\notto";
        var now = DateTimeOffset.UtcNow;
        var mark = new TidyMark("m1", "Dec 7");
        var first = new MainChatDeclutter(prefs, account);
        var scope = first.Scope("otto", "main");
        var expected = new ChatBriefState(mark, now, now);
        first.SetTidyMark(scope, mark);
        first.RecordSeen(scope, now);
        first.Dismiss(scope, now);
        first.Dispose();

        using var second = new MainChatDeclutter(prefs, other);
        var otherScope = second.Scope("otto", "main");
        Assert.NotEqual(scope, otherScope);
        Assert.DoesNotContain("example.com", scope);
        Assert.Equal(new ChatBriefState(), second.Get(otherScope));
        second.SetTidyMark(scope, mark);  // An old archive click cannot mutate this gateway.
        Assert.Null(second.Get(scope).Tidy);
        second.RecordSeen(otherScope, now.AddMinutes(1));
        using (var back = new MainChatDeclutter(prefs, account))
        {
            Assert.Equal(expected, back.Get(scope));
            back.RecordSeen(back.Scope("ivy", "other"), now);
        }

        MainChatDeclutter.Forget(prefs, account);
        first.RecordSeen(scope, now);
        first.Dismiss(scope, now);
        first.SetTidyMark(scope, mark);
        using var signedIn = new MainChatDeclutter(prefs, account);
        Assert.Equal(new ChatBriefState(), signedIn.Get(scope));
        Assert.Equal(new ChatBriefState(), signedIn.Get(signedIn.Scope("ivy", "other")));
        using var kept = new MainChatDeclutter(prefs, other);
        Assert.Equal(now.AddMinutes(1), kept.Get(otherScope).LastSeen);
    }

    [Fact]
    public void UnscopedLegacyPreferencesAreIgnored()
    {
        var prefs = new MemoryPreferences();
        prefs.Set("hq.chat.tidyMarks", """{"otto|main":{"MessageId":"m1","CutoffLabel":"Dec 7"}}""");
        prefs.Set("hq.briefs.lastSeen.otto|main", "123");
        prefs.Set("hq.briefs.dismissed.otto|main", "123");
        using var markers = new MainChatDeclutter(prefs, "gateway");
        Assert.Equal(new ChatBriefState(), markers.Get(markers.Scope("otto", "main")));
    }

    [Fact]
    public void UserTextAndOutstandingMessagesAreNeverAutoFoldedAsNotifications()
    {
        var messages = new[]
        {
            UserMsg("a", "Task opened: my own question"),
            UserMsg("b", "[Task notification] an example"),
            UserMsg("c", "Task opened: pending") with { IsPending = true, Job = "Tasks" },
            UserMsg("d", "Task opened: failed") with { Error = "Retry", Job = "Tasks" },
            SysMsg("e", "Task opened: active") with { IsStreaming = true },
        };
        var projection = TranscriptFilter.Project(messages, "scope", false, false);
        Assert.Equal(messages, projection.VisibleMessages);
    }

    [Fact]
    public void TidyKeepsPresenceControlsAccessibleAndRoutesArchivedBriefs()
    {
        var history = new[]
        {
            SysMsg("s1", "Earlier"),
            UserMsg("cron", "[Cronjob \"Echo\" output — scheduled]\nQuiet"),
            UserMsg("u1", "First"), SysMsg("s2", "Later"), UserMsg("u2", "Newest")
        };
        var result = TranscriptFilter.Project(history, "scope", true, false, tidyBeforeMessageId: "u1");
        Assert.Single(result.RoutedBriefs);
        Assert.Equal(1, result.HiddenSystemTurnCount);
        Assert.Equal([MainChatDeclutter.ArchiveDividerMessageId, PresenceMode.DividerMessageId, "u2"],
            result.VisibleMessages.Select(m => m.Id));

        var expanded = TranscriptFilter.Project(history, "scope", true, true, tidyBeforeMessageId: "u1", revealArchived: true);
        Assert.Equal([PresenceMode.DividerMessageId, "s1", "u1", MainChatDeclutter.ArchiveDividerMessageId, "s2", "u2"],
            expanded.VisibleMessages.Select(m => m.Id));
    }

    [Fact]
    public void NewerRowsStayVisibleEvenWhenTheClockIsBehindTheArchiveCutoff()
    {
        var now = DateTimeOffset.UtcNow;
        var row = UserMsg("new", "Newer", rowId: 11, ts: now.AddMinutes(-5));
        var result = TranscriptFilter.Project([row], "scope", false, false,
            tidyBeforeMessageId: "old", tidyRowId: 10, tidyCutoffUtc: now);
        Assert.Same(row, Assert.Single(result.VisibleMessages));
    }
}
