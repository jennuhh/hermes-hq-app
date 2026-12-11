using System.Text.Json.Nodes;
using Hermes.Core.Bots;

namespace Hermes.Core.Sessions;

// [v1.0.0] Delta change events (`sessions.changed`, `projects.changed`) and cursor-paged
// `projects.tree` / `projects.project_sessions` wire contracts.
// Empty `{}` payloads from pre-v1.0.0 gateways remain valid.

public sealed record ProfileSessionsChange(
    string Profile,
    long Seq,
    IReadOnlyList<string>? SessionIds,
    IReadOnlyList<string>? DeletedIds,
    bool FullRefresh,
    bool TreeChanged)
{
    public static ProfileSessionsChange? Read(JsonNode? node)
    {
        if (RosterText.Trimmed(node?["profile"]) is not { } profile) return null;
        var seq = RosterText.Count(node?["seq"]) ?? 0;
        IReadOnlyList<string>? sessionIds = node?["session_ids"] is JsonArray sa
            ? [.. sa.Select(RosterText.Trimmed).OfType<string>()] : null;
        IReadOnlyList<string>? deletedIds = node?["deleted_ids"] is JsonArray da
            ? [.. da.Select(RosterText.Trimmed).OfType<string>()] : null;
        return new ProfileSessionsChange(
            profile,
            seq,
            sessionIds,
            deletedIds,
            RosterText.Bool(node?["full_refresh"]) ?? false,
            RosterText.Bool(node?["tree_changed"]) ?? false);
    }
}

public sealed record SessionsChangedDelta(
    IReadOnlyList<string>? Profiles,
    IReadOnlyList<ProfileSessionsChange>? Changes,
    bool? FullRefresh,
    string? BroadcastId)
{
    public bool IsLegacyEmpty => Profiles == null && Changes == null && FullRefresh == null && BroadcastId == null;

    public bool AffectsTree => FullRefresh == true || IsLegacyEmpty
        || (Changes?.Any(c => c.TreeChanged || c.FullRefresh) ?? false);

    public IReadOnlyDictionary<string, HashSet<string>> DeletedByProfile
    {
        get
        {
            var map = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
            foreach (var change in Changes ?? [])
            {
                if (change.DeletedIds is not { Count: > 0 } deleted) continue;
                if (!map.TryGetValue(change.Profile, out var set)) map[change.Profile] = set = [];
                foreach (var id in deleted) set.Add(id);
            }
            return map;
        }
    }

    public IReadOnlyList<string>? TreeAffectedProfiles
    {
        get
        {
            if (FullRefresh == true || IsLegacyEmpty) return Profiles;
            var hit = (Changes ?? []).Where(c => c.TreeChanged || c.FullRefresh).Select(c => c.Profile).Distinct().Order().ToList();
            return hit.Count == 0 ? null : hit;
        }
    }

    public static SessionsChangedDelta Read(JsonNode? node)
    {
        IReadOnlyList<string>? profiles = node?["profiles"] is JsonArray pa
            ? [.. pa.Select(RosterText.Trimmed).OfType<string>()] : null;
        IReadOnlyList<ProfileSessionsChange>? changes = node?["changes"] is JsonArray ca
            ? [.. ca.Select(ProfileSessionsChange.Read).OfType<ProfileSessionsChange>()] : null;
        return new SessionsChangedDelta(
            profiles,
            changes,
            RosterText.Bool(node?["full_refresh"]),
            RosterText.Trimmed(node?["broadcast_id"]));
    }
}

public sealed record ProjectsChangedDelta(
    IReadOnlyList<string>? Profiles,
    IReadOnlyDictionary<string, long>? ProfileSeqs,
    bool? FullRefresh,
    string? BroadcastId)
{
    public bool IsLegacyEmpty => Profiles == null && ProfileSeqs == null && FullRefresh == null && BroadcastId == null;

    public IReadOnlyList<string>? AffectedProfiles
    {
        get
        {
            if (FullRefresh == true || IsLegacyEmpty) return null;
            var set = new HashSet<string>(Profiles ?? [], StringComparer.Ordinal);
            if (ProfileSeqs != null) foreach (var k in ProfileSeqs.Keys) set.Add(k);
            return set.Count == 0 ? null : set.Order().ToList();
        }
    }

    public static ProjectsChangedDelta Read(JsonNode? node)
    {
        IReadOnlyList<string>? profiles = node?["profiles"] is JsonArray pa
            ? [.. pa.Select(RosterText.Trimmed).OfType<string>()] : null;
        Dictionary<string, long>? seqs = null;
        if (node?["profile_seqs"] is JsonObject obj)
        {
            seqs = new Dictionary<string, long>(StringComparer.Ordinal);
            foreach (var (k, v) in obj)
                if (RosterText.Count(v) is { } n) seqs[k] = n;
            if (seqs.Count == 0) seqs = null;
        }
        return new ProjectsChangedDelta(
            profiles,
            seqs,
            RosterText.Bool(node?["full_refresh"]),
            RosterText.Trimmed(node?["broadcast_id"]));
    }
}

public sealed record ProjectTreeLaneInfo(
    string Id,
    string Label,
    string? Path,
    bool IsMain,
    bool IsKanban,
    bool IsGit,
    IReadOnlyList<SidebarSessionRow> Sessions,
    int? SessionCount)
{
    public static ProjectTreeLaneInfo? Read(JsonNode? node, string profile)
    {
        if (RosterText.Trimmed(node?["id"]) is not { } id) return null;
        var rows = new List<SidebarSessionRow>();
        foreach (var raw in node?["sessions"] as JsonArray ?? [])
        {
            if (SidebarSessionRow.From(raw) is not { } row) continue;
            if (row.Profile == "default" && profile != "default" && raw?["profile"] == null && raw?["profile_name"] == null)
                row = row with { Profile = profile };
            rows.Add(row);
        }
        return new ProjectTreeLaneInfo(
            id,
            RosterText.Trimmed(node?["label"]) ?? id,
            RosterText.Trimmed(node?["path"]),
            RosterText.Bool(node?["isMain"]) ?? false,
            RosterText.Bool(node?["isKanban"]) ?? false,
            RosterText.Bool(node?["isGit"]) ?? false,
            rows,
            (int?)(RosterText.Count(node?["sessionCount"]) ?? RosterText.Count(node?["session_count"])));
    }
}

public sealed record ProjectTreeRepoInfo(
    string Id,
    string Label,
    string? Path,
    IReadOnlyList<ProjectTreeLaneInfo> Groups,
    int SessionCount)
{
    public static ProjectTreeRepoInfo? Read(JsonNode? node, string profile)
    {
        if (RosterText.Trimmed(node?["id"]) is not { } id) return null;
        var groups = (node?["groups"] as JsonArray ?? [])
            .Select(g => ProjectTreeLaneInfo.Read(g, profile))
            .OfType<ProjectTreeLaneInfo>()
            .ToList();
        var count = (int?)(RosterText.Count(node?["sessionCount"]) ?? RosterText.Count(node?["session_count"]))
            ?? groups.Sum(g => g.Sessions.Count);
        return new ProjectTreeRepoInfo(id, RosterText.Trimmed(node?["label"]) ?? id, RosterText.Trimmed(node?["path"]), groups, count);
    }
}

public sealed record ProjectSessionsPageResult(
    string ProjectId,
    IReadOnlyList<ProjectTreeRepoInfo> Repos,
    IReadOnlyList<SidebarSessionRow> Sessions,
    bool HasMore,
    string? NextCursor,
    int? SessionCount)
{
    public static ProjectSessionsPageResult Read(JsonNode? node, string projectId, string profile)
    {
        var projectObj = node?["project"] ?? node;
        var repos = ((projectObj?["repos"] as JsonArray) ?? (node?["repos"] as JsonArray) ?? [])
            .Select(r => ProjectTreeRepoInfo.Read(r, profile))
            .OfType<ProjectTreeRepoInfo>()
            .ToList();
        var direct = ((node?["sessions"] as JsonArray) ?? (projectObj?["sessions"] as JsonArray) ?? [])
            .Select(raw =>
            {
                if (SidebarSessionRow.From(raw) is not { } row) return null;
                if (row.Profile == "default" && profile != "default" && raw?["profile"] == null && raw?["profile_name"] == null)
                    row = row with { Profile = profile };
                return row;
            })
            .OfType<SidebarSessionRow>()
            .ToList();
        var sessions = direct.Count > 0 ? direct : repos.SelectMany(r => r.Groups.SelectMany(g => g.Sessions)).ToList();
        return new ProjectSessionsPageResult(
            RosterText.Trimmed(projectObj?["id"]) ?? projectId,
            repos,
            sessions,
            RosterText.Bool(node?["hasMore"]) ?? RosterText.Bool(node?["has_more"]) ?? RosterText.Bool(projectObj?["hasMore"]) ?? false,
            RosterText.Trimmed(node?["nextCursor"]) ?? RosterText.Trimmed(node?["next_cursor"])
                ?? RosterText.Trimmed(projectObj?["nextCursor"]) ?? RosterText.Trimmed(projectObj?["next_cursor"]),
            (int?)(RosterText.Count(node?["sessionCount"]) ?? RosterText.Count(node?["session_count"]) ?? RosterText.Count(projectObj?["sessionCount"])));
    }
}
