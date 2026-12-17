using Hermes.Core.Settings;
using Hermes.Core.Shell;
using Hermes.Core.Transcripts;
using Xunit;

namespace Hermes.Core.Tests;

public sealed class Phase4DesktopTests
{
    private sealed class MemoryPrefs : IPreferences
    {
        private readonly Dictionary<string, string?> _values = new(StringComparer.Ordinal);
        public string? Get(string key) => _values.TryGetValue(key, out var v) ? v : null;
        public void Set(string key, string? value)
        {
            if (value == null) _values.Remove(key);
            else _values[key] = value;
        }
    }

    [Fact]
    public void LimenNowParser_ExtractsFirstMeaningfulLine_SkipsFrontmatterAndHeadings()
    {
        var md = """
            ---
            updated: 2026-12-17
            ---
            # Now
            > Working through the morning graph sync quietly.
            Second line ignored.
            """;

        var line = LimenNowParser.ExtractLine(md);
        Assert.Equal("Working through the morning graph sync quietly.", line);
    }

    [Fact]
    public void LimenNowParser_ReturnsNullWhenEmptyOrMissing_NeverFabricates()
    {
        Assert.Null(LimenNowParser.ExtractLine(null));
        Assert.Null(LimenNowParser.ExtractLine("   \n\n  "));
        Assert.Null(LimenNowParser.ExtractLine("# Now\n<!-- comment -->"));
    }

    [Fact]
    public void BrainDeltaParser_ExtractsStructuredOrRenderedDelta_AndNeverFabricates()
    {
        Assert.Equal("+14 nodes today", BrainDeltaParser.ExtractDailyDelta("""{"daily_node_delta": 14}"""));
        Assert.Equal("-3 nodes today", BrainDeltaParser.ExtractDailyDelta("<div>Graph summary: -3 nodes since midnight</div>"));
        Assert.Null(BrainDeltaParser.ExtractDailyDelta("<div>No metrics available</div>"));
        Assert.Null(BrainDeltaParser.ExtractDailyDelta(null));
    }

    [Fact]
    public void CornerWidgetLayout_PlacesBottomRightWithinWorkArea()
    {
        var rect = CornerWidgetLayout.ComputeBottomRight(100, 50, 1920, 1080);
        Assert.Equal(CornerWidgetLayout.DefaultWidth, rect.Width);
        Assert.Equal(CornerWidgetLayout.DefaultHeight, rect.Height);
        Assert.Equal(100 + 1920 - CornerWidgetLayout.DefaultWidth - CornerWidgetLayout.Margin, rect.X);
        Assert.Equal(50 + 1080 - CornerWidgetLayout.DefaultHeight - CornerWidgetLayout.Margin, rect.Y);
    }

    [Fact]
    public void PersonalMacroStore_RoundTripsMacrosAndDeletesCleanly()
    {
        var temp = Path.Combine(Path.GetTempPath(), $"hq-macros-{Guid.NewGuid():N}.json");
        try
        {
            var store = new PersonalMacroStore(temp);
            var saved = store.Save(new PersonalMacro("", "Morning Check", PersonalMacroKind.SendPrompt, "Check today's priorities"));
            Assert.False(string.IsNullOrWhiteSpace(saved.Id));

            var reloaded = new PersonalMacroStore(temp);
            var list = reloaded.List();
            Assert.Single(list);
            Assert.Equal("Morning Check", list[0].Name);
            Assert.Equal(PersonalMacroKind.SendPrompt, list[0].Kind);

            Assert.True(reloaded.Delete(saved.Id));
            Assert.Empty(new PersonalMacroStore(temp).List());
        }
        finally
        {
            if (File.Exists(temp)) File.Delete(temp);
        }
    }

    [Fact]
    public void WindowLayoutStore_SavesAndRestoresNamedDesktopLayouts()
    {
        var temp = Path.Combine(Path.GetTempPath(), $"hq-layouts-{Guid.NewGuid():N}.json");
        try
        {
            var store = new WindowLayoutStore(temp);
            var layout = new SavedWindowLayout(
                "",
                "Focus Desk",
                120, 80, 1400, 900,
                CornerWidgetOpen: true,
                PlaceWindows: [new SavedPlaceWindowFrame("briefs", 1540, 80, 520, 720)],
                SavedAt: DateTimeOffset.UtcNow);
            var saved = store.Save(layout);

            var reloaded = new WindowLayoutStore(temp).List();
            Assert.Single(reloaded);
            Assert.Equal("Focus Desk", reloaded[0].Name);
            Assert.True(reloaded[0].CornerWidgetOpen);
            Assert.Single(reloaded[0].PlaceWindows);
            Assert.Equal("briefs", reloaded[0].PlaceWindows[0].PlaceId);
            Assert.True(store.Delete(saved.Id));
        }
        finally
        {
            if (File.Exists(temp)) File.Delete(temp);
        }
    }

    [Fact]
    public void SidebarCustomLabelsPrefs_SetsAndResetsCustomPlaceTitles()
    {
        var prefs = new SidebarCustomLabelsPrefs(new MemoryPrefs());
        Assert.Null(prefs.GetLabel("briefs"));

        prefs.SetLabel("briefs", "Morning Briefs");
        Assert.Equal("Morning Briefs", prefs.GetLabel("briefs"));

        prefs.SetLabel("briefs", "   ");
        Assert.Null(prefs.GetLabel("briefs"));
    }

    [Fact]
    public void BackdropCatalog_IncludesLiminalAmberPreset()
    {
        var preset = BackdropCatalog.Find("ombreLiminalAmber");
        Assert.NotNull(preset);
        Assert.Equal("Liminal Amber", preset!.Label);
        Assert.NotNull(preset.LightStops);
        Assert.NotNull(preset.DarkStops);
        Assert.True(preset.LightStops!.Length >= 3);
        Assert.True(preset.DarkStops!.Length >= 3);
    }
}
