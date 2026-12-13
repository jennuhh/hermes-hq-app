using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.QuickActions;
using Hermes.Core.Shell;
using Hermes.Core.Tasks;
using Hermes.Core.Workspace;

namespace Hermes.Core.Tests;

public class ToolSummaryTests
{
    private static readonly Bot Ivy = new("ivy", "Ivy", null, null, false, false, false, null, false, null, null);

    [Fact]
    public void DueTodayUsesTheLocalDayAndCountsOnlyOpenTasks()
    {
        var zone = TimeZoneInfo.CreateCustomTimeZone("local", TimeSpan.FromHours(-6), "local", "local");
        var now = new DateTimeOffset(2026, 11, 6, 2, 0, 0, TimeSpan.Zero);
        TodoTask[] tasks =
        [
            new("today") { Due = "2026-11-05" },
            new("tonight") { Due = "2026-11-06T03:00:00Z" },
            new("done") { Due = "2026-11-05", Status = "done" },
            new("later") { Due = "2026-11-06" },
            new("undated"),
        ];
        Assert.Equal("2 due today", ToolSummary.Tasks(tasks, now, zone));
        Assert.Equal("4 open", ToolSummary.Tasks(tasks, now.AddDays(2), zone));
        Assert.Equal("0 open", ToolSummary.Tasks([], now, zone));
    }

    [Fact]
    public void FavoritesPreviewNeverSeedsOrRepairsTheStoredList()
    {
        var store = new MemoryStore();
        Assert.Null(ToolSummary.Favorites(store, "one", null));
        Assert.Equal("5 actions", ToolSummary.Favorites(store, "one", [Ivy]));
        Assert.Null(store.Get(QuickTileStore.Key));
        store.Set(QuickTileStore.Key, "unreadable");
        Assert.Null(ToolSummary.Favorites(store, "one", [Ivy]));
        Assert.Null(store.Get(QuickTileStore.UnreadableKey));
    }

    [Fact]
    public void FavoritesOmitSectionHeadersOtherGatewaysAndMissingBots()
    {
        var store = new MemoryStore();
        var list = new QuickTileList([
            QuickTile.Create(QuickTileKind.Section),
            QuickTile.Create(QuickTileKind.Search) with { GatewayId = "one" },
            QuickTile.Create(QuickTileKind.Memo) with { Bot = "ivy" },
            QuickTile.Create(QuickTileKind.Search) with { GatewayId = "two" },
        ], seeded: true);
        store.Set(QuickTileStore.Key, QuickTileStore.Encode(list));
        Assert.Equal("2 saved", ToolSummary.Favorites(store, "one", [Ivy]));
        Assert.Equal("1 saved", ToolSummary.Favorites(store, "two", []));
        Assert.Null(ToolSummary.Favorites(store, "three", []));
    }

    [Fact]
    public void FilesOnlyDescribesAnExplicitChoiceOnThisAccountAndNeverDisclosesTheFolder()
    {
        var prefs = new WorkspaceTests.Prefs();
        Assert.Null(ToolSummary.Workspace(prefs, "one", [Ivy]).Files);
        prefs.Set(WorkspaceVisit.BotKey("one"), "ivy");
        Assert.Equal(("Ivy", "Ivy"), ToolSummary.Workspace(prefs, "one", [Ivy]));
        WorkspaceRoot.SetChosen(prefs, "/private/project", "one", "ivy");
        Assert.Equal(("Custom folder", "Ivy"), ToolSummary.Workspace(prefs, "one", [Ivy]));
        Assert.Null(ToolSummary.Workspace(prefs, "two", [Ivy]).Files);
        Assert.Null(ToolSummary.Workspace(prefs, "one", [Ivy with { Hidden = true }]).Changes);
    }
}
