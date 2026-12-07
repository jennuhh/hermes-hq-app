using Hermes.Core.Briefs;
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

    private static ChatMessage UserMsg(string id, string text) => new(id, Role.User, [new TextPart(text)]);
    private static ChatMessage BotMsg(string id, string text) => new(id, Role.Assistant, [new TextPart(text)]);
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
            "limen|s1",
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
            "limen|s1",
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

        var folded = TranscriptFilter.Project(raw, "limen|s1", presenceMode: false, revealSystemTurns: false);
        Assert.Equal(3, folded.VisibleMessages.Count);
        var chip = Assert.IsType<FoldedRunPart>(Assert.Single(folded.VisibleMessages[1].Parts));
        Assert.Equal(3, chip.Count);
        Assert.Equal("3 system & task notices · expand", chip.Label);
        Assert.Equal("a1", folded.VisibleMessages[2].Id);

        var expanded = TranscriptFilter.Project(
            raw,
            "limen|s1",
            presenceMode: false,
            revealSystemTurns: false,
            expandedFoldRuns: new HashSet<string>([chip.RunKey]));

        Assert.Equal(["u1", chip.RunKey, "s1", "s2", "t1", "a1"],
            expanded.VisibleMessages.Select(m => m.Id).ToArray());
    }

    [Fact]
    public void TidyMarkPersistsAndClearsPerScope()
    {
        var prev = MainChatDeclutter.Store;
        MainChatDeclutter.Store = new MemoryPreferences();
        try
        {
            Assert.Null(MainChatDeclutter.GetTidyMark("limen|s1"));
            MainChatDeclutter.SetTidyMark("limen|s1", "m-42", "Dec 7");
            var mark = MainChatDeclutter.GetTidyMark("limen|s1");
            Assert.NotNull(mark);
            Assert.Equal(("m-42", "Dec 7"), (mark!.MessageId, mark.CutoffLabel));

            MainChatDeclutter.ClearTidyMark("limen|s1");
            Assert.Null(MainChatDeclutter.GetTidyMark("limen|s1"));
        }
        finally
        {
            MainChatDeclutter.Store = prev;
        }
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
        TaskChatLinkCache.Remember(acct, "task:abc", new TodoChat("limen", "sess-99"));
        Assert.True(TaskChatLinkCache.HasSession(acct, "sess-99"));
        Assert.Equal("task:abc", TaskChatLinkCache.FindKeyForSession(acct, "sess-99"));
        Assert.False(TaskChatLinkCache.HasSession(acct, "sess-other"));
    }
}
