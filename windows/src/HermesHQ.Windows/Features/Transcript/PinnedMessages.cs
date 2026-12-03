using System.Text.Json;
using HermesHQ.Services;

namespace HermesHQ.Features.Transcript;

public sealed record PinnedMessageEntry(string MessageId, string Preview, DateTimeOffset PinnedAt);

/// Local persistence for In-Chat Pinned Messages, keyed by "{profile}/{storedId}".
internal static class PinnedMessagesStore
{
    private static readonly object Gate = new();
    private static readonly string FilePath = Path.Combine(AppPaths.Root, "pinned-messages.json");
    private static Dictionary<string, List<PinnedMessageEntry>>? _cache;

    public static event Action<string>? Changed;

    public static string Key(string profile, string storedId) => $"{(string.IsNullOrEmpty(profile) ? "default" : profile)}/{storedId}";

    private static Dictionary<string, List<PinnedMessageEntry>> LoadLocked()
    {
        if (_cache != null) return _cache;
        try
        {
            if (File.Exists(FilePath))
            {
                var json = File.ReadAllText(FilePath);
                _cache = JsonSerializer.Deserialize<Dictionary<string, List<PinnedMessageEntry>>>(json) ?? new();
                return _cache;
            }
        }
        catch { }
        _cache = new();
        return _cache;
    }

    private static void SaveLocked(Dictionary<string, List<PinnedMessageEntry>> map)
    {
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
            var tmp = FilePath + ".tmp";
            File.WriteAllText(tmp, JsonSerializer.Serialize(map));
            File.Move(tmp, FilePath, overwrite: true);
        }
        catch { }
    }

    public static IReadOnlyList<PinnedMessageEntry> List(string sessionKey)
    {
        lock (Gate)
        {
            var map = LoadLocked();
            return map.TryGetValue(sessionKey, out var list) ? [.. list] : [];
        }
    }

    public static bool IsPinned(string sessionKey, string messageId)
    {
        lock (Gate)
        {
            var map = LoadLocked();
            return map.TryGetValue(sessionKey, out var list) && list.Any(e => e.MessageId == messageId);
        }
    }

    public static bool Toggle(string sessionKey, string messageId, string preview)
    {
        bool pinned;
        lock (Gate)
        {
            var map = LoadLocked();
            if (!map.TryGetValue(sessionKey, out var list))
            {
                list = [];
                map[sessionKey] = list;
            }
            var idx = list.FindIndex(e => e.MessageId == messageId);
            if (idx >= 0)
            {
                list.RemoveAt(idx);
                if (list.Count == 0) map.Remove(sessionKey);
                pinned = false;
            }
            else
            {
                var clean = preview.Replace('\r', ' ').Replace('\n', ' ').Trim();
                if (clean.Length > 120) clean = clean[..117] + "…";
                list.Insert(0, new PinnedMessageEntry(messageId, clean, DateTimeOffset.UtcNow));
                pinned = true;
            }
            SaveLocked(map);
        }
        Changed?.Invoke(sessionKey);
        return pinned;
    }

    public static void Unpin(string sessionKey, string messageId)
    {
        var removed = false;
        lock (Gate)
        {
            var map = LoadLocked();
            if (map.TryGetValue(sessionKey, out var list))
            {
                removed = list.RemoveAll(e => e.MessageId == messageId) > 0;
                if (list.Count == 0) map.Remove(sessionKey);
                if (removed) SaveLocked(map);
            }
        }
        if (removed) Changed?.Invoke(sessionKey);
    }
}
