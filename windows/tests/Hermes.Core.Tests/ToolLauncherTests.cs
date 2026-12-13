using Hermes.Core.BotPages;
using Hermes.Core.Shell;
using Xunit;

namespace Hermes.Core.Tests;

public class ToolLauncherTests
{
    private static ToolLauncher Sample() => new([
        new("files", "Files"), new("quick-actions", "Favorites", Keywords: ["Quick Actions", "starred"]),
        new("tasks", "Tasks"), new("kanban", "Kanban", Keywords: ["tasks"]),
        new("review", "Changes"), new("files", "Duplicate"), new("custom", "Custom tool")
    ]);

    [Fact]
    public void EmptyFilterReinstatesSidebarOrderAndOnlyAvailableGroups()
    {
        var tools = Sample();
        tools.Filter("workspace");
        Assert.Equal(["files", "review"], Assert.Single(tools.Groups).PlaceIds);
        tools.Filter("  ");
        Assert.Equal(["Productivity", "Workspace", "More Tools"], tools.Groups.Select(g => g.Title));
        Assert.Equal(["quick-actions", "tasks", "kanban", "files", "review", "custom"], tools.Groups.SelectMany(g => g.PlaceIds));
        Assert.Null(tools.MarkedId);
        Assert.Equal("quick-actions", tools.OpenId);
    }

    [Theory]
    [InlineData("quick actions", "quick-actions")]
    [InlineData("starréd", "quick-actions")]
    [InlineData("git", "review")]
    [InlineData("checklist", "tasks")]
    [InlineData("documents", "files")]
    public void SearchUsesRegisteredAndSharedAliases(string query, string expected)
    {
        var tools = Sample();
        tools.Filter(query);
        Assert.Equal(expected, tools.OpenId);
    }

    [Fact]
    public void KeysFollowVisibleOrderAndNeverOpenAStaleSelection()
    {
        var tools = Sample();
        tools.Move(-1);
        Assert.Equal("custom", tools.MarkedId);
        tools.Move(1);
        Assert.Equal("quick-actions", tools.MarkedId);
        tools.Filter("tasks");
        Assert.Equal("tasks", tools.MarkedId);
        tools.Move(1);
        Assert.Equal("kanban", tools.OpenId);
        tools.Filter("unknown");
        tools.Move(-1);
        Assert.Empty(tools.Groups);
        Assert.Null(tools.OpenId);
    }

    [Fact]
    public void MatchingToolsAreNotLimitedToTheQuickSearchPageSize()
    {
        var tools = new ToolLauncher(Enumerable.Range(0, 9).Select(i => new MoreSearch.Item($"tool{i}", $"Action {i}")));
        tools.Filter("action");
        Assert.Equal(9, Assert.Single(tools.Groups).PlaceIds.Count);
    }
}
