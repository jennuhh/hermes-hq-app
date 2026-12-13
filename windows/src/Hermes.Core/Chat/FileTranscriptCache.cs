using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Hermes.Core.Attachments;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Chat;

/// The newest 40 messages of each chat on disk, so a chat opens with its history already drawn
/// (HermesKit/Store/TranscriptCache.swift): &lt;root&gt;/&lt;sha256(account)[..16]&gt;/&lt;profile&gt;/&lt;storedId&gt;.json,
/// at most 256 KiB an entry and 64 entries (least recently used go first). Purged on sign-out.
public sealed class FileTranscriptCache(string root) : ITranscriptCache
{
    private const int KeepMessages = 40, MaxEntryBytes = 256 * 1024, MaxEntries = 64;
    private readonly object _lock = new();
    private readonly Dictionary<(string Account, string Profile, string Id), IReadOnlyList<ChatMessage>> _pending = [];
    private Timer? _writer;
    private readonly object _queueGate = new();
    private Dictionary<string, long>? _access;
    private long _lastAccess;
    private long MarkUsed() => _lastAccess = Math.Max(DateTime.UtcNow.Ticks, _lastAccess + 1);

    public void ScheduleWrite(string account, string profile, string id, IReadOnlyList<ChatMessage> messages)
    {
        lock (_queueGate)
        {
            _pending[(account, profile, id)] = messages;
            if (_writer == null)
                _writer = new Timer(_ => Flush(), null, 100, Timeout.Infinite);
        }
    }

    public void Flush()
    {
        lock (_lock)
        {
            // Detach the batch quickly so a UI enqueue never waits for serialization or disk I/O.
            Dictionary<(string Account, string Profile, string Id), IReadOnlyList<ChatMessage>> batch;
            lock (_queueGate)
            {
                _writer?.Dispose();
                _writer = null;
                batch = new(_pending);
                _pending.Clear();
            }
            foreach (var (key, messages) in batch) WriteNow(key.Account, key.Profile, key.Id, messages);
        }
    }

    private sealed record Dto(
        string Id,
        Role Role,
        List<PartDto> Parts,
        DateTimeOffset? Timestamp,
        long? RowId,
        bool Interrupted,
        List<MessageReaction>? Reactions = null,
        long? ReactionRow = null);
    private sealed record PartDto(string Kind, string? Text, ToolCall? Tool);

    public IReadOnlyList<ChatMessage>? Read(string account, string profile, string storedId)
    {
        var path = PathFor(account, profile, storedId);
        try
        {
            lock (_lock)
            {
                lock (_queueGate)
                    if (_pending.TryGetValue((account, profile, storedId), out var queued))
                        return queued.Where(m => !m.Id.StartsWith("local-")).TakeLast(KeepMessages).ToArray();
                if (!File.Exists(path)) return null;
                var touched = DateTime.UtcNow;
                File.SetLastWriteTimeUtc(path, touched);
                if (_access != null) _access[Path.GetFullPath(path)] = MarkUsed();
                var dtos = JsonSerializer.Deserialize<List<Dto>>(File.ReadAllBytes(path));
                return dtos?.Select(FromDto).ToList();
            }
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return null; }
    }

    public void Write(string account, string profile, string storedId, IReadOnlyList<ChatMessage> messages)
    {
        lock (_lock)
        {
            lock (_queueGate) _pending.Remove((account, profile, storedId));
            WriteNow(account, profile, storedId, messages);
        }
    }

    private void WriteNow(string account, string profile, string storedId, IReadOnlyList<ChatMessage> messages)
    {
        var stored = messages.Where(m => !m.Id.StartsWith("local-")).TakeLast(KeepMessages).Select(ToDto).ToList();
        var bytes = JsonSerializer.SerializeToUtf8Bytes(stored);
        while (bytes.Length > MaxEntryBytes && stored.Count > 1)
        {
            stored.RemoveRange(0, Math.Max(1, stored.Count / 4));
            bytes = JsonSerializer.SerializeToUtf8Bytes(stored);
        }
        if (bytes.Length > MaxEntryBytes) return;
        var path = PathFor(account, profile, storedId);
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var tmp = path + ".tmp";
            File.WriteAllBytes(tmp, bytes);
            File.Move(tmp, path, overwrite: true);
            Trim(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public void Purge(string account)
    {
        try
        {
            lock (_lock)
            {
                lock (_queueGate)
                    foreach (var key in _pending.Keys.Where(k => k.Account == account).ToArray()) _pending.Remove(key);
                _access = null;
                Directory.Delete(Path.Combine(root, AccountDir(account)), recursive: true);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// Re-keys cached transcripts when a bot profile is renamed across all accounts in this store (H16).
    public void RenameProfile(string oldProfile, string newProfile)
    {
        var fromSafe = Safe(oldProfile);
        var toSafe = Safe(newProfile);
        if (fromSafe == toSafe) return;
        try
        {
            lock (_lock)
            {
                Flush();
                _access = null;
                if (!Directory.Exists(root)) return;
                foreach (var accountDir in Directory.EnumerateDirectories(root))
                    RenameProfileInAccountDir(accountDir, fromSafe, toSafe);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    /// Re-keys cached transcripts for one account when a bot profile is renamed (H16).
    public void RenameProfile(string account, string oldProfile, string newProfile)
    {
        var fromSafe = Safe(oldProfile);
        var toSafe = Safe(newProfile);
        if (fromSafe == toSafe) return;
        try
        {
            lock (_lock)
            {
                Flush();
                _access = null;
                RenameProfileInAccountDir(Path.Combine(root, AccountDir(account)), fromSafe, toSafe);
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    private static void RenameProfileInAccountDir(string accountDir, string fromSafe, string toSafe)
    {
        var oldDir = Path.Combine(accountDir, fromSafe);
        if (!Directory.Exists(oldDir)) return;
        var newDir = Path.Combine(accountDir, toSafe);
        if (!Directory.Exists(newDir))
        {
            Directory.Move(oldDir, newDir);
            return;
        }
        foreach (var file in Directory.EnumerateFiles(oldDir))
        {
            var dest = Path.Combine(newDir, Path.GetFileName(file));
            if (!File.Exists(dest)) File.Move(file, dest);
            else File.Delete(file);
        }
        try { Directory.Delete(oldDir, recursive: true); }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    // Only the first write after startup, purge or rename needs a directory walk.
    private void Trim(string path)
    {
        if (_access == null)
        {
            var index = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
            foreach (var file in new DirectoryInfo(root).EnumerateFiles("*.json", SearchOption.AllDirectories))
                index[file.FullName] = file.LastWriteTimeUtc.Ticks;
            _access = index;
        }
        path = Path.GetFullPath(path);
        _access[path] = MarkUsed();
        while (_access.Count > MaxEntries)
        {
            var oldest = _access.Where(entry => entry.Key != path).MinBy(entry => entry.Value).Key;
            File.Delete(oldest);
            _access.Remove(oldest);
        }
    }

    private string PathFor(string account, string profile, string storedId) =>
        Path.Combine(root, AccountDir(account), Safe(profile), Safe(storedId) + ".json");

    private static string AccountDir(string account) =>
        Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(account)))[..16].ToLowerInvariant();

    /// Safe single path segment; never returns empty, ".", or ".." so ".json" or traversal names are impossible (H16).
    internal static string Safe(string s)
    {
        var trimmed = (s ?? "").Trim();
        if (trimmed.Length == 0) return "_";
        var cleaned = string.Concat(trimmed.Select(c => char.IsLetterOrDigit(c) || c is '-' or '_' or '.' ? c : '_'))
            .TrimStart('.')
            .TrimEnd('.');
        if (cleaned.Length == 0 || cleaned is "." or "..")
            return "_" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(trimmed)))[..8].ToLowerInvariant();
        return cleaned;
    }

    private static Dto ToDto(ChatMessage m) => new(m.Id, m.Role, [.. m.Parts.Select(p => p switch
    {
        TextPart t => new PartDto("text", t.Text, null),
        ReasoningPart r => new PartDto("reasoning", r.Text, null),
        ToolPart tp => new PartDto("tool", null, tp.Call),
        AttachmentPart a => new PartDto(AttachmentCodec.AttachmentKindName, AttachmentCodec.Encode(a), null),
        GeneratedImagePart g => new PartDto(AttachmentCodec.GeneratedKindName, AttachmentCodec.Encode(g), null),
        _ => new PartDto("text", "", null),
    })], m.Timestamp, m.RowId, m.Interrupted, m.Reactions is { Count: > 0 } ? [.. m.Reactions] : null, m.ReactionRow);

    private static ChatMessage FromDto(Dto d) => new(d.Id, d.Role, [.. d.Parts.Select<PartDto, ChatPart>(p => p.Kind switch
    {
        "reasoning" => new ReasoningPart(p.Text ?? ""),
        "tool" when p.Tool != null => new ToolPart(p.Tool),
        AttachmentCodec.AttachmentKindName or AttachmentCodec.GeneratedKindName =>
            AttachmentCodec.Decode(p.Kind, p.Text) ?? new TextPart(""),
        _ => new TextPart(p.Text ?? ""),
    })], d.Timestamp, d.RowId, Reactions: d.Reactions is { Count: > 0 } ? d.Reactions : null, ReactionRow: d.ReactionRow, Interrupted: d.Interrupted);
}
