using System.Security.Cryptography;
using System.Text;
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

/// All device-local markers for one conversation. Preserve sub-second timestamps so a dismissed
/// delivery does not reappear when its timestamp is later than the start of the same second.
public sealed record ChatBriefState(
    TidyMark? Tidy = null,
    DateTimeOffset? LastSeen = null,
    DateTimeOffset? DismissedThrough = null);

/// One instance per live gateway client. Closing it prevents delayed callbacks from writing into a
/// later login, even when it uses the same account. Never import unscoped profile/session markers.
public sealed class MainChatDeclutter : IDisposable
{
    public const string ArchiveDividerMessageId = "local-archive-divider";
    public const string FoldRunMessagePrefix = "local-fold-";

    private readonly object _gate = new();
    private readonly string _accountKey;
    private readonly Dictionary<string, ChatBriefState> _states;
    private IPreferences? _store;
    private static readonly ChatBriefState Empty = new();

    public static event Action<string>? TidyChanged;
    public static event Action<string>? ArchiveToggleRequested;
    public static event Action<string>? ArchiveClearRequested;
    public static event Action<string, string>? FoldRunToggleRequested;
    public event Action? Dismissed;

    public static void RequestToggleArchive(string scope) => ArchiveToggleRequested?.Invoke(scope);
    public static void RequestClearArchive(string scope) => ArchiveClearRequested?.Invoke(scope);
    public static void RequestToggleFoldRun(string scope, string runKey) => FoldRunToggleRequested?.Invoke(scope, runKey);

    private static string Hash(string value) => Convert.ToHexStringLower(SHA256.HashData(Encoding.UTF8.GetBytes(value)));

    // The saved account key includes the gateway URL and username. Do not put either in file names.
    public static string AccountHash(string accountId) => Hash(accountId);
    private static string AccountKey(string accountId) => "hq.briefs.chats.v1." + AccountHash(accountId);
    public static void Forget(IPreferences store, string accountId) => store.Set(AccountKey(accountId), null);

    public MainChatDeclutter(IPreferences store, string accountId)
    {
        _store = store;
        _accountKey = AccountKey(accountId);
        var raw = store.Get(_accountKey);
        try
        {
            _states = raw == null ? [] : JsonSerializer.Deserialize<Dictionary<string, ChatBriefState>>(raw) ?? [];
        }
        catch (JsonException) { _states = []; }
    }

    // The length keeps ("a|b", "c") and ("a", "b|c") distinct. The account prefix also scopes
    // transient divider and fold-click events, which can reach multiple open views.
    public string Scope(string profile, string sessionId) =>
        _accountKey + "." + Hash(profile.Length.ToString(System.Globalization.CultureInfo.InvariantCulture) + ":" + profile + sessionId);

    public ChatBriefState Get(string scope)
    {
        lock (_gate) return _states.GetValueOrDefault(scope) ?? Empty;
    }

    private bool Update(string scope, Func<ChatBriefState, ChatBriefState> change)
    {
        lock (_gate)
        {
            if (_store == null || !scope.StartsWith(_accountKey + ".", StringComparison.Ordinal)) return false;
            var old = _states.GetValueOrDefault(scope) ?? Empty;
            var next = change(old);
            if (next == old) return false;
            if (next == Empty) _states.Remove(scope);
            else _states[scope] = next;
            _store.Set(_accountKey, _states.Count == 0 ? null : JsonSerializer.Serialize(_states));
            return true;
        }
    }

    public void SetTidyMark(string scope, TidyMark? mark)
    {
        if (mark != null && string.IsNullOrWhiteSpace(mark.MessageId)) return;
        if (Update(scope, old => old with { Tidy = mark })) TidyChanged?.Invoke(scope);
    }

    public void RecordSeen(string scope, DateTimeOffset at) =>
        Update(scope, old => old.LastSeen >= at ? old : old with { LastSeen = at.ToUniversalTime() });

    public void Dismiss(string scope, DateTimeOffset through)
    {
        if (Update(scope, old => old.DismissedThrough >= through ? old : old with { DismissedThrough = through.ToUniversalTime() }))
            Dismissed?.Invoke();
    }

    public void Dispose()
    {
        lock (_gate)
        {
            _store = null;
            _states.Clear();
        }
    }
}
