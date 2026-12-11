using System.Text.Json;
using Hermes.Core.Model;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Briefs;

/// Synthetic archive divider inserted by "Tidy From Here". Hide-never-delete: toggling expands
/// the older messages above the cutoff inline without modifying the underlying transcript.
public sealed record ArchiveDividerPart(string Scope, int HiddenCount, string CutoffLabel, bool Expanded) : ChatPart
{
    public string Label => $"{HiddenCount} {(HiddenCount == 1 ? "message" : "messages")} before {CutoffLabel} · {(Expanded ? "collapse" : "expand")}";
}

/// Compact inline fold chip for consecutive system notices or task notifications in main chat.
public sealed record FoldedRunPart(string Scope, string RunKey, int Count, string Summary, bool Expanded) : ChatPart
{
    public string Label => $"{Summary} · {(Expanded ? "hide" : "expand")}";
}

public sealed record TidyMark(
    string MessageId,
    string CutoffLabel,
    long? RowId = null,
    DateTimeOffset? CutoffTimestampUtc = null);

/// Per-chat device-local "Tidy From Here" archive markers and fold-chip toggle requests.
public static class MainChatDeclutter
{
    public const string TidyMarksKey = "hq.chat.tidyMarks";
    public const string ArchiveDividerMessageId = "local-archive-divider";
    public const string FoldRunMessagePrefix = "local-fold-";

    private static readonly object Gate = new();

    public static IPreferences? Store { get; set; }
    public static event Action? Changed;
    public static event Action<string>? ArchiveToggleRequested;
    public static event Action<string>? ArchiveClearRequested;
    public static event Action<string, string>? FoldRunToggleRequested;

    public static TidyMark? GetTidyMark(string scope)
    {
        if (string.IsNullOrWhiteSpace(scope)) return null;
        lock (Gate)
        {
            var map = ReadMapLocked();
            return map.TryGetValue(scope, out var mark) && !string.IsNullOrWhiteSpace(mark.MessageId) ? mark : null;
        }
    }

    public static void SetTidyMark(
        string scope,
        string messageId,
        string cutoffLabel,
        long? rowId = null,
        DateTimeOffset? cutoffTimestampUtc = null)
    {
        if (string.IsNullOrWhiteSpace(scope) || string.IsNullOrWhiteSpace(messageId)) return;
        lock (Gate)
        {
            var map = ReadMapLocked();
            map[scope] = new TidyMark(
                messageId,
                string.IsNullOrWhiteSpace(cutoffLabel) ? "earlier" : cutoffLabel.Trim(),
                rowId,
                cutoffTimestampUtc?.ToUniversalTime());
            WriteMapLocked(map);
        }
        Changed?.Invoke();
    }

    public static void ClearTidyMark(string scope)
    {
        if (string.IsNullOrWhiteSpace(scope)) return;
        var removed = false;
        lock (Gate)
        {
            var map = ReadMapLocked();
            removed = map.Remove(scope);
            if (removed) WriteMapLocked(map);
        }
        if (removed)
        {
            ArchiveClearRequested?.Invoke(scope);
            Changed?.Invoke();
        }
    }

    public static void RequestToggleArchive(string scope) => ArchiveToggleRequested?.Invoke(scope);
    public static void RequestClearArchive(string scope) => ClearTidyMark(scope);
    public static void RequestToggleFoldRun(string scope, string runKey) => FoldRunToggleRequested?.Invoke(scope, runKey);

    private static Dictionary<string, TidyMark> ReadMapLocked()
    {
        var raw = Store?.Get(TidyMarksKey);
        if (string.IsNullOrWhiteSpace(raw)) return new Dictionary<string, TidyMark>(StringComparer.Ordinal);
        try
        {
            return JsonSerializer.Deserialize<Dictionary<string, TidyMark>>(raw)
                ?? new Dictionary<string, TidyMark>(StringComparer.Ordinal);
        }
        catch (JsonException)
        {
            return new Dictionary<string, TidyMark>(StringComparer.Ordinal);
        }
    }

    private static void WriteMapLocked(Dictionary<string, TidyMark> map)
    {
        if (Store == null) return;
        Store.Set(TidyMarksKey, map.Count == 0 ? null : JsonSerializer.Serialize(map));
    }
}
