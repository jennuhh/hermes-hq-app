using System.Net;
using System.Net.Sockets;
using System.Net.WebSockets;
using System.Text;
using System.Text.Json.Nodes;
using Hermes.Core.Auth;
using Hermes.Core.Chat;
using Hermes.Core.Model;
using Hermes.Core.Net;
using Hermes.Core.Transcripts;

namespace Hermes.Core.Tests;

[CollectionDefinition("ChatDisplaySettings", DisableParallelization = true)]
public sealed class ChatDisplaySettingsCollection;

[Collection("ChatDisplaySettings")]
public class MessageReactionsSessionTests
{
    private sealed class MemoryPreferences : IPreferences
    {
        private readonly Dictionary<string, string?> _values = new(StringComparer.Ordinal);
        public string? Get(string key) => _values.GetValueOrDefault(key);
        public void Set(string key, string? value)
        {
            if (value == null) _values.Remove(key);
            else _values[key] = value;
        }
    }

    private sealed class LoopbackGateway : IAsyncDisposable
    {
        private readonly HttpListener _http = new();
        private readonly CancellationTokenSource _life = new();
        private readonly List<(string Method, JsonObject Params)> _calls = [];
        private int _resumeSeq;

        public string Url { get; }
        public Func<string, JsonObject, (JsonNode? Result, (int Code, string Message)? Error)>? OnRpc { get; set; }
        public JsonArray HistoryRows { get; set; } = [];

        public LoopbackGateway()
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

        public List<(string Method, JsonObject Params)> Calls(string method)
        {
            lock (_calls) return [.. _calls.Where(c => c.Method == method)];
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
                await WriteJson(ctx, """{"ticket":"synthetic-ticket"}""");
                return;
            }
            if (path.EndsWith("/messages", StringComparison.Ordinal))
            {
                var payload = new JsonObject { ["messages"] = HistoryRows.DeepClone(), ["has_more"] = false };
                await WriteJson(ctx, payload.ToJsonString());
                return;
            }
            if (path == "/api/ws" && ctx.Request.IsWebSocketRequest)
            {
                var ws = (await ctx.AcceptWebSocketAsync(null)).WebSocket;
                await Send(ws, new JsonObject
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
                    WebSocketReceiveResult r;
                    try
                    {
                        do
                        {
                            r = await ws.ReceiveAsync(buffer, _life.Token);
                            if (r.MessageType == WebSocketMessageType.Close) return;
                            frame.Write(buffer, 0, r.Count);
                        } while (!r.EndOfMessage);
                    }
                    catch { return; }
                    if (JsonNode.Parse(Encoding.UTF8.GetString(frame.ToArray())) is not JsonObject req) continue;
                    var method = req["method"]?.GetValue<string>() ?? "";
                    var p = (req["params"] as JsonObject)?.DeepClone() as JsonObject ?? [];
                    lock (_calls) _calls.Add((method, p));
                    if (req["id"] is not { } id) continue;

                    (JsonNode? Result, (int Code, string Message)? Error) reply = OnRpc?.Invoke(method, p) ?? (null, null);
                    if (reply.Error is { } err)
                    {
                        await Send(ws, new JsonObject
                        {
                            ["jsonrpc"] = "2.0",
                            ["id"] = id.DeepClone(),
                            ["error"] = new JsonObject { ["code"] = err.Code, ["message"] = err.Message },
                        });
                        continue;
                    }

                    var result = reply.Result ?? method switch
                    {
                        "session.resume" => new JsonObject { ["session_id"] = $"rt-{++_resumeSeq}" },
                        _ => new JsonObject(),
                    };
                    await Send(ws, new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(), ["result"] = result });
                }
                return;
            }
            ctx.Response.StatusCode = 404;
            ctx.Response.Close();
        }

        private static async Task WriteJson(HttpListenerContext ctx, string json)
        {
            var bytes = Encoding.UTF8.GetBytes(json);
            ctx.Response.ContentType = "application/json";
            ctx.Response.ContentLength64 = bytes.Length;
            await ctx.Response.OutputStream.WriteAsync(bytes);
            ctx.Response.Close();
        }

        private static Task Send(WebSocket ws, JsonNode n) =>
            ws.SendAsync(Encoding.UTF8.GetBytes(n.ToJsonString()), WebSocketMessageType.Text, true, CancellationToken.None);

        public ValueTask DisposeAsync()
        {
            _life.Cancel();
            try { _http.Close(); } catch (ObjectDisposedException) { }
            return ValueTask.CompletedTask;
        }
    }

    private sealed class Harness : IAsyncDisposable
    {
        private readonly IPreferences? _prevStore;
        public LoopbackGateway Gateway { get; } = new();
        public HermesClient Client { get; }
        public ChatSession Chat { get; }
        public MemoryPreferences Prefs { get; } = new();

        public Harness(JsonArray? rows = null)
        {
            _prevStore = ChatDisplaySettings.Store;
            ChatDisplaySettings.Store = Prefs;
            if (rows != null) Gateway.HistoryRows = rows;
            var account = new StoredAccount(Gateway.Url, "synthetic");
            Client = new HermesClient(new GatewaySession(GatewayAddress.Validated(Gateway.Url), account, new MemoryTokenStore()));
            Chat = Client.OpenChat("ivy", "st-1", "Test chat");
        }

        public async ValueTask DisposeAsync()
        {
            ChatDisplaySettings.Store = _prevStore;
            await Chat.DisposeAsync();
            await Client.DisposeAsync();
            await Gateway.DisposeAsync();
        }
    }

    [Fact]
    public async Task ReactAsyncTogglesRetriesOnStaleRuntimeAndSyncsRowId()
    {
        var rows = (JsonArray)JsonNode.Parse("""
        [
            {"role":"user","content":"Ship it?","row_id":21,"timestamp":100},
            {"role":"assistant","content":"Done.","row_id":22,"timestamp":101,"display_metadata":{"reactions":[{"emoji":"👍","author":"agent","at":1}]}}
        ]
        """)!;
        await using var h = new Harness(rows);
        h.Prefs.Set(ChatDisplaySettings.ReactionsKey, "true");
        var reactAttempts = 0;
        h.Gateway.OnRpc = (method, p) =>
        {
            if (method != "message.react") return (null, null);
            reactAttempts++;
            if (reactAttempts == 1) return (null, (4001, "stale session"));
            var emoji = p["emoji"]?.GetValue<string>();
            var list = new JsonArray { new JsonObject { ["emoji"] = "👍", ["author"] = "agent", ["at"] = 1 } };
            if (!string.IsNullOrEmpty(emoji))
                list.Add(new JsonObject { ["emoji"] = emoji, ["author"] = "user", ["at"] = 2 });
            return (new JsonObject { ["row_id"] = 22, ["reactions"] = list }, null);
        };

        await h.Chat.OpenAsync();
        var reply = h.Chat.Messages.Last(m => m.Role == Role.Assistant);
        Assert.True(h.Chat.CanReact(reply.Id));

        await h.Chat.ReactAsync(reply.Id, "❤️");
        var reactCalls = h.Gateway.Calls("message.react");
        Assert.Equal(2, reactCalls.Count); // stale 4001 resumed and retried once
        Assert.Equal(22, reactCalls[1].Params.Int("row_id"));
        Assert.Equal("❤️", reactCalls[1].Params.Str("emoji"));
        Assert.Equal(["👍", "❤️"], h.Chat.Messages.Last(m => m.Role == Role.Assistant).Reactions!.Select(r => r.Emoji).ToArray());

        // Same emoji again clears with emoji: null
        await h.Chat.ReactAsync(reply.Id, "❤️");
        var clearCall = h.Gateway.Calls("message.react").Last();
        Assert.Null(clearCall.Params.Str("emoji"));
        Assert.Equal(["👍"], h.Chat.Messages.Last(m => m.Role == Role.Assistant).Reactions!.Select(r => r.Emoji).ToArray());
    }

    [Fact]
    public async Task ReactAsyncWithoutRowIdSendsNewestRoleAndSavesReturnedRowId()
    {
        var rows = (JsonArray)JsonNode.Parse("""
        [
            {"role":"user","content":"Hello","timestamp":100}
        ]
        """)!;
        await using var h = new Harness(rows);
        h.Prefs.Set(ChatDisplaySettings.ReactionsKey, "true");
        h.Gateway.OnRpc = (method, p) =>
        {
            if (method != "message.react") return (null, null);
            var emoji = p["emoji"]?.GetValue<string>() ?? "❓";
            return (new JsonObject
            {
                ["row_id"] = 30,
                ["reactions"] = new JsonArray { new JsonObject { ["emoji"] = emoji, ["author"] = "user", ["at"] = 1 } },
            }, null);
        };

        await h.Chat.OpenAsync();
        var user = Assert.Single(h.Chat.Messages);
        Assert.Null(user.RowId);
        Assert.True(h.Chat.CanReact(user.Id));

        await h.Chat.ReactAsync(user.Id, "❓");
        var first = Assert.Single(h.Gateway.Calls("message.react"));
        Assert.Equal("user", first.Params.Str("newest_role"));
        Assert.Null(first.Params.Int("row_id"));
        Assert.Equal(30, h.Chat.Messages.Single().ReactionRow);

        await h.Chat.ReactAsync(user.Id, "👍");
        var second = h.Gateway.Calls("message.react").Last();
        Assert.Equal(30, second.Params.Int("row_id"));
        Assert.Null(second.Params.Str("newest_role"));
    }

    [Fact]
    public async Task ReactAsyncMissingMethodRestoresPreviousReactionsAndDisablesCanReact()
    {
        var rows = (JsonArray)JsonNode.Parse("""
        [
            {"role":"assistant","content":"Done.","row_id":22,"timestamp":101,"display_metadata":{"reactions":[{"emoji":"👍","author":"agent","at":1}]}}
        ]
        """)!;
        await using var h = new Harness(rows);
        h.Prefs.Set(ChatDisplaySettings.ReactionsKey, "true");
        h.Gateway.OnRpc = (method, _) => method == "message.react"
            ? (null, (-32601, "unknown method"))
            : (null, null);

        await h.Chat.OpenAsync();
        var reply = Assert.Single(h.Chat.Messages);
        var ex = await Assert.ThrowsAsync<GatewayException>(() => h.Chat.ReactAsync(reply.Id, "😂"));
        Assert.Equal(-32601, ex.RpcCode);
        Assert.Equal(["👍"], Assert.Single(h.Chat.Messages).Reactions!.Select(r => r.Emoji).ToArray());
        Assert.True(h.Chat.ReactionsMissing);
        Assert.False(h.Chat.CanReact(reply.Id));
    }

    [Fact]
    public async Task MirrorReactionsSwitchSyncsOnlyOnceTouchedAndOncePerBotValue()
    {
        await using var h = new Harness();
        await h.Chat.OpenAsync();
        await h.Chat.MirrorReactionsSwitchAsync();
        Assert.Empty(h.Gateway.Calls("config.set")); // untouched: don't override gateway config

        ChatDisplaySettings.Reactions = true;
        Assert.True(ChatDisplaySettings.ReactionsTouched);
        for (var i = 0; i < 100 && h.Gateway.Calls("config.set").Count == 0; i++)
            await Task.Delay(20);
        await h.Chat.MirrorReactionsSwitchAsync();
        await h.Chat.MirrorReactionsSwitchAsync();

        var sets = h.Gateway.Calls("config.set");
        Assert.Single(sets);
        Assert.Equal("display.message_reactions", sets[0].Params.Str("key"));
        Assert.Equal("true", sets[0].Params.Str("value"));
        for (var i = 0; i < 100 && ChatDisplaySettings.ReactionsWritten($"{h.Client.AccountId}|ivy") != true; i++)
            await Task.Delay(20);
        Assert.True(ChatDisplaySettings.ReactionsWritten($"{h.Client.AccountId}|ivy"));
    }

    [Fact]
    public void HistoryFoldPrefersRowHoldingUsersReactionInMultiRowAssistantTurn()
    {
        var rows = (JsonArray)JsonNode.Parse("""
        [
            {"role":"assistant","content":"First","row_id":10,"timestamp":100,"display_metadata":{"reactions":[{"emoji":"❤️","author":"user","at":2}]}},
            {"role":"assistant","content":"Second","row_id":12,"timestamp":101}
        ]
        """)!;
        var folded = HistoryFold.Fold(rows);
        var reply = Assert.Single(folded);
        Assert.Equal(10, reply.ReactionRow);
        Assert.Equal(["❤️"], reply.Reactions!.Select(r => r.Emoji).ToArray());
    }
}
