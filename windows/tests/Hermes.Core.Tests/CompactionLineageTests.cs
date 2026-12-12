using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Bots;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Sessions;
using Hermes.Core.Shell;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

public sealed class CompactionLineageTests
{
    private sealed class MemoryCache : ITranscriptCache
    {
        public Dictionary<(string Account, string Profile, string StoredId), IReadOnlyList<ChatMessage>> Entries { get; } = [];

        public IReadOnlyList<ChatMessage>? Read(string account, string profile, string storedId) =>
            Entries.GetValueOrDefault((account, profile, storedId));

        public void Write(string account, string profile, string storedId, IReadOnlyList<ChatMessage> messages) =>
            Entries[(account, profile, storedId)] = [.. messages];

        public void Purge(string account)
        {
            foreach (var k in Entries.Keys.Where(k => k.Account == account).ToList())
                Entries.Remove(k);
        }
    }

    private sealed class FakeGateway : IListsGateway
    {
        public string AccountId => "synthetic-compaction";
        public bool SupportsProjectSessionsPaging => false;
        public List<(string Method, string? SessionId)> Calls { get; } = [];

        public Task<RestAnswer> RestAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, CancellationToken ct = default)
        {
            if (path.EndsWith("/messages", StringComparison.Ordinal))
                return Task.FromResult(new RestAnswer(200, "{}"));
            Calls.Add((method.Method, path));
            return Task.FromResult(new RestAnswer(200, "{}"));
        }

        public Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default)
        {
            Calls.Add((method, parameters["session_id"]?.GetValue<string>()));
            return Task.FromResult<JsonNode>(new JsonObject());
        }
    }

    private sealed class LoopbackChatGateway : IAsyncDisposable
    {
        private readonly HttpListener _http = new();
        private readonly CancellationTokenSource _life = new();
        private WebSocket? _ws;

        public string Url { get; }
        public string HistorySessionId { get; set; } = "s-new";

        public LoopbackChatGateway()
        {
            var probe = new TcpListener(IPAddress.Loopback, 0);
            probe.Start();
            var port = ((IPEndPoint)probe.LocalEndpoint).Port;
            probe.Stop();
            Url = $"http://127.0.0.1:{port}";
            _http.Prefixes.Add(Url + "/");
            _http.Start();
            _ = Task.Run(Serve);
        }

        public async Task EmitEventAsync(string type, string sessionId, JsonObject payload)
        {
            if (_ws is not { State: WebSocketState.Open } ws)
                throw new InvalidOperationException("WebSocket is not connected.");
            await SendJsonAsync(ws, new JsonObject
            {
                ["jsonrpc"] = "2.0",
                ["method"] = "event",
                ["params"] = new JsonObject
                {
                    ["type"] = type,
                    ["session_id"] = sessionId,
                    ["payload"] = payload,
                },
            });
        }

        private async Task Serve()
        {
            while (!_life.IsCancellationRequested)
            {
                HttpListenerContext ctx;
                try { ctx = await _http.GetContextAsync(); }
                catch { return; }
                _ = Task.Run(() => Handle(ctx));
            }
        }

        private async Task Handle(HttpListenerContext ctx)
        {
            var path = ctx.Request.Url!.AbsolutePath;
            if (path == "/api/auth/ws-ticket")
            {
                await WriteJsonAsync(ctx, """{"ticket":"synthetic-ticket"}""");
                return;
            }
            if (path.EndsWith("/messages", StringComparison.Ordinal))
            {
                var payload = new JsonObject
                {
                    ["session_id"] = HistorySessionId,
                    ["messages"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["id"] = 1,
                            ["role"] = "user",
                            ["content"] = "continue analysis",
                            ["timestamp"] = 1791560000,
                        },
                    },
                    ["has_more"] = false,
                };
                await WriteJsonAsync(ctx, payload.ToJsonString());
                return;
            }
            if (path == "/api/ws" && ctx.Request.IsWebSocketRequest)
            {
                var ws = (await ctx.AcceptWebSocketAsync(null)).WebSocket;
                _ws = ws;
                await SendJsonAsync(ws, new JsonObject
                {
                    ["jsonrpc"] = "2.0",
                    ["method"] = "event",
                    ["params"] = new JsonObject
                    {
                        ["type"] = "gateway.ready",
                        ["payload"] = new JsonObject { ["replay_epoch"] = "e1" },
                    },
                });
                var buffer = new byte[64 * 1024];
                while (ws.State == WebSocketState.Open && !_life.IsCancellationRequested)
                {
                    using var frame = new MemoryStream();
                    WebSocketReceiveResult got;
                    do
                    {
                        try { got = await ws.ReceiveAsync(buffer, _life.Token); }
                        catch { return; }
                        if (got.MessageType == WebSocketMessageType.Close) return;
                        frame.Write(buffer, 0, got.Count);
                    } while (!got.EndOfMessage);

                    var msg = JsonNode.Parse(Encoding.UTF8.GetString(frame.ToArray()))!.AsObject();
                    var id = msg["id"]!.DeepClone();
                    var method = msg["method"]!.GetValue<string>();
                    JsonNode result = method switch
                    {
                        "session.resume" => new JsonObject
                        {
                            ["session_id"] = "rt-1",
                            ["status"] = "active",
                        },
                        _ => new JsonObject { ["ok"] = true },
                    };
                    await SendJsonAsync(ws, new JsonObject
                    {
                        ["jsonrpc"] = "2.0",
                        ["id"] = id,
                        ["result"] = result,
                    });
                }
                return;
            }
            ctx.Response.StatusCode = 404;
            ctx.Response.Close();
        }

        private static async Task WriteJsonAsync(HttpListenerContext ctx, string json)
        {
            var bytes = Encoding.UTF8.GetBytes(json);
            ctx.Response.StatusCode = 200;
            ctx.Response.ContentType = "application/json";
            ctx.Response.ContentLength64 = bytes.Length;
            await ctx.Response.OutputStream.WriteAsync(bytes);
            ctx.Response.Close();
        }

        private static Task SendJsonAsync(WebSocket ws, JsonNode n) =>
            ws.SendAsync(Encoding.UTF8.GetBytes(n.ToJsonString()), WebSocketMessageType.Text, true, CancellationToken.None);

        public ValueTask DisposeAsync()
        {
            _life.Cancel();
            try { _http.Close(); } catch (ObjectDisposedException) { }
            return ValueTask.CompletedTask;
        }
    }

    private static SidebarSessionRow Row(string id, string? root = null, string[]? lineage = null, bool unread = false, long count = 4)
    {
        var obj = new JsonObject
        {
            ["id"] = id,
            ["profile"] = "scout",
            ["title"] = "Long debugging chat",
            ["last_active"] = 1791560000.0,
            ["message_count"] = count,
            ["unread"] = unread,
        };
        if (root != null) obj["_lineage_root_id"] = root;
        if (lineage != null) obj["_lineage_ids"] = new JsonArray([.. lineage.Select(x => (JsonNode)JsonValue.Create(x)!)]);
        return SidebarSessionRow.From(obj)!;
    }

    private static string WinSource(params string[] parts)
    {
        var dir = AppContext.BaseDirectory;
        while (dir != null && !File.Exists(Path.Combine(dir, "HermesHQ.sln")))
            dir = Directory.GetParent(dir)?.FullName;
        Assert.NotNull(dir);
        return File.ReadAllText(Path.Combine([dir!, "src", "HermesHQ.Windows", .. parts])).ReplaceLineEndings("\n");
    }

    private static async Task Until(Func<bool> predicate, int seconds = 10)
    {
        var deadline = DateTime.UtcNow.AddSeconds(seconds);
        while (!predicate())
        {
            if (DateTime.UtcNow > deadline) throw new TimeoutException("Condition was not met in time.");
            await Task.Delay(20);
        }
    }

    [Fact]
    public void SidebarRowDecodesCompactionLineageAndMatchesAllSegments()
    {
        var row = Row("s-new", root: "s-root", lineage: ["s-root", "s-old", "s-new"]);

        Assert.Equal("s-root", row.LineageRootId);
        Assert.Equal(["s-root", "s-old", "s-new"], row.LineageIds);
        Assert.Equal("s-root", row.DurableId);
        Assert.True(row.MatchesSessionId("s-new"));
        Assert.True(row.MatchesSessionId("s-old"));
        Assert.True(row.MatchesSessionId("s-root"));
        Assert.False(row.MatchesSessionId("s-other"));

        var working = new HashSet<string>(StringComparer.Ordinal) { "s-old" };
        Assert.Equal("s-old", row.LiveId(working.Contains));
        Assert.Null(row.LiveId(id => id == "s-other"));
    }

    [Fact]
    public void SessionStoreFollowsCompactedSelectionPreservesWorkingAndResolvesOldSegmentId()
    {
        var store = new SessionStore(new FakeGateway(), new MemoryDeviceStore());
        var initial = Row("s-old", root: "s-root", lineage: ["s-root", "s-old"], count: 10);
        store.Apply(new SidebarPayload([initial], [], [], []));
        store.Selected = ("scout", "s-old");
        store.SetRunning(new HashSet<string>(StringComparer.Ordinal) { "s-old" });
        store.SetSteps(new Dictionary<string, string>(StringComparer.Ordinal) { ["s-old"] = "running tests" });

        // Gateway compacts mid-turn: s-old is replaced by s-new carrying s-old in _lineage_ids.
        var compacted = Row("s-new", root: "s-root", lineage: ["s-root", "s-old", "s-new"], unread: true, count: 14);
        store.Apply(new SidebarPayload([compacted], [], [], []));

        Assert.Equal(("scout", "s-new"), store.Selected);
        Assert.Equal("s-new", store.Row("scout", "s-old")?.Id);
        Assert.Equal("s-new", store.ResolveRow("scout", "s-old", "s-root")?.Id);

        var summary = Assert.Single(store.LiveSummaries());
        Assert.Equal("s-new", summary.Id);
        Assert.Equal("s-root", summary.DurableId);
        Assert.True(summary.MatchesSessionId("s-old"));
        Assert.True(summary.IsRunning);
        Assert.Equal(SessionStatus.Working, summary.Status);
        Assert.Equal("running tests", summary.Step);
        Assert.False(summary.Unread);
    }

    [Fact]
    public async Task ChatSessionAdoptsCompactedIdFromHistoryAndSessionInfo()
    {
        await using var gw = new LoopbackChatGateway { HistorySessionId = "s-new" };
        var cache = new MemoryCache();
        var account = new StoredAccount(gw.Url, "synthetic");
        await using var client = new HermesClient(new GatewaySession(GatewayAddress.Validated(gw.Url), account, new MemoryTokenStore()), cache);
        await using var chat = client.OpenChat("scout", "s-old", "Long debugging chat");

        var resolutions = new List<(string From, string To)>();
        chat.StoredIdResolved += (from, to) => { lock (resolutions) resolutions.Add((from, to)); };

        await chat.OpenAsync();
        await Until(() => chat.RuntimeId != null);

        Assert.Equal("s-new", chat.StoredId);
        Assert.Contains(("s-old", "s-new"), resolutions);
        Assert.True(cache.Entries.ContainsKey((client.AccountId, "scout", "s-new")));
        Assert.False(cache.Entries.ContainsKey((client.AccountId, "scout", "s-old")));

        await gw.EmitEventAsync("session.info", chat.RuntimeId!, new JsonObject { ["stored_session_id"] = "s-newer" });
        await Until(() => chat.StoredId == "s-newer");

        Assert.Contains(("s-new", "s-newer"), resolutions);
    }

    [Fact]
    public void WorkspaceTabListReplacesCompactedSessionIdInPlace()
    {
        var list = new WorkspaceTabList(
        [
            new WorkspaceTabRecord(WorkspaceTabKind.Bot, "alpha", "alpha", "Alpha"),
            new WorkspaceTabRecord(WorkspaceTabKind.Session, "scout", "s-old", "Long debugging chat"),
            new WorkspaceTabRecord(WorkspaceTabKind.Bot, "scout", "scout", "Scout"),
        ]);

        Assert.True(list.ReplaceSessionId("scout", "s-old", "s-new"));
        Assert.Equal(["bot:alpha", "session:scout:s-new", "bot:scout"], list.Tabs.Select(t => t.TabId));
        Assert.Equal("Long debugging chat", list.Tabs[1].Title);

        // If target already exists as its own tab, replacing removes the duplicate stale tab.
        list.Open(new WorkspaceTabRecord(WorkspaceTabKind.Session, "scout", "s-tip", "Long debugging chat"));
        Assert.True(list.ReplaceSessionId("scout", "s-new", "s-tip"));
        Assert.Equal(["bot:alpha", "bot:scout", "session:scout:s-tip"], list.Tabs.Select(t => t.TabId));
    }

    [Fact]
    public void SessionsPageFollowsCompactedLineageAndGuardsActiveTurnBeforeClosing()
    {
        var src = WinSource("Pages", "SessionsPage.xaml.cs");
        Assert.Contains("MatchesSessionId(", src);
        Assert.Contains("FollowCompactedId(", src);
        Assert.Contains("HasActiveTurn != true", src);
        Assert.Contains("CloseEmbeddedChat()", src);
    }
}
