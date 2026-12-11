using Hermes.Core.Briefs;
using Hermes.Core.Chat;
using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.Tasks;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

[CollectionDefinition("MainChatDeclutter", DisableParallelization = true)]
public sealed class MainChatDeclutterCollection;

[Collection("MainChatDeclutter")]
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
            UserMsg("t1", "Task opened: Ship Windows build"),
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
        var prev = MainChatDeclutter.Store;
        MainChatDeclutter.Store = new MemoryPreferences();
        try
        {
            Assert.Null(MainChatDeclutter.GetTidyMark("bot|s1"));
            var cutoffUtc = new DateTimeOffset(2026, 12, 7, 15, 30, 0, TimeSpan.Zero);
            MainChatDeclutter.SetTidyMark("bot|s1", "m-42", "Dec 7", rowId: 42, cutoffTimestampUtc: cutoffUtc);
            var mark = MainChatDeclutter.GetTidyMark("bot|s1");
            Assert.NotNull(mark);
            Assert.Equal(("m-42", "Dec 7", (long?)42, (DateTimeOffset?)cutoffUtc),
                (mark!.MessageId, mark.CutoffLabel, mark.RowId, mark.CutoffTimestampUtc));

            MainChatDeclutter.ClearTidyMark("bot|s1");
            Assert.Null(MainChatDeclutter.GetTidyMark("bot|s1"));
        }
        finally
        {
            MainChatDeclutter.Store = prev;
        }
    }
}
