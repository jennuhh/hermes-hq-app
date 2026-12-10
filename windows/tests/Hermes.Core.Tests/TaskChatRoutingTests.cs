using Hermes.Core.Composer;
using Hermes.Core.Sessions;
using Hermes.Core.Tasks;
using Xunit;

namespace Hermes.Core.Tests;

public class TaskChatRoutingTests
{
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

    [Fact]
    public void SessionTitlesIncludeUniqueIdPrefixAndTruncateLongNames()
    {
        var t1 = new TodoTask("441c652df583452aa66c801879d27c91") { Title = "Draft Q1 release notes" };
        var t2 = new TodoTask("99999999f583452aa66c801879d27c91") { Title = "Draft Q1 release notes" };

        Assert.Equal("Task: Draft Q1 release notes", TaskChatLinks.SessionTitle(t1));

        var title1 = TaskChatLinks.UniqueSessionTitle(t1);
        var title2 = TaskChatLinks.UniqueSessionTitle(t2);
        Assert.NotEqual(title1, title2);
        Assert.Equal("Task: Draft Q1 release notes · 441c65", title1);

        var longTitle = new string('a', 90);
        var tLong = new TodoTask("abcdef123456") { Title = longTitle };
        var shortened = TaskChatLinks.UniqueSessionTitle(tLong);
        Assert.StartsWith("Task: " + new string('a', 69) + "… · abcdef", shortened);
        Assert.True(shortened.Length <= 100);

        var goal = new Goal("g12345678") { Title = "Launch Q1" };
        Assert.Equal("Goal: Launch Q1", TaskChatLinks.GoalSessionTitle(goal));
        Assert.Equal("Goal: Launch Q1 · g12345", TaskChatLinks.UniqueGoalSessionTitle(goal));
    }

    [Fact]
    public void LinkCacheRemembersPersistsPurgesAndCapsContinuations()
    {
        var store = new MemoryKeyValueStore();
        try
        {
            TaskChatLinkCache.ConfigureStore(store);

            var chat = new TodoChat("otto", "sess-task-42");
            TaskChatLinkCache.Remember("acct-1", "task:t-42", chat);
            TaskChatLinkCache.Remember("acct-2", "task:t-99", new TodoChat("otto", "sess-task-99"));

            Assert.Equal(chat, TaskChatLinkCache.Get("acct-1", "task:t-42"));
            Assert.Null(TaskChatLinkCache.Get("acct-2", "task:t-42"));

            // Reload from the backing store to verify persistence.
            TaskChatLinkCache.ConfigureStore(store);
            Assert.Equal(chat, TaskChatLinkCache.Get("acct-1", "task:t-42"));

            // Bound task-cont: entries per account while keeping task:/goal: entries intact.
            for (var i = 0; i < TaskChatLinkCache.MaxContinuationEntriesPerAccount + 10; i++)
                TaskChatLinkCache.Remember("acct-1", $"task-cont:s-{i}", new TodoChat("otto", $"s-{i}"));

            Assert.Equal(chat, TaskChatLinkCache.Get("acct-1", "task:t-42"));
            Assert.Null(TaskChatLinkCache.Get("acct-1", "task-cont:s-0"));
            Assert.Null(TaskChatLinkCache.Get("acct-1", "task-cont:s-9"));
            Assert.NotNull(TaskChatLinkCache.Get("acct-1", "task-cont:s-10"));
            Assert.NotNull(TaskChatLinkCache.Get("acct-1", $"task-cont:s-{TaskChatLinkCache.MaxContinuationEntriesPerAccount + 9}"));

            // Purge removes only that account and persists.
            TaskChatLinkCache.Purge("acct-1");
            TaskChatLinkCache.ConfigureStore(store);
            Assert.Null(TaskChatLinkCache.Get("acct-1", "task:t-42"));
            Assert.NotNull(TaskChatLinkCache.Get("acct-2", "task:t-99"));

            TaskChatLinkCache.Clear("acct-2", "task:t-99");
            Assert.Null(TaskChatLinkCache.Get("acct-2", "task:t-99"));
        }
        finally
        {
            TaskChatLinkCache.ConfigureStore(null);
        }
    }

    [Fact]
    public void ResolveTaskDraftsPreservesOutgoingPromptWhenCreatingNewTaskChatForChoice()
    {
        var task = new TodoTask("t-choice") { Title = "Confirm deployment window", Notes = "Needs sign-off." };
        var (existingDraft, initialDraft) = TaskChatLinks.ResolveTaskDrafts(task, directDraft: "Yes");

        Assert.Equal("Yes", existingDraft);
        Assert.Contains("Confirm deployment window", initialDraft);
        Assert.Contains("Needs sign-off.", initialDraft);
        Assert.EndsWith("Yes", initialDraft);
    }

    [Fact]
    public void PickSidebarTaskChatsFiltersHiddenBotsAndArchivedAndCapsList()
    {
        var now = DateTimeOffset.UtcNow;
        var sessions = new List<SessionSummary>
        {
            new() { Id = "s-hidden", Profile = "hidden-bot", Title = "Task: Hidden", LastActive = now, Status = SessionStatus.Idle },
            new() { Id = "s-archived", Profile = "otto", Title = "Task: Archived", LastActive = now, Status = SessionStatus.Idle, Archived = true },
            new() { Id = "s-active", Profile = "otto", Title = "Task: Active", LastActive = now.AddMinutes(-30), Status = SessionStatus.Working },
        };
        for (var i = 0; i < 12; i++)
            sessions.Add(new() { Id = $"s-{i}", Profile = "otto", Title = $"Task: Item {i}", LastActive = now.AddMinutes(-i), Status = SessionStatus.Idle });

        var picked = TaskChatLinks.PickSidebarTaskChats(sessions, profile => profile == "hidden-bot");

        Assert.Equal(TaskChatLinks.MaxSidebarTaskChats, picked.Count);
        Assert.DoesNotContain(picked, s => s.Id == "s-hidden");
        Assert.DoesNotContain(picked, s => s.Id == "s-archived");
        Assert.Equal("s-active", picked[0].Id);
    }
}
