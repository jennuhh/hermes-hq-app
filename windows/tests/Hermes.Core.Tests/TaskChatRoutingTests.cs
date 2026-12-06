using Hermes.Core.Composer;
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
        var t1 = new TodoTask("441c652df583452aa66c801879d27c91") { Title = "Wisdom & Development final paper" };
        var t2 = new TodoTask("99999999f583452aa66c801879d27c91") { Title = "Wisdom & Development final paper" };

        Assert.Equal("Task: Wisdom & Development final paper", TaskChatLinks.SessionTitle(t1));

        var title1 = TaskChatLinks.UniqueSessionTitle(t1);
        var title2 = TaskChatLinks.UniqueSessionTitle(t2);
        Assert.NotEqual(title1, title2);
        Assert.Equal("Task: Wisdom & Development final paper · 441c65", title1);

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
    public void LinkCacheRemembersPersistsAndClearsPerAccount()
    {
        var store = new MemoryKeyValueStore();
        try
        {
            TaskChatLinkCache.ConfigureStore(store);

            var chat = new TodoChat("otto", "sess-task-42");
            TaskChatLinkCache.Remember("acct-1", "task:t-42", chat);

            Assert.Equal(chat, TaskChatLinkCache.Get("acct-1", "task:t-42"));
            Assert.Null(TaskChatLinkCache.Get("acct-2", "task:t-42"));

            // Reload from the backing store to verify persistence.
            TaskChatLinkCache.ConfigureStore(store);
            Assert.Equal(chat, TaskChatLinkCache.Get("acct-1", "task:t-42"));

            TaskChatLinkCache.Clear("acct-1", "task:t-42");
            Assert.Null(TaskChatLinkCache.Get("acct-1", "task:t-42"));
        }
        finally
        {
            TaskChatLinkCache.ConfigureStore(null);
        }
    }
}
