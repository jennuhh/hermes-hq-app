using System.Text.Json.Nodes;
using Hermes.Core.Bots;
using Hermes.Core.Chat;
using Hermes.Core.Net;
using Hermes.Core.Sessions;

namespace Hermes.Core.Tests;

public class BranchMutationTests
{
    private sealed class FakeAuthorityGateway : IListsGateway
    {
        public string AccountId { get; } = "branch-test-" + Guid.NewGuid().ToString("N");
        public bool SessionAuthority { get; set; } = true;
        public List<(string Method, JsonObject Params)> Calls { get; } = [];
        public List<string> RestPaths { get; } = [];
        public Func<string, JsonObject, int, JsonNode>? OnCall { get; set; }
        public Func<string, RestAnswer>? OnRest { get; set; }

        public Task<JsonNode> CallAsync(string method, JsonObject parameters, TimeSpan timeout, CancellationToken ct = default)
        {
            var copy = (JsonObject)parameters.DeepClone();
            Calls.Add((method, copy));
            var count = Calls.Count(c => c.Method == method);
            if (OnCall != null) return Task.FromResult(OnCall(method, copy, count));
            throw new GatewayException("rpc", $"unknown method: {method}", rpcCode: -32601);
        }

        public Task<RestAnswer> RestAsync(HttpMethod method, string path, IEnumerable<KeyValuePair<string, string>>? query = null,
            JsonNode? body = null, CancellationToken ct = default)
        {
            RestPaths.Add(path);
            if (OnRest != null) return Task.FromResult(OnRest(path));
            return Task.FromResult(new RestAnswer(200, "{}"));
        }
    }

    [Fact]
    public void FoldedAssistantTurnTracksHighestRowIdForBranchBoundary()
    {
        var rows = new JsonNode[]
        {
            new JsonObject { ["id"] = 10, ["role"] = "user", ["content"] = "Plan a trip", ["timestamp"] = 1 },
            new JsonObject
            {
                ["id"] = 11, ["role"] = "assistant", ["content"] = "", ["timestamp"] = 2,
                ["tool_calls"] = new JsonArray(new JsonObject { ["id"] = "c1", ["name"] = "search", ["arguments"] = "{}" }),
            },
            new JsonObject { ["id"] = 12, ["role"] = "tool", ["content"] = "ok", ["tool_call_id"] = "c1", ["timestamp"] = 3 },
            new JsonObject { ["id"] = 13, ["role"] = "assistant", ["content"] = "Here is the plan.", ["timestamp"] = 4 },
        };
        var folded = HistoryFold.Fold(rows);
        Assert.Equal(2, folded.Count);
        var reply = folded[1];
        Assert.Equal(11L, reply.RowId);
        Assert.Equal(13L, reply.LastRowId);
        Assert.Equal(13L, ChatSession.BranchThroughRowId(reply));
    }

    [Fact]
    public async Task AuthorityBranchSendsSessionMutateWithThroughMessageIdAndReturnsChildId()
    {
        BranchMutation.ResetPending();
        var gw = new FakeAuthorityGateway
        {
            OnCall = (method, p, _) => method switch
            {
                "session.resume" => new JsonObject
                {
                    ["session_id"] = "local-owner-1", ["revision"] = 7, ["execution_generation"] = 3,
                },
                "session.mutate" => new JsonObject
                {
                    ["session_id"] = p.Str("session_id"), ["operation"] = "branch", ["revision"] = 8,
                    ["branched_session_id"] = "local-child-99", ["copied_messages"] = 4,
                },
                _ => throw new GatewayException("rpc", $"unexpected {method}", rpcCode: -32601),
            },
        };

        var result = await BranchMutation.SendAsync(gw, "compressed-tip", "ivy", throughMessageId: 13);
        Assert.Equal(new ChatBranchResult("local-child-99", "local-child-99"), result);
        var mutate = Assert.Single(gw.Calls, c => c.Method == "session.mutate").Params;
        Assert.Equal("local-owner-1", mutate.Str("session_id"));
        Assert.Equal("branch", mutate.Str("operation"));
        Assert.Equal("ivy", mutate.Str("profile"));
        Assert.Equal(7L, mutate.Int("expected_revision"));
        Assert.Equal(3L, mutate.Int("expected_generation"));
        Assert.Equal(13L, mutate.Obj("payload").Int("through_message_id"));
    }

    [Fact]
    public async Task AuthorityBranchRetriesFenceConflictAndReplaysRequestIdAfterTimeout()
    {
        BranchMutation.ResetPending();
        var gw = new FakeAuthorityGateway
        {
            OnCall = (method, p, attempt) =>
            {
                if (method == "session.resume")
                {
                    return new JsonObject { ["session_id"] = "local-owner-2", ["revision"] = 4, ["execution_generation"] = 2 };
                }
                if (method == "session.mutate" && attempt == 1)
                {
                    throw new GatewayException("rpc", "revision_conflict",
                        body: """{"reason":"revision_conflict","revision":9,"execution_generation":5}""", rpcCode: 4001);
                }
                if (method == "session.mutate" && attempt == 2)
                {
                    throw new GatewayException("timeout", "request timed out");
                }
                return new JsonObject
                {
                    ["session_id"] = p.Str("session_id"), ["operation"] = "branch", ["revision"] = 10,
                    ["branched_session_id"] = "local-child-replayed", ["copied_messages"] = 2,
                };
            },
        };

        await Assert.ThrowsAsync<GatewayException>(() => BranchMutation.SendAsync(gw, "local-owner-2", "default"));
        var retry = await BranchMutation.SendAsync(gw, "local-owner-2", "default");
        Assert.Equal("local-child-replayed", retry.StoredId);
        var mutates = gw.Calls.Where(c => c.Method == "session.mutate").Select(c => c.Params).ToList();
        Assert.Equal(3, mutates.Count);
        Assert.Equal(4L, mutates[0].Int("expected_revision"));
        Assert.Equal(9L, mutates[1].Int("expected_revision"));
        Assert.Equal(5L, mutates[1].Int("expected_generation"));
        Assert.NotEqual(mutates[0].Str("request_id"), mutates[1].Str("request_id"));
        Assert.Equal(mutates[1].Str("request_id"), mutates[2].Str("request_id"));
        Assert.Equal(9L, mutates[2].Int("expected_revision"));
    }

    [Fact]
    public async Task SessionStoreBranchesThroughSessionMutateOnAuthorityGateway()
    {
        BranchMutation.ResetPending();
        var gw = new FakeAuthorityGateway
        {
            OnCall = (method, p, _) => method switch
            {
                "session.resume" => new JsonObject { ["session_id"] = "local-owner-s" },
                "session.mutate" => new JsonObject
                {
                    ["session_id"] = p.Str("session_id"), ["operation"] = "branch", ["revision"] = 12,
                    ["branched_session_id"] = "local-child-s", ["copied_messages"] = 3,
                },
                _ => new JsonObject(),
            },
            OnRest = path => path.EndsWith("/mutation-snapshot", StringComparison.Ordinal)
                ? new RestAnswer(200, """{"session_id":"local-owner-s","exists":true,"runtime_revision":11,"runtime_generation":4}""")
                : new RestAnswer(200, "{}"),
        };
        var store = new SessionStore(gw, new MemoryDeviceStore());
        var summary = new SessionSummary { Id = "s-tip", Profile = "ivy", Title = "Trip" };
        var id = await store.BranchAsync(summary);
        Assert.Equal("local-child-s", id);
        Assert.DoesNotContain(gw.Calls, c => c.Method == "session.branch_stored");
        Assert.Contains(gw.RestPaths, p => p == "/api/sessions/local-owner-s/mutation-snapshot");
        var mutate = Assert.Single(gw.Calls, c => c.Method == "session.mutate").Params;
        Assert.Equal(11L, mutate.Int("expected_revision"));
        Assert.Equal(4L, mutate.Int("expected_generation"));
    }
}
