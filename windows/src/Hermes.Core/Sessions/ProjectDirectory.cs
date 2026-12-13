using System.Globalization;
using System.Text;

namespace Hermes.Core.Sessions;

/// Folder identity and words shared by the directory, selectors and search. A display name is never a route.
public static class ProjectDirectory
{
    public static string? Folder(string key) =>
        key == SessionProjects.HomeKey || key.StartsWith("id:", StringComparison.Ordinal) ? null : key;

    public static string Initials(string name)
    {
        var words = name.Split([' ', '\t', '-', '_', '/', '.'], StringSplitOptions.RemoveEmptyEntries);
        return string.Concat(words.Select(word => StringInfo.GetNextTextElement(word))
            .Where(s => Rune.IsLetterOrDigit(Rune.GetRuneAt(s, 0))).Take(2)).ToUpperInvariant();
    }

    // Matches the six stable project tints in App/Sessions/ProjectCard.swift, including the UTF-8 hash.
    public static int TintIndex(string key)
    {
        ulong hash = 14695981039346656037;
        foreach (var b in Encoding.UTF8.GetBytes(key.ToLowerInvariant()))
            hash = unchecked((hash ^ b) * 1099511628211);
        return (int)(hash % 6);
    }

    /// Compare against the entire directory before filtering, so the suffix survives a search.
    public static Dictionary<string, string> Distinguish(IEnumerable<SessionProjectEntry> entries)
    {
        var result = new Dictionary<string, string>();
        foreach (var set in entries.DistinctBy(e => e.Key).GroupBy(e => e.Label.Trim(), StringComparer.CurrentCultureIgnoreCase))
        {
            if (set.Count() < 2) continue;
            var paths = set.ToDictionary(e => e.Key, e => e.Key.Split('/', StringSplitOptions.RemoveEmptyEntries));
            var remaining = paths.Keys.ToHashSet();
            for (var n = 1; remaining.Count > 0; n++)
            {
                string Suffix(string key) => key == SessionProjects.HomeKey ? "Outside projects"
                    : n > paths[key].Length ? key : string.Join('/', paths[key].TakeLast(n));
                foreach (var group in remaining.GroupBy(Suffix, StringComparer.Ordinal).ToList())
                {
                    if (group.Count() != 1 && n <= paths[group.First()].Length) continue;
                    foreach (var key in group)
                    {
                        result[key] = group.Count() == 1 ? group.Key : key;
                        remaining.Remove(key);
                    }
                }
            }
        }
        return result;
    }

    public static string DisplayName(SessionProjectEntry entry, IReadOnlyDictionary<string, string> suffixes) =>
        suffixes.TryGetValue(entry.Key, out var suffix) ? $"{entry.Label} · {suffix}" : entry.Label;

    public static bool Matches(SessionGroup group, string query)
    {
        if (SessionListPipeline.ProjectKey(group.Id) is not { } key) return false;
        var haystack = group.Title + "\n" + Folder(key);
        return query.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)
            .All(word => haystack.Contains(word, StringComparison.CurrentCultureIgnoreCase));
    }

    /// Unknown counts are common on older gateways and in limited recent history.
    public static HashSet<string> VerifiedEmpty(SessionListInput input) =>
        input.ProjectsByProfile.SelectMany(pair => pair.Value.Select(p => (Key: SessionProjects.KeyOf(p, pair.Key), Project: p)))
            .GroupBy(x => x.Key).Where(g => g.All(x => x.Project.SessionCount == 0 && x.Project.HasMore != true))
            .Select(g => g.Key).ToHashSet();

    public static string? Activity(SessionGroup group)
    {
        if (group.Needs > 0) return group.Needs == 1 ? "Needs you" : $"{group.Needs} need you";
        if (group.Ready > 0) return group.Ready == 1 ? "New" : $"{group.Ready} new";
        if (group.Busy > 0) return group.Busy == 1 ? "Working" : $"{group.Busy} working";
        return null;
    }

    public static string? Status(SessionGroup group) =>
        Activity(group) ?? (group.Total > 0 ? null : group.VerifiedEmpty ? "No chats yet" : "No recent chats");

    /// The distinguishing path occupies the preview slot. Never repeat "Recent" beside a timestamp.
    public static string? Digest(SessionGroup group, bool showTitle)
    {
        var state = Status(group);
        if (!showTitle || group.DistinguishingPath != null || string.IsNullOrWhiteSpace(group.LatestTitle)) return state;
        return state == null ? group.LatestTitle : $"{state} · {group.LatestTitle}";
    }

    /// Only offer bots registered to this folder. Selecting a project should never silently start in Home.
    public static List<string> Holders(string key, IReadOnlyDictionary<string, List<SessionProject>> byProfile,
        IEnumerable<string> visibleBots) => visibleBots.Where(bot => key == SessionProjects.HomeKey ||
            (Folder(key) != null && byProfile.TryGetValue(bot, out var projects) &&
             projects.Any(p => SessionProjects.KeyOf(p, bot) == key))).Distinct().ToList();
}
