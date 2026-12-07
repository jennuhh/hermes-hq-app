using Hermes.Core.Shell;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

public class PlaceTabsAndWindowsTests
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

    [Fact]
    public void PlaceTabsRoundTripJsonAndMixCleanlyWithSessionAndBotTabs()
    {
        var prefs = new MemoryPreferences();
        var list = new WorkspaceTabList(
        [
            new(WorkspaceTabKind.Bot, "limen", "limen", "Limen"),
            new(WorkspaceTabKind.Place, "", "favorites", "Favorites"),
            new(WorkspaceTabKind.Session, "limen", "s-1", "School Project"),
            new(WorkspaceTabKind.Place, "", "jobs", "Jobs"),
        ]);

        Assert.Equal("place:favorites", list.Tabs[1].TabId);
        Assert.Equal("place:jobs", list.Tabs[3].TabId);
        Assert.Equal("place:jobs", new WorkspacePlaceNav("jobs").TabId);

        list.Save("acct-1", prefs);
        var loaded = WorkspaceTabList.Load("acct-1", prefs);
        Assert.Equal(4, loaded.Tabs.Count);
        Assert.Equal(WorkspaceTabKind.Place, loaded.Tabs[1].Kind);
        Assert.Equal("favorites", loaded.Tabs[1].Id);
        Assert.Equal("Favorites", loaded.Tabs[1].Title);

        var (removed, next) = loaded.Close("place:favorites", "place:favorites");
        Assert.True(removed);
        Assert.Equal("session:limen:s-1", next?.TabId);
        Assert.Equal(1, WorkspaceTabList.CycledIndex(loaded.Tabs.Count, 0, +1));
    }

    [Fact]
    public void IsOutsideWindowChecksBoundsPlusMargin()
    {
        // Window at (100, 100), size 1000x800, default margin 12 -> inside [88..1112] x [88..912]
        Assert.False(PlaceWindowPlacement.IsOutsideWindow(500, 500, 100, 100, 1000, 800));
        Assert.False(PlaceWindowPlacement.IsOutsideWindow(95, 105, 100, 100, 1000, 800));
        Assert.True(PlaceWindowPlacement.IsOutsideWindow(80, 500, 100, 100, 1000, 800));
        Assert.True(PlaceWindowPlacement.IsOutsideWindow(1120, 500, 100, 100, 1000, 800));
        Assert.True(PlaceWindowPlacement.IsOutsideWindow(500, 920, 100, 100, 1000, 800));
    }

    [Fact]
    public void ComputeFramePlacesDropSavedAndCascadeClampedInWorkArea()
    {
        var workArea = (X: 0, Y: 0, W: 1920, H: 1040);

        // Drop at cursor near right edge gets clamped inside workArea
        var drop = PlaceWindowPlacement.ComputeFrame(dropX: 1850, dropY: 50, saved: null, mainWin: null, workArea: workArea);
        Assert.Equal(820, drop.Width);
        Assert.Equal(640, drop.Height);
        Assert.Equal(1920 - 820, drop.X);
        Assert.Equal(26, drop.Y);

        // Saved frame off-screen gets clamped safely and honors minimum size
        var saved = PlaceWindowPlacement.ComputeFrame(dropX: null, dropY: null, saved: (X: -200, Y: 900, W: 300, H: 200), mainWin: null, workArea: workArea);
        Assert.Equal(480, saved.Width);
        Assert.Equal(380, saved.Height);
        Assert.Equal(0, saved.X);
        Assert.Equal(1040 - 380, saved.Y);

        // Cascade shifts successive windows
        var c0 = PlaceWindowPlacement.ComputeFrame(null, null, null, (0, 0, 1200, 900), workArea, cascadeIndex: 0);
        var c1 = PlaceWindowPlacement.ComputeFrame(null, null, null, (0, 0, 1200, 900), workArea, cascadeIndex: 1);
        Assert.True(c1.X > c0.X || c1.Y > c0.Y);
    }
}
