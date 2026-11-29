using System.Text;
using System.Text.Json.Nodes;

namespace Hermes.Core.Kanban;

/// The Kanban plugin's `/events` WebSocket wire (HermesKit/Pages/KanbanEventsSocket.swift):
/// `/api/plugins/kanban/events?board=<slug>&since=<cursor>&ticket=<ws ticket>`, receiving text JSON frames
/// `{"events":[…],"cursor":N}` whenever tasks change.
public static class KanbanEventsWire
{
    public const string Path = KanbanApi.Base + "/events";
    /// Room for a batch of 200 task events with payloads.
    public const int MaxMessage = 2 << 20;

    private static readonly HashSet<string> NonCountKinds =
        ["heartbeat", "commented", "reprioritized", "specified", "assigned", "spawned"];

    public sealed record Event(long Id, string? TaskId, string? RunId, string Kind, double? CreatedAt)
    {
        /// True when this event can change task totals or per-status counts in `/boards`.
        public bool ChangesBoardCounts => !NonCountKinds.Contains(Kind);
    }

    public sealed record Frame(IReadOnlyList<Event> Events, long? Cursor);

    public enum EndingKind
    {
        /// Link dropped or transient failure: back off and dial again.
        Retry,
        /// Gateway or proxy refused the WebSocket upgrade (403/404/405/501): stop dialling until reconnect and poll.
        Unsupported,
        /// Close code 1008: auth refused or the pinned board slug was archived/deleted.
        PolicyViolation,
    }

    /// Query parameters for `/events`: `board` omitted for the server's current board; `since` omitted when no cursor
    /// is known yet so the server starts at its current tail without replaying history.
    public static List<KeyValuePair<string, string>> Query(string board, long? since)
    {
        var items = new List<KeyValuePair<string, string>>();
        if (board.Length > 0) items.Add(new("board", board));
        if (since is { } cursor) items.Add(new("since", Math.Max(0, cursor).ToString()));
        return items;
    }

    /// `ws(s)://<gateway><prefix>/api/plugins/kanban/events?…&ticket=<ticket>`, null for a non-http(s) gateway URL.
    public static Uri? SocketUrl(Uri baseUrl, string basePath, IEnumerable<KeyValuePair<string, string>> query, string ticket)
    {
        if (string.IsNullOrEmpty(ticket)) return null;
        var scheme = baseUrl.Scheme.ToLowerInvariant() switch { "https" => "wss", "http" => "ws", _ => null };
        if (scheme == null) return null;
        var sb = new StringBuilder(scheme).Append("://").Append(baseUrl.Authority).Append(basePath.TrimEnd('/')).Append(Path);
        var first = true;
        foreach (var (k, v) in query.Where(q => q.Key is not ("ticket" or "token")).Append(new("ticket", ticket)))
        {
            sb.Append(first ? '?' : '&').Append(Uri.EscapeDataString(k)).Append('=').Append(Uri.EscapeDataString(v));
            first = false;
        }
        return new Uri(sb.ToString());
    }

    public static Frame? Parse(string text)
    {
        if (J.Parse(text) is not JsonObject body) return null;
        var rawEvents = body.Arr("events");
        var rawCursor = ParseLong(body, "cursor");
        if (rawEvents == null && rawCursor == null) return null;
        var events = new List<Event>();
        foreach (var row in rawEvents ?? [])
        {
            if (row is not JsonObject obj || ParseLong(obj, "id") is not { } id) continue;
            var taskId = KanbanRest.Id(obj, "task_id");
            var runId = KanbanRest.Id(obj, "run_id");
            events.Add(new Event(id, taskId, runId, obj.Str("kind") ?? "", KanbanRest.Seconds(obj, "created_at")));
        }
        var cursor = rawCursor ?? (events.Count > 0 ? events.Max(e => e.Id) : (long?)null);
        return new Frame(events, cursor);
    }

    public static EndingKind EndingFor(int? code, int? refused)
    {
        if (code == null && refused is 403 or 404 or 405 or 501) return EndingKind.Unsupported;
        if (code == 1008) return EndingKind.PolicyViolation;
        return EndingKind.Retry;
    }

    private static long? ParseLong(JsonNode? n, string key)
    {
        if (n.Int(key) is { } value) return value;
        if (n.Str(key) is { Length: > 0 } text && long.TryParse(text, out var parsed)) return parsed;
        return null;
    }
}
