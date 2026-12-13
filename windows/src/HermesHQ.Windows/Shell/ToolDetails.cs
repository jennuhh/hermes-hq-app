using Hermes.Core;
using Hermes.Core.Shell;
using HermesHQ.Features.Bots;
using HermesHQ.Features.Briefs;
using HermesHQ.Features.Insights;
using HermesHQ.Features.QuickActions;
using HermesHQ.Features.Tasks;
using HermesHQ.Features.Transcript;
using HermesHQ.Services;

namespace HermesHQ.Shell;

/// Snapshot for the current window's All Tools panel. A missing detail means no local value is known yet.
internal static class ToolDetails
{
    internal static IReadOnlyDictionary<string, string> Snapshot(HermesClient? client, ListsHub? hub)
    {
        var details = new Dictionary<string, string>();
        if (client == null || client != AppState.Client || hub == null || hub.Client != client) return details;

        var roster = hub.Bots.HasRoster ? hub.Bots.Rows.Select(row => row.Model).ToList() : null;
        if (ToolSummary.Favorites(QuickActionsFeature.Store, client.AccountId, roster) is { } favorites)
            details[QuickActionsFeature.PlaceId] = favorites;
        if (TasksHub.LoadedTasks(client) is { } tasks)
            details["tasks"] = ToolSummary.Tasks(tasks, DateTimeOffset.Now, TimeZoneInfo.Local);
        if (BriefsHub.LoadedUnreadCount(client) is int unread && unread > 0)
            details["briefs"] = $"{unread} unread";
        if (TilesPage.LoadedPinnedCount(client) is int count)
            details["tiles"] = $"{count} pinned";
        if (client.Bots is { } bots)
        {
            var (files, changes) = ToolSummary.Workspace(FilePreferences.Shared, client.AccountId, bots);
            if (files != null) details["files"] = files;
            if (changes != null) details["review"] = changes;
        }
        return details;
    }
}
