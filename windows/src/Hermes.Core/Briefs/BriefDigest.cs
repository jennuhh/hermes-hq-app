using System.Text;

namespace Hermes.Core.Briefs;

/// One cron delivery stored in the Briefs pane.
public sealed record BriefEntry(
    string Id,
    string JobName,
    string Body,
    DateTimeOffset Timestamp,
    string Profile,
    string SessionId,
    long? RowId = null,
    long Sequence = 0,
    string? JobId = null,
    string? DocumentPath = null,
    bool IsFullBody = true);

/// Display row inside a job group in the Briefs pane.
public abstract record BriefRow;

/// A single non-collapsed brief entry.
public sealed record BriefSingleRow(BriefEntry Entry) : BriefRow;

/// N consecutive quiet (near-identical/repetitive) deliveries collapsed into one expandable summary row.
public sealed record BriefDigestRow(string JobName, IReadOnlyList<BriefEntry> Entries) : BriefRow
{
    public string Summary => $"{JobName} · {Entries.Count} ticks · quiet";
    public DateTimeOffset LatestTimestamp => Entries[0].Timestamp;
    public DateTimeOffset EarliestTimestamp => Entries[^1].Timestamp;
    public string CollapseKey => $"{JobName}|{Entries[0].Id}|{Entries[^1].Id}";
}

/// Collapses consecutive quiet deliveries from the same job using a simple same-prefix + similar-length heuristic.
public static class BriefDigest
{
    private const double MinLengthRatio = 0.75;
    private const int ShortLengthTolerance = 24;
    private const int MaxPrefixWindow = 24;
    private const double MinPrefixFraction = 0.60;

    /// Returns true when two delivery bodies are near-identical/repetitive ("quiet").
    public static bool AreQuietPeers(string a, string b)
    {
        var na = Normalize(a);
        var nb = Normalize(b);

        if (na.Length == 0 && nb.Length == 0) return true;
        if (na.Length == 0 || nb.Length == 0) return false;
        if (string.Equals(na, nb, StringComparison.Ordinal)) return true;

        var minLen = Math.Min(na.Length, nb.Length);
        var maxLen = Math.Max(na.Length, nb.Length);

        var similarLength = (double)minLen / maxLen >= MinLengthRatio || (maxLen - minLen) <= ShortLengthTolerance;
        if (!similarLength) return false;

        var lcp = LongestCommonPrefix(na, nb);
        var requiredPrefix = Math.Min(MaxPrefixWindow, (int)Math.Ceiling(minLen * MinPrefixFraction));
        return lcp >= Math.Max(1, requiredPrefix);
    }

    /// Collapses consecutive quiet deliveries in a job's newest-first entry list into `BriefDigestRow` items.
    public static IReadOnlyList<BriefRow> Collapse(string jobName, IReadOnlyList<BriefEntry> entries)
    {
        if (entries.Count == 0) return [];
        var rows = new List<BriefRow>(entries.Count);
        var i = 0;
        while (i < entries.Count)
        {
            var anchor = entries[i];
            var run = new List<BriefEntry> { anchor };
            var j = i + 1;
            while (j < entries.Count && AreQuietPeers(anchor.Body, entries[j].Body))
            {
                run.Add(entries[j]);
                j++;
            }

            if (run.Count >= 2)
                rows.Add(new BriefDigestRow(jobName, run));
            else
                rows.Add(new BriefSingleRow(anchor));

            i = j;
        }
        return rows;
    }

    private static string Normalize(string text)
    {
        if (string.IsNullOrWhiteSpace(text)) return "";
        var sb = new StringBuilder(text.Length);
        var prevSpace = true;
        foreach (var ch in text)
        {
            if (char.IsWhiteSpace(ch))
            {
                if (!prevSpace) { sb.Append(' '); prevSpace = true; }
            }
            else
            {
                sb.Append(char.ToLowerInvariant(ch));
                prevSpace = false;
            }
        }
        if (sb.Length > 0 && sb[^1] == ' ') sb.Length--;
        return sb.ToString();
    }

    private static int LongestCommonPrefix(string a, string b)
    {
        var limit = Math.Min(a.Length, b.Length);
        var i = 0;
        while (i < limit && a[i] == b[i]) i++;
        return i;
    }
}
