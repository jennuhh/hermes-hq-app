using System.Text.Json;
using Hermes.Core.Model;

namespace Hermes.Core.Briefs;

/// Grouped briefs for one cron job, newest first, with digest-collapsed rows and unread count.
public sealed record BriefJobGroup(
    string JobName,
    IReadOnlyList<BriefEntry> Entries,
    IReadOnlyList<BriefRow> Rows,
    DateTimeOffset LatestTimestamp,
    int UnreadCount);

/// Client-side store for cron output routed out of Bot Chat. Deduplicates entries, groups by job name
/// (newest first), tracks per-job unread state, and persists locally to JSON.
public sealed class BriefsStore
{
    private const int MaxEntries = 500;
    private const int MaxSeenIds = 2000;

    private readonly object _gate = new();
    private readonly string? _cachePath;
    private readonly Dictionary<string, BriefEntry> _entries = new(StringComparer.Ordinal);
    private readonly HashSet<string> _seenIds = new(StringComparer.Ordinal);
    private readonly List<string> _seenOrder = [];
    private long _nextSeq;

    public DateTimeOffset? LastSyncedAtUtc { get; private set; }

    public event Action? Changed;

    public BriefsStore(string? cachePath = null)
    {
        _cachePath = cachePath;
        if (!string.IsNullOrWhiteSpace(cachePath)) LoadFromDisk();
    }

    /// Total unread count across all jobs.
    public int TotalUnreadCount
    {
        get
        {
            lock (_gate)
            {
                var count = 0;
                foreach (var e in _entries.Values)
                    if (!_seenIds.Contains(e.Id)) count++;
                return count;
            }
        }
    }

    /// Total stored brief entries.
    public int Count { get { lock (_gate) return _entries.Count; } }

    /// Thread-safe snapshot of all stored brief entries.
    public IReadOnlyList<BriefEntry> SnapshotEntries()
    {
        lock (_gate) return [.. _entries.Values];
    }

    /// Upserts gateway-synced brief entries (cron runs / inbox deliveries) without downgrading full bodies.
    public int UpsertGatewayEntries(IEnumerable<BriefEntry> entries, bool markAsReadIfNew = false)
    {
        var added = 0;
        var changed = false;

        lock (_gate)
        {
            foreach (var e in entries)
            {
                if (string.IsNullOrWhiteSpace(e.Id) || string.IsNullOrWhiteSpace(e.JobName)) continue;
                if (_entries.TryGetValue(e.Id, out var existing))
                {
                    if (existing.IsFullBody && !string.IsNullOrWhiteSpace(existing.Body) && !e.IsFullBody)
                        continue;

                    var shouldUpdate = (e.IsFullBody && !existing.IsFullBody)
                        || existing.Body != e.Body
                        || existing.JobName != e.JobName
                        || existing.DocumentPath != e.DocumentPath
                        || existing.SessionId != e.SessionId;
                    if (shouldUpdate)
                    {
                        _entries[e.Id] = e with
                        {
                            RowId = existing.RowId ?? e.RowId,
                            Sequence = existing.Sequence,
                        };
                        changed = true;
                    }
                    continue;
                }

                _entries[e.Id] = e with { Sequence = ++_nextSeq };
                if (markAsReadIfNew) AddSeenLocked(e.Id);
                added++;
                changed = true;
            }

            if (changed)
            {
                TrimLocked();
                SaveToDiskLocked();
            }
        }

        if (changed) Changed?.Invoke();
        return added;
    }

    /// Records the latest successful gateway sync timestamp and persists it.
    public void MarkSynced(DateTimeOffset atUtc)
    {
        lock (_gate)
        {
            LastSyncedAtUtc = atUtc;
            SaveToDiskLocked();
        }
    }

    /// Ingests parsed cron messages from a chat session. Returns the number of newly added entries.
    public int Ingest(
        string profile,
        string sessionId,
        IEnumerable<(ChatMessage Message, ParsedBrief Brief)> routed,
        DateTimeOffset? fallbackNow = null)
    {
        var added = 0;
        var changed = false;
        var now = fallbackNow ?? DateTimeOffset.UtcNow;

        lock (_gate)
        {
            foreach (var (message, brief) in routed)
            {
                var id = EntryId(profile, sessionId, message);
                var ts = message.Timestamp ?? now;

                if (_entries.TryGetValue(id, out var existing))
                {
                    if (existing.Body != brief.Body || existing.JobName != brief.JobName)
                    {
                        _entries[id] = existing with { JobName = brief.JobName, Body = brief.Body, Timestamp = ts };
                        changed = true;
                    }
                    continue;
                }

                // If a previously ingested local/history message now arrives with a stored RowId, upgrade its key in place.
                if (message.RowId != null && FindUpgradeableMatchLocked(profile, sessionId, brief, ts) is { } oldId)
                {
                    var prev = _entries[oldId];
                    _entries.Remove(oldId);
                    var wasSeen = _seenIds.Remove(oldId);
                    if (wasSeen) AddSeenLocked(id);
                    _entries[id] = prev with
                    {
                        Id = id,
                        JobName = brief.JobName,
                        Body = brief.Body,
                        Timestamp = ts,
                        RowId = message.RowId,
                    };
                    changed = true;
                    continue;
                }

                var entry = new BriefEntry(
                    Id: id,
                    JobName: brief.JobName,
                    Body: brief.Body,
                    Timestamp: ts,
                    Profile: profile,
                    SessionId: sessionId,
                    RowId: message.RowId,
                    Sequence: ++_nextSeq);

                _entries[id] = entry;
                added++;
                changed = true;
            }

            if (changed)
            {
                TrimLocked();
                SaveToDiskLocked();
            }
        }

        if (changed) Changed?.Invoke();
        return added;
    }

    /// Returns all briefs grouped by job name (newest group first, newest entry first inside each group).
    public IReadOnlyList<BriefJobGroup> Groups()
    {
        lock (_gate)
        {
            if (_entries.Count == 0) return [];

            var byJob = new Dictionary<string, List<BriefEntry>>(StringComparer.OrdinalIgnoreCase);
            foreach (var entry in _entries.Values)
            {
                if (!byJob.TryGetValue(entry.JobName, out var list))
                {
                    list = [];
                    byJob[entry.JobName] = list;
                }
                list.Add(entry);
            }

            var groups = new List<BriefJobGroup>(byJob.Count);
            foreach (var list in byJob.Values)
            {
                list.Sort(CompareNewestFirst);
                var jobName = list[0].JobName;
                var unread = 0;
                foreach (var e in list)
                    if (!_seenIds.Contains(e.Id)) unread++;
                var rows = BriefDigest.Collapse(jobName, list);
                groups.Add(new BriefJobGroup(jobName, list, rows, list[0].Timestamp, unread));
            }

            groups.Sort((a, b) =>
            {
                var c = b.LatestTimestamp.CompareTo(a.LatestTimestamp);
                if (c != 0) return c;
                c = b.Entries[0].Sequence.CompareTo(a.Entries[0].Sequence);
                return c != 0 ? c : StringComparer.OrdinalIgnoreCase.Compare(a.JobName, b.JobName);
            });

            return groups;
        }
    }

    /// Marks all current entries for one job as read.
    public bool MarkJobRead(string jobName)
    {
        if (string.IsNullOrWhiteSpace(jobName)) return false;
        var changed = false;
        lock (_gate)
        {
            foreach (var e in _entries.Values)
            {
                if (string.Equals(e.JobName, jobName, StringComparison.OrdinalIgnoreCase) && !_seenIds.Contains(e.Id))
                {
                    AddSeenLocked(e.Id);
                    changed = true;
                }
            }
            if (changed) SaveToDiskLocked();
        }
        if (changed) Changed?.Invoke();
        return changed;
    }

    /// Marks all current entries across all jobs as read.
    public bool MarkAllRead()
    {
        var changed = false;
        lock (_gate)
        {
            foreach (var e in _entries.Values)
            {
                if (!_seenIds.Contains(e.Id))
                {
                    AddSeenLocked(e.Id);
                    changed = true;
                }
            }
            if (changed) SaveToDiskLocked();
        }
        if (changed) Changed?.Invoke();
        return changed;
    }

    public void Clear()
    {
        lock (_gate)
        {
            _entries.Clear();
            _seenIds.Clear();
            _seenOrder.Clear();
            _nextSeq = 0;
            if (!string.IsNullOrWhiteSpace(_cachePath))
            {
                try { if (File.Exists(_cachePath)) File.Delete(_cachePath); }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
        }
        Changed?.Invoke();
    }

    private static string EntryId(string profile, string sessionId, ChatMessage m) =>
        m.RowId is { } rowId
            ? $"{profile}|{sessionId}|row:{rowId}"
            : $"{profile}|{sessionId}|msg:{m.Id}";

    private string? FindUpgradeableMatchLocked(string profile, string sessionId, ParsedBrief brief, DateTimeOffset ts)
    {
        foreach (var e in _entries.Values)
        {
            if (e.RowId != null) continue;
            if (!string.Equals(e.Profile, profile, StringComparison.Ordinal)
                || !string.Equals(e.SessionId, sessionId, StringComparison.Ordinal)) continue;
            if (!string.Equals(e.JobName, brief.JobName, StringComparison.OrdinalIgnoreCase)) continue;
            if (!string.Equals(e.Body, brief.Body, StringComparison.Ordinal)) continue;
            if (Math.Abs((e.Timestamp - ts).TotalSeconds) <= 120) return e.Id;
        }
        return null;
    }

    private static int CompareNewestFirst(BriefEntry a, BriefEntry b)
    {
        var c = b.Timestamp.CompareTo(a.Timestamp);
        if (c != 0) return c;
        c = b.Sequence.CompareTo(a.Sequence);
        if (c != 0) return c;
        return StringComparer.Ordinal.Compare(b.Id, a.Id);
    }

    private void AddSeenLocked(string id)
    {
        if (_seenIds.Add(id))
            _seenOrder.Add(id);
        while (_seenOrder.Count > MaxSeenIds)
        {
            var oldest = _seenOrder[0];
            _seenOrder.RemoveAt(0);
            _seenIds.Remove(oldest);
        }
    }

    private void TrimLocked()
    {
        if (_entries.Count <= MaxEntries) return;
        var sorted = _entries.Values.ToList();
        sorted.Sort(CompareNewestFirst);
        for (var i = MaxEntries; i < sorted.Count; i++)
            _entries.Remove(sorted[i].Id);
    }

    private sealed class DiskPayload
    {
        public List<BriefEntry> Entries { get; set; } = [];
        public List<string> SeenIds { get; set; } = [];
        public long NextSeq { get; set; }
        public DateTimeOffset? LastSyncedAtUtc { get; set; }
    }

    private void LoadFromDisk()
    {
        if (string.IsNullOrWhiteSpace(_cachePath) || !File.Exists(_cachePath)) return;
        try
        {
            var json = File.ReadAllText(_cachePath);
            var payload = JsonSerializer.Deserialize<DiskPayload>(json);
            if (payload == null) return;
            lock (_gate)
            {
                _nextSeq = payload.NextSeq;
                LastSyncedAtUtc = payload.LastSyncedAtUtc;
                if (payload.Entries != null)
                {
                    foreach (var e in payload.Entries)
                    {
                        if (e != null && !string.IsNullOrWhiteSpace(e.Id) && !string.IsNullOrWhiteSpace(e.JobName))
                        {
                            _entries[e.Id] = e;
                            if (e.Sequence > _nextSeq) _nextSeq = e.Sequence;
                        }
                    }
                }
                if (payload.SeenIds != null)
                {
                    foreach (var id in payload.SeenIds)
                    {
                        if (!string.IsNullOrWhiteSpace(id)) AddSeenLocked(id);
                    }
                }
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException)
        {
            // Corrupt or unreadable cache starts fresh.
        }
    }

    private void SaveToDiskLocked()
    {
        if (string.IsNullOrWhiteSpace(_cachePath)) return;
        try
        {
            var dir = Path.GetDirectoryName(_cachePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var payload = new DiskPayload
            {
                Entries = [.. _entries.Values],
                SeenIds = [.. _seenOrder],
                NextSeq = _nextSeq,
                LastSyncedAtUtc = LastSyncedAtUtc,
            };
            var tmp = _cachePath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(payload));
            File.Move(tmp, _cachePath, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Non-fatal; in-memory state remains intact.
        }
    }
}
