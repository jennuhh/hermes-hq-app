using System.Text.Json.Nodes;
using System.Threading.Channels;
using Hermes.Core.Kanban;

namespace Hermes.Core.Tests;

public class KanbanEventsWireTests
{
    [Fact]
    public void SocketUrlBuildsWebSocketAddressWithPrefixAndTicketLast()
    {
        var query = KanbanEventsWire.Query("release-2-4", 42);
        query.Add(new("ticket", "stale"));
        query.Add(new("token", "secret"));
        var url = KanbanEventsWire.SocketUrl(new Uri("https://example.com:8443"), "/hermes/", query, "fresh-ticket");
        Assert.Equal("wss://example.com:8443/hermes/api/plugins/kanban/events?board=release-2-4&since=42&ticket=fresh-ticket", url?.AbsoluteUri);

        var current = KanbanEventsWire.SocketUrl(new Uri("http://127.0.0.1:9119"), "", KanbanEventsWire.Query("", null), "t1");
        Assert.Equal("ws://127.0.0.1:9119/api/plugins/kanban/events?ticket=t1", current?.AbsoluteUri);

        Assert.Null(KanbanEventsWire.SocketUrl(new Uri("ftp://example.com"), "", [], "t1"));
        Assert.Null(KanbanEventsWire.SocketUrl(new Uri("http://127.0.0.1:9119"), "", [], ""));
    }

    [Fact]
    public void ParsesEventFramesAndClassifiesBoardCountChanges()
    {
        const string text = """{"events":[{"id":43,"task_id":"t_1","run_id":7,"kind":"status","created_at":1791636400},{"id":44,"task_id":"t_1","kind":"heartbeat"}],"cursor":44}""";
        var frame = KanbanEventsWire.Parse(text);
        Assert.NotNull(frame);
        Assert.Equal(44, frame.Cursor);
        Assert.Equal(2, frame.Events.Count);
        Assert.Equal("t_1", frame.Events[0].TaskId);
        Assert.Equal("7", frame.Events[0].RunId);
        Assert.True(frame.Events[0].ChangesBoardCounts);
        Assert.False(frame.Events[1].ChangesBoardCounts);

        var inferred = KanbanEventsWire.Parse("""{"events":[{"id":9,"task_id":"t_2","kind":"commented"}]}""");
        Assert.NotNull(inferred);
        Assert.Equal(9, inferred.Cursor);
        Assert.False(inferred.Events[0].ChangesBoardCounts);

        Assert.Null(KanbanEventsWire.Parse("[]"));
        Assert.Null(KanbanEventsWire.Parse("""{"ok":true}"""));
        Assert.Null(KanbanEventsWire.Parse("not json"));
    }

    [Fact]
    public void ClassifiesSocketEndings()
    {
        Assert.Equal(KanbanEventsWire.EndingKind.Unsupported, KanbanEventsWire.EndingFor(null, 404));
        Assert.Equal(KanbanEventsWire.EndingKind.Unsupported, KanbanEventsWire.EndingFor(null, 403));
        Assert.Equal(KanbanEventsWire.EndingKind.Unsupported, KanbanEventsWire.EndingFor(null, 405));
        Assert.Equal(KanbanEventsWire.EndingKind.Unsupported, KanbanEventsWire.EndingFor(null, 501));
        Assert.Equal(KanbanEventsWire.EndingKind.PolicyViolation, KanbanEventsWire.EndingFor(1008, null));
        Assert.Equal(KanbanEventsWire.EndingKind.Retry, KanbanEventsWire.EndingFor(null, 502));
        Assert.Equal(KanbanEventsWire.EndingKind.Retry, KanbanEventsWire.EndingFor(1006, null));
        Assert.Equal(KanbanEventsWire.EndingKind.Retry, KanbanEventsWire.EndingFor(null, null));
    }
}

public class KanbanLiveUpdatesTests
{
    private const string BoardPath = "/api/plugins/kanban/board";
    private const string BoardsPath = "/api/plugins/kanban/boards";

    private sealed class FakeKanbanEventsSocket(int? refusedStatus = null) : IKanbanEventsSocket
    {
        private readonly Channel<(string? Message, int? Close, int? Refused)> _incoming = Channel.CreateUnbounded<(string?, int?, int?)>();
        public bool Closed { get; private set; }
        public int? CloseCode { get; private set; }
        public int? RefusedStatus { get; private set; } = refusedStatus;

        public void Push(string text) => _incoming.Writer.TryWrite((text, null, null));
        public void Fail(int? closeCode = null, int? refused = null) => _incoming.Writer.TryWrite((null, closeCode, refused));

        public async Task<string> ReceiveAsync(CancellationToken ct)
        {
            if (RefusedStatus is { } status) throw new InvalidOperationException($"HTTP {status}");
            var item = await _incoming.Reader.ReadAsync(ct);
            if (item.Message != null) return item.Message;
            if (item.Close != null) CloseCode = item.Close;
            if (item.Refused != null) RefusedStatus = item.Refused;
            throw new IOException("socket closed");
        }

        public void Close()
        {
            Closed = true;
            _incoming.Writer.TryComplete();
        }
    }

    private static JsonNode BoardJson(long eventId, params (string Id, string Title, string Status)[] tasks) => new JsonObject
    {
        ["columns"] = new JsonArray([.. new[] { "triage", "todo", "scheduled", "ready", "running", "blocked", "review", "done" }.Select(name =>
            (JsonNode)new JsonObject
            {
                ["name"] = name,
                ["tasks"] = new JsonArray([.. tasks.Where(t => t.Status == name).Select(t => (JsonNode)new JsonObject { ["id"] = t.Id, ["title"] = t.Title, ["status"] = t.Status })]),
            })]),
        ["latest_event_id"] = eventId,
    };

    private static KanbanStoreTiming FastTiming() => new()
    {
        Poll = TimeSpan.FromHours(1),
        PollWhenLive = TimeSpan.FromHours(1),
        EventCoalesce = TimeSpan.FromMilliseconds(40),
        RetryBase = TimeSpan.FromMilliseconds(40),
        RetryMax = TimeSpan.FromMilliseconds(200),
        RetryDelay = TimeSpan.FromMilliseconds(20),
    };

    private static Dictionary<string, string> QueryMap(IReadOnlyList<KeyValuePair<string, string>> query) =>
        query.ToDictionary(kv => kv.Key, kv => kv.Value);

    private static async Task Until(Func<bool> condition, int ms = 3000)
    {
        var until = DateTime.UtcNow.AddMilliseconds(ms);
        while (!condition())
        {
            if (DateTime.UtcNow > until) throw new TimeoutException("condition not met");
            await Task.Delay(15);
        }
    }

    [Fact]
    public Task LiveEventsStreamStartsAtBoardCursorAndRefreshesBoardAndBoardsLive() => MainLoop.Drive(async () =>
    {
        var status = "ready";
        long eventId = 41;
        var rest = new FakeRest(r => r.Path switch
        {
            BoardPath => BoardJson(eventId, ("t_a", "Ship live board", status)),
            BoardsPath => JsonNode.Parse("""{"boards":[{"slug":"release-2-4","total":1,"is_current":true}],"current":"release-2-4"}""")!,
            _ => new JsonObject { ["ok"] = true },
        });
        var dials = new List<(Dictionary<string, string> Query, FakeKanbanEventsSocket Socket)>();
        var store = new KanbanStore(new KanbanApi(rest), "acct", timing: FastTiming(), dialEvents: (q, _) =>
        {
            var s = new FakeKanbanEventsSocket();
            dials.Add((QueryMap(q), s));
            return Task.FromResult<IKanbanEventsSocket>(s);
        });
        var batches = new List<KanbanLiveBatch>();
        store.LiveEvents += batches.Add;

        store.SetVisible(true);
        await Until(() => store.EventsLive);
        Assert.Single(dials);
        Assert.False(dials[0].Query.ContainsKey("board"));
        Assert.Equal("41", dials[0].Query["since"]);
        Assert.Equal("ready", store.Board!.Task("t_a")!.Status);

        var boardsBefore = rest.Log.Count(r => r.Path == BoardsPath);
        status = "running";
        eventId = 42;
        dials[0].Socket.Push("""{"events":[{"id":42,"task_id":"t_a","kind":"claimed"}],"cursor":42}""");

        await Until(() => store.Board?.Task("t_a")?.Status == "running");
        await Until(() => rest.Log.Count(r => r.Path == BoardsPath) > boardsBefore);
        Assert.Contains("t_a", batches[^1].TaskIds);

        // Heartbeat refreshes board without hitting /boards again.
        var boardsAfterClaim = rest.Log.Count(r => r.Path == BoardsPath);
        var boardReadsBeforeHeartbeat = rest.Log.Count(r => r.Path == BoardPath);
        eventId = 43;
        dials[0].Socket.Push("""{"events":[{"id":43,"task_id":"t_a","kind":"heartbeat"}],"cursor":43}""");
        await Until(() => rest.Log.Count(r => r.Path == BoardPath) > boardReadsBeforeHeartbeat);
        await Task.Delay(80);
        Assert.Equal(boardsAfterClaim, rest.Log.Count(r => r.Path == BoardsPath));

        store.Stop();
    });

    [Fact]
    public Task AlreadyAppliedCursorSkipsRedundantBoardReadAndBurstsCoalesce() => MainLoop.Drive(async () =>
    {
        var status = "todo";
        long eventId = 10;
        var rest = new FakeRest(r => r.Path == BoardPath
            ? BoardJson(eventId, ("t_a", "Task A", status))
            : JsonNode.Parse("""{"boards":[{"slug":"default","total":1,"is_current":true}],"current":"default"}""")!);
        FakeKanbanEventsSocket? socket = null;
        var timing = FastTiming() with { EventCoalesce = TimeSpan.FromMilliseconds(120) };
        var store = new KanbanStore(new KanbanApi(rest), "acct", timing: timing, dialEvents: (_, _) =>
        {
            socket = new FakeKanbanEventsSocket();
            return Task.FromResult<IKanbanEventsSocket>(socket);
        });

        store.SetVisible(true);
        await Until(() => store.EventsLive);
        var readsAfterOpen = rest.Log.Count(r => r.Path == BoardPath);

        socket!.Push("""{"events":[{"id":10,"task_id":"t_a","kind":"status"}],"cursor":10}""");
        await Task.Delay(160);
        Assert.Equal(readsAfterOpen, rest.Log.Count(r => r.Path == BoardPath));

        status = "done";
        eventId = 15;
        for (var id = 11; id <= 15; id++)
            socket.Push($$"""{"events":[{"id":{{id}},"task_id":"t_a","kind":"heartbeat"}],"cursor":{{id}}}""");

        await Until(() => store.Board?.Task("t_a")?.Status == "done");
        await Task.Delay(200);
        var readsForBurst = rest.Log.Count(r => r.Path == BoardPath) - readsAfterOpen;
        Assert.InRange(readsForBurst, 1, 2);

        store.Stop();
    });

    private sealed class AsyncRest(Func<string, string, Task<JsonNode?>> respond) : IPagesRest
    {
        public List<(string Method, string Path)> Log { get; } = [];
        public Task<JsonNode?> JsonAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, TimeSpan? timeout = null, CancellationToken ct = default)
        {
            Log.Add((method.Method, path));
            return respond(method.Method, path);
        }
        public Task<string> UploadAsync(string path, IEnumerable<KeyValuePair<string, string>>? query, string contentType, string bodyFile,
            TimeSpan timeout, Action<long, long>? progress = null, CancellationToken ct = default) => throw new NotImplementedException();
        public Task DownloadAsync(string path, IEnumerable<KeyValuePair<string, string>>? query, string file, long ceiling,
            CancellationToken ct = default) => throw new NotImplementedException();
    }

    [Fact]
    public Task InFlightOptimisticWriteIsNotOverwrittenByIncomingLiveEvent() => MainLoop.Drive(async () =>
    {
        var patchGate = new TaskCompletionSource();
        var patchStarted = false;
        var status = "todo";
        long eventId = 5;
        var rest = new AsyncRest(async (method, path) =>
        {
            if (method == "GET" && path == BoardPath) return BoardJson(eventId, ("t_a", "A", status));
            if (method == "PATCH" && path == "/api/plugins/kanban/tasks/t_a")
            {
                patchStarted = true;
                await patchGate.Task;
                status = "ready";
                eventId = 7;
                return new JsonObject { ["task"] = new JsonObject { ["id"] = "t_a", ["title"] = "A", ["status"] = "ready" } };
            }
            return new JsonObject { ["ok"] = true };
        });
        FakeKanbanEventsSocket? socket = null;
        var store = new KanbanStore(new KanbanApi(rest, new KanbanNudger(rest, TimeSpan.FromMinutes(1))), "acct", timing: FastTiming(), dialEvents: (_, _) =>
        {
            socket = new FakeKanbanEventsSocket();
            return Task.FromResult<IKanbanEventsSocket>(socket);
        });

        store.SetVisible(true);
        await Until(() => store.EventsLive);
        var task = store.Board!.Task("t_a")!;

        var move = store.MoveAsync(task, "ready");
        await Until(() => patchStarted);
        Assert.Equal("ready", store.Board!.Task("t_a")!.Status);
        var readsDuringWrite = rest.Log.Count(r => r.Path == BoardPath);

        socket!.Push("""{"events":[{"id":6,"task_id":"t_other","kind":"heartbeat"}],"cursor":6}""");
        await Task.Delay(120);
        Assert.Equal(readsDuringWrite, rest.Log.Count(r => r.Path == BoardPath));
        Assert.Equal("ready", store.Board!.Task("t_a")!.Status);

        patchGate.TrySetResult();
        await move;
        await Until(() => rest.Log.Count(r => r.Path == BoardPath) > readsDuringWrite);
        Assert.Equal("ready", store.Board!.Task("t_a")!.Status);

        store.Stop();
    });

    [Fact]
    public Task BoardSwitchClosesOldSocketAndDialsNewBoardWithItsCursor() => MainLoop.Drive(async () =>
    {
        var rest = new FakeRest(r => r.Path switch
        {
            BoardsPath => JsonNode.Parse("""{"boards":[{"slug":"release-2-4","total":1,"is_current":true},{"slug":"home","total":1}],"current":"release-2-4"}""")!,
            BoardPath => r.Query.GetValueOrDefault("board") == "home"
                ? BoardJson(99, ("t_h", "Home task", "todo"))
                : BoardJson(12, ("t_r", "Release task", "todo")),
            _ => new JsonObject { ["ok"] = true },
        });
        var dials = new List<(Dictionary<string, string> Query, FakeKanbanEventsSocket Socket)>();
        var store = new KanbanStore(new KanbanApi(rest), "acct", timing: FastTiming(), dialEvents: (q, _) =>
        {
            var s = new FakeKanbanEventsSocket();
            dials.Add((QueryMap(q), s));
            return Task.FromResult<IKanbanEventsSocket>(s);
        });

        store.SetVisible(true);
        await Until(() => dials.Count == 1 && store.EventsLive);
        Assert.False(dials[0].Query.ContainsKey("board"));
        Assert.Equal("12", dials[0].Query["since"]);

        store.Select("home");
        Assert.True(dials[0].Socket.Closed);
        await Until(() => dials.Count == 2 && store.EventsLive);
        Assert.Equal("home", dials[1].Query["board"]);
        Assert.Equal("99", dials[1].Query["since"]);

        store.Stop();
    });

    [Fact]
    public Task Unsupported404FallsBackToPollingUntilGatewayReady() => MainLoop.Drive(async () =>
    {
        var rest = new FakeRest(r => r.Path == BoardPath ? BoardJson(3, ("t_a", "A", "todo")) : new JsonObject { ["ok"] = true });
        var dialCount = 0;
        var allowLive = false;
        var timing = FastTiming() with { Poll = TimeSpan.FromMilliseconds(120) };
        var store = new KanbanStore(new KanbanApi(rest), "acct", timing: timing, dialEvents: (_, _) =>
        {
            dialCount++;
            return Task.FromResult<IKanbanEventsSocket>(allowLive ? new FakeKanbanEventsSocket() : new FakeKanbanEventsSocket(refusedStatus: 404));
        });

        store.SetVisible(true);
        await Until(() => dialCount == 1);
        await Task.Delay(350);
        Assert.Equal(1, dialCount);
        Assert.False(store.EventsLive);
        Assert.True(rest.Log.Count(r => r.Path == BoardPath) >= 2);

        allowLive = true;
        store.GatewayReady();
        await Until(() => store.EventsLive);
        Assert.Equal(2, dialCount);

        store.Stop();
    });

    [Fact]
    public Task DropReconnectsWithLastCursorAndHideClosesSocket() => MainLoop.Drive(async () =>
    {
        var rest = new FakeRest(r => r.Path == BoardPath ? BoardJson(20, ("t_a", "A", "todo")) : new JsonObject { ["ok"] = true });
        var dials = new List<(Dictionary<string, string> Query, FakeKanbanEventsSocket Socket)>();
        var store = new KanbanStore(new KanbanApi(rest), "acct", timing: FastTiming(), dialEvents: (q, _) =>
        {
            var s = new FakeKanbanEventsSocket();
            dials.Add((QueryMap(q), s));
            return Task.FromResult<IKanbanEventsSocket>(s);
        });

        store.SetVisible(true);
        await Until(() => store.EventsLive);
        dials[0].Socket.Push("""{"events":[{"id":25,"task_id":"t_a","kind":"heartbeat"}],"cursor":25}""");
        await Task.Delay(60);

        dials[0].Socket.Fail(closeCode: 1006);
        await Until(() => dials.Count >= 2 && store.EventsLive);
        Assert.Equal("25", dials[1].Query["since"]);

        store.SetVisible(false);
        Assert.True(dials[1].Socket.Closed);
        Assert.False(store.EventsLive);
    });

    [Fact]
    public Task PolicyViolation1008RefreshesBoardsToFallBackFromDeletedBoard() => MainLoop.Drive(async () =>
    {
        var boardsAlive = true;
        var rest = new FakeRest(r => r.Path switch
        {
            BoardsPath => boardsAlive
                ? JsonNode.Parse("""{"boards":[{"slug":"default","total":1,"is_current":true},{"slug":"home","total":1}],"current":"default"}""")!
                : JsonNode.Parse("""{"boards":[{"slug":"default","total":1,"is_current":true}],"current":"default"}""")!,
            BoardPath => BoardJson(4, ("t_a", "A", "todo")),
            _ => new JsonObject { ["ok"] = true },
        });
        var dials = new List<(Dictionary<string, string> Query, FakeKanbanEventsSocket Socket)>();
        var store = new KanbanStore(new KanbanApi(rest), "acct", timing: FastTiming(), dialEvents: (q, _) =>
        {
            var s = new FakeKanbanEventsSocket();
            dials.Add((QueryMap(q), s));
            return Task.FromResult<IKanbanEventsSocket>(s);
        });

        await store.ReadBoardsAsync();
        store.Select("home");
        store.SetVisible(true);
        await Until(() => dials.Count > 0 && dials[^1].Query.GetValueOrDefault("board") == "home" && store.EventsLive);
        var homeSocket = dials[^1].Socket;

        boardsAlive = false;
        homeSocket.Fail(closeCode: 1008);
        await Until(() => store.Slug == "" && !dials[^1].Query.ContainsKey("board") && store.EventsLive);

        store.Stop();
    });
}
