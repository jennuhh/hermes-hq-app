using Hermes.Core.Sessions;

namespace Hermes.Core.Tests;

public sealed class ProjectDirectoryTests
{
    private static SessionProject Project(string path, string title = "Website", bool auto = false, int? count = null) =>
        new(path, title, path, [path], auto) { SessionCount = count };

    private static SessionSummary Chat(string title, int time, SessionStatus status = SessionStatus.Idle, bool unread = false) =>
        new() { Profile = "ivy", Cwd = "/studio/site", Title = title, Id = title, Status = status, Unread = unread,
            LastActive = DateTimeOffset.FromUnixTimeSeconds(time), IsRunning = status == SessionStatus.Working };

    private static SessionListInput Directory(Dictionary<string, List<SessionProject>> byProfile, List<SessionSummary>? chats = null,
        string? bot = null) => new()
    {
        ProjectsByProfile = byProfile, Projects = SessionProjects.MenuEntries(byProfile, ["ivy", "otto"]),
        Prefs = new SessionsViewPrefs { GroupBy = SessionGroupBy.Project }, Live = chats ?? [], BotFilter = bot,
    };

    [Fact]
    public void SavedFoldersSurviveAnAccountWithoutAnyChats()
    {
        var input = Directory(new()
        {
            ["ivy"] = [Project("/studio/site", count: 0), Project("/found", auto: true)],
            ["otto"] = [Project("/personal/site"), Project("/studio/site", count: 0)],
        });
        var groups = SessionListPipeline.Groups(input);
        Assert.Equal(2, groups.Count);
        var studio = Assert.Single(groups, g => ProjectDirectory.Matches(g, "WEBSITE studio"));
        Assert.Equal("studio/site", studio.DistinguishingPath);
        Assert.Equal("No chats yet", ProjectDirectory.Digest(studio, true));
        Assert.Equal("No recent chats", ProjectDirectory.Status(Assert.Single(groups, g => ProjectDirectory.Matches(g, "Personal"))));
        input.Prefs.StatusFilter.Add(SessionStatus.Working);
        Assert.Empty(SessionListPipeline.Groups(input));
        input.Prefs.StatusFilter.Clear();
        input.Prefs.ProjectFilter.Add("/studio/site");
        Assert.Equal("/studio/site", Assert.Single(SessionListPipeline.Groups(input)).PageKey);
    }

    [Fact]
    public void ScopeLimitsRegisteredFoldersAndStartBots()
    {
        var input = Directory(new()
        {
            ["ivy"] = [Project("/studio/site")], ["otto"] = [Project("/personal/site"), Project("/studio/site")],
        }, bot: "ivy");
        Assert.Equal("/studio/site", SessionListPipeline.ProjectKey(Assert.Single(SessionListPipeline.Groups(input)).Id));
        Assert.Equal(["ivy"], ProjectDirectory.Holders("/studio/site", input.ProjectsByProfile, ["ivy", "wren"]));
        Assert.Empty(ProjectDirectory.Holders("id:ivy/unknown", input.ProjectsByProfile, ["ivy"]));
        Assert.Empty(ProjectDirectory.Holders("/missing", input.ProjectsByProfile, ["ivy"]));
        Assert.Null(ProjectDirectory.Folder(SessionProjects.HomeKey));
        Assert.Null(ProjectDirectory.Folder("id:ivy/unknown"));
    }

    [Fact]
    public void DirectoryPreviewAndPageAgreeOnTheLeadingChatAndTime()
    {
        var input = Directory(new() { ["ivy"] = [Project("/studio/site")] },
            [Chat("Quiet", 500), Chat("Running", 400, SessionStatus.Working), Chat("Newer", 300, unread: true),
             Chat("Earlier", 200, unread: true), Chat("Question", 100, SessionStatus.NeedsInput, unread: true)]);
        var group = Assert.Single(SessionListPipeline.Groups(input));
        Assert.Empty(group.Sessions);
        Assert.Equal((1, 2, 1), (group.Needs, group.Ready, group.Busy));
        Assert.Equal(100, group.Newest!.Value.ToUnixTimeSeconds());
        Assert.Equal("Needs you · Question", ProjectDirectory.Digest(group, true));
        Assert.Equal("Needs you", ProjectDirectory.Digest(group, false));
        input.Prefs.ProjectFilter.Add("/studio/site");
        Assert.Equal(group.LatestTitle, SessionListPipeline.Groups(input)[1].Sessions[0].Title);
        input.Prefs.ProjectFilter.Clear();
        input.Live.RemoveAt(4);
        Assert.Equal("2 new · Newer", ProjectDirectory.Digest(Assert.Single(SessionListPipeline.Groups(input)), true));
        input.Live.RemoveRange(2, 2);
        Assert.Equal("Working · Running", ProjectDirectory.Digest(Assert.Single(SessionListPipeline.Groups(input)), true));
        input.Live.RemoveAt(1);
        var quiet = Assert.Single(SessionListPipeline.Groups(input));
        Assert.Equal("Quiet", ProjectDirectory.Digest(quiet, true));
        Assert.Null(ProjectDirectory.Digest(quiet, false));
    }

    [Fact]
    public void ADisambiguatingPathReplacesThePreviewButKeepsTheLeadingActivity()
    {
        var input = Directory(new() { ["ivy"] = [Project("/studio/site"), Project("/personal/site")] },
            [Chat("Private detail", 100), Chat("Question", 200, SessionStatus.NeedsInput)]);
        var group = Assert.Single(SessionListPipeline.Groups(input), g => g.DistinguishingPath == "studio/site");
        Assert.Equal("Needs you", ProjectDirectory.Digest(group, true));
        Assert.Equal("Needs you", ProjectDirectory.Activity(group with { Ready = 3, Busy = 2 }));
        Assert.Null(ProjectDirectory.Digest(group with { Needs = 0 }, true));
        Assert.Null(ProjectDirectory.Activity(new SessionGroup { Id = "empty", Title = "Empty", VerifiedEmpty = true }));
    }

    [Fact]
    public void IdentitySupportsUnicodeStableTintAndDistinctNestedPaths()
    {
        Assert.Equal("FG", ProjectDirectory.Initials("Field Guide"));
        Assert.Equal("É", ProjectDirectory.Initials("Édition"));
        Assert.Equal("東", ProjectDirectory.Initials("東京"));
        Assert.Equal("", ProjectDirectory.Initials("…"));
        Assert.Equal(ProjectDirectory.TintIndex("/studio/site"), ProjectDirectory.TintIndex("/STUDIO/site"));
        var paths = ProjectDirectory.Distinguish([new("/one/docs/site", "Site"), new("/two/docs/site", "site"),
            new("/three/site", "Site"), new("/unique", "Other")]);
        Assert.Equal("one/docs/site", paths["/one/docs/site"]);
        Assert.Equal("two/docs/site", paths["/two/docs/site"]);
        Assert.Equal("three/site", paths["/three/site"]);
        Assert.False(paths.ContainsKey("/unique"));
        Assert.Equal("Site · three/site", ProjectDirectory.DisplayName(new("/three/site", "Site"), paths));
    }
}
