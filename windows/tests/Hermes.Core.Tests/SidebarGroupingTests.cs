using Hermes.Core.BotPages;
using Hermes.Core.Bots;
using System.Text.RegularExpressions;
using Hermes.Core.QuickActions;
using Hermes.Core.Shell;
using Xunit;

namespace Hermes.Core.Tests;

public class SidebarGroupingTests
{
    [Fact]
    public void EveryBuiltInToolHasExactlyOneExplicitGroup()
    {
        // Partition hides duplicate assignments and puts unassigned tools in More Tools. Check the
        // declarations themselves so neither fallback can mask a missing navigation decision.
        var assigned = SidebarToolGroups.GroupedToolIds.ToList();
        Assert.All(assigned.GroupBy(id => id), group => Assert.Single(group));

        var tools = new SidebarLayout().Tools(RegisteredTools().ToList());
        Assert.Equal(tools.Order(), assigned.Order());
    }

    // WinUI is not linked into this project. Read the real Places.All table and feature registrations
    // (new Place and RegisterPlace) so a new tool does not need a second inventory in the tests.
    private static IEnumerable<PlaceInfo> RegisteredTools()
    {
        var dir = AppContext.BaseDirectory;
        while (!File.Exists(Path.Combine(dir, "HermesHQ.sln")))
            dir = Path.GetDirectoryName(dir) ?? throw new InvalidOperationException("Windows solution not found");
        var app = Path.Combine(dir, "src", "HermesHQ.Windows");
        var registration = new Regex(@"\b(?:new(?:\s+Place)?|RegisterPlace)\s*\(\s*([^,()]+),[^;()]*?,\s*(?:Places\.)?Tools\s*,");
        foreach (var path in Directory.EnumerateFiles(app, "*.cs", SearchOption.AllDirectories))
        {
            var source = File.ReadAllText(path);
            var count = Regex.Matches(source, @"\bTools\s*,\s*typeof\s*\(").Count;
            if (count == 0) continue;
            var matches = registration.Matches(source);
            Assert.True(count == matches.Count, $"Check the sidebar registration syntax in {path}");
            foreach (Match match in matches)
            {
                var token = match.Groups[1].Value.Trim();
                var id = token switch
                {
                    "QuickTileStore.RowID" => QuickTileStore.RowID,
                    _ when token.StartsWith('"') => token.Trim('"'),
                    _ => Regex.Match(source, $"""\bconst\s+string\s+{Regex.Escape(token)}\s*=\s*"([^"]+)"\s*;""").Groups[1].Value,
                };
                Assert.False(string.IsNullOrEmpty(id), $"Unresolved sidebar place {token} in {path}");
                yield return new PlaceInfo(id, id, true);
            }
        }
    }

    [Fact]
    public void GBrainIsOneExtensionsToolOrOnePin()
    {
        var all = RegisteredTools().Append(new PlaceInfo("sessions", "Sessions", false)).ToList();
        var layout = new SidebarLayout();
        Assert.Equal(["sessions"], layout.Shown(all));
        var group = Assert.Single(SidebarToolGroups.Partition(layout.Tools(all)), g => g.PlaceIds.Contains("gbrain"));
        Assert.Equal("Apps & Extensions", group.Title);
        Assert.Contains(layout.AddRows(all), p => p.Id == "gbrain");
        layout.Add("gbrain", all);
        var store = new MemoryDeviceStore();
        layout.Save(store);
        var loaded = SidebarLayout.Load(store);
        Assert.Equal(["sessions", "gbrain"], loaded.Shown(all));
        Assert.DoesNotContain("gbrain", loaded.Tools(all));
        loaded.Remove("gbrain", all);
        Assert.Contains("gbrain", loaded.Tools(all));
    }

    [Fact]
    public void ToolsExcludesSettingsPlace()
    {
        var all = new List<PlaceInfo>
        {
            new("sessions", "Sessions", false),
            new("tasks", "Tasks", true),
            new("settings", "Settings", true),
            new("plugin-page", "Plugin Page", true),
        };
        var layout = new SidebarLayout();
        Assert.Equal(["tasks"], layout.Tools(all));
        Assert.DoesNotContain(layout.AddRows(all), p => p.Id == SidebarLayout.PluginPagePlaceId);
    }

    [Fact]
    public void PartitionGroupsToolsIntoCategoriesAndPreservesUnknowns()
    {
        var tools = new List<string>
        {
            "quick-actions", "tasks", "files", "terminal", "usage", "marketplace", "profiles", "custom-tool",
        };
        var groups = SidebarToolGroups.Partition(tools);
        Assert.Equal(["Productivity", "Workspace", "Monitor", "Bots & Channels", "Apps & Extensions", "More Tools"], groups.Select(g => g.Title));
        Assert.Equal(["quick-actions", "tasks"], groups[0].PlaceIds);
        Assert.Equal(["files", "terminal"], groups[1].PlaceIds);
        Assert.Equal(["usage"], groups[2].PlaceIds);
        Assert.Equal(["profiles"], groups[3].PlaceIds);
        Assert.Equal(["marketplace"], groups[4].PlaceIds);
        Assert.Equal(["custom-tool"], groups[5].PlaceIds);
    }

    [Fact]
    public void PartitionOmitsEmptyCategories()
    {
        var groups = SidebarToolGroups.Partition(["tasks", "files"]);
        Assert.Equal(["Productivity", "Workspace"], groups.Select(g => g.Title));
    }

    [Fact]
    public void IsToolsHeaderKeyMatchesLegacyAndGroupedKeys()
    {
        Assert.True(SidebarToolGroups.IsToolsHeaderKey("tools"));
        Assert.True(SidebarToolGroups.IsToolsHeaderKey("tools:work"));
        Assert.True(SidebarToolGroups.IsToolsHeaderKey("tools:setup"));
        Assert.False(SidebarToolGroups.IsToolsHeaderKey("pinned"));
    }

    [Fact]
    public void PartitionAssignsCodingRepositoryAndConnectAppsToExpectedGroups()
    {
        var groups = SidebarToolGroups.Partition(["coding-repository", "connect-apps"]);
        Assert.Equal(["Workspace", "Apps & Extensions"], groups.Select(g => g.Title));
        Assert.Equal(["coding-repository"], groups[0].PlaceIds);
        Assert.Equal(["connect-apps"], groups[1].PlaceIds);
    }

    [Fact]
    public void PinnedPlacesStayAboveTheTwoSetupGroups()
    {
        string[] ids = ["messaging", "import-sessions", "phone-calls", "profiles", "webhooks", "connect-apps", "marketplace", "capabilities"];
        var all = ids.Select(id => new PlaceInfo(id, id, true)).ToList();
        var layout = new SidebarLayout { Order = ["profiles", "marketplace"] };
        var groups = SidebarToolGroups.Partition(layout.Tools(all));
        Assert.Equal(["profiles", "marketplace"], layout.Shown(all));
        Assert.Equal(["tools:channels", "tools:setup"], groups.Select(g => g.Key));
        Assert.Equal(["messaging", "phone-calls", "import-sessions"], groups[0].PlaceIds);
        Assert.Equal(["capabilities", "connect-apps", "webhooks"], groups[1].PlaceIds);
    }

    [Fact]
    public void MoveFromAllToolsPersistsAsOnePlaceAndUnpinRestoresTheTool()
    {
        var disk = new MemoryDeviceStore();
        PlaceInfo[] all = [new("sessions", "Sessions", false), new("settings", "Settings", true),
            new("files", "Files", true), new("tasks", "Tasks", true), new("plugin-page", "Host", true)];
        ToolLauncher Panel(SidebarLayout layout) =>
            new(layout.Tools(all).Select(id => new MoreSearch.Item(id, all.Single(p => p.Id == id).Title)));
        var layout = new SidebarLayout();
        var panel = Panel(layout);
        Assert.Equal(["tasks", "files"], panel.Groups.SelectMany(g => g.PlaceIds));
        panel.Filter("documents");
        Assert.Equal("files", panel.OpenId);
        layout.Add(panel.OpenId!, all);
        layout.Add("files", all);
        layout.Save(disk);
        var loaded = SidebarLayout.Load(disk);
        Assert.Equal(["sessions", "files"], loaded.Shown(all));
        Assert.Equal(["tasks"], Panel(loaded).Groups.SelectMany(g => g.PlaceIds));
        loaded.Remove("files", all);
        Assert.Equal(["tasks", "files"], Panel(loaded).Groups.SelectMany(g => g.PlaceIds));
    }

    [Fact]
    public void ShowToolGroupsDefaultsOffAndPersistsRoundTrip()
    {
        var disk = new MemoryDeviceStore();
        var layout = new SidebarLayout();
        Assert.False(layout.ShowToolGroups);
        Assert.Equal("Add to Sidebar", SidebarPage.AddHeaderFor(false));
        Assert.Equal("Pin Above Tools", SidebarPage.AddHeaderFor(true));

        layout.ShowToolGroups = true;
        layout.Save(disk);
        var loaded = SidebarLayout.Load(disk);
        Assert.True(loaded.ShowToolGroups);
    }
}
