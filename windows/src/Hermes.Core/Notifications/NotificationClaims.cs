namespace Hermes.Core.Notifications;

/// [v0.23.6] Scoped claim ownership for `notification.show` / `notification.clear`.
/// - `Session`: withdraws only the emitting session's claim, dismissing once no owner remains.
/// - `Account` or `null` (absent): withdraws all claims for `key` and dismisses immediately.
public enum NotificationClearScope { Session, Account }

public static class NotificationClearScopes
{
    public static NotificationClearScope? Parse(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "session" => NotificationClearScope.Session,
        "account" => NotificationClearScope.Account,
        _ => null,
    };
}

public sealed record ActiveNotificationRecord(
    string Key,
    string? Id,
    string Text,
    string? Detail,
    string? Level,
    IReadOnlySet<string> Owners,
    IReadOnlySet<string> DeliveredIds);

public sealed record NotificationClearOutcome(bool Cleared, int RemainingOwners, IReadOnlySet<string> DeliveredIds);

/// Thread-safe store tracking active claims per notification key across sessions and account scope.
public sealed class NotificationClaimStore
{
    public const string AccountOwner = "account";
    private readonly object _gate = new();
    private readonly Dictionary<string, (string? Id, string Text, string? Detail, string? Level, HashSet<string> Owners, HashSet<string> Delivered)> _active = new(StringComparer.Ordinal);

    public static string OwnerFor(string? sessionId) =>
        sessionId?.Trim() is { Length: > 0 } s ? "session:" + s : AccountOwner;

    public ActiveNotificationRecord Show(string key, string? sessionId = null, string? id = null, string text = "",
        string? detail = null, string? level = null, string? deliveredId = null)
    {
        var cleanKey = key.Trim();
        var owner = OwnerFor(sessionId);
        lock (_gate)
        {
            if (!_active.TryGetValue(cleanKey, out var cur))
                cur = (id, text, detail, level, new HashSet<string>(StringComparer.Ordinal), new HashSet<string>(StringComparer.Ordinal));
            cur.Id = id ?? cur.Id;
            cur.Text = text;
            if (detail != null) cur.Detail = detail;
            if (level != null) cur.Level = level;
            cur.Owners.Add(owner);
            if (!string.IsNullOrEmpty(deliveredId)) cur.Delivered.Add(deliveredId);
            _active[cleanKey] = cur;
            return new ActiveNotificationRecord(cleanKey, cur.Id, cur.Text, cur.Detail, cur.Level,
                new HashSet<string>(cur.Owners, StringComparer.Ordinal),
                new HashSet<string>(cur.Delivered, StringComparer.Ordinal));
        }
    }

    public NotificationClearOutcome Clear(string key, string? sessionId = null, NotificationClearScope? scope = null)
    {
        var cleanKey = key.Trim();
        lock (_gate)
        {
            if (!_active.TryGetValue(cleanKey, out var cur))
                return new NotificationClearOutcome(false, 0, new HashSet<string>());
            if (scope == NotificationClearScope.Session)
            {
                cur.Owners.Remove(OwnerFor(sessionId));
                if (cur.Owners.Count > 0)
                {
                    _active[cleanKey] = cur;
                    return new NotificationClearOutcome(false, cur.Owners.Count, new HashSet<string>());
                }
            }
            _active.Remove(cleanKey);
            return new NotificationClearOutcome(true, 0, new HashSet<string>(cur.Delivered, StringComparer.Ordinal));
        }
    }

    public bool IsActive(string key)
    {
        lock (_gate) return _active.ContainsKey(key.Trim());
    }

    public ActiveNotificationRecord? Get(string key)
    {
        lock (_gate)
        {
            if (!_active.TryGetValue(key.Trim(), out var cur)) return null;
            return new ActiveNotificationRecord(key.Trim(), cur.Id, cur.Text, cur.Detail, cur.Level,
                new HashSet<string>(cur.Owners, StringComparer.Ordinal),
                new HashSet<string>(cur.Delivered, StringComparer.Ordinal));
        }
    }

    public IReadOnlySet<string> ClearAll()
    {
        lock (_gate)
        {
            var all = new HashSet<string>(StringComparer.Ordinal);
            foreach (var cur in _active.Values) all.UnionWith(cur.Delivered);
            _active.Clear();
            return all;
        }
    }
}
