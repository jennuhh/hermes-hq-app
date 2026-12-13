using Hermes.Core.Composer;
using Hermes.Core.Model;
using Hermes.Core.QuickActions;
using Hermes.Core.Tasks;
using Hermes.Core.Transcripts;
using Hermes.Core.Workspace;

namespace Hermes.Core.Shell;

/// All Tools uses the same local values as the Mac's App/Pages/More/MoreTileDetails.swift.
public static class ToolSummary
{
    public static string Tasks(IReadOnlyList<TodoTask> tasks, DateTimeOffset now, TimeZoneInfo zone)
    {
        var today = TodoDates.LocalDay(now, zone);
        int open = 0, due = 0;
        foreach (var task in tasks)
        {
            if (task.IsDone) continue;
            open++;
            if (TodoDates.Due(task.Due, zone) is { } whenDue && TodoDates.LocalDay(whenDue.Date, zone) == today)
                due++;
        }
        return due > 0 ? $"{due} due today" : $"{open} open";
    }

    public static string? Favorites(IKeyValueStore store, string accountId, IReadOnlyList<Bot>? roster)
    {
        // Load() may write a recovery copy. A preview never modifies the list or seeds the user's first visit.
        var list = store.Get(QuickTileStore.Key) is { } raw ? QuickTileStore.Decode(raw) : new QuickTileList();
        if (list == null) return null;
        var first = roster?.FirstOrDefault();
        var shown = QuickTileStore.ListToShow(list, first == null ? null : (first.Name, first.DisplayName)).List;
        var bots = roster?.GroupBy(b => b.Name).ToDictionary(g => g.Key, g => g.First().DisplayName);
        var world = new QuickTileWorld(Bots: bots, CurrentGatewayId: accountId);
        var count = shown.Tiles.Count(t => t.Known != QuickTileKind.Section && !QuickTileRules.IsOtherGateway(t, world));
        if (count == 0) return null;
        if (QuickTileStore.IsUneditedStarter(shown)) return count == 1 ? "1 action" : $"{count} actions";
        return $"{count} saved";
    }

    public static (string? Files, string? Changes) Workspace(IPreferences prefs, string accountId, IReadOnlyList<Bot> bots)
    {
        var choices = bots.Where(b => !b.Hidden).ToList();
        var profile = WorkspaceVisit.ReadBot(prefs, accountId, choices);
        var name = profile != "default" && prefs.Get(WorkspaceVisit.BotKey(accountId)) == profile
            ? choices.FirstOrDefault(b => b.Name == profile)?.DisplayName : null;
        // Show only the fact that a folder was chosen, never a path or chat title.
        return (WorkspaceRoot.Chosen(prefs, accountId, profile) != null ? "Custom folder" : name, name);
    }
}
