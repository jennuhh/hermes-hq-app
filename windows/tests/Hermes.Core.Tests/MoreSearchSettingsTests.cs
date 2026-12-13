using Hermes.Core.BotPages;
using Hermes.Core.Settings;
using Hermes.Core.Shell;

namespace Hermes.Core.Tests;

/// Open Quickly / More search's Settings group (App/Pages/More/MoreSearchUI.swift:242-251 and
/// HermesKit/Pages/More/MoreSearch.swift:104-109 at 93f984bb1): the Settings index without its file actions, found as
/// Settings' own search finds it (exact labels first, then pages, then other rows, at most six), each row
/// "Settings › <context>" ("Settings" for a page with no context). A picked row opens its entry's target in Settings
/// (MacOpenQuickly.swift:450-461, MoreSearchUI.swift:337-343), not its id.
public class MoreSearchSettingsTests
{
    private static IReadOnlyList<MoreSearch.Group> Find(string query) =>
        MoreSearch.Results(query, [], [], [], MoreSearch.SettingsShown(SettingsSearch.Index), []);

    private static MoreSearch.Group? SettingsGroup(string query) =>
        Find(query).SingleOrDefault(g => g.Kind == MoreSearch.Kind.Settings);

    [Fact]
    public void DirectProjectsAreDistinctFromTheDefaultFolderPreference()
    {
        var groups = MoreSearch.Results("project", [], [], [], MoreSearch.SettingsShown(SettingsSearch.Index), [],
            projects: [new("/studio/site", "Site"), new("/studio/site", "Site"), new("/personal/site", "Site"), new("home", "Home")]);
        var projects = Assert.Single(groups, group => group.Kind == MoreSearch.Kind.Projects);
        Assert.Equal(["studio/site", "personal/site"], projects.Rows.Select(row => row.Detail));
        Assert.Equal(new OpenQuickly.OpenProject("/personal/site"), OpenQuickly.Route(projects.Kind, projects.Rows[1]));
        Assert.Contains(groups, group => group.Kind == MoreSearch.Kind.Settings && group.Rows.Any(row => row.Id == "app:default-folder"));
    }

    [Fact]
    public void TheIndexWithoutItsFileActions()
    {
        var shown = MoreSearch.SettingsShown(SettingsSearch.Index);
        Assert.DoesNotContain(shown, e => e.Id.StartsWith("action:", StringComparison.Ordinal));
        Assert.DoesNotContain(shown, e => SettingsSearch.ActionId(e.Target) != null);
        Assert.Equal(SettingsSearch.Index.Where(e => SettingsSearch.ActionId(e.Target) == null).Select(e => e.Id), shown.Select(e => e.Id));
        Assert.Contains(shown, e => e.Id == "app:ui-scale");
    }

    [Theory]
    [InlineData("samplehost API key")]
    [InlineData("samplehst")]
    [InlineData("Caller ID")]
    [InlineData("Voice connection")]
    [InlineData("Phone Calls Setup")]
    public void CallingSetupHasOneDirectResultInsideVoice(string query)
    {
        var row = Assert.Single(SettingsGroup(query)!.Rows);
        Assert.Equal(new MoreSearch.Item("app:phone-calls", "Phone Calls Setup", "Settings › Voice"), row);
        var entry = Assert.Single(SettingsSearch.Index, e => e.Id == row.Id);
        Assert.Equal("voice:phone-calls", entry.Target);
        Assert.Equal(SettingsCategory.Gateway, SettingsSearch.Category(entry.Target));
        Assert.Null(SettingsSearch.SidebarPlace(entry.Target));
    }

    [Fact]
    public void ARowIsItsLabelUnderSettingsAndItsPlace()
    {
        var group = SettingsGroup("ui scale");
        Assert.NotNull(group);
        Assert.Equal([new MoreSearch.Item("app:ui-scale", "UI Scale", "Settings › Appearance"), new MoreSearch.Item("app:density", "Density", "Settings › Appearance")],
            group.Rows);
        Assert.Equal("Settings", MoreSearch.Title(group.Kind));
    }

    /// "about": the About page first (no context, so just "Settings"), then the rows on About in the index's order.
    [Fact]
    public void PagesFirstThenIndexOrder()
    {
        var group = SettingsGroup("about")!;
        Assert.Equal(["page:about", "app:diagnostics", "app:detailed-log", "app:licenses"], group.Rows.Select(r => r.Id));
        Assert.Equal("Settings", group.Rows[0].Detail);
        Assert.Equal("Settings › About", group.Rows[1].Detail);
        Assert.Equal(group.Rows.Count, group.Total);
    }

    /// Settings' own order, not More's scores: Share Logs (a title word "logs") stays after the two rows above it.
    [Fact]
    public void NotReRankedByMoreScores()
    {
        Assert.Equal(["app:diagnostics", "app:detailed-log", "app:share-logs"], SettingsGroup("logs")!.Rows.Select(r => r.Id));
    }

    /// The file actions are About's buttons, not Open Quickly rows (MoreSearchUI.swift:243 drops `.action`).
    [Theory]
    [InlineData("export", new string[0])]
    [InlineData("import", new[] { "more:import-sessions" })]
    [InlineData("factory", new[] { "app:theme" })]
    [InlineData("backup", new string[0])]
    [InlineData("reset", new[] { "app:sound" })]   // Sound's "preset", as the Mac's substring match finds it
    public void NoFileActionRows(string query, string[] ids)
    {
        Assert.DoesNotContain(Find(query).SelectMany(g => g.Rows), r => r.Id.StartsWith("action:", StringComparison.Ordinal));
        Assert.Equal(ids, SettingsGroup(query)?.Rows.Select(r => r.Id) ?? []);
    }

    /// The word "Settings" in a row's detail is not something to find it by (the Mac matches label, place and keywords).
    [Fact]
    public void TheWordSettingsAloneFindsNoSettingsRow() => Assert.Null(SettingsGroup("settings"));

    [Fact]
    public void AtMostSixRows()
    {
        var group = SettingsGroup("a")!;
        Assert.Equal(MoreSearch.Limit, group.Rows.Count);
        Assert.Equal(MoreSearch.Limit, group.Total);
    }

    /// A picked row opens its entry's target in Settings ("row:ui-scale", "about", "about:detailed-log"), not its id.
    [Theory]
    [InlineData("UI   Scále", "app:ui-scale", "row:ui-scale")]
    [InlineData("Tile Model", "page:tile-model", "tile-model")]
    [InlineData("Check Automatically", "app:plugin-update-checks", "row:plugin-update-checks")]
    [InlineData("Check for Plugin Updates", "app:check-plugin-updates", "row:check-plugin-updates")]
    [InlineData("auto send", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("background work", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("longer tasks", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("detail or correction", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("current reply finishes", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("ctrl+enter", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("steer", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("queue", "app:send-while-busy", "row:send-while-busy")]
    [InlineData("text size", "app:ui-scale", "row:ui-scale")]
    [InlineData("smaller rows", "app:density", "row:density")]
    [InlineData("default project folder", "app:default-folder", "sessions")]
    [InlineData("about", "page:about", "about")]
    [InlineData("verbose", "app:detailed-log", "about:detailed-log")]
    [InlineData("tapback", "app:message-reactions", "row:message-reactions")]
    [InlineData("rose pine", "app:theme", "theme")]
    [InlineData("Haze", "app:theme", "theme")]
    [InlineData("Haze Light", "app:theme", "theme")]
    [InlineData("Haze Dark", "app:theme", "theme")]
    [InlineData("Factory", "app:theme", "theme")]
    [InlineData("Factory Light", "app:theme", "theme")]
    [InlineData("Factory Dark", "app:theme", "theme")]
    public void APickedRowOpensItsTargetInSettings(string query, string id, string target)
    {
        var row = SettingsGroup(query)!.Rows[0];
        Assert.Equal(id, row.Id);
        Assert.Equal(new OpenQuickly.OpenSettings(target), OpenQuickly.Route(MoreSearch.Kind.Settings, row));
    }

    [Fact]
    public void AnUnknownSettingOpensNothing() =>
        Assert.Null(OpenQuickly.Route(MoreSearch.Kind.Settings, new MoreSearch.Item("theme", "Theme")));

    /// Every row the group can show routes somewhere in Settings.
    [Fact]
    public void EveryShownEntryRoutes()
    {
        foreach (var e in MoreSearch.SettingsShown(SettingsSearch.Index))
            Assert.Equal(new OpenQuickly.OpenSettings(e.Target),
                OpenQuickly.Route(MoreSearch.Kind.Settings, MoreSearch.SettingsItem(e)));
    }

    [Theory]
    [InlineData("profiles", "Bot Profiles", "Bot Profiles")]
    [InlineData("messaging", "Messaging", "signal")]
    [InlineData("capabilities", "Capabilities", "abilities")]
    [InlineData("webhooks", "Webhooks", "hooks")]
    [InlineData("import-sessions", "Import Sessions", "Import Sessions")]
    public void SidebarShortcutsKeepTheirSettingsAliasesAndOpenOnce(string id, string label, string query)
    {
        var groups = MoreSearch.Results(query, [new(id, label)], [], [], MoreSearch.SettingsShown(SettingsSearch.Index), []);
        var group = Assert.Single(groups);
        Assert.Equal(MoreSearch.Kind.GoTo, group.Kind);
        Assert.Equal(new OpenQuickly.OpenPlace(id), OpenQuickly.Route(group.Kind, Assert.Single(group.Rows)));
        var tools = new ToolLauncher([new(id, label)]);
        tools.Filter(query);
        Assert.Equal(id, Assert.Single(Assert.Single(tools.Groups).PlaceIds));
        Assert.Equal(id, tools.OpenId);
    }

    [Fact]
    public void GBrainOpensDirectlyWhileItsProactivitySettingStaysSeparate()
    {
        MoreSearch.Item[] pages = [new("gbrain", "GBrain"), new("plugin-page", "Plugin Page")];
        var tools = new ToolLauncher(pages.Where(p => p.Id == "gbrain"));
        foreach (var query in new[] { "GBrain", "g brain", "knowledge graph", "knowledge base", "backlinks", "saved facts", "recall" })
        {
            var groups = MoreSearch.Results(query, pages, [], [], MoreSearch.SettingsShown(SettingsSearch.Index), []);
            var go = Assert.Single(groups, g => g.Kind == MoreSearch.Kind.GoTo);
            Assert.Equal(new OpenQuickly.OpenPlace("gbrain"), OpenQuickly.Route(go.Kind, Assert.Single(go.Rows)));
            tools.Filter(query);
            Assert.Equal("gbrain", tools.OpenId);
        }
        var setting = Assert.Single(SettingsGroup("gbrain")!.Rows);
        Assert.Equal(new OpenQuickly.OpenSettings(ProactivityBeta.SubpagePrefix + "sources"), OpenQuickly.Route(MoreSearch.Kind.Settings, setting));
    }

    [Fact]
    public void ThePluginHostNeedsAnArgumentAndIsNotASearchDestination()
    {
        Assert.Empty(MoreSearch.Results("plugin page", [new("plugin-page", "Plugin Page")], [], [], [], []));
    }

    [Fact]
    public void ExactNamesWinBeforeEitherResultsLimit()
    {
        var pages = Enumerable.Range(0, 10).Select(n => new MoreSearch.Item($"page-{n}", $"Files {n}"));
        var rows = pages.Select(p => new SettingsSearchEntry(p.Id, p.Title, "", [], p.Id, true))
            .Append(new("setting", "Files", "Chat", [], "row:files")).ToList();
        Assert.Equal("setting", Assert.Single(SettingsSearch.Results("files", rows, limit: 1)).Id);
        var groups = MoreSearch.Results("files", pages.Append(new("files", "Files")), [], [], rows, []);
        Assert.Equal("files", groups[0].Rows[0].Id);
        Assert.Equal("setting", groups[1].Rows[0].Id);
    }
}
