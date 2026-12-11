using System.Globalization;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Briefs;

/// Compact one-line summary of overnight/missed cron deliveries since the user last left main chat.
public sealed record SinceAwaySummary(
    int Count,
    string Line,
    DateTimeOffset LatestTimestamp,
    IReadOnlyList<string> JobNames);

/// Builds and persists per-scope "Since you were here" state without hitting the server.
public static class SinceYouWereHere
{
    private const string LastSeenPrefix = "hq.briefs.lastSeen.";
    private const string DismissedPrefix = "hq.briefs.dismissed.";
    private static readonly TimeSpan DefaultLookback = TimeSpan.FromHours(12);

    public static IPreferences? Store { get; set; }
    public static event Action? Changed;

    public static DateTimeOffset? GetLastSeen(string scope, IPreferences? store = null) =>
        ReadTime((store ?? Store)?.Get(LastSeenPrefix + scope));

    public static void RecordSeen(string scope, DateTimeOffset atUtc, IPreferences? store = null)
    {
        var prefs = store ?? Store;
        if (prefs == null || string.IsNullOrWhiteSpace(scope)) return;
        prefs.Set(LastSeenPrefix + scope, atUtc.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture));
    }

    public static DateTimeOffset? GetDismissedAt(string scope, IPreferences? store = null) =>
        ReadTime((store ?? Store)?.Get(DismissedPrefix + scope));

    public static void Dismiss(string scope, DateTimeOffset throughUtc, IPreferences? store = null)
    {
        var prefs = store ?? Store;
        if (prefs == null || string.IsNullOrWhiteSpace(scope)) return;
        prefs.Set(DismissedPrefix + scope, throughUtc.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture));
        if (store == null) Changed?.Invoke();
    }

    public static SinceAwaySummary? Build(
        IReadOnlyList<BriefEntry> entries,
        DateTimeOffset? lastSeenUtc,
        DateTimeOffset? dismissedThroughUtc,
        DateTimeOffset nowUtc,
        string? profile = null)
    {
        if (entries.Count == 0) return null;
        var cutoff = lastSeenUtc ?? (nowUtc - DefaultLookback);
        if (dismissedThroughUtc is { } d && d > cutoff) cutoff = d;

        var hasProfile = !string.IsNullOrWhiteSpace(profile);
        var recent = entries
            .Where(e => (!hasProfile || string.Equals(e.Profile, profile, StringComparison.OrdinalIgnoreCase))
                && e.Timestamp > cutoff)
            .OrderByDescending(e => e.Timestamp)
            .ThenByDescending(e => e.Sequence)
            .ToList();
        if (recent.Count == 0) return null;

        var jobs = new List<string>();
        var seenJobs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var e in recent)
        {
            var job = string.IsNullOrWhiteSpace(e.JobName) ? "Brief" : e.JobName.Trim();
            if (seenJobs.Add(job)) jobs.Add(job);
        }

        string line;
        if (recent.Count == 1)
        {
            var first = recent[0];
            var snippet = FirstLineSnippet(first.Body, 64);
            line = snippet.Length > 0
                ? $"Since you were here: {jobs[0]} · {snippet}"
                : $"Since you were here: 1 update from {jobs[0]}";
        }
        else
        {
            var topJobs = jobs.Take(3).ToList();
            var suffix = jobs.Count > 3 ? $" (+{jobs.Count - 3} more)" : "";
            line = $"Since you were here: {recent.Count} updates · {string.Join(" · ", topJobs)}{suffix}";
        }

        return new SinceAwaySummary(recent.Count, line, recent[0].Timestamp, jobs);
    }

    private static DateTimeOffset? ReadTime(string? raw) =>
        long.TryParse(raw, NumberStyles.Integer, CultureInfo.InvariantCulture, out var seconds) && seconds > 0
            ? DateTimeOffset.FromUnixTimeSeconds(seconds)
            : null;

    private static string FirstLineSnippet(string? body, int maxChars)
    {
        if (string.IsNullOrWhiteSpace(body)) return "";
        var first = body.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries).FirstOrDefault() ?? "";
        var clean = string.Join(" ", first.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries));
        if (clean.Length <= maxChars) return clean;
        return clean[..(maxChars - 1)].TrimEnd() + "…";
    }
}
