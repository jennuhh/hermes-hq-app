using System.Text.Json.Nodes;
using Hermes.Core.Net;
using Hermes.Core.Rpc;

namespace Hermes.Core.Jobs;

/// One scheduled job run filed by `deliver=inbox` (`inbox.list`, Hermes v0.23.6).
public sealed record CronInboxItem(
    string SessionId,
    string JobId,
    string JobName,
    double DeliveredAt,
    string Preview,
    bool Unread,
    bool Running,
    string Profile = "default")
{
    public DateTimeOffset DeliveredDate => DateTimeOffset.FromUnixTimeSeconds((long)DeliveredAt);

    public static CronInboxItem? From(JsonNode? json, string profile = "default")
    {
        if (json is not JsonObject) return null;
        var sid = json.Str("session_id")?.Trim();
        if (string.IsNullOrEmpty(sid)) return null;
        var jobId = json.Str("job_id") ?? "";
        var rawName = json.Str("job_name")?.Trim() ?? "";
        var jobName = rawName.Length > 0 ? rawName : (jobId.Length > 0 ? jobId : "Scheduled Run");
        var deliveredAt = json.Num("delivered_at") ?? 0;
        var preview = json.Str("preview") ?? "";
        var unread = json.Bool("unread") ?? false;
        var running = json.Bool("running") ?? false;
        var cleanProfile = profile.Trim();
        if (cleanProfile.Length == 0 || cleanProfile == "all") cleanProfile = "default";
        return new CronInboxItem(sid, jobId, jobName, deliveredAt, preview, unread, running, cleanProfile);
    }
}

public sealed record CronInboxPage(IReadOnlyList<CronInboxItem> Items, int UnreadCount, bool Unsupported = false);

public sealed record CronInboxReadResult(string SessionId, bool Unread);

public static class CronInboxApi
{
    public const int DefaultLimit = 200;
    public const string SessionSource = "cron_inbox";

    public static string? ViewOnlyReason(string? source, bool isRunning) =>
        source == SessionSource && isRunning
            ? "Scheduled job is still running — you can reply here once it finishes."
            : null;

    public static async Task<CronInboxPage> ListAsync(
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> call,
        string? profile = null,
        int limit = DefaultLimit,
        CancellationToken ct = default)
    {
        var p = new JsonObject { ["limit"] = Math.Max(1, limit) };
        var trimmed = profile?.Trim() ?? "";
        var effective = trimmed.Length > 0 && trimmed != "all" ? trimmed : null;
        if (effective != null) p["profile"] = effective;
        try
        {
            var res = await call("inbox.list", p, TimeSpan.FromSeconds(10), ct).ConfigureAwait(false);
            var owner = effective ?? "default";
            var items = (res.Arr("items") ?? [])
                .Select(n => CronInboxItem.From(n, owner))
                .OfType<CronInboxItem>()
                .ToList();
            var unread = (int)(res.Int("unread_count") ?? items.Count(i => i.Unread));
            return new CronInboxPage(items, unread, Unsupported: false);
        }
        catch (GatewayException e) when (e.Code == "rpc" && e.RpcCode == -32601)
        {
            return new CronInboxPage([], 0, Unsupported: true);
        }
    }

    public static Task<CronInboxPage> ListAsync(RpcConnection rpc, string? profile = null, int limit = DefaultLimit, CancellationToken ct = default) =>
        ListAsync((m, p, t, c) => rpc.RequestAsync(m, p, t, c), profile, limit, ct);

    public static async Task<CronInboxReadResult> SetReadAsync(
        Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> call,
        string sessionId,
        bool read = true,
        string? profile = null,
        CancellationToken ct = default)
    {
        var p = new JsonObject
        {
            ["session_id"] = sessionId,
            ["read"] = read,
        };
        var trimmed = profile?.Trim() ?? "";
        if (trimmed.Length > 0 && trimmed != "all") p["profile"] = trimmed;
        var res = await call("inbox.read", p, TimeSpan.FromSeconds(10), ct).ConfigureAwait(false);
        return new CronInboxReadResult(res.Str("session_id") ?? sessionId, res.Bool("unread") ?? !read);
    }

    public static Task<CronInboxReadResult> SetReadAsync(RpcConnection rpc, string sessionId, bool read = true, string? profile = null, CancellationToken ct = default) =>
        SetReadAsync((m, p, t, c) => rpc.RequestAsync(m, p, t, c), sessionId, read, profile, ct);
}

/// Optimistic state store for Cron Inbox matching `HermesKit/Pages/CronInbox.swift` and upstream `store/inbox.ts`.
public sealed class CronInboxStore
{
    private readonly Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> _call;
    private readonly List<CronInboxItem> _items = [];
    private readonly Dictionary<string, (bool Unread, int Token)> _pendingReads = new();
    private int _listGeneration;
    private int _nextReadToken;

    public CronInboxStore(Func<string, JsonObject, TimeSpan, CancellationToken, Task<JsonNode>> call) => _call = call;
    public CronInboxStore(RpcConnection rpc) : this((m, p, t, c) => rpc.RequestAsync(m, p, t, c)) { }

    public IReadOnlyList<CronInboxItem> Items => _items;
    public int UnreadCount { get; private set; }
    public bool Supported { get; private set; }
    public bool Loading { get; private set; }
    public string? LoadError { get; private set; }
    public event Action? Changed;

    public async Task RefreshAsync(string? profile = null, int limit = CronInboxApi.DefaultLimit, CancellationToken ct = default)
    {
        var gen = ++_listGeneration;
        Loading = true;
        Changed?.Invoke();
        try
        {
            var page = await CronInboxApi.ListAsync(_call, profile, limit, ct).ConfigureAwait(false);
            if (gen != _listGeneration) return;
            if (page.Unsupported)
            {
                Supported = false;
                _items.Clear();
                UnreadCount = 0;
                LoadError = null;
            }
            else
            {
                Supported = true;
                LoadError = null;
                ApplyPage(page);
            }
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (gen != _listGeneration) return;
            LoadError = ex.Message;
        }
        finally
        {
            if (gen == _listGeneration)
            {
                Loading = false;
                Changed?.Invoke();
            }
        }
    }

    public async Task<bool> SetReadAsync(string sessionId, bool read, string? profile = null, CancellationToken ct = default)
    {
        var targetUnread = !read;
        var existing = _items.FirstOrDefault(i => i.SessionId == sessionId);
        var prior = existing?.Unread;
        var token = ++_nextReadToken;
        _pendingReads[sessionId] = (targetUnread, token);
        ApplyLocalUnread(sessionId, targetUnread);
        Changed?.Invoke();

        try
        {
            var owner = profile ?? existing?.Profile;
            var res = await CronInboxApi.SetReadAsync(_call, sessionId, read, owner, ct).ConfigureAwait(false);
            if (_pendingReads.TryGetValue(sessionId, out var cur) && cur.Token == token)
            {
                _pendingReads.Remove(sessionId);
                ApplyLocalUnread(res.SessionId, res.Unread);
                Changed?.Invoke();
            }
            return true;
        }
        catch (Exception ex) when (ex is not OperationCanceledException)
        {
            if (_pendingReads.TryGetValue(sessionId, out var cur) && cur.Token == token)
            {
                _pendingReads.Remove(sessionId);
                if (prior.HasValue) ApplyLocalUnread(sessionId, prior.Value);
                Changed?.Invoke();
            }
            return false;
        }
    }

    private void ApplyPage(CronInboxPage page)
    {
        _items.Clear();
        var delta = 0;
        foreach (var item in page.Items)
        {
            if (_pendingReads.TryGetValue(item.SessionId, out var pending) && item.Unread != pending.Unread)
            {
                delta += pending.Unread ? 1 : -1;
                _items.Add(item with { Unread = pending.Unread });
            }
            else
            {
                _items.Add(item);
            }
        }
        UnreadCount = Math.Max(0, page.UnreadCount + delta);
    }

    private void ApplyLocalUnread(string sessionId, bool unread)
    {
        var idx = _items.FindIndex(i => i.SessionId == sessionId);
        if (idx < 0 || _items[idx].Unread == unread) return;
        _items[idx] = _items[idx] with { Unread = unread };
        UnreadCount = Math.Max(0, UnreadCount + (unread ? 1 : -1));
    }
}
